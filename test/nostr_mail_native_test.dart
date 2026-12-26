import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_offer.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_addressing.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/media_object.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/features/chat/chat_routes.dart';
import 'package:xveil/state/nostr_chat.dart';

import 'support/isolated_chat.dart';

Future<void> until(
  String stage,
  Future<bool> Function() check, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < timeout) {
    if (await check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  fail(stage);
}

// Pin only this run's ephemeral TLS certificate on its exact loopback
// endpoint. No trust-store changes or certificate exceptions in the app.
class _StandTrust extends HttpOverrides {
  _StandTrust(this.pem, this.port);
  final String pem;
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..badCertificateCallback = (cert, host, p) =>
            host == '127.0.0.1' && p == port && cert.pem.trim() == pem;
}

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  final minutes = int.parse(
    Platform.environment['XV_NOSTR_LOAD_MINUTES'] ?? '0',
  );
  if (minutes != 0 && (minutes < 3 || minutes > 60)) {
    throw ArgumentError('XV_NOSTR_LOAD_MINUTES must be 0 or 3..60');
  }
  final relayPort = Platform.environment['XVEIL_NOSTR_STAND_PORT'];
  test(
    'only Nostr transports sealed offline chat and its receipt after isolation',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final events = NostrMailEvents.load(library: lib);
      if (events == null) {
        if (relayPort != null) fail('Veil library lacks Nostr mail support');
        markTestSkipped('Veil library lacks Nostr mail support');
        return;
      }
      final stand = IsolatedChatStand(lib, ['201::1', '201::2', '201::3']);
      var a = await stand.start(0);
      var b = await stand.start(1);
      final alice = a.invite.nodeId;
      final bob = b.invite.nodeId;
      // Configure fallback on a live route. No external seed or relay.
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv6, 0);
      final sockets = <Socket>[];
      Future<void> cut() async {
        await proxy.close();
        for (final socket in sockets) {
          socket.destroy();
        }
      }

      addTearDown(cut);
      proxy.listen((source) async {
        final target = await Socket.connect(
          InternetAddress.loopbackIPv6,
          b.port,
        );
        sockets.addAll([source, target]);
        source.listen(
          target.add,
          onError: (Object _) => target.destroy(),
          onDone: target.destroy,
        );
        target.listen(
          source.add,
          onError: (Object _) => source.destroy(),
          onDone: source.destroy,
        );
      });
      final invite = BootstrapInvite(
        publicKey: b.invite.publicKey,
        nonce: b.invite.nonce,
        algo: b.invite.algo,
        transport: 'tcp://[::1]:${proxy.port}',
      );
      await a.client.joinP2PEndpoint(invite.toUri());
      Future<bool> direct() async =>
          (await a.client.peerPnetStatus(bob.bytes)).admitted ||
          (await b.client.peerPnetStatus(alice.bytes)).admitted;
      await until('no initial session', direct);
      final temp = await Directory.systemTemp.createTemp('xv-nostr-');
      addTearDown(() => temp.delete(recursive: true));
      final cert = '${temp.path}/stand.pem';
      final key = '${temp.path}/stand.key';
      final made = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '1',
        '-subj',
        '/CN=localhost',
        '-addext',
        'subjectAltName=IP:127.0.0.1',
        '-keyout',
        key,
        '-out',
        cert,
      ]);
      expect(made.exitCode, 0, reason: made.stderr.toString());
      final context = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      addTearDown(() => server.close(force: true));
      final previous = HttpOverrides.current;
      HttpOverrides.global = _StandTrust(
        (await File(cert).readAsString()).trim(),
        server.port,
      );
      addTearDown(() => HttpOverrides.global = previous);
      final stored = <Map<String, dynamic>>[];
      var accepted = 0;
      var reject = true;
      var rejected = 0;
      var historyRequests = 0;
      var bucketRequests = 0;
      var secondaryRequests = 0;
      var rejectBuckets = false;
      var rejectSecondary = false;
      var cap = 0;
      var outage = false;
      var refusedReads = 0;
      String? withheldLabel;
      Map<String, dynamic>? stalledEvent;
      Map<String, dynamic>? behindStall;
      var stalledHeads = 0;
      var pollAllowed = true;
      final revokedFrames = <String>[];
      final revokedClosed = Completer<void>();
      final mirrorWaiting = Completer<void>();
      final releaseMirror = Completer<void>();
      server.listen((request) async {
        if (request.uri.path == '/revoke') {
          pollAllowed = false;
          final ws = await WebSocketTransformer.upgrade(request);
          await for (final frame in ws) {
            final message = jsonDecode(frame as String) as List;
            revokedFrames.add(message.first as String);
            ws.add(jsonEncode(['EOSE', message[1]]));
          }
          revokedClosed.complete();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(request);
        await for (final frame in ws) {
          final msg = jsonDecode(frame as String) as List;
          if (request.uri.path == '/mirror' && msg.first == 'REQ') {
            if (!mirrorWaiting.isCompleted) mirrorWaiting.complete();
            await releaseMirror.future;
          }
          final stalled = stalledEvent;
          if (msg.first == 'REQ' &&
              stalled != null &&
              msg[2]['#d'][0] == stalled['tags'][0][1]) {
            final history = msg[2].containsKey('until');
            ws.add(
              jsonEncode(['EVENT', msg[1], history ? behindStall : stalled]),
            );
            if (!history && ++stalledHeads <= 2) continue;
            ws.add(jsonEncode(['EOSE', msg[1]]));
            continue;
          }
          if (outage && msg.first == 'REQ') {
            refusedReads++;
            ws.add(jsonEncode(['CLOSED', msg[1], 'error: offline']));
            continue;
          }
          if (msg.first == 'REQ' && msg[2]['#d'][0] == withheldLabel) {
            ws.add(jsonEncode(['EOSE', msg[1]]));
            continue;
          }
          if (msg.first == 'REQ' && msg[2]['until'] != null) historyRequests++;
          if (msg.first == 'REQ' && cap > 0) {
            if (msg[2]['#c'] != null) {
              secondaryRequests++;
              if (rejectSecondary) {
                ws.add(jsonEncode(['CLOSED', msg[1], 'unsupported filter']));
                continue;
              }
            }
            if (msg[2]['#b'] != null) {
              bucketRequests++;
              if (rejectBuckets) {
                ws.add(jsonEncode(['CLOSED', msg[1], 'unsupported filter']));
                continue;
              }
            }
            if (msg[2]['limit'] > cap) msg[2]['limit'] = cap;
          }
          // Except during the simulated outage, forward frames through
          // this test-only TLS terminator to an unmodified local relay.
          if (relayPort != null && !reject) {
            final relay = await WebSocket.connect(
              'ws://127.0.0.1:${int.parse(relayPort)}/',
            );
            try {
              relay.add(jsonEncode(msg));
              await for (final reply in relay.timeout(
                const Duration(seconds: 6),
              )) {
                final packet = jsonDecode(reply as String) as List;
                ws.add(reply);
                if (packet.first == 'OK') {
                  expect(packet[2], isTrue, reason: packet.last.toString());
                  stored.add(msg[1] as Map<String, dynamic>);
                  accepted++;
                  break;
                }
                if (packet.first == 'EOSE' || packet.first == 'CLOSED') break;
              }
            } finally {
              await relay.close();
            }
            break;
          }
          if (msg.first == 'EVENT') {
            final event = msg[1] as Map<String, dynamic>;
            if (reject) {
              rejected++;
              ws.add(jsonEncode(['OK', event['id'], false, 'error: offline']));
              continue;
            }
            stored.add(event);
            ws.add('invalid');
            ws.add(jsonEncode(['OK', 'unrelated', false, '']));
            ws.add(jsonEncode(['OK', event['id'], true, '']));
            accepted++;
          } else if (msg.first == 'REQ') {
            final label = msg[2]['#d'][0];
            final limit = msg[2]['limit'] as int;
            final until = msg[2]['until'] as int?;
            final buckets = msg[2]['#b'] as List?;
            final secondary = msg[2]['#c'] as List?;
            final matching = stored.reversed.where(
              (e) =>
                  e['tags'][0][1] == label &&
                  (buckets == null || buckets.contains(e['tags'][2][1])) &&
                  (secondary == null || secondary.contains(e['tags'][3][1])) &&
                  e['created_at'] >= msg[2]['since'] &&
                  (until == null || (e['created_at'] as int) <= until),
            );
            for (final row in matching.take(limit).toList()) {
              ws.add(
                jsonEncode([
                  'EVENT',
                  msg[1],
                  {...row, 'content': 'ZmFrZQ=='},
                ]),
              );
              ws.add(jsonEncode(['EVENT', msg[1], row]));
              ws.add(jsonEncode(['EVENT', msg[1], row]));
            }
            ws.add(jsonEncode(['EOSE', msg[1]]));
          }
        }
      });

      expect(
        () => NostrMailRelay(Uri.parse('ws://example.org'), events),
        throwsFormatException,
      );
      expect(
        () => NostrMailRelay(Uri.parse('wss://user@example.org'), events),
        throwsFormatException,
      );
      final revoked = NostrMailRelay(
        Uri.parse('wss://127.0.0.1:${server.port}/revoke'),
        events,
      );
      await revoked.fetch(Uint8List(32), allowed: () async => pollAllowed);
      await revokedClosed.future.timeout(const Duration(seconds: 2));
      expect(pollAllowed, isFalse);
      expect(
        revokedFrames,
        isEmpty,
        reason: 'permission changed during upgrade',
      );
      var left = await stand.chat(a.client, a.path, b.invite);
      var right = await stand.chat(b.client, b.path, a.invite);
      final code = NostrChatCode.create(alice, bob);
      final labels = NostrChatCode.parse(code, alice, bob);
      final ab = labels.outgoing;
      final ba = labels.incoming;
      final settings = (
        code: code,
        urls: 'wss://127.0.0.1:${server.port}',
        alongsideRelays: false,
        groups: true,
        endpoints: false,
      );
      final parallel = (
        code: code,
        urls: settings.urls,
        alongsideRelays: true,
        groups: true,
        endpoints: false,
      );
      // Existing two- and three-field profiles grant personal chat only.
      await left.store.putSetting(
        'chat.nostr.routes.v1',
        jsonEncode({
          bob.hex: [code, settings.urls, true],
        }),
      );
      await right.store.putSetting(
        'chat.nostr.routes.v1',
        jsonEncode({
          alice.hex: [code, settings.urls],
        }),
      );
      final first = NostrChats(
        alice,
        left.store,
        a.client,
        left.service,
        events,
        a.handle,
      );
      addTearDown(first.close);
      expect(await first.ready, isTrue);
      expect(first.settings(bob)!.groups, isFalse);
      expect(first.groupFallbackPolicy, isEmpty);
      expect(first.settings(bob)!.alongsideRelays, isTrue);
      expect(await first.save(bob, parallel), isTrue);
      final other = NostrChats(
        bob,
        right.store,
        b.client,
        right.service,
        events,
        b.handle,
      );
      addTearDown(other.close);
      expect(await other.ready, isTrue);
      expect(other.settings(alice)!.groups, isFalse);
      expect(other.settings(alice)!.alongsideRelays, isFalse);
      expect(await other.save(alice, settings), isTrue);
      final checkpoint = a.handle!.nostrCheckpoint(bob.bytes);
      expect(checkpoint, isNotNull);
      expect(
        a.handle!.nostrCheckpointLifetime(bob.bytes, checkpoint!),
        greaterThan(Duration.zero),
      );
      expect(
        a.handle!.nostrCheckpointLifetime(alice.bytes, checkpoint),
        Duration.zero,
      );
      expect(
        a.handle!.nostrCheckpoint(alice.bytes, restore: checkpoint),
        isNull,
      );
      expect(
        a.handle!.nostrCheckpoint(bob.bytes, restore: Uint8List(3)),
        isNull,
      );
      final records = jsonDecode(utf8.decode(checkpoint)) as List;
      final registry = base64.decode(records[1] as String);
      registry.last ^= 1;
      records[1] = base64.encode(registry);
      expect(
        a.handle!.nostrCheckpointLifetime(
          bob.bytes,
          utf8.encode(jsonEncode(records)),
        ),
        Duration.zero,
      );
      expect(
        a.handle!.nostrCheckpoint(
          bob.bytes,
          restore: Uint8List.fromList(utf8.encode(jsonEncode(records))),
        ),
        isNull,
      );
      expect(first.hasCheckpoint(bob), isTrue);
      expect(other.hasCheckpoint(alice), isTrue);
      await cut();
      await until(
        'direct session survived isolation',
        () async => !await direct(),
      );

      reject = false;
      // Isolate a backlog on fresh labels. Both clients use real mailbox
      // encryption, but the stress frames bypass the chat database.
      final stress = NostrChatCode.parse(
        NostrChatCode.create(alice, bob),
        alice,
        bob,
      );
      NostrChatRoute batchRoute(NostrChatRoute route, bool sending) =>
          NostrChatRoute(
            me: route.me,
            peer: route.peer,
            crypto: route.crypto,
            allowed: route.allowed,
            accepted: route.accepted,
            outgoing: sending ? stress.outgoing : stress.incoming,
            incoming: sending ? stress.incoming : stress.outgoing,
            relays: [NostrMailRelay(Uri.parse(settings.urls), events)],
          );
      final writer = batchRoute(left.service.nostrRouteFor!(bob)!, true);
      final reader = batchRoute(right.service.nostrRouteFor!(alice)!, false);
      addTearDown(writer.close);
      addTearDown(reader.close);
      // Existing direct-chat routes do not publish group data or their ACKs.
      final tid = 'grp:${'ab' * 32}:${'cd' * 32}:${bob.hex}';
      final groupFrame = const WireEnvelope.groupEntry('{}').withFrameId(tid);
      expect(await writer.deposit(groupFrame.encode()), 0);
      expect(await reader.deposit(WireEnvelope.ack('grpa:$tid').encode()), 0);
      final optedIn = left.service.nostrRouteFor!(bob)!;
      expect(optedIn.groups, isTrue);
      final fileId = 'cd' * 32;
      final nonce = '12' * 12;
      final requestId = 'gcr:${'ab' * 32}:$fileId:$nonce:${bob.hex}';
      final request = WireEnvelope.groupContentRequest(jsonEncode({
        'gid': 'ab' * 32,
        'cid': fileId,
        'req': alice.hex,
        'n': nonce,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'sig': base64Encode(Uint8List(64)),
      })).withFrameId(requestId);
      expect(await writer.deposit(request.encode()), 0);
      expect(await reader.deposit(WireEnvelope.ack(requestId).encode()), 0);
      final wrongPeer = requestId.replaceAll(bob.hex, alice.hex);
      expect(await optedIn.deposit(request.withFrameId(wrongPeer).encode()), 0);
      final unsolicited = groupContentManifestEnvelope(
        jsonEncode({'id': fileId, 'name': 'attachment', 'size': 100}),
      );
      expect(await optedIn.deposit(unsolicited.encode()), 0);
      const receipt = WireEnvelope.groupContentReceipt('{}');
      expect(await optedIn.deposit(receipt.encode()), 0);
      expect(await optedIn.deposit(WireEnvelope.ack(tid).encode()), 0);
      expect(
        await optedIn.deposit(
          groupFrame.withFrameId(tid.replaceAll(bob.hex, alice.hex)).encode(),
        ),
        0,
      );
      expect(
        await optedIn.deposit(
          WireEnvelope.groupEntry('x' * 16385).withFrameId(tid).encode(),
        ),
        0,
      );
      expect(
        await optedIn.deposit(
          WireEnvelope(
            WireKind.groupCallSignal,
            'not group history',
            id: tid,
          ).encode(),
        ),
        0,
      );
      final inviteFrame = const WireEnvelope.spaceInvite(
        '{}',
      ).withFrameId('space-invite:${'12' * 32}');
      expect(await writer.deposit(inviteFrame.encode()), 0);
      expect(
        await reader.deposit(WireEnvelope.ack(inviteFrame.frameId!).encode()),
        0,
      );
      // A sealed event on a personal mailbox still needs local consent.
      final probe = NostrMailRelay(Uri.parse(settings.urls), events);
      for (final frame in [groupFrame, inviteFrame]) {
        final sealed = await writer.crypto.seal(
          recipient: bob,
          appId: chatAppIdFor(bob),
          endpointId: veilChatEndpointId,
          data: frame.encode(),
        );
        expect(
          await probe.publish(events.signSealed(stress.outgoing, sealed)!),
          isTrue,
        );
      }
      final declined = <WireKind>[];
      await reader.drain(
        (msg) async => declined.add(WireEnvelope.decode(msg.payload).kind),
      );
      expect(declined, isEmpty);
      // Same signed events over two WSS connections. Keep the first mirror
      // silent until both group and community frames arrive on the second.
      final mirror = NostrChatRoute(
        me: bob,
        peer: alice,
        crypto: reader.crypto,
        allowed: reader.allowed,
        accepted: reader.accepted,
        groups: true,
        outgoing: stress.incoming,
        incoming: stress.outgoing,
        relays: [
          NostrMailRelay(Uri.parse('${settings.urls}/mirror'), events),
          NostrMailRelay(Uri.parse(settings.urls), events),
        ],
      );
      addTearDown(mirror.close);
      final mirroredKinds = <WireKind>[];
      final both = Completer<void>();
      final poll = mirror.drain((msg) async {
        mirroredKinds.add(WireEnvelope.decode(msg.payload).kind);
        if (mirroredKinds.length == 2) both.complete();
      });
      try {
        await Future.wait([
          mirrorWaiting.future,
          both.future,
        ]).timeout(const Duration(seconds: 5));
      } finally {
        releaseMirror.complete();
        await poll;
      }
      expect(
        mirroredKinds,
        unorderedEquals([WireKind.groupEntry, WireKind.spaceInvite]),
      );
      debugPrint('Nostr mirrored group and community poll passed');
      final earlierWire = await writer.crypto.seal(
        recipient: bob,
        appId: chatAppIdFor(bob),
        endpointId: veilChatEndpointId,
        data: const WireEnvelope.message('earlier', id: 'hidden').encode(),
      );
      behindStall = events.signSealed(stress.outgoing, earlierWire)!;
      final stalledWire = await writer.crypto.seal(
        recipient: bob,
        appId: chatAppIdFor(bob),
        endpointId: veilChatEndpointId,
        data: const WireEnvelope.message('partial', id: 'stalled').encode(),
      );
      stalledEvent = events.signSealed(stress.outgoing, stalledWire)!;
      final partialInbox = <String>[];
      Future<void> readStalled() => reader.drain((msg) async {
        partialInbox.add(WireEnvelope.decode(msg.payload).id!);
      });
      await readStalled();
      expect(partialInbox, ['stalled']);
      await readStalled();
      expect(partialInbox, ['stalled', 'hidden']);
      await readStalled();
      expect(partialInbox, ['stalled', 'hidden']);
      stalledEvent = null;
      final ids = List.generate(44, (i) => 'backlog-$i');
      for (final id in ids) {
        final wire = WireEnvelope(WireKind.message, 'batch', id: id).encode();
        await until(
          'deposit failed for $id',
          () async => await writer.deposit(wire) == 1,
        );
        expect(await writer.deposit(wire), 0);
      }
      // Seal first, then sign each burst in one actual second.
      // No synthetic timestamps or disabled signature checks.
      final burst = <Uint8List>[];
      for (var i = 0; i < 300; i++) {
        final id = 'burst-$i';
        ids.add(id);
        burst.add(
          await writer.crypto.seal(
            recipient: bob,
            appId: chatAppIdFor(bob),
            endpointId: veilChatEndpointId,
            data: WireEnvelope(WireKind.message, 'burst', id: id).encode(),
          ),
        );
      }
      final relay = NostrMailRelay(Uri.parse(settings.urls), events);
      final seconds = <int>{};
      for (final chunk in [burst.take(150), burst.skip(150)]) {
        await Future<void>.delayed(
          Duration(milliseconds: 1010 - DateTime.now().millisecond),
        );
        final signed = [
          for (final blob in chunk) events.signSealed(stress.outgoing, blob)!,
        ];
        expect(signed.map((row) => row['created_at']).toSet(), hasLength(1));
        seconds.add(signed.first['created_at'] as int);
        for (final event in signed) {
          expect(await relay.publish(event), isTrue);
        }
      }
      expect(seconds, hasLength(2));
      cap = 12;
      final received = <String>[];
      Future<void> readBacklog() => reader.drain((msg) async {
        received.add(WireEnvelope.decode(msg.payload).id!);
      });
      for (var i = 0; i < 80 && received.length < ids.length; i++) {
        await readBacklog();
        if (i == 0) {
          expect(received.length, lessThan(150));
          await Future<void>.delayed(const Duration(seconds: 1));
          ids.add('new-during-history');
          expect(
            await writer.deposit(
              WireEnvelope(WireKind.message, 'new', id: ids.last).encode(),
            ),
            1,
          );
        }
        if (i == 1) expect(received, contains(ids.last));
      }
      expect(bucketRequests, greaterThan(0));
      expect(received, unorderedEquals(ids));
      await readBacklog();
      // A replacement for the same mailbox must skip already consumed
      // events. A genuinely fresh reader below still gets the full history.
      final replacement = batchRoute(
        right.service.nostrRouteFor!(alice)!,
        false,
      );
      addTearDown(replacement.close);
      replacement.retainConsumedFrom(reader);
      var duplicates = 0;
      await replacement.drain((_) async {
        duplicates++;
      });
      expect(replacement.recentlyResponded, isTrue);
      expect(duplicates, 0);
      // Replay the same signed history on a fresh reader. Reject every
      // primary tag query and leave secondary matching to the relay.
      rejectBuckets = true;
      final fallback = batchRoute(right.service.nostrRouteFor!(alice)!, false);
      addTearDown(fallback.close);
      final replayed = <String>[];
      final before = secondaryRequests;
      for (var i = 0; i < 100 && replayed.length < ids.length; i++) {
        await fallback.drain((msg) async {
          replayed.add(WireEnvelope.decode(msg.payload).id!);
        });
      }
      expect(secondaryRequests, greaterThan(before));
      expect(replayed, unorderedEquals(ids));
      rejectBuckets = false;
      // Publish only three signed events from the same second and
      // primary bucket with distinct secondary values on a fresh label.
      final isolated = NostrChatCode.parse(
        NostrChatCode.create(alice, bob),
        alice,
        bob,
      ).outgoing;
      final groups = <String, Map<String, Map<String, dynamic>>>{};
      final selected = <Map<String, dynamic>>[];
      for (var i = 0; i < 1500 && selected.isEmpty; i++) {
        final row = events.signSealed(isolated, burst[i % burst.length])!;
        final tags = row['tags'] as List;
        final key = "${row['created_at']}:${tags[2][1]}";
        final group = groups.putIfAbsent(key, () => {});
        group[tags[3][1] as String] = row;
        if (group.length == 3) selected.addAll(group.values);
      }
      expect(selected, hasLength(3));
      for (final row in selected) {
        expect(await relay.publish(row), isTrue);
      }
      for (final limit in [2, 1]) {
        cap = limit;
        final inbox = NostrMailRelay(Uri.parse(settings.urls), events);
        final observed = <String>{};
        final previousCount = secondaryRequests;
        for (var i = 0; i < 24 && observed.length < 3; i++) {
          final page = await inbox.fetch(isolated, allowed: () async => true);
          observed.addAll(page.keys);
        }
        expect(secondaryRequests, greaterThan(previousCount));
        expect(observed, unorderedEquals(selected.map((row) => row['id'])));
      }
      // A transient refusal of both indexes must not strand the rest of
      // the second behind the five-minute idle-history rescan.
      cap = 1;
      final interrupted = NostrMailRelay(Uri.parse(settings.urls), events);
      rejectBuckets = rejectSecondary = true;
      final prior = (bucketRequests, secondaryRequests);
      final partial = await interrupted.fetch(
        isolated,
        allowed: () async => true,
      );
      expect(partial, hasLength(1));
      expect((bucketRequests, secondaryRequests), (prior.$1 + 1, prior.$2 + 1));
      rejectBuckets = rejectSecondary = false;
      final resumed = partial.keys.toSet();
      for (var i = 0; i < 24 && resumed.length < 3; i++) {
        resumed.addAll(
          (await interrupted.fetch(isolated, allowed: () async => true)).keys,
        );
      }
      expect(
        resumed,
        unorderedEquals(selected.map((row) => row['id'])),
        reason: 'filter recovery',
      );
      // Persistent refusal gets one retry, then older history must progress.
      final denied = NostrMailRelay(Uri.parse(settings.urls), events);
      rejectBuckets = rejectSecondary = true;
      final counts = (bucketRequests, secondaryRequests);
      for (var i = 0; i < 4; i++) {
        await denied.fetch(isolated, allowed: () async => true);
      }
      expect(
        (bucketRequests, secondaryRequests),
        (counts.$1 + 2, counts.$2 + 2),
      );
      rejectBuckets = rejectSecondary = false;
      // With both index values identical, a one-row relay can conceal
      // the other event. Repost that message in a later second with its
      // original chat ID, as the durable sender does on a missing receipt.
      final crowded = NostrChatCode.parse(
        NostrChatCode.create(alice, bob),
        alice,
        bob,
      );
      final samples = <String, (int, Map<String, dynamic>)>{};
      final pair = <int, Map<String, dynamic>>{};
      for (var i = 0; i < 4096 && pair.isEmpty; i++) {
        final index = i % burst.length;
        final row = events.signSealed(crowded.outgoing, burst[index])!;
        final tags = row['tags'] as List;
        final key = "${row['created_at']}:${tags[2][1]}:${tags[3][1]}";
        final prior = samples.putIfAbsent(key, () => (index, row));
        if (prior.$1 != index) {
          pair[prior.$1] = prior.$2;
          pair[index] = row;
        }
      }
      expect(pair, hasLength(2));
      for (final event in pair.values) {
        expect(await relay.publish(event), isTrue);
      }
      final narrow = NostrMailRelay(Uri.parse(settings.urls), events);
      final visible = <String>{};
      Future<void> readCrowded() async {
        final page = await narrow.fetch(
          crowded.outgoing,
          allowed: () async => true,
        );
        for (final blob in page.values) {
          final opened = await reader.crypto.open(
            blob: blob,
            ourCertVersion: 0,
          );
          expect(opened.verifiedSender, alice);
          visible.add(WireEnvelope.decode(opened.data).id!);
        }
      }

      final desired = pair.keys.map((i) => 'burst-$i').toSet();
      final beforeCrowding = secondaryRequests;
      for (var i = 0; i < 6; i++) {
        await readCrowded();
      }
      expect(secondaryRequests, greaterThan(beforeCrowding));
      expect(visible, hasLength(1));
      final missing = desired.difference(visible).single;
      await Future<void>.delayed(const Duration(seconds: 1));
      final retry = await writer.crypto.seal(
        recipient: bob,
        appId: chatAppIdFor(bob),
        endpointId: veilChatEndpointId,
        data: WireEnvelope(WireKind.message, 'burst', id: missing).encode(),
      );
      expect(
        await relay.publish(events.signSealed(crowded.outgoing, retry)!),
        isTrue,
      );
      await until('fresh deposit did not recover the hidden message', () async {
        await readCrowded();
        return visible.contains(missing);
      });
      expect(visible, unorderedEquals(desired));
      cap = 0;
      expect(historyRequests, greaterThan(0));
      expect(received, unorderedEquals(ids));
      expect(await direct(), isFalse);

      // A rejected publication must not start a cooldown. A successful
      // message and its receipt have independent retry budgets.
      const id = 'retry-after-rejection';
      final retryWire = WireEnvelope(
        WireKind.message,
        'retry',
        id: id,
      ).encode();
      reject = true;
      final beforeReject = rejected;
      expect(await writer.deposit(retryWire), 0);
      expect(writer.writeFailure, NostrWriteFailure.rejected);
      expect(rejected, greaterThan(beforeReject));
      reject = false;
      expect(await writer.deposit(retryWire), 1);
      expect(writer.writeFailure, isNull);
      expect(await writer.deposit(WireEnvelope.ack(id).encode()), 1);
      expect(await writer.deposit(WireEnvelope.ack(id).encode()), 0);
      stored.clear();
      accepted = 0;
      reject = true;
      final unavailable = NostrMailRelay(Uri.parse(settings.urls), events);
      expect(unavailable.recentlyResponded, isFalse);
      expect(await unavailable.publish(selected.first), isFalse);
      expect(unavailable.recentlyResponded, isFalse);
      rejected = 0;
      const body = 'Private text across the isolated relay';
      await left.service.sendText(bob, body);
      await until(
        'relay did not reject initial deposit',
        () async => rejected > 0,
      );
      await until(
        'contact route did not report the rejected publication',
        () async =>
            first.volunteerRoute(bob)?.writeFailure ==
            NostrWriteFailure.rejected,
      );
      expect(first.groupFallbackPolicy, isEmpty);
      first.close();
      other.close();
      final queued = (await left.store.loadMessages(bob.hex)).single;
      expect(queued.status, isNot(MessageStatus.delivered));
      expect(stored, isEmpty);
      final paths = (a.path, b.path);
      await left.close();
      await right.close();
      await a.stop();
      await b.stop();
      reject = false;
      a = await stand.start(0);
      expect(a.invite.nodeId, alice);
      left = await stand.chat(a.client, paths.$1, b.invite, reopen: true);
      final sender = NostrChats(
        alice,
        left.store,
        a.client,
        left.service,
        events,
        a.handle,
      );
      addTearDown(sender.close);
      expect(await sender.ready, isTrue);
      expect(sender.settings(bob), parallel);
      expect(sender.hasCheckpoint(bob), isTrue);
      final outbound = left.service.nostrRouteFor!(bob)!;
      expect(
        await outbound.allowed(),
        isTrue,
        reason: 'Veil should be offline',
      );
      expect((await left.store.loadMessages(bob.hex)).single.id, queued.id);
      await until(
        'relay did not get a sealed event',
        () async => stored.isNotEmpty,
      );
      expect(accepted, greaterThan(0));
      final sent = (await left.store.loadMessages(bob.hex)).single;
      expect(sent.status, isNot(MessageStatus.delivered));
      expect(jsonEncode(stored), isNot(contains(body)));
      expect(jsonEncode(stored), isNot(contains(alice.hex)));
      expect(jsonEncode(stored), isNot(contains(bob.hex)));
      expect(events.verify(ba, stored.first), isNull);
      expect(events.verify(ab, stored.first), isNotNull);
      await until(
        'successful deposit not observed',
        () async => outbound.recentlyResponded,
      );
      expect(outbound.writeFailure, isNull);
      expect(sender.groupFallbackPolicy, {bob.hex: true});
      // Keep Bob stopped after the relay accepts the first event. Only
      // the normal sender timer can create a fresh copy in a later second.
      final original = stored.first;
      await until('no automatic deposit after an unacknowledged OK', () async {
        return stored
            .skip(1)
            .any(
              (row) =>
                  row['id'] != original['id'] &&
                  row['created_at'] > original['created_at'] &&
                  events.verify(ab, row) != null,
            );
      });
      expect(
        (await left.store.loadMessages(bob.hex)).single.status,
        MessageStatus.sent,
      );
      b = await stand.start(1);
      expect(b.invite.nodeId, bob);
      expect(await direct(), isFalse);
      right = await stand.chat(b.client, paths.$2, a.invite, reopen: true);
      expect(await right.store.loadMessages(alice.hex), isEmpty);
      final notifications = <String?>[];
      final subscription = right.service.incoming.listen(
        (event) => notifications.add(event.messageId),
      );
      addTearDown(subscription.cancel);
      final receiver = NostrChats(
        bob,
        right.store,
        b.client,
        right.service,
        events,
        b.handle,
      );
      addTearDown(receiver.close);
      expect(await receiver.ready, isTrue);
      expect(receiver.settings(alice), settings);
      Future<ChatRoutes> receiverRoutes() => ChatRoutes.read(
        peer: alice,
        client: b.client,
        chats: receiver,
        networkState: () async => null,
        verifiedDevice: (device) =>
            right.service.deviceProofAllowed(alice, device),
      );
      var inbound = right.service.nostrRouteFor!(alice)!;
      // Match the production poller. Do not block a subscription on the
      // independent attempt to send a receipt through the partition.
      Future<void> pollBob() => inbound.drain(
        (msg) => right.service.deliverInbound(msg, waitForReceipts: false),
      );
      Future<void> pollAlice() => outbound.drain(
        (msg) => left.service.deliverInbound(msg, waitForReceipts: false),
      );
      await until('receiver did not open the Nostr message', () async {
        await pollBob();
        return (await right.store.loadMessages(alice.hex)).isNotEmpty;
      });
      expect((await right.store.loadMessages(alice.hex)).single.body, body);
      expect(inbound.recentlyResponded, isTrue);
      expect(receiver.groupFallbackPolicy, {alice.hex: false});
      await until(
        'receipt not posted',
        () async => stored.any((e) => events.verify(ba, e) != null),
      );
      expect(
        (await left.store.loadMessages(bob.hex)).single.status,
        isNot(MessageStatus.delivered),
      );
      await pollAlice();
      await until(
        'receipt did not settle the outbox',
        () async =>
            (await left.store.loadMessageById(bob.hex, sent.id))?.status ==
            MessageStatus.delivered,
      );
      await pollBob();
      expect((await right.store.loadMessages(alice.hex)).single.id, sent.id);
      expect(await direct(), isFalse);

      const reply = 'Reply while Veil is still offline';
      await right.service.sendText(alice, reply);
      final response = (await right.store.loadMessages(
        alice.hex,
      )).singleWhere((m) => m.body == reply);
      await until('reply missing', () async {
        await pollAlice();
        return (await left.store.loadMessageById(bob.hex, response.id))?.body ==
            reply;
      });
      await until('reply receipt missing', () async {
        await pollBob();
        return (await right.store.loadMessageById(
              alice.hex,
              response.id,
            ))?.status ==
            MessageStatus.delivered;
      });
      expect(await direct(), isFalse);

      // Both profiles restored their opt-in. Neither node has a live path.
      expect((await a.client.mailboxPeers()).where((p) => p.isActive), isEmpty);
      expect((await b.client.mailboxPeers()).where((p) => p.isActive), isEmpty);
      final owner = await stand.groups(
        0,
        alice,
        a.client,
        left.store,
        left.service,
      );
      final member = await stand.groups(
        1,
        bob,
        b.client,
        right.store,
        right.service,
      );
      final gid = await owner.createGroup('Isolated group');
      Future<void> groupWait(String stage, Future<bool> Function() check) =>
          until(stage, () async {
            await pollBob();
            await pollAlice();
            return check();
          }, timeout: const Duration(seconds: 75));
      expect(
        await owner.addControlOp(
          gid,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );
      await groupWait(
        'group membership',
        () async => await member.load(gid) != null,
      );
      expect(await owner.postMessage(gid, 'owner over Nostr'), isTrue);
      await groupWait(
        'group delivery',
        () async => (await member.messagesOf(
          gid,
        )).any((m) => m.body == 'owner over Nostr'),
      );
      expect(await member.postMessage(gid, 'member over Nostr'), isTrue);
      await groupWait('group reply and durable receipts', () async {
        if (!(await owner.messagesOf(
          gid,
        )).any((m) => m.body == 'member over Nostr')) {
          return false;
        }
        for (final store in [left.store, right.store]) {
          if ((await store.pendingOutboxFrames()).any(
            (f) =>
                f.frameId.startsWith('grp:') || f.frameId.startsWith('grpc:'),
          )) {
            return false;
          }
        }
        return true;
      });
      for (final group in [owner, member]) {
        expect(
          (await group.messagesOf(gid)).map((m) => m.body),
          unorderedEquals(['owner over Nostr', 'member over Nostr']),
        );
      }
      expect(await direct(), isFalse);
      stdout.writeln('Nostr group membership, posts and receipts passed');
      const name = 'nostr-group.bin';
      final bytes = Uint8List(180000)..fillRange(0, 180000, 37);
      final cid = await left.service.registerGroupContent(bytes, name: name);
      expect(await owner.postMessage(gid, 'attachment', attachment: MediaObject(
        kind: 'file', cid: cid, name: name, dataB64: 'QQ==', w: bytes.length, h: 1,
      )), isTrue);
      await groupWait('group file reference', () async =>
          (await member.messagesOf(gid)).any((m) => m.attachment?.contentId == cid));
      final offers = <String>[];
      final notify = right.service.onGroupContentOffer!;
      right.service.onGroupContentOffer = (peer, id) {
        if (peer == alice) offers.add(id);
        notify(peer, id);
      };
      expect(await member.requestGroupContent(gid, cid, alice), isTrue);
      await groupWait('signed attachment request, holder hint and ACK', () async =>
          offers.contains(cid) && !(await right.store.pendingOutboxFrames()).any(
            (row) => row.frameId.startsWith('gcr:'),
          ));
      expect(await right.store.hasFile(cid), isFalse);
      expect((await right.store.loadMessages(alice.hex)).where((m) => m.fileContentId == cid), isEmpty);
      expect(await direct(), isFalse);
      stdout.writeln('Nostr signed file request and holder metadata passed');
      await stand.exerciseChannel(owner, member, bob, groupWait);
      await groupWait('community receipts', () async {
        for (final store in [left.store, right.store]) {
          if ((await store.pendingOutboxFrames()).any(
            (f) =>
                f.frameId.startsWith('space-') ||
                f.frameId.startsWith('grp:') ||
                f.frameId.startsWith('grpc:'),
          )) {
            return false;
          }
        }
        return true;
      });
      expect(await direct(), isFalse);
      stdout.writeln('Nostr community admission, channel and receipts passed');
      await stand.closeGroups(left.service, owner);
      await stand.closeGroups(right.service, member);

      final fromAlice = <String, String>{};
      final fromBob = <String, String>{};
      if (minutes > 0) {
        // Only production timers drain either mailbox during the load phase.
        final arrivals = <String?>[];
        final listener = left.service.incoming.listen(
          (event) => arrivals.add(event.messageId),
        );
        addTearDown(listener.cancel);
        final before = rejected;
        final watch = Stopwatch()..start();
        final downAt = minutes ~/ 2 * 3;
        for (var i = 0; i < minutes * 3; i++) {
          outage = reject = i >= downAt && i < downAt + 3;
          for (final node in [a, b]) {
            expect(
              (await node.client.peers()).where((p) => p.isActive),
              isEmpty,
            );
          }
          final one = 'Alice load $i';
          final two = 'Bob load $i';
          await Future.wait([
            left.service.sendText(bob, one),
            right.service.sendText(alice, two),
          ]);
          for (final (store, peer, body, sentIds) in [
            (left.store, bob, one, fromAlice),
            (right.store, alice, two, fromBob),
          ]) {
            final row = (await store.loadMessages(
              peer.hex,
            )).singleWhere((m) => m.body == body);
            expect(sentIds.containsKey(row.id), isFalse);
            sentIds[row.id] = body;
            if (outage) expect(row.status, isNot(MessageStatus.delivered));
          }
          if (i % 3 == 0) {
            debugPrint(
              'Nostr load round ${i + 1}, outage=$outage, accepted=$accepted, rejected=${rejected - before}',
            );
          }
          final wait = Duration(seconds: 20 * (i + 1)) - watch.elapsed;
          if (!wait.isNegative) await Future<void>.delayed(wait);
        }
        expect(rejected, greaterThan(before));
        expect(refusedReads, greaterThan(0));
        await until('unsettled Nostr load messages', () async {
          for (final (store, peer, outgoing) in [
            (left.store, bob, fromAlice),
            (right.store, alice, fromBob),
          ]) {
            final rows = await store.loadMessages(peer.hex);
            if (rows
                    .where(
                      (m) =>
                          outgoing.containsKey(m.id) &&
                          m.status == MessageStatus.delivered,
                    )
                    .length !=
                outgoing.length) {
              await Future<void>.delayed(const Duration(seconds: 1));
              return false;
            }
          }
          return true;
        }, timeout: const Duration(minutes: 3));
        await listener.cancel();
        expect(arrivals.whereType<String>(), unorderedEquals(fromBob.keys));
        debugPrint(
          'Nostr load settled ${fromAlice.length + fromBob.length} messages in ${watch.elapsed.inSeconds}s, refused reads=$refusedReads',
        );
      }

      // Bob can see a relay, but Alice is in a separate partition.
      // Keep the original offline-only policy until Bob opts in.
      final island = await stand.start(2, regularRelay: true);
      await b.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: island.invite.publicKey,
          nonce: island.invite.nonce,
          transport: 'tcp://[::1]:${island.port}',
        ).toUri(),
      );
      Future<bool> partitioned() async =>
          !(await a.client.mailboxPeers()).any((p) => p.isActive) &&
          (await b.client.mailboxPeers()).any(
            (p) =>
                p.isActive &&
                p.relayCapable == true &&
                p.nodeId == island.invite.nodeId,
          );
      await until('isolated relay missing', partitioned);
      expect(await inbound.allowed(), isFalse);
      final paused = await receiverRoutes();
      expect(paused.direct, DirectLink.absent);
      expect(paused.relay, RelayLink.connected);
      expect(paused.nostr, NostrLink.suspended);
      const split = 'Across a partition with one visible Veil relay';
      final beforeSplit = stored.length;
      await left.service.sendText(bob, split);
      await until(
        'missing Nostr deposit in partition',
        () async =>
            stored.skip(beforeSplit).any((e) => events.verify(ab, e) != null),
      );
      final splitMessage = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == split);
      await pollBob();
      expect(receiver.groupFallbackPolicy, isEmpty);
      expect(
        await right.store.loadMessageById(alice.hex, splitMessage.id),
        isNull,
      );
      expect(await receiver.save(alice, parallel), isTrue);
      inbound = right.service.nostrRouteFor!(alice)!;
      expect(await inbound.allowed(), isTrue);
      final enabled = await receiverRoutes();
      expect(enabled.relay, RelayLink.connected);
      expect(enabled.nostr, anyOf(NostrLink.configured, NostrLink.responded));
      // Rely on the real startup and periodic subscriptions for this
      // exchange, including the sender's 30-second background poll.
      await until('partitioned delivery failed', () async {
        return (await right.store.loadMessageById(
              alice.hex,
              splitMessage.id,
            ))?.body ==
            split;
      });
      await until('partitioned receipt failed', () async {
        return (await left.store.loadMessageById(
              bob.hex,
              splitMessage.id,
            ))?.status ==
            MessageStatus.delivered;
      }, timeout: const Duration(seconds: 65));
      expect(await partitioned(), isTrue);

      // The last Nostr message reaches the recipient. Withhold the
      // receipt subscription while Veil reconnects and settles the retry.
      withheldLabel = ba.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      const second = 'Pending during recovery';

      await left.service.sendText(bob, second);
      await until('last message not delivered', () async {
        await pollBob();
        return (await right.store.loadMessages(
          alice.hex,
        )).any((m) => m.body == second);
      });
      await pollBob();
      final pending = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == second);
      expect(pending.status, isNot(MessageStatus.delivered));
      expect(
        (await right.store.loadMessageById(alice.hex, pending.id))?.body,
        second,
      );
      expect(await partitioned(), isTrue);
      await a.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: b.invite.publicKey,
          nonce: b.invite.nonce,
          algo: b.invite.algo,
          transport: 'tcp://[::1]:${b.port}',
        ).toUri(),
      );
      await until('no recovery', direct);
      await until(
        'direct sessions did not suspend Nostr',
        () async => !await outbound.allowed() && !await inbound.allowed(),
      );
      final restored = await receiverRoutes();
      expect(restored.direct, DirectLink.direct);
      expect(restored.nostr, NostrLink.suspended);
      stdout.writeln('Chat routes matched partition, opt-in and direct return');
      // Let the running client settle delivery without test-side nudges.
      await until(
        'no receipt after Veil recovery',
        () async =>
            (await left.store.loadMessageById(bob.hex, pending.id))?.status ==
            MessageStatus.delivered,
      );
      // A structurally readable checkpoint can still lack a usable
      // certificate. Damage only the test profile's saved certificate.
      sender.close();
      expect(sender.groupFallbackPolicy, isEmpty);
      final file = 'nostr:peer.v1.${bob.hex}';
      final broken = jsonDecode(utf8.decode(checkpoint)) as List;
      for (var i = 2; i < broken.length; i++) {
        final bytes = base64.decode(broken[i] as String);
        bytes.last ^= 1;
        broken[i] = base64.encode(bytes);
      }
      final damaged = utf8.encode(jsonEncode(broken));
      expect(
        a.handle!.nostrCheckpointLifetime(bob.bytes, damaged),
        Duration.zero,
      );
      await left.store.storeFile(file, damaged);
      await left.close();
      await a.stop();
      Future<NostrChats> reopenSender() async {
        a = await stand.start(0);
        left = await stand.chat(a.client, paths.$1, b.invite, reopen: true);
        final chats = NostrChats(
          alice,
          left.store,
          a.client,
          left.service,
          events,
          a.handle,
        );
        addTearDown(chats.close);
        expect(await chats.ready, isTrue);
        expect(chats.settings(bob), parallel);
        return chats;
      }

      final recovering = await reopenSender();
      expect(recovering.hasCheckpoint(bob), isFalse);
      final blocked = left.service.nostrRouteFor!(bob)!;
      expect(await blocked.allowed(), isTrue);
      Future<Uint8List> seal(NostrChatRoute route) => route.crypto.seal(
        recipient: bob,
        appId: chatAppIdFor(bob),
        endpointId: veilChatEndpointId,
        data: Uint8List(1),
      );
      await expectLater(seal(blocked), throwsA(isA<Exception>()));
      const afterLoss = 'Waiting for a usable contact certificate';
      await left.service.sendText(bob, afterLoss);
      final waiting = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == afterLoss);
      expect(waiting.status, isNot(MessageStatus.delivered));
      expect(await right.store.loadMessageById(alice.hex, waiting.id), isNull);
      await a.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: b.invite.publicKey,
          nonce: b.invite.nonce,
          algo: b.invite.algo,
          transport: 'tcp://[::1]:${b.port}',
        ).toUri(),
      );
      await until(
        'direct session did not return after certificate loss',
        direct,
      );
      await until(
        'message did not survive certificate loss',
        () async =>
            (await left.store.loadMessageById(bob.hex, waiting.id))?.status ==
            MessageStatus.delivered,
      );
      await until(
        'automatic certificate refresh did not run',
        () async => recovering.hasCheckpoint(bob),
        timeout: const Duration(seconds: 75),
      );
      recovering.close();
      await left.close();
      await a.stop();
      final recovered = await reopenSender();
      expect(recovered.hasCheckpoint(bob), isTrue);
      expect((await a.client.mailboxPeers()).any((p) => p.isActive), isFalse);
      expect(await seal(left.service.nostrRouteFor!(bob)!), isNotEmpty);
      // Share a separate ephemeral node through the restored chat route.
      Future<void> checkVolunteerReplacement() async {
        await island.stop();
        Future<bool> isolated() async =>
            !(await a.client.mailboxPeers()).any((p) => p.isActive) &&
            !(await b.client.mailboxPeers()).any((p) => p.isActive);
        await until('isolated relay did not retire', isolated);
        Future<VolunteerRelay> startVolunteer(int identity) async {
          final reservation = await ServerSocket.bind(
            InternetAddress.loopbackIPv6,
            0,
          );
          final port = reservation.port;
          await reservation.close();
          final relay = await VolunteerRelay.startFixture(
            parent: temp,
            port: port,
            seconds: 120,
            identity: await File(
              'test/native/fixtures/public_discovery_identity_$identity.toml',
            ).readAsString(),
            permitted: () => true,
            lib: lib,
          );
          addTearDown(relay.stop);
          expect(await relay.reachableOffer(owner: alice), isNull);
          return relay;
        }

        final volunteer = await startVolunteer(0);
        final witness = await stand.start(
          2,
          identityFixture:
              'test/native/fixtures/public_discovery_identity_1.toml',
        );
        await witness.client.joinInvite(volunteer.invite.toUri());
        await until(
          'missing inbound session',
          () async => await volunteer.reachableOffer(owner: alice) != null,
        );
        final offer = (await volunteer.reachableOffer(owner: alice))!;
        expect(offer.validAt(offer.expires), isFalse);
        expect(offer.validAt(offer.issued - 1), isFalse);
        final fields = jsonDecode(offer.wire) as List;
        for (final i in [0, 1, 2, 3, 4, 5]) {
          final changed = [...fields];
          changed[i] = switch (i) {
            2 => offer.issued - 1,
            3 => offer.expires - 1,
            4 => offer.uri.replaceFirst('::1', '::2'),
            5 => base64.encode(Uint8List(64)),
            _ => 'wrong',
          };
          expect(
            VolunteerOffer.verify(jsonEncode(changed), lib: lib),
            isNull,
            reason: 'field $i',
          );
        }
        final restoredRoute = left.service.nostrRouteFor!(bob)!;
        expect(await restoredRoute.shareOffer(offer, () => false), 0);
        expect(await inbound.findOffer(() => true), isNull);
        expect(
          await restoredRoute.shareOffer(offer, () => true),
          greaterThan(0),
        );
        expect(jsonEncode(stored), isNot(contains(offer.uri)));
        expect(await inbound.findOffer(() => false), isNull);
        final found = await inbound.findOffer(() => true);
        expect(found?.wire, offer.wire);
        Future<bool> joined() async => (await b.client.mailboxPeers()).any(
          (p) =>
              p.nodeId == volunteer.invite.nodeId &&
              p.isActive &&
              p.relayCapable == true,
        );
        expect(await joined(), isFalse);
        // The stand alone permits a loopback address.
        await b.client.joinInvite(found!.uri);
        await until('discovered relay did not authenticate', joined);
        await volunteer.stop();
        expect(await volunteer.reachableOffer(owner: alice), isNull);
        await until('volunteer session did not retire', isolated);
        // The old signature is still valid. Discovery cannot prove liveness.
        expect(offer.current, isTrue);
        expect((await inbound.findOffer(() => true))?.wire, offer.wire);
        expect(await joined(), isFalse);
        // Give the replacement a strictly newer signed second.
        await until(
          'clock did not advance',
          () async =>
              DateTime.now().millisecondsSinceEpoch ~/ 1000 > offer.issued,
        );
        final replacement = await startVolunteer(2);
        expect(replacement.invite.nodeId, isNot(volunteer.invite.nodeId));
        await witness.client.joinInvite(replacement.invite.toUri());
        await until(
          'no witness for replacement',
          () async => await replacement.reachableOffer(owner: alice) != null,
        );
        final next = (await replacement.reachableOffer(owner: alice))!;
        expect(next.issued, greaterThan(offer.issued));
        expect(
          await restoredRoute.shareOffer(next, () => true),
          greaterThan(0),
        );
        final selected = await inbound.findOffer(() => true);
        expect(selected?.wire, next.wire);
        expect(await isolated(), isTrue);
        // Disable both Nostr routes before enqueueing. Only the replacement
        // volunteer can deliver this text or its receipt.
        expect(await recovered.save(bob, null), isTrue);
        expect(left.service.nostrRouteFor, isNull);
        expect(await left.store.hasFile(file), isFalse);
        receiver.close();
        expect(right.service.nostrRouteFor, isNull);
        const rescue = 'Queued between two volunteers';
        await left.service.sendText(bob, rescue);
        final queued = (await left.store.loadMessages(
          bob.hex,
        )).singleWhere((m) => m.body == rescue);
        fromAlice[queued.id] = rescue;
        expect(queued.status, isNot(MessageStatus.delivered));
        expect(await right.store.loadMessageById(alice.hex, queued.id), isNull);
        expect(await isolated(), isTrue);
        await b.client.joinInvite(selected!.uri);
        await a.client.joinInvite(replacement.invite.toUri());
        Future<bool> onlyReplacement() async {
          for (final client in [a.client, b.client]) {
            final peers = (await client.mailboxPeers()).where(
              (p) => p.isActive,
            );
            if (peers.length != 1 ||
                peers.single.nodeId != replacement.invite.nodeId ||
                peers.single.relayCapable != true) {
              return false;
            }
          }
          return true;
        }

        await until('replacement did not authenticate', onlyReplacement);
        await until(
          'missing receipt via replacement',
          () async =>
              (await left.store.loadMessageById(bob.hex, queued.id))?.status ==
              MessageStatus.delivered,
        );
        expect(await onlyReplacement(), isTrue);
        expect(
          (await right.store.loadMessageById(alice.hex, queued.id))?.body,
          rescue,
        );
        await replacement.stop();
        await until('replacement session did not retire', isolated);
      }

      await checkVolunteerReplacement();
      debugPrint(
        'Nostr volunteer replacement delivered queued text and receipt',
      );
      await subscription.cancel();
      expect(
        notifications.whereType<String>(),
        unorderedEquals([
          sent.id,
          splitMessage.id,
          pending.id,
          waiting.id,
          ...fromAlice.keys,
        ]),
      );
      await right.close();
      right = await stand.chat(b.client, paths.$2, a.invite, reopen: true);
      for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
        final history = await store.loadMessages(peer.hex);
        for (final row in history) {
          final body = fromAlice[row.id] ?? fromBob[row.id];
          if (body == null) continue;
          expect(row.body, body);
          final outgoing = (peer == bob ? fromAlice : fromBob).containsKey(
            row.id,
          );
          expect(
            row.direction,
            outgoing ? MessageDirection.outgoing : MessageDirection.incoming,
          );
          if (outgoing) expect(row.status, MessageStatus.delivered);
        }
        expect(
          history.map((m) => m.id),
          unorderedEquals([
            sent.id,
            response.id,
            splitMessage.id,
            pending.id,
            waiting.id,
            ...fromAlice.keys,
            ...fromBob.keys,
          ]),
        );
      }
    },
    skip: dylib == null || hv == null,
    timeout: Timeout(Duration(minutes: minutes == 0 ? 6 : minutes + 10)),
  );
}
