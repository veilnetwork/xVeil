import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/yggdrasil_contacts.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';

import 'support/isolated_chat.dart';

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  test(
    'offline chat survives profile reopen and gets receipts over direct IPv6 TCP',
    () async {
      final env = Platform.environment;
      final bridge = int.tryParse(env['XV_YGG_BRIDGE'] ?? '');
      final recipientPort = int.tryParse(env['XV_YGG_PORT'] ?? '') ?? 0;
      final hosts = [env['XV_YGG_A'] ?? '201::1', env['XV_YGG_B'] ?? '201::2'];
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final stand = IsolatedChatStand(lib, hosts);
      final start = stand.start;
      final chat = stand.chat;
      final original = await start(0);
      final initialRecipient = await start(1, listenPort: recipientPort);
      final alice = original.invite.nodeId;
      final bob = initialRecipient.invite.nodeId;
      final first = await chat(
        original.client,
        original.path,
        initialRecipient.invite,
      );
      final direct = BootstrapInvite(
        publicKey: initialRecipient.invite.publicKey,
        nonce: initialRecipient.invite.nonce,
        algo: initialRecipient.invite.algo,
        transport: initialRecipient.listener.transport,
      );
      await YggdrasilContacts(
        first.store,
      ).remember(bob, bob, [direct.toUri()], DateTime.now());
      await initialRecipient.stop();
      const offline = 'Queued before IPv6';
      // Offline acceptance is proved by the persisted row, not a live send result.
      await first.service.sendText(bob, offline);
      final queued = (await first.store.loadMessages(bob.hex)).single;
      expect(queued.body, offline);
      expect(queued.status, anyOf(MessageStatus.sending, MessageStatus.sent));
      await first.close();
      await original.stop();
      final a = await start(0);
      expect(a.invite.nodeId, alice);
      final left = await chat(
        a.client,
        original.path,
        initialRecipient.invite,
        reopen: true,
      );
      final b = await start(1, listenPort: initialRecipient.port);
      expect(b.invite.nodeId, bob);
      final right = await chat(b.client, b.path, a.invite);
      final restored = (await left.store.loadMessages(bob.hex)).single;
      expect(restored.id, queued.id);
      expect(restored.status, anyOf(MessageStatus.sending, MessageStatus.sent));
      expect(await right.store.loadMessages(alice.hex), isEmpty);
      expect((await a.client.peerPnetStatus(bob.bytes)).admitted, isFalse);
      final joins = <String>[];
      final endpoints = P2PEndpointService(
        left.service,
        localAllowsP2P: (peer) async => peer == bob,
        messagingAllowsP2P: (peer) async => peer == bob,
        yggdrasilListener: a.listener,
        yggdrasilContacts: YggdrasilContacts(left.store),
        myIdentity: () => a.invite,
        selfNode: a.client.nodeId,
        listenScheme: () => 'quic',
        listenPort: () => a.port,
        lanListenEnabled: () => true,
        localAddresses: () async => [],
        pnetStatus: a.client.peerPnetStatus,
        joinEndpoint: (uri) async {
          joins.add(uri);
          if (uri != direct.toUri()) throw StateError('Unexpected endpoint');
          // Only the socket address changes at the stand boundary.
          final invite = BootstrapInvite.parse(uri);
          await a.client.joinP2PEndpoint(
            BootstrapInvite(
              publicKey: invite.publicKey,
              nonce: invite.nonce,
              algo: invite.algo,
              transport:
                  'tcp://[::1]:${bridge ?? Uri.parse(invite.transport!).port}',
            ).toUri(),
          );
        },
      )..start();
      final receivedAtAlice = <String?>[];
      final receivedAtBob = <String?>[];
      final aliceEvents = left.service.incoming.listen(
        (n) => receivedAtAlice.add(n.messageId),
      );
      final bobEvents = right.service.incoming.listen(
        (n) => receivedAtBob.add(n.messageId),
      );
      addTearDown(aliceEvents.cancel);
      addTearDown(bobEvents.cancel);
      addTearDown(endpoints.dispose);
      endpoints.onDirectSessionUp = left.service.onDirectSessionUp;
      left.service.routeFor = endpoints.routeFor;
      left.service.prepareDirectRoute = (peer) {
        if (peer != alice) unawaited(endpoints.warmForMessaging(peer));
      };
      unawaited(endpoints.announceLocalEndpoints());
      for (var i = 0; i < 300; i++) {
        if ((await a.client.peerPnetStatus(b.invite.nodeId.bytes)).admitted &&
            (await b.client.peerPnetStatus(a.invite.nodeId.bytes)).admitted) {
          break;
        }
        if (i == 299) {
          fail('No IPv6 direct session after ${joins.length} dials');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(joins, [direct.toUri()]);
      Future<void> receipt(
        HiddenVolumeStorage sender,
        HiddenVolumeStorage recipient,
        String from,
        String to,
        String id,
        String text,
      ) async {
        for (var i = 0; i < 300; i++) {
          final sent = await sender.loadMessageById(to, id);
          if (sent?.status == MessageStatus.delivered) {
            final received = await recipient.loadMessageById(from, id);
            expect(received?.direction, MessageDirection.incoming);
            expect(received?.author, from);
            expect(received?.body, text);
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('Missing receipt for $text');
      }

      await receipt(
        left.store,
        right.store,
        alice.hex,
        bob.hex,
        queued.id,
        offline,
      );
      const reply = 'Reply over IPv6';
      expect(await right.service.sendText(alice, reply), isTrue);
      final answer = (await right.store.loadMessages(
        alice.hex,
      )).singleWhere((m) => m.body == reply);
      await receipt(
        right.store,
        left.store,
        bob.hex,
        alice.hex,
        answer.id,
        reply,
      );
      await Future.wait([
        left.service.reconcileOnConnect(),
        right.service.reconcileOnConnect(),
      ]);
      await Future<void>.delayed(const Duration(seconds: 1));
      await aliceEvents.cancel();
      await bobEvents.cancel();
      expect(receivedAtAlice.where((id) => id == answer.id), hasLength(1));
      expect(receivedAtBob.where((id) => id == queued.id), hasLength(1));
      left.service.prepareDirectRoute = null;
      endpoints.dispose();
      await left.close();
      await right.close();
      await a.stop();
      await b.stop();
      for (final (path, peer, outgoing) in [
        (original.path, bob, queued.id),
        (b.path, alice, answer.id),
      ]) {
        final store = HiddenVolumeStorage.async(workerSpaceOpener(path));
        expect(
          await store.open(password: 'ipv6-stand-only', createIfMissing: false),
          isTrue,
        );
        try {
          final messages = await store.loadMessages(peer.hex);
          expect(
            messages.map((m) => m.id),
            unorderedEquals([queued.id, answer.id]),
          );
          expect(
            messages.singleWhere((m) => m.id == outgoing).status,
            MessageStatus.delivered,
          );
        } finally {
          await store.close();
        }
      }
    },
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
