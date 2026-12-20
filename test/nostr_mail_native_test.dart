import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/nostr_chat.dart';

import 'support/isolated_chat.dart';

Future<void> until(String stage, Future<bool> Function() check) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 30)) {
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
  test(
    'only Nostr transports sealed offline chat and its receipt after isolation',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final events = NostrMailEvents.load(library: lib);
      if (events == null) {
        markTestSkipped('Veil library lacks Nostr mail support');
        return;
      }
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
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
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        await for (final frame in ws) {
          final msg = jsonDecode(frame as String) as List;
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
            for (final row
                in stored.where((e) => e['tags'][0][1] == label).toList()) {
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
      var left = await stand.chat(a.client, a.path, b.invite);
      var right = await stand.chat(b.client, b.path, a.invite);
      final code = NostrChatCode.create(alice, bob);
      final labels = NostrChatCode.parse(code, alice, bob);
      final ab = labels.outgoing;
      final ba = labels.incoming;
      final settings = (code: code, urls: 'wss://127.0.0.1:${server.port}');
      final first = NostrChats(
        alice,
        left.store,
        a.client,
        left.service,
        events,
        a.handle,
      );
      addTearDown(first.close);
      expect(await first.save(bob, settings), isTrue);
      final other = NostrChats(
        bob,
        right.store,
        b.client,
        right.service,
        events,
        b.handle,
      );
      addTearDown(other.close);
      expect(await other.save(alice, settings), isTrue);
      final checkpoint = a.handle!.nostrCheckpoint(bob.bytes);
      expect(checkpoint, isNotNull);
      expect(
        a.handle!.nostrCheckpoint(alice.bytes, restore: checkpoint),
        isNull,
      );
      expect(
        a.handle!.nostrCheckpoint(bob.bytes, restore: Uint8List(3)),
        isNull,
      );
      final records = jsonDecode(utf8.decode(checkpoint!)) as List;
      final registry = base64.decode(records[1] as String);
      registry.last ^= 1;
      records[1] = base64.encode(registry);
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

      const body = 'Private text across the isolated relay';
      await left.service.sendText(bob, body);
      await until(
        'relay did not reject initial deposit',
        () async => rejected > 0,
      );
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
      expect(sender.settings(bob), settings);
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
      // The recipient is still stopped when the relay accepts the retry.
      b = await stand.start(1);
      expect(b.invite.nodeId, bob);
      expect(await direct(), isFalse);
      right = await stand.chat(b.client, paths.$2, a.invite, reopen: true);
      expect(await right.store.loadMessages(alice.hex), isEmpty);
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
      final inbound = right.service.nostrRouteFor!(alice)!;
      await until('receiver did not open the Nostr message', () async {
        await inbound.drain(right.service.deliverInbound);
        return (await right.store.loadMessages(alice.hex)).isNotEmpty;
      });
      expect((await right.store.loadMessages(alice.hex)).single.body, body);
      await until(
        'receipt not posted',
        () async => stored.any((e) => events.verify(ba, e) != null),
      );
      expect(
        (await left.store.loadMessages(bob.hex)).single.status,
        isNot(MessageStatus.delivered),
      );
      await outbound.drain(left.service.deliverInbound);
      await until(
        'receipt did not settle the outbox',
        () async =>
            (await left.store.loadMessageById(bob.hex, sent.id))?.status ==
            MessageStatus.delivered,
      );
      await inbound.drain(right.service.deliverInbound);
      expect((await right.store.loadMessages(alice.hex)).single.id, sent.id);
      expect(await direct(), isFalse);

      const reply = 'Reply while Veil is still offline';
      await right.service.sendText(alice, reply);
      final response = (await right.store.loadMessages(
        alice.hex,
      )).singleWhere((m) => m.body == reply);
      await until('reply missing', () async {
        await outbound.drain(left.service.deliverInbound);
        return (await left.store.loadMessageById(bob.hex, response.id))?.body ==
            reply;
      });
      await until('reply receipt missing', () async {
        await inbound.drain(right.service.deliverInbound);
        return (await right.store.loadMessageById(
              alice.hex,
              response.id,
            ))?.status ==
            MessageStatus.delivered;
      });
      expect(await direct(), isFalse);

      // The last Nostr message reaches the recipient. Withhold the
      // receipt subscription while Veil reconnects and settles the retry.
      const second = 'Pending during recovery';

      await left.service.sendText(bob, second);
      await until('last message not delivered', () async {
        await inbound.drain(right.service.deliverInbound);
        return (await right.store.loadMessages(
          alice.hex,
        )).any((m) => m.body == second);
      });
      await inbound.drain(right.service.deliverInbound);
      final pending = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == second);
      expect(pending.status, isNot(MessageStatus.delivered));
      expect(
        (await right.store.loadMessageById(alice.hex, pending.id))?.body,
        second,
      );
      expect(await direct(), isFalse);
      await a.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: b.invite.publicKey,
          nonce: b.invite.nonce,
          algo: b.invite.algo,
          transport: 'tcp://[::1]:${b.port}',
        ).toUri(),
      );
      await until('no recovery', direct);
      left.service.onDirectSessionUp(bob);
      await left.service.reconcileOnConnect();
      await until(
        'no receipt after Veil recovery',
        () async =>
            (await left.store.loadMessageById(bob.hex, pending.id))?.status ==
            MessageStatus.delivered,
      );
      await right.service.reconcileOnConnect();
      expect(await sender.save(bob, null), isTrue);
      expect(left.service.nostrRouteFor, isNull);
      expect(await left.store.hasFile('nostr:peer.v1.${bob.hex}'), isFalse);
      for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
        expect(
          (await store.loadMessages(peer.hex)).map((m) => m.id),
          unorderedEquals([sent.id, response.id, pending.id]),
        );
      }
    },
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
