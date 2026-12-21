import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart'
    show BootstrapPeerCfg, EmbeddedNode;
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/yggdrasil_contacts.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart' show registerRuntimeBootstrapPeers;
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging_core.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';

import 'support/android_nostr.dart';
import 'support/isolated_chat.dart';
import 'support/stand_gate.dart';

Future<void> _recordLongSilence(HiddenVolumeStorage store, String peer) async {
  // Model a five-hour outage with a failed probe one minute ago.
  // A normal offline retry would wait another 29 minutes.
  final now = DateTime.now();
  final since = now.subtract(const Duration(hours: 5)).millisecondsSinceEpoch;
  // A prior conversation takes precedence over the first queued frame.
  if (await store.getSetting('peer_seen:$peer') != null) {
    await store.putSetting('peer_seen:$peer', '$since');
  }
  await store.putSetting(
    'peer_probe:$peer',
    '$since,'
        '${now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch}',
  );
}

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  for (final (restart, silent) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      'first contact via a single Yggdrasil invitation without Veil relays (offline restart=$restart, long silence=$silent)',
      () async {
        final elapsed = Stopwatch()..start();
        void mark(String stage) => stdout.writeln(
          'Yggdrasil $stage at ${elapsed.elapsedMilliseconds} ms',
        );
        final env = Platform.environment;
        final bridge = int.tryParse(env['XV_YGG_BRIDGE'] ?? '');
        final port = int.tryParse(env['XV_YGG_PORT'] ?? '') ?? 0;
        final stand = IsolatedChatStand(
          verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!)),
          [env['XV_YGG_A'] ?? '201::1', env['XV_YGG_B'] ?? '201::2'],
        );
        var a = await stand.start(0);
        var b = await stand.start(1, listenPort: port);
        final alice = a.invite.nodeId, bob = b.invite.nodeId;
        var left = await stand.chatWithId(a.client, a.path, null);
        var right = await stand.chatWithId(b.client, b.path, null);
        expect(await left.store.getContact(bob), isNull);
        expect(await right.store.getContact(alice), isNull);
        expect(await a.client.peers(), isEmpty);
        expect(await b.client.peers(), isEmpty);
        final offer = b.listener.invitationFor(b.invite, b.invite)!;
        final parsed = BootstrapInvite.parse(offer.toUri());
        expect(parsed.nodeId, bob);
        String local(BootstrapInvite endpoint) => BootstrapInvite(
          publicKey: endpoint.publicKey,
          nonce: endpoint.nonce,
          algo: endpoint.algo,
          transport:
              'tcp://[::1]:${bridge ?? Uri.parse(endpoint.transport!).port}',
        ).toUri();
        var checks = 0;
        if (restart) {
          final paths = (a.path, b.path);
          final listenPort = b.port;
          await b.listener.rememberPort(right.store);
          await right.close();
          await b.stop();
          await left.store.putSetting(yggdrasilSetting, '1');
          expect(await left.service.stageYggdrasilRequest(parsed), isTrue);
          await left.service.submitContactRequest(bob, 'hello via Yggdrasil');
          final pending = (await left.store.loadMessages(bob.hex)).single;
          expect(pending.status, isNot(MessageStatus.delivered));
          expect(
            (await left.store.getContact(bob))?.status,
            ContactStatus.pendingOutgoing,
          );
          if (silent) {
            await _recordLongSilence(left.store, bob.hex);
          }
          await left.close();
          await a.stop();
          a = await stand.start(0);
          // Reopen the encrypted preferences and supply a different default,
          // as happens when xVeil alternates the main port after locking.
          final profile = HiddenVolumeStorage.async(
            workerSpaceOpener(paths.$2),
          );
          expect(
            await profile.open(
              password: 'ipv6-stand-only',
              createIfMissing: false,
            ),
            isTrue,
          );
          try {
            final changed = listenPort <= 65471
                ? listenPort + 64
                : listenPort - 64;
            b = await stand.start(
              1,
              listenPort: changed,
              listenerProfile: profile,
            );
            expect(b.port, listenPort);
          } finally {
            await profile.close();
          }
          expect(a.invite.nodeId, alice);
          expect(b.invite.nodeId, bob);
          right = await stand.chatWithId(
            b.client,
            paths.$2,
            null,
            reopen: true,
          );
          left = await stand.chatWithId(a.client, paths.$1, null, reopen: true);
          expect(
            (await left.store.loadMessages(bob.hex)).single.id,
            pending.id,
          );
          final cache = YggdrasilContacts(left.store);
          expect(await cache.lookup(bob, DateTime.now()), isNull);
          expect(
            (await cache.pendingRequest(bob, DateTime.now()))?.toUri(),
            offer.toUri(),
          );
          final endpoints = P2PEndpointService(
            left.service,
            localAllowsP2P: (peer) async => peer == bob,
            messagingAllowsP2P: (peer) async => peer == bob,
            yggdrasilListener: a.listener,
            yggdrasilContacts: cache,
            myIdentity: () => a.invite,
            selfNode: a.client.nodeId,
            listenScheme: () => 'quic',
            listenPort: () => a.port,
            lanListenEnabled: () => true,
            localAddresses: () async => [],
            pnetStatus: a.client.peerPnetStatus,
            joinEndpoint: (uri) async {
              if (uri != offer.toUri()) throw StateError('Unexpected endpoint');
              await a.client.joinP2PEndpoint(local(BootstrapInvite.parse(uri)));
            },
          )..start();
          addTearDown(endpoints.dispose);
          endpoints.onDirectSessionUp = (peer) {
            mark('direct callback');
            left.service.onDirectSessionUp(peer);
          };
          left.service.restorePendingRequest = (peer, requestId, current) {
            checks++;
            return endpoints.restorePendingRequest(peer, requestId, current);
          };
          left.service.routeFor = endpoints.routeFor;
          left.service.prepareDirectRoute = (peer) {
            if (peer != alice) unawaited(endpoints.warmForMessaging(peer));
          };
          unawaited(endpoints.announceLocalEndpoints());
        } else {
          await a.client.joinInvite(local(parsed));
        }
        Future<void> waitFor(String stage, Future<bool> Function() done) async {
          for (var i = 0; i < 150; i++) {
            if (await done()) {
              mark(stage);
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          fail(stage);
        }

        await waitFor(
          'direct session',
          () async =>
              (await a.client.peerPnetStatus(bob.bytes)).admitted &&
              (await b.client.peerPnetStatus(alice.bytes)).admitted,
        );
        if (!restart) {
          await left.service.submitContactRequest(bob, 'hello via Yggdrasil');
        }
        final sent = (await left.store.loadMessages(bob.hex)).single;
        await waitFor(
          'incoming request',
          () async =>
              (await right.store.getContact(alice))?.status ==
              ContactStatus.pendingIncoming,
        );
        expect(checks, silent ? 1 : 0);
        await right.service.acceptContact(alice);
        await waitFor(
          'acceptance and greeting receipt',
          () async =>
              (await left.store.getContact(bob))?.status ==
                  ContactStatus.accepted &&
              (await left.store.loadMessageById(bob.hex, sent.id))?.status ==
                  MessageStatus.delivered,
        );
        expect(
          await YggdrasilContacts(
            left.store,
          ).pendingRequest(bob, DateTime.now()),
          isNull,
        );
        await right.service.sendText(alice, 'reply via Yggdrasil');
        final reply = (await right.store.loadMessages(
          alice.hex,
        )).singleWhere((m) => m.body == 'reply via Yggdrasil');
        await waitFor(
          'reply receipt',
          () async =>
              (await right.store.loadMessageById(
                alice.hex,
                reply.id,
              ))?.status ==
              MessageStatus.delivered,
        );
        if (!restart) {
          Future<GroupService> groups(
            int index,
            NodeId id,
            VeilFlutterTransport client,
            HiddenVolumeStorage store,
            MessagingService messaging,
          ) async {
            final identity = await File(
              'test/native/fixtures/ratchet_state_identity_$index.toml',
            ).readAsString();
            final service = GroupService(
              store,
              NativeGroupSigner(
                identityToml: identity,
                selfId: id,
                selfPubKey: EmbeddedNode.signMessage(
                  identity,
                  Uint8List.fromList([1]),
                  lib: stand.lib,
                ).publicKey,
                lib: stand.lib,
              ),
              epochService: GroupEpochService(client.mailboxCrypto()),
              send: (dst, gid, json) =>
                  messaging.sendGroupSnapshot(dst, gid.hex, json),
            );
            messaging.onGroupEntry = (sender, json) =>
                service.receiveGroupFrame(sender, json, fromStranger: false);
            addTearDown(() async {
              messaging.onGroupEntry = null;
              await service.dispose();
            });
            return service;
          }

          final owner = await groups(
            0,
            alice,
            a.client,
            left.store,
            left.service,
          );
          final member = await groups(
            1,
            bob,
            b.client,
            right.store,
            right.service,
          );
          final gid = await owner.createGroup('Direct group');
          expect(
            await owner.addControlOp(
              gid,
              ControlOp.addMember,
              target: bob,
              role: GroupRole.member,
            ),
            isTrue,
          );
          await waitFor(
            'group membership',
            () async => await member.load(gid) != null,
          );
          expect(await owner.postMessage(gid, 'owner post'), isTrue);
          await waitFor(
            'group post',
            () async => (await member.messagesOf(
              gid,
            )).any((m) => m.body == 'owner post'),
          );
          expect(await member.postMessage(gid, 'member reply'), isTrue);
          await waitFor(
            'group reply',
            () async => (await owner.messagesOf(
              gid,
            )).any((m) => m.body == 'member reply'),
          );
          for (final service in [owner, member]) {
            expect(
              (await service.messagesOf(gid)).map((m) => m.body),
              unorderedEquals(['owner post', 'member reply']),
            );
          }
        }
        for (final history in [
          await left.store.loadMessages(bob.hex),
          await right.store.loadMessages(alice.hex),
        ]) {
          expect(
            history.map((m) => m.id),
            unorderedEquals([sent.id, reply.id]),
          );
          expect(
            history.map((m) => m.body),
            unorderedEquals(['hello via Yggdrasil', 'reply via Yggdrasil']),
          );
        }
      },
      skip: dylib == null || hv == null,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
  test(
    'offline chat survives profile reopen, direct IPv6 and return to a Veil relay',
    () async {
      final env = Platform.environment;
      final bridge = int.tryParse(env['XV_YGG_BRIDGE'] ?? '');
      final recipientPort = int.tryParse(env['XV_YGG_PORT'] ?? '') ?? 0;
      final hosts = [env['XV_YGG_A'] ?? '201::1', env['XV_YGG_B'] ?? '201::2'];
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final stand = IsolatedChatStand(lib, [...hosts, '201::3']);
      final start = stand.start;
      final chat = stand.chat;
      final viaNostr = env['XV_YGG_NOSTR'] == '1';
      final mailbox = viaNostr
          ? await AndroidNostrStand.start(
              InternetAddress.loopbackIPv4,
              loopbackPort: int.parse(env['XVEIL_NOSTR_STAND_PORT']!),
            )
          : null;
      if (viaNostr) expect(bridge, isNotNull);
      final elapsed = Stopwatch()..start();
      void stage(String message) {
        if (viaNostr) debugPrint('${elapsed.elapsed.inSeconds}s $message');
      }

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
      Future<void> onlyRelay(
        List<VeilFlutterTransport> clients,
        BootstrapInvite pin, {
        Duration timeout = const Duration(seconds: 15),
      }) async {
        final clock = Stopwatch()..start();
        for (final client in clients) {
          while (true) {
            final live = (await client.peers()).where((p) => p.isActive);
            if (live.length == 1 &&
                live.single.nodeId == pin.nodeId &&
                live.single.relayCapable == true) {
              break;
            }
            if (clock.elapsed >= timeout) {
              fail('Expected only the pinned Veil relay');
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      }

      Future<void> receipt(
        HiddenVolumeStorage sender,
        HiddenVolumeStorage recipient,
        String from,
        String to,
        String id,
        String text,
      ) async {
        for (var i = 0; i < (viaNostr ? 1200 : 300); i++) {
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

      final before = await chat(
        initialRecipient.client,
        initialRecipient.path,
        original.invite,
      );
      final preparation = await start(2, regularRelay: true);
      final initialPin = preparation.invite;
      final alicePath = await StandGate.open(preparation.port);
      final bobPath = await StandGate.open(preparation.port);
      Future<void> register(VeilFlutterTransport client, StandGate path) async {
        final seed = BootstrapPeerCfg(
          publicKey: base64.encode(initialPin.publicKey),
          nonce: base64.encode(initialPin.nonce),
          algo: initialPin.algo,
          transport: 'tcp://[::1]:${path.port}',
        );
        expect(
          await registerRuntimeBootstrapPeers([seed], client.joinP2PEndpoint),
          1,
        );
      }

      final clients = [original.client, initialRecipient.client];
      await register(original.client, alicePath);
      await register(initialRecipient.client, bobPath);
      await onlyRelay(clients, initialPin);
      // Exchange real endpoint frames over Veil before removing the relay.
      // No direct socket is available until the recovery phase.
      final publishers = [
        for (final (node, profile, contact) in [
          (original, first, bob),
          (initialRecipient, before, alice),
        ])
          P2PEndpointService(
            profile.service,
            localAllowsP2P: (peer) async => peer == contact,
            messagingAllowsP2P: (peer) async => peer == contact,
            acceptedPeers: () async => [contact],
            yggdrasilListener: node.listener,
            yggdrasilContacts: YggdrasilContacts(profile.store),
            myIdentity: () => node.invite,
            selfNode: node.client.nodeId,
            listenScheme: () => 'quic',
            listenPort: () => node.port,
            lanListenEnabled: () => true,
            localAddresses: () async => [],
            pnetStatus: node.client.peerPnetStatus,
            joinEndpoint: (_) async {},
          )..start(),
      ];
      for (final publisher in publishers) {
        addTearDown(publisher.dispose);
      }
      await Future.wait([
        for (final p in publishers) p.announceLocalEndpoints(),
      ]);
      for (final (store, contact, listener) in [
        (first.store, bob, initialRecipient.listener),
        (before.store, alice, original.listener),
      ]) {
        final routes = YggdrasilContacts(store);
        for (var n = 0; ; n++) {
          final route = await routes.lookup(contact, DateTime.now());
          if (route != null) {
            expect(route.nodeId, contact);
            expect(route.transport, listener.transport);
            break;
          }
          if (n >= 200) fail('No authenticated route for ${contact.short}');
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      const baseline = 'Before relay outage';
      await first.service.sendText(bob, baseline);
      final previous = (await first.store.loadMessages(bob.hex)).single;
      await receipt(
        first.store,
        before.store,
        alice.hex,
        bob.hex,
        previous.id,
        baseline,
      );
      await onlyRelay(clients, initialPin);
      for (final publisher in publishers) {
        publisher.dispose();
      }
      alicePath.cut();
      bobPath.cut();
      await preparation.stop();
      await before.close();
      await initialRecipient.stop();
      const offline = 'Queued before IPv6';
      // Offline acceptance is proved by the persisted row, not a live send result.
      await first.service.sendText(bob, offline);
      final queued = (await first.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == offline);

      expect(queued.status, anyOf(MessageStatus.sending, MessageStatus.sent));
      await _recordLongSilence(first.store, bob.hex);
      await first.close();
      await original.stop();
      final a = await start(0);
      expect(a.invite.nodeId, alice);
      final aliceRefusals = alicePath.refused;
      await register(a.client, alicePath);
      final left = await chat(
        a.client,
        original.path,
        initialRecipient.invite,
        reopen: true,
      );
      final b = await start(1, listenPort: initialRecipient.port);
      expect(b.invite.nodeId, bob);
      await register(b.client, bobPath);
      final right = await chat(
        b.client,
        initialRecipient.path,
        a.invite,
        reopen: true,
      );
      final restored = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == offline);
      expect(restored.id, queued.id);
      expect(restored.status, anyOf(MessageStatus.sending, MessageStatus.sent));
      expect(
        (await right.store.loadMessages(alice.hex)).single.id,
        previous.id,
      );
      expect((await left.service.silentFor(bob))!.inHours, 5);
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
      for (final (client, other) in [(a.client, bob), (b.client, alice)]) {
        final active = (await client.peers()).where((p) => p.isActive);
        expect(active.map((p) => p.nodeId), [other]);
      }
      await aliceEvents.cancel();
      await bobEvents.cancel();
      expect(receivedAtAlice.where((id) => id == answer.id), hasLength(1));
      expect(receivedAtBob.where((id) => id == queued.id), hasLength(1));
      NostrChats? sender;
      NostrChats? receiver;
      if (mailbox != null) {
        final crypto = NostrMailEvents.load(library: lib)!;
        final settings = (
          code: NostrChatCode.create(alice, bob),
          urls: mailbox.localUrl.toString(),
          alongsideRelays: false,
        );
        sender = NostrChats(
          alice,
          left.store,
          a.client,
          left.service,
          crypto,
          a.handle,
        );
        addTearDown(sender.close);
        final recipient = NostrChats(
          bob,
          right.store,
          b.client,
          right.service,
          crypto,
          b.handle,
        );
        addTearDown(recipient.close);
        expect(await sender.save(bob, settings), isTrue);
        expect(await recipient.save(alice, settings), isTrue);
        expect(sender.hasCheckpoint(bob), isTrue);
        expect(recipient.hasCheckpoint(alice), isTrue);
        expect(await left.service.nostrRouteFor!(bob)!.allowed(), isFalse);
        expect(mailbox.accepted, isEmpty);
        stage('Yggdrasil receipts and Nostr checkpoints ready');
        recipient.close();
      }
      // Keep Alice's process, endpoint state and outbox live. Bob goes
      // offline and comes back on a new port without a direct dial.
      await right.close();
      await b.stop();
      // Pnet admission can disappear before the transport reports the
      // socket closed. Wait for both before testing fallback eligibility.
      for (var n = 0; ; n++) {
        if (!(await a.client.peerPnetStatus(bob.bytes)).admitted &&
            !(await a.client.peers()).any((p) => p.isActive)) {
          break;
        }
        if (n >= 100) {
          fail('Direct session did not retire');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      const duringSwitch = 'queued while Yggdrasil is down';
      await left.service.sendText(bob, duringSwitch);
      final pending = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == duringSwitch);
      expect(pending.status, isNot(MessageStatus.delivered));
      final bobRefusals = bobPath.refused;
      final resumed = await start(1);
      await register(resumed.client, bobPath);
      expect(resumed.invite.nodeId, bob);
      final reopened = await chat(
        resumed.client,
        initialRecipient.path,
        a.invite,
        reopen: true,
      );
      expect(
        await reopened.store.loadMessageById(alice.hex, pending.id),
        isNull,
      );
      final events = <String?>[];
      final subscription = reopened.service.incoming.listen(
        (n) => events.add(n.messageId),
      );
      addTearDown(subscription.cancel);
      final additional = <String, String>{};
      String? unconfirmed;
      var waitingId = pending.id;
      var waitingText = duringSwitch;
      if (mailbox != null) {
        Future<void> isolated() async {
          for (final client in [a.client, resumed.client]) {
            expect((await client.peers()).where((p) => p.isActive), isEmpty);
          }
        }

        Future<void> rejected(int previous) async {
          for (var n = 0; mailbox.refused <= previous; n++) {
            if (n >= 600) fail('No rejected deposit during outage');
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }

        await isolated();
        await rejected(0);
        expect(mailbox.accepted, isEmpty);
        expect(
          await reopened.store.loadMessageById(alice.hex, pending.id),
          isNull,
        );
        receiver = NostrChats(
          bob,
          reopened.store,
          resumed.client,
          reopened.service,
          NostrMailEvents.load(library: lib)!,
          resumed.handle,
        );
        addTearDown(receiver.close);
        expect(await receiver.ready, isTrue);
        expect(receiver.hasCheckpoint(alice), isTrue);
        stage('Nostr deposit refused, original ID still queued');
        mailbox.online = true;
        await receipt(
          left.store,
          reopened.store,
          alice.hex,
          bob.hex,
          pending.id,
          duringSwitch,
        );
        const reverse = 'Reply via Nostr after IPv6 loss';
        await reopened.service.sendText(alice, reverse);
        final response = (await reopened.store.loadMessages(
          alice.hex,
        )).singleWhere((m) => m.body == reverse);
        await receipt(
          reopened.store,
          left.store,
          bob.hex,
          alice.hex,
          response.id,
          reverse,
        );
        additional[response.id] = reverse;
        await isolated();
        expect(
          mailbox.accepted[mailbox.localUrl.host]!.length,
          greaterThanOrEqualTo(4),
        );
        stage('Nostr delivered both directions without Veil peers');
        // Withhold only Alice's fetches. Bob receives the text over Nostr,
        // but the sender must retry the same ID through the returning relay.
        mailbox.withheldLabel = NostrChatCode.parse(
          sender!.settings(bob)!.code,
          alice,
          bob,
        ).incoming.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        const inFlight = 'Nostr received before relay recovery';
        await left.service.sendText(bob, inFlight);
        final sent = (await left.store.loadMessages(
          bob.hex,
        )).singleWhere((m) => m.body == inFlight);
        unconfirmed = sent.id;
        additional[sent.id] = inFlight;
        for (var n = 0; ; n++) {
          final copy = await reopened.store.loadMessageById(alice.hex, sent.id);
          if (copy?.body == inFlight && mailbox.withheldReads > 0) break;
          if (n >= 900) fail('Did not isolate the in-flight receipt');
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(
          (await left.store.loadMessageById(bob.hex, sent.id))!.status,
          isNot(MessageStatus.delivered),
        );
        stage('Nostr recipient has the original ID, receipt withheld');
        mailbox.online = false;
        final failures = mailbox.refused;
        waitingText = 'Queued after Nostr loss';
        await left.service.sendText(bob, waitingText);
        final stalled = (await left.store.loadMessages(
          bob.hex,
        )).singleWhere((m) => m.body == waitingText);
        waitingId = stalled.id;
        additional[waitingId] = waitingText;
        await rejected(failures);
        expect(stalled.status, isNot(MessageStatus.delivered));
        expect(
          await reopened.store.loadMessageById(alice.hex, waitingId),
          isNull,
        );
        await isolated();
      }
      // Exercise a full retry interval after a long outage. Opening the
      // paths immediately can accidentally land just before both retries.
      final previousAlice = viaNostr ? alicePath.refused : aliceRefusals;
      final previousBob = viaNostr ? bobPath.refused : bobRefusals;
      final retryWindow = Duration(seconds: viaNostr ? 85 : 15);
      final blocked = Stopwatch()..start();
      while (alicePath.refused == previousAlice ||
          bobPath.refused == previousBob) {
        if (blocked.elapsed >= retryWindow) {
          fail('Missing relay dial during outage');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(alicePath.refused, greaterThan(aliceRefusals));
      expect(bobPath.refused, greaterThan(bobRefusals));
      final relay = await start(
        2,
        regularRelay: true,
        listenPort: preparation.port,
      );
      expect(relay.invite.nodeId, initialPin.nodeId);
      alicePath.resume();
      bobPath.resume();
      stage('Veil paths restored, waiting for automatic seed retries');
      // One shared deadline covers the 60 s retry cap, 20% jitter and
      // loopback handshakes. Low battery scaling is inactive on this host.
      await onlyRelay(
        [a.client, resumed.client],
        initialPin,
        timeout: const Duration(seconds: 85),
      );
      stage('Both clients retried their original Veil seeds');
      expect(alicePath.links, isNotEmpty);
      expect(bobPath.links, isNotEmpty);
      // Let the live transport wake the queue before any explicit reconciliation.
      await receipt(
        left.store,
        reopened.store,
        alice.hex,
        bob.hex,
        waitingId,
        waitingText,
      );
      if (unconfirmed != null) {
        await receipt(
          left.store,
          reopened.store,
          alice.hex,
          bob.hex,
          unconfirmed,
          additional[unconfirmed]!,
        );
      }
      await left.service.reconcileOnConnect();
      await reopened.service.reconcileOnConnect();
      await Future<void>.delayed(const Duration(seconds: 1));
      await onlyRelay([a.client, resumed.client], initialPin);
      expect((await a.client.peerPnetStatus(bob.bytes)).admitted, isFalse);
      expect(events.where((id) => id == pending.id), hasLength(1));
      if (mailbox != null) {
        expect(events.where((id) => id == waitingId), hasLength(1));
        expect(await left.service.nostrRouteFor!(bob)!.allowed(), isFalse);
        expect(additional, hasLength(3));
        expect(events.where((id) => id == unconfirmed), hasLength(1));
        stage('Veil delivered the last queued ID and suspended Nostr');
        sender!.close();
        receiver!.close();
      }
      await subscription.cancel();
      left.service.prepareDirectRoute = null;
      endpoints.dispose();
      await left.close();
      await reopened.close();
      await a.stop();
      await resumed.stop();
      await relay.stop();
      for (final (path, peer, outgoing) in [
        (original.path, bob, queued.id),
        (initialRecipient.path, alice, answer.id),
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
            unorderedEquals([
              previous.id,
              queued.id,
              answer.id,
              pending.id,
              ...additional.keys,
            ]),
          );
          expect(
            {for (final m in messages) m.id: m.body},
            {
              previous.id: baseline,
              queued.id: offline,
              answer.id: reply,
              pending.id: duringSwitch,
              ...additional,
            },
          );
          expect(
            (await store.getContact(peer))?.status,
            ContactStatus.accepted,
          );
          for (final m in messages.where(
            (m) => m.direction == MessageDirection.outgoing,
          )) {
            expect(m.status, MessageStatus.delivered);
          }
          if (peer == bob) {
            expect(
              messages.singleWhere((m) => m.id == previous.id).status,
              MessageStatus.delivered,
            );
            expect(
              messages.singleWhere((m) => m.id == pending.id).status,
              MessageStatus.delivered,
            );
          }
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
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
