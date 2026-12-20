import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_addressing.dart';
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
      final a = await stand.start(0);
      final b = await stand.start(1);
      final alice = a.invite.nodeId;
      final bob = b.invite.nodeId;
      // Learn certificates while a route is available. Cut it before either
      // messaging service exists. The nodes cannot redial a stopped proxy.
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
      for (final (client, other) in [(a.client, bob), (b.client, alice)]) {
        await client.mailboxCrypto().seal(
          recipient: other,
          appId: chatAppIdFor(other),
          endpointId: veilChatEndpointId,
          data: Uint8List.fromList([1]),
        );
      }
      await cut();
      await until(
        'direct session survived isolation',
        () async => !await direct(),
      );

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
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        await for (final frame in ws) {
          final msg = jsonDecode(frame as String) as List;
          if (msg.first == 'EVENT') {
            final event = msg[1] as Map<String, dynamic>;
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
      final left = await stand.chat(a.client, a.path, b.invite);
      final right = await stand.chat(b.client, b.path, a.invite);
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
      );
      addTearDown(first.close);
      expect(await first.save(bob, settings), isTrue);
      first.close();
      final sender = NostrChats(
        alice,
        left.store,
        a.client,
        left.service,
        events,
      );
      final receiver = NostrChats(
        bob,
        right.store,
        b.client,
        right.service,
        events,
      );
      addTearDown(sender.close);
      addTearDown(receiver.close);
      expect(await sender.ready, isTrue);
      expect(sender.settings(bob), settings);
      expect(await receiver.save(alice, settings), isTrue);
      final outbound = left.service.nostrRouteFor!(bob)!;
      final inbound = right.service.nostrRouteFor!(alice)!;
      expect(
        await NostrMailRelay(Uri.parse(settings.urls), events).fetch(ab),
        isEmpty,
      );
      expect(
        await outbound.allowed(),
        isTrue,
        reason: 'Veil should be offline',
      );
      const body = 'Private text across the isolated relay';
      await left.service.sendText(bob, body);
      await until(
        'relay did not get a sealed event',
        () async => stored.isNotEmpty,
      );
      expect(accepted, greaterThan(0));
      final sent = (await left.store.loadMessages(bob.hex)).single;
      expect(sent.status, isNot(MessageStatus.delivered));
      expect(await right.store.loadMessages(alice.hex), isEmpty);
      expect(jsonEncode(stored), isNot(contains(body)));
      expect(jsonEncode(stored), isNot(contains(alice.hex)));
      expect(jsonEncode(stored), isNot(contains(bob.hex)));
      expect(events.verify(ba, stored.first), isNull);
      expect(events.verify(ab, stored.first), isNotNull);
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

      // The second Nostr message reaches the recipient. Withhold the
      // receipt subscription while Veil reconnects and settles the retry.
      const second = 'Pending during recovery';
      final before = stored.where((e) => events.verify(ab, e) != null).length;
      await left.service.sendText(bob, second);
      await until(
        'second message not deposited',
        () async =>
            stored.where((e) => events.verify(ab, e) != null).length > before,
      );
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
      for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
        expect(
          (await store.loadMessages(peer.hex)).map((m) => m.id),
          unorderedEquals([sent.id, pending.id]),
        );
      }
    },
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
