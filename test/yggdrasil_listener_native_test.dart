import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart' show EmbeddedNode;
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/state/group_crypto.dart'
    show setIdentityDocumentLookup, debugClearVerdicts;
import 'package:xveil/state/yggdrasil_binding.dart';
import 'package:xveil/state/group_service.dart'
    show
        NativeGroupSigner,
        GroupService,
        NativeSovereignGroupSigner,
        SpacePublicDiscoverySearchStatus;
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/node/yggdrasil_contacts.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/media_object.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/peer_inventory.dart';

import 'support/android_nostr.dart';
import 'support/device_cloud.dart';
import 'support/isolated_chat.dart';
import 'support/mesh_calls.dart';
import 'support/stand_gate.dart';
import 'support/stand_relay.dart';
import 'support/system_device_history.dart';

Future<YggdrasilBinding> _binding(
  int index,
  BootstrapInvite invite,
  DynamicLibrary lib, {
  NodeId? identity,
}) async => YggdrasilBinding(
  NativeGroupSigner(
    identityToml: await File(
      'test/native/fixtures/ratchet_state_identity_$index.toml',
    ).readAsString(),
    selfId: identity ?? invite.nodeId,
    selfPubKey: invite.publicKey,
    lib: lib,
  ),
);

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

enum _AttachmentRelay {
  regular,
  volunteer,
  pair,
  roundTrip,
  withdraw,
  withdrawReceiver,
}

enum _Triangle { room, directory, attachment }

enum _CloudCase {
  offlineEdit,
  nostr,
  concurrentEdits,
  interrupted,
  restartReceiver,
}

Future<(VolunteerRelay, int)> _startVolunteer(IsolatedChatStand stand) async {
  final parent = await Directory.systemTemp.createTemp('xv-stand-relay-');
  addTearDown(() => parent.delete(recursive: true));
  final reservation = await ServerSocket.bind(
    InternetAddress.loopbackIPv6,
    0,
  );
  final relayPort = reservation.port;
  await reservation.close();
  final volunteer = await VolunteerRelay.startFixture(
    parent: parent,
    port: relayPort,
    seconds: 180,
    identity: await File(
      'test/native/fixtures/ratchet_state_identity_2.toml',
    ).readAsString(),
    permitted: () => true,
    lib: stand.lib,
  );
  addTearDown(volunteer.stop);
  return (volunteer, relayPort);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  test(
    'hybrid profiles exchange signed Yggdrasil addresses and chat',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final env = Platform.environment;
      final stand = IsolatedChatStand(lib, [
        env['XV_YGG_A'] ?? '201::1',
        env['XV_YGG_B'] ?? '201::2',
      ]);
      final documents = <NodeId, Uint8List>{};
      final identities = <BootstrapInvite>[];
      Future<Uint8List> provision(String dir, String toml) async {
        final phrase = veil.generateMasterPhrase();
        final bundle = EmbeddedNode.createHybridSovereignBundle(
          phrase,
          lib: lib,
        );
        try {
          EmbeddedNode.provisionHybridSovereignIdentity(
            bundle,
            phrase,
            veilDir: dir,
            instanceLabel: 'ygg-chat',
            nodeConfigToml: toml,
            lib: lib,
          );
        } finally {
          bundle.fillRange(0, bundle.length, 0);
        }
        final doc = (await collectSovereignIdentity(
          dir,
        ))[kIdentityDocumentFile]!;
        final master = EmbeddedNode.identityDocumentMaster(doc, lib: lib);
        expect(master.algo, 3);
        final identity = BootstrapInvite(
          publicKey: master.publicKey,
          nonce: Uint8List(0),
          algo: sovereignMasterAlgoName(master.algo),
          transport: null,
        );
        expect(
          identity.nodeId.bytes,
          EmbeddedNode.identityDocumentNodeId(doc, lib: lib),
        );
        identities.add(identity);
        documents[identity.nodeId] = doc;
        return identity.nodeId.bytes;
      }

      NodeId? unavailable;
      var missingLookups = 0;
      setIdentityDocumentLookup((id) {
        if (id == unavailable) {
          missingLookups++;
          return null;
        }
        return documents[id];
      });
      addTearDown(() {
        setIdentityDocumentLookup(null);
        debugClearVerdicts();
      });
      final a = await stand.start(0, provisionIdentity: provision);
      final b = await stand.start(
        1,
        listenPort: int.parse(env['XV_YGG_PORT'] ?? '0'),
        provisionIdentity: provision,
      );
      final alice = identities.first.nodeId, bob = identities.last.nodeId;
      expect(documents, hasLength(2));
      expect(a.invite.nodeId, isNot(alice));
      expect(b.invite.nodeId, isNot(bob));
      expect(await a.client.nodeId(), a.invite.nodeId);
      expect(await b.client.nodeId(), b.invite.nodeId);
      final left = await stand.chatWithId(
        a.client,
        a.path,
        bob,
        p2pStreamAllowed: (p) async => p == bob,
      );
      final right = await stand.chatWithId(
        b.client,
        b.path,
        alice,
        p2pStreamAllowed: (p) async => p == alice,
      );
      final gate = await StandGate.open(
        int.tryParse(env['XV_YGG_BRIDGE'] ?? '') ?? b.port,
      );
      Future<void> dial(BootstrapInvite device) async {
        expect(device.nodeId, b.invite.nodeId);
        await a.client.joinP2PEndpoint(
          BootstrapInvite(
            publicKey: device.publicKey,
            nonce: device.nonce,
            algo: device.algo,
            transport: 'tcp://[::1]:${gate.port}',
          ).toUri(),
        );
      }

      Future<void> until(String stage, Future<bool> Function() ready) async {
        final watch = Stopwatch()..start();
        while (watch.elapsed < const Duration(seconds: 18)) {
          if (await ready()) {
            stdout.writeln('Hybrid stand $stage');
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        fail(stage);
      }

      await dial(b.invite);
      await until(
        'direct session',
        () async =>
            (await a.client.peerPnetStatus(b.invite.nodeId.bytes)).admitted &&
            (await b.client.peerPnetStatus(a.invite.nodeId.bytes)).admitted,
      );
      final routes = <P2PEndpointService>[];
      var redials = 0;
      for (final (index, node, chat, peer) in [
        (0, a, left, bob),
        (1, b, right, alice),
      ]) {
        chat.service.selfIdentityHex = () async => identities[index].nodeId.hex;
        final endpoints = P2PEndpointService(
          chat.service,
          localAllowsP2P: (p) async => p == peer,
          messagingAllowsP2P: (p) async => p == peer,
          yggdrasilListener: node.listener,
          yggdrasilBinding: () => _binding(
            index,
            node.invite,
            lib,
            identity: identities[index].nodeId,
          ),
          myIdentity: () => identities[index],
          myTransportIdentity: () async => node.invite,
          selfNode: node.client.nodeId,
          listenScheme: () => 'quic',
          listenPort: () => node.port,
          lanListenEnabled: () => true,
          localAddresses: () async => [],
          pnetStatus: node.client.peerPnetStatus,
          joinEndpoint: (uri) async {
            if (index != 0) throw StateError('no reverse adapter');
            final candidate = BootstrapInvite.parse(uri);
            expect(candidate.transport, b.listener.transport);
            redials++;
            await dial(candidate);
          },
        )..start();
        chat.service.routeFor = endpoints.routeFor;
        routes.add(endpoints);
        addTearDown(endpoints.dispose);
      }
      unavailable = bob;
      await routes.last.maybeShare(alice, force: true);
      await until('document unavailable', () async => missingLookups > 0);
      expect(routes.first.knownEndpoints(bob), isEmpty);
      unavailable = null;
      await routes.last.maybeShare(alice, force: true);
      await until(
        'signed device address',
        () async => routes.first
            .knownEndpoints(bob)
            .contains(b.listener.invitationFor(b.invite, b.invite)!.toUri()),
      );
      await until(
        'reverse signed address',
        () async => routes.last
            .knownEndpoints(alice)
            .contains(a.listener.invitationFor(a.invite, a.invite)!.toUri()),
      );
      gate.cut();
      await until(
        'direct session lost',
        () async =>
            !(await a.client.peerPnetStatus(b.invite.nodeId.bytes)).admitted &&
            !(await b.client.peerPnetStatus(a.invite.nodeId.bytes)).admitted,
      );
      gate.resume();
      final previous = redials;
      expect(
        await routes.first.ensureReady(bob, budget: const Duration(seconds: 6)),
        isTrue,
      );
      expect(redials, greaterThan(previous));
      await until(
        'restored from signed address',
        () async =>
            (await a.client.peerPnetStatus(b.invite.nodeId.bytes)).admitted &&
            (await b.client.peerPnetStatus(a.invite.nodeId.bytes)).admitted,
      );
      for (final (sender, recipient, src, dst, text) in [
        (left, right, alice, bob, 'hybrid first'),
        (right, left, bob, alice, 'hybrid reply'),
      ]) {
        expect(await sender.service.sendText(dst, text), isTrue);
        await until(
          text,
          () async =>
              (await recipient.store.loadMessages(
                src.hex,
              )).any((m) => m.body == text) &&
              (await sender.store.loadMessages(dst.hex)).any(
                (m) => m.body == text && m.status == MessageStatus.delivered,
              ),
        );
      }
      expect(await left.store.loadMessages(bob.hex), hasLength(2));
      expect(await right.store.loadMessages(alice.hex), hasLength(2));
      final payload = Uint8List.fromList(
        List.generate(2 * 1024 * 1024 + 17, (i) => (i ^ (i >> 7)) & 255),
      );
      await right.service.sendFile(alice, payload, 'hybrid.bin');
      String? cid;
      await until('hybrid attachment manifest', () async {
        final rows = (await left.store.loadMessages(
          bob.hex,
        )).where((m) => m.fileName == 'hybrid.bin');
        if (rows.isEmpty) return false;
        cid = rows.single.fileContentId;
        return cid != null;
      });
      if (!await left.store.hasFile(cid!)) {
        await left.service.downloadContent(bob, cid!);
      }
      await until('hybrid attachment complete', () => left.store.hasFile(cid!));
      expect(await left.store.loadFile(cid!), payload);
      await exerciseDirectCalls(
        MeshCallMedia(a.client, lib),
        MeshCallMedia(b.client, lib),
        left.service,
        right.service,
        alice,
        bob,
        routes.first,
        routes.last,
        () => true,
        () => true,
        until,
      );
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
      final gid = await exerciseGroupChat(owner, member, bob, until);
      await exerciseMeshRoom(stand, gid, owner, member, a.client, b.client, until);
      await stand.exerciseChannel(owner, member, bob, until);
      expect(await left.store.loadMessages(b.invite.nodeId.hex), isEmpty);
      expect(await right.store.loadMessages(a.invite.nodeId.hex), isEmpty);
    },
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 2)),
  );
  Future<void> Function() partitionCase({
    required bool viaRelay,
    bool viaNostr = false,
    bool volunteerFirst = false,
    _AttachmentRelay? attachmentRelay,
  }) {
    return () async {
      final attachment = attachmentRelay != null;
      final withdrawReceiver =
          attachmentRelay == _AttachmentRelay.withdrawReceiver;
      final withdraw =
          withdrawReceiver || attachmentRelay == _AttachmentRelay.withdraw;
      final withdrawing = withdrawReceiver ? 'receiver' : 'sender';
      var directAllowed = true;
      var refusedDirect = false;
      final env = Platform.environment;
      final stand = IsolatedChatStand(
        verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!)),
        [env['XV_YGG_A'] ?? '201::1', env['XV_YGG_B'] ?? '201::2', '201::3'],
      );
      final clock = Stopwatch()..start();
      void mark(String stage) =>
          stdout.writeln('Partition $stage at ${clock.elapsedMilliseconds} ms');
      Future<void> waitFor(String stage, Future<bool> Function() ready) async {
        final deadline =
            clock.elapsed + Duration(seconds: viaNostr ? 100 : viaRelay ? 60 : 25);
        while (clock.elapsed < deadline) {
          if (await ready()) {
            mark(stage);
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        fail(stage);
      }

      var a = await stand.start(0);
      var b = await stand.start(
        1,
        listenPort: int.tryParse(env['XV_YGG_PORT'] ?? '') ?? 0,
      );
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      expect(await a.client.peers(), isEmpty);
      expect(await b.client.peers(), isEmpty);
      final paths = [a.path, b.path];
      final port = b.port;
      final gate = await StandGate.open(
        int.tryParse(env['XV_YGG_BRIDGE'] ?? '') ?? port,
      );
      final invite = BootstrapInvite(
        publicKey: b.invite.publicKey,
        nonce: b.invite.nonce,
        algo: b.invite.algo,
        transport: 'tcp://[::1]:${gate.port}',
      );
      Future<void> connect() async {
        await a.client.joinP2PEndpoint(invite.toUri());
        await waitFor(
          'connected',
          () async =>
              (await a.client.peerPnetStatus(bob.bytes)).admitted &&
              (await b.client.peerPnetStatus(alice.bytes)).admitted,
        );
      }

      Future<bool> allowFile(
        NodeId peer,
        NodeId expected, {
        required bool receiver,
      }) async {
        if (peer != expected) return false;
        if (receiver != withdrawReceiver || directAllowed) return true;
        refusedDirect = true;
        return false;
      }

      var left = await stand.chatWithId(
        a.client,
        paths.first,
        bob,
        p2pStreamAllowed: attachment
            ? (peer) => allowFile(peer, bob, receiver: false)
            : null,
      );
      var right = await stand.chatWithId(
        b.client,
        paths.last,
        alice,
        p2pStreamAllowed: attachment
            ? (peer) => allowFile(peer, alice, receiver: true)
            : null,
      );
      var owner = await stand.groups(
        0,
        alice,
        a.client,
        left.store,
        left.service,
      );
      var member = await stand.groups(
        1,
        bob,
        b.client,
        right.store,
        right.service,
      );
      final mail = <NostrChats>[];
      Future<void> close() async {
        for (final m in mail) {
          m.close();
        }
        mail.clear();
        await stand.closeGroups(left.service, owner);
        await stand.closeGroups(right.service, member);
        await left.close();
        await right.close();
        await a.stop();
        await b.stop();
      }

      Future<void> reopen() async {
        a = await stand.start(0);
        b = await stand.start(1, listenPort: port);
        expect(a.invite.nodeId, alice);
        expect(b.invite.nodeId, bob);
        left = await stand.chatWithId(
          a.client,
          paths.first,
          null,
          reopen: true,
        );
        right = await stand.chatWithId(
          b.client,
          paths.last,
          null,
          reopen: true,
        );
        owner = await stand.groups(
          0,
          alice,
          a.client,
          left.store,
          left.service,
        );
        member = await stand.groups(
          1,
          bob,
          b.client,
          right.store,
          right.service,
        );
      }

      await connect();
      final gid = await exerciseGroupChat(owner, member, bob, waitFor);
      if (attachment) {
        final roundTrip = attachmentRelay == _AttachmentRelay.roundTrip;
        final pair =
            roundTrip || withdraw || attachmentRelay == _AttachmentRelay.pair;
        final size = (pair ? 8 : 4) * 1024 * 1024 + 17;
        const cutAt = 2 * 1024 * 1024;
        final bytes = Uint8List(size);
        for (var i = 0; i < size; i++) {
          bytes[i] = (i * 31 + (i >> 16)) & 255;
        }
        final reads = <(int, int)>[];
        final cid = await left.service.registerGroupContentStreaming(
          'handover.bin',
          size,
          (offset, length) async {
            reads.add((offset, length));
            return Uint8List.sublistView(bytes, offset, offset + length);
          },
          close: () async {},
        );
        expect(
          await owner.postMessage(
            gid,
            'relay handover',
            attachment: MediaObject(
              kind: 'file',
              dataB64: 'QQ==',
              w: size,
              h: 1,
              cid: cid,
              name: 'handover.bin',
            ),
          ),
          isTrue,
        );
        await waitFor(
          'file reference',
          () async => (await member.messagesOf(
            gid,
          )).any((m) => m.attachment?.contentId == cid),
        );
        late final BootstrapInvite pin;
        late final int relayPort;
        late final Future<void> Function() stopRelay;
        if (attachmentRelay == _AttachmentRelay.volunteer) {
          final (volunteer, port) = await _startVolunteer(stand);
          relayPort = port;
          pin = volunteer.invite;
          stopRelay = volunteer.stop;
        } else {
          final relay = await stand.start(2, regularRelay: true);
          relayPort = relay.port;
          pin = relay.invite;
          stopRelay = relay.stop;
        }
        final second = pair
            ? await stand.start(
                2,
                regularRelay: true,
                identityFixture:
                    'test/native/fixtures/public_discovery_identity_0.toml',
              )
            : null;
        final relays = [
          (pin, relayPort),
          if (second != null) (second.invite, second.port),
        ];
        if (second != null) {
          expect(second.invite.nodeId, isNot(pin.nodeId));
          final link = await StandGate.open(relayPort);
          await registerStandRelay(pin, second.client, link);
          await expectOnlyStandRelay([second.client], pin);
        }
        Future<void> checkRelayPaths() async {
          final ids = relays.map((entry) => entry.$1.nodeId).toSet();
          for (final client in [a.client, b.client]) {
            await waitFor('verified ${attachmentRelay.name} paths', () async {
              final active = (await client.peers()).where(
                (peer) => peer.isActive,
              );
              final other = client == a.client ? bob : alice;
              final expected = {...ids, if (withdraw) other};
              return active.length == expected.length &&
                  active.every(
                    (peer) => peer.relayCapable == ids.contains(peer.nodeId),
                  ) &&
                  active
                      .map((peer) => peer.nodeId)
                      .toSet()
                      .containsAll(expected);
            });
          }
        }

        final senderPaths = <StandGate>[];
        final pathsToRelay = <StandGate>[];
        for (final client in [a.client, b.client]) {
          for (final (invite, port) in relays) {
            final path = await StandGate.open(port);
            pathsToRelay.add(path);
            if (client == a.client) senderPaths.add(path);
            path.cut();
            await registerStandRelay(invite, client, path);
          }
        }
        await waitFor(
          'relay unavailable',
          () async => pathsToRelay.every((path) => path.refused > 0),
        );
        final cut = Completer<void>();
        final relayCut = Completer<void>();
        const relayCutAt = 4 * 1024 * 1024;
        final sub = right.service.contentProgress.listen((event) {
          if (event.contentId != cid || event.done < cutAt) return;
          if (cut.isCompleted) {
            if (roundTrip &&
                event.done >= relayCutAt &&
                !relayCut.isCompleted) {
              for (final path in pathsToRelay) {
                path.cut();
              }
              mark('relay cut at ${event.done}/${event.total}');
              relayCut.complete();
            }
            return;
          }
          if (withdraw) {
            directAllowed = false;
            mark(
              '$withdrawing withdrew direct consent at ${event.done}/${event.total}',
            );
          } else {
            gate.cut();
            mark('direct cut at ${event.done}/${event.total}');
          }
          cut.complete();
        });
        addTearDown(sub.cancel);
        final verified = <NodeId>{};
        right.service.onGroupContentVerifiedSources = (id, peers) async {
          await member.handleVerifiedContentSources(id, peers);
          if (id == cid) verified.addAll(peers);
        };
        final download = member.fetchGroupContent(gid, cid, alice);
        await cut.future.timeout(const Duration(seconds: 35));
        expect(await right.store.hasFile(cid), isFalse);
        expect(
          await right.store.readFileRange(cid, 0, cutAt),
          Uint8List.sublistView(bytes, 0, cutAt),
        );
        if (withdraw) {
          await waitFor(
            '$withdrawing denied direct file traffic',
            () async => refusedDirect,
          );
          expect(gate.forwardedBytes, greaterThan(cutAt));
          expect((await a.client.peerPnetStatus(bob.bytes)).admitted, isTrue);
          expect((await b.client.peerPnetStatus(alice.bytes)).admitted, isTrue);
        } else {
          await waitFor(
            'direct path gone',
            () async =>
                !(await a.client.peerPnetStatus(bob.bytes)).admitted &&
                !(await b.client.peerPnetStatus(alice.bytes)).admitted,
          );
        }
        reads.clear();
        for (final path in pathsToRelay) {
          path.resume();
        }
        await checkRelayPaths();
        final directBefore = gate.forwardedBytes;
        if (roundTrip) {
          await relayCut.future.timeout(const Duration(seconds: 80));
          await waitFor('both relays gone', () async {
            for (final client in [a.client, b.client]) {
              if ((await client.peers()).any((p) => p.isActive)) return false;
            }
            return true;
          });
          expect(await right.store.hasFile(cid), isFalse);
          expect(
            await right.store.readFileRange(cid, 0, relayCutAt),
            Uint8List.sublistView(bytes, 0, relayCutAt),
          );
          // Let the node redial its saved peer. No explicit join or new pull.
          reads.clear();
          gate.resume();
          await waitFor(
            'Yggdrasil readmitted',
            () async =>
                (await a.client.peerPnetStatus(bob.bytes)).admitted &&
                (await b.client.peerPnetStatus(alice.bytes)).admitted,
          );
        }
        expect(await download.timeout(const Duration(seconds: 80)), isTrue);
        await waitFor(
          'attachment complete',
          () async =>
              verified.contains(alice) && await right.store.hasFile(cid),
        );
        expect(verified, {alice});
        await waitFor(
          'attachment queues empty',
          () async =>
              (await left.store.pendingOutboxFrames()).isEmpty &&
              (await right.store.pendingOutboxFrames()).isEmpty,
        );
        expect(await right.store.loadFile(cid), bytes);
        final forwarded = senderPaths.fold<int>(
          0,
          (n, path) => n + path.forwardedBytes,
        );
        mark('sender forwarded $forwarded bytes to relay');
        expect(forwarded, greaterThan(256 * 1024));
        // Relay framing and retransmissions can cost more than the file.
        // Measure the actual file offsets separately from socket traffic.
        expect(reads, isNotEmpty);
        final first = reads.map((r) => r.$1).reduce((a, b) => a < b ? a : b);
        final payload = reads.fold<int>(0, (total, r) => total + r.$2);
        mark('source read $payload bytes after recovery, first offset $first');
        expect(first, greaterThanOrEqualTo(roundTrip ? relayCutAt : cutAt));
        if (pair) {
          expect(reads.any((r) => r.$2 > 4096), isTrue);
          expect(
            reads.fold<int>(first, (cursor, read) {
              expect(read.$1, cursor);
              return cursor + read.$2;
            }),
            size,
          );
        }
        expect(payload, lessThan(size));
        expect(reads.any((r) => r.$1 + r.$2 == size), isTrue);
        expect(await right.store.loadMessages(alice.hex), isEmpty);
        if (roundTrip) {
          final sent = gate.forwardedBytes - directBefore;
          mark('direct return forwarded $sent bytes');
          expect(sent, greaterThan(256 * 1024));
          for (final client in [a.client, b.client]) {
            final peer = (await client.peers()).where((p) => p.isActive).single;
            expect(peer.nodeId, client == a.client ? bob : alice);
          }
        } else {
          await checkRelayPaths();
        }
        for (final service in [owner, member]) {
          expect(
            (await service.messagesOf(
              gid,
            )).where((m) => m.attachment?.contentId == cid),
            hasLength(1),
          );
        }
        await sub.cancel();
        await close();
        await second?.stop();
        await stopRelay();
        return;
      }
      final room = await stand.exerciseChannel(owner, member, bob, waitFor);
      Future<bool> drained() async =>
          (await left.store.pendingOutboxFrames()).isEmpty &&
          (await right.store.pendingOutboxFrames()).isEmpty;
      await waitFor('initial queues empty', drained);
      final mailbox = viaNostr
          ? await AndroidNostrStand.start(
              InternetAddress.loopbackIPv4,
              loopbackPort: int.parse(env['XVEIL_NOSTR_STAND_PORT']!),
            )
          : null;
      Future<void> openMail() async {
        final crypto = NostrMailEvents.load(
          library: DynamicLibrary.open(dylib),
        )!;
        mail.addAll([
          NostrChats(
            alice,
            left.store,
            a.client,
            left.service,
            crypto,
            a.handle,
          ),
          NostrChats(
            bob,
            right.store,
            b.client,
            right.service,
            crypto,
            b.handle,
          ),
        ]);
        for (final m in mail) {
          addTearDown(m.close);
        }
        // Route restoration is lazy. Reopen both subscriptions after
        // every profile restart, even if no settings are being edited.
        for (final m in mail) {
          expect(await m.ready, isTrue);
        }
      }

      if (mailbox != null) {
        mailbox.online = false;
        await openMail();
        final settings = (
          code: NostrChatCode.create(alice, bob),
          urls: mailbox.localUrl.toString(),
          alongsideRelays: false,
          groups: true,
          endpoints: false,
        );
        expect(await mail.first.save(bob, settings), isTrue);
        expect(await mail.last.save(alice, settings), isTrue);
      }
      gate.cut();
      await waitFor(
        'disconnected',
        () async =>
            !(await a.client.peerPnetStatus(bob.bytes)).admitted &&
            !(await b.client.peerPnetStatus(alice.bytes)).admitted,
      );
      final streams = {gid: null, room.space: room.channel};
      final expected = <NodeId, Set<(String, String)>>{};
      for (final entry in streams.entries) {
        final id = entry.key, channel = entry.value;
        final before = await owner.messagesOf(id, channelId: channel);
        final records = expected[id] = before
            .map((m) => (m.ref, m.body))
            .toSet();
        expect(records, hasLength(2));
        for (final (index, group) in [owner, member].indexed) {
          final body =
              'offline ${channel == null ? "group" : "channel"} $index';
          expect(await group.postMessage(id, body, channelId: channel), isTrue);
          final post = (await group.messagesOf(
            id,
            channelId: channel,
          )).singleWhere((m) => m.body == body);
          expect(records.add((post.ref, body)), isTrue);
        }
      }

      Future<bool> hasBoth(HiddenVolumeStorage store, NodeId peer) async {
        final rows = await store.pendingOutboxFrames();
        return streams.keys.every(
          (id) => rows.any(
            (r) =>
                r.peerHex == peer.hex && r.frameId.startsWith('grp:${id.hex}:'),
          ),
        );
      }

      Future<bool> queued() async =>
          await hasBoth(left.store, bob) && await hasBoth(right.store, alice);

      Future<void> reconnect() async {
        await connect();
        left.service.onDirectSessionUp(bob);
        right.service.onDirectSessionUp(alice);
      }

      await waitFor('both queues contain both conversations', queued);
      await _recordLongSilence(left.store, bob.hex);
      await _recordLongSilence(right.store, alice.hex);
      await close();
      await reopen();
      expect(await queued(), isTrue);
      for (final entry in streams.entries) {
        for (final group in [owner, member]) {
          final rows = await group.messagesOf(
            entry.key,
            channelId: entry.value,
          );
          expect(rows, hasLength(3));
          expect(
            rows.where((m) => m.body.startsWith('offline ')).single.author,
            group == owner ? alice : bob,
          );
        }
      }
      final temporary = volunteerFirst ? await _startVolunteer(stand) : null;
      final temporaryPaths = <StandGate>[];
      final relay = viaRelay
          ? await stand.start(
              2,
              regularRelay: true,
              identityFixture: volunteerFirst
                  ? 'test/native/fixtures/public_discovery_identity_0.toml'
                  : null,
            )
          : null;
      final relayPaths = <StandGate>[];
      Future<void> verifyRelay({bool volunteer = false}) async {
        if (relay == null) return;
        await expectOnlyStandRelay(
          [a.client, b.client],
          volunteer ? temporary!.$1.invite : relay.invite,
          timeout: volunteerFirst && !volunteer
              ? const Duration(seconds: 90)
              : const Duration(seconds: 15),
        );
        expect((await a.client.peerPnetStatus(bob.bytes)).admitted, isFalse);
        expect((await b.client.peerPnetStatus(alice.bytes)).admitted, isFalse);
      }

      if (relay != null) {
        for (final client in [a.client, b.client]) {
          final path = await StandGate.open(relay.port);
          relayPaths.add(path);
          path.cut();
          await registerStandRelay(relay.invite, client, path);
        }
        await waitFor(
          'both relay dials failed',
          () async => relayPaths.every((p) => p.refused > 0),
        );
        expect(await queued(), isTrue);
        if (temporary != null) {
          expect(temporary.$1.invite.nodeId, isNot(relay.invite.nodeId));
          for (final client in [a.client, b.client]) {
            final path = await StandGate.open(temporary.$2);
            temporaryPaths.add(path);
            await registerStandRelay(temporary.$1.invite, client, path);
          }
          await verifyRelay(volunteer: true);
          mark('both clients recovered via temporary relay alone');
        } else {
          for (final path in relayPaths) {
            path.resume();
          }
          // Only native seed retries can reach the relay. Do not send a
          // direct-session notification or manually flush either client.
          await verifyRelay();
          mark('both clients recovered via Veil alone');
        }
      } else if (mailbox != null) {
        final refused = Map.of(mailbox.refusedByLabel);
        await openMail();
        await waitFor(
          'both restored mailboxes refused writes',
          () async =>
              mailbox.refusedByLabel.entries
                  .where((e) => e.value > (refused[e.key] ?? 0))
                  .length >=
              2,
        );
        expect(await queued(), isTrue);
        expect(mailbox.accepted, isEmpty);
        mailbox.stallNextWrite = true;
        mailbox.online = true;
        await waitFor(
          'client abandoned an unanswered Nostr write',
          () async => mailbox.stalledWrites == 1,
        );
      } else {
        gate.resume();
        await reconnect();
      }

      Future<bool> converged() async {
        for (final entry in streams.entries) {
          for (final group in [owner, member]) {
            final rows = await group.messagesOf(
              entry.key,
              channelId: entry.value,
            );
            if (rows.length < expected[entry.key]!.length) return false;
            expect(
              rows.map((m) => (m.ref, m.body)),
              unorderedEquals(expected[entry.key]!),
            );
          }
        }
        return await drained();
      }

      String queuedKind(Uint8List wire) {
        final envelope = WireEnvelope.decode(wire);
        if (envelope.kind != WireKind.groupEntry) return envelope.kind.name;
        final data = jsonDecode(envelope.body);
        if (data is Map && data['sreq'] == 1) {
          return data.containsKey('rack') ? 'receipt' : 'sync';
        }
        return 'snapshot';
      }

      Future<void> waitForRecovery(
        String stage,
        Future<bool> Function() condition,
      ) async {
        if (mailbox == null) return waitFor(stage, condition);
        var next = clock.elapsed + const Duration(seconds: 15);
        await waitFor(stage, () async {
          final ready = await condition();
          if (ready || clock.elapsed >= next) {
            final pending = [
              for (final store in [left.store, right.store])
                [
                  for (final row in await store.pendingOutboxFrames())
                    queuedKind(row.wire),
                ],
            ];
            mark(
              'Nostr pending=$pending accepted=${mailbox.acceptedByLabel.values.toList()} '
              'unanswered reads=${mailbox.unansweredReads} writes=${mailbox.unansweredWrites}',
            );
            next = clock.elapsed + const Duration(seconds: 15);
          }
          return ready;
        });
      }

      await waitForRecovery('histories match and queues empty', converged);
      if (mailbox != null) {
        for (final client in [a.client, b.client]) {
          expect((await client.peers()).where((p) => p.isActive), isEmpty);
        }
        expect(
          mailbox.refusedByLabel.keys.every(
            mailbox.acceptedByLabel.containsKey,
          ),
          isTrue,
        );
        expect(
          mailbox.accepted.values.expand((events) => events).toSet().length,
          greaterThanOrEqualTo(4),
        );
      }

      Future<void> postBoth(GroupService writer, String stage) async {
        for (final entry in streams.entries) {
          final body = '$stage ${entry.key.hex}';
          expect(
            await writer.postMessage(entry.key, body, channelId: entry.value),
            isTrue,
          );
          final post = (await writer.messagesOf(
            entry.key,
            channelId: entry.value,
          )).singleWhere((m) => m.body == body);
          expect(post.author, writer.selfId);
          expect(expected[entry.key]!.add((post.ref, body)), isTrue);
        }
      }

      Future<void> verifyMailboxOnly(Map<String, int> before) async {
        for (final client in [a.client, b.client]) {
          expect((await client.peers()).where((p) => p.isActive), isEmpty);
        }
        // Both directions must carry new events: the saved update and
        // the acknowledgement. Earlier accepted events do not count.
        expect(before, hasLength(2));
        for (final entry in before.entries) {
          expect(mailbox!.acceptedByLabel[entry.key], greaterThan(entry.value));
        }
      }

      if (mailbox != null) {
        final deposits = Map.of(mailbox.acceptedByLabel);
        gate.resume();
        await reconnect();
        await postBoth(member, 'direct return');
        await waitFor('direct posts after Nostr recovery', converged);
        expect(mailbox.acceptedByLabel, deposits);
        if (env['XV_YGG_LONG_OUTAGE'] == '1') {
          // Keep the processes, system interfaces and saved endpoint alive.
          // Only the path fails. No explicit join or session-up callback.
          final refused = gate.refused;
          gate.cut();
          await waitFor('both system sessions retired', () async {
            for (final client in [a.client, b.client]) {
              if ((await client.peers()).any((p) => p.isActive)) return false;
            }
            return true;
          });
          final outage = Stopwatch()..start();
          for (final second in [0, 85]) {
            final wait = Duration(seconds: second) - outage.elapsed;
            if (wait > Duration.zero) await Future<void>.delayed(wait);
            final before = Map.of(mailbox.acceptedByLabel);
            await postBoth(owner, 'outage $second owner');
            await postBoth(member, 'outage $second member');
            await waitForRecovery('Nostr after ${second}s of path loss', converged);
            await verifyMailboxOnly(before);
          }
          expect(gate.refused, greaterThan(refused));
          final beforeReturn = Map.of(mailbox.acceptedByLabel);
          final bytes = gate.forwardedBytes;
          mark('reopening system path');
          gate.resume();
          await waitFor(
            'system path readmitted automatically',
            () async =>
                gate.forwardedBytes > bytes &&
                (await a.client.peerPnetStatus(bob.bytes)).admitted &&
                (await b.client.peerPnetStatus(alice.bytes)).admitted,
          );
          await postBoth(owner, 'automatic return');
          await waitFor('automatic return receipts', converged);
          expect(mailbox.acceptedByLabel, beforeReturn);
        }
        mailbox.online = false;
      }

      Future<void> replayAfterLostReceipt({
        bool throughMail = false,
        bool fromVolunteer = false,
      }) async {
        if (relay != null) {
          await verifyRelay(volunteer: fromVolunteer);
        } else {
          expect((await a.client.peerPnetStatus(bob.bytes)).admitted, isTrue);
          expect((await b.client.peerPnetStatus(alice.bytes)).admitted, isTrue);
        }
        final link = fromVolunteer
            ? temporaryPaths.last
            : relay == null
            ? gate
            : relayPaths.last;
        final route = fromVolunteer
            ? 'volunteer'
            : relay == null
            ? 'direct'
            : 'relay';
        // Cut the receiver's sole link after the real group handler has
        // committed the post, before ingestGroupFrame can send its ACK.
        final body = throughMail
            ? 'direct channel post before Nostr replay'
            : 'channel post before $route loss';
        final ingest = right.service.onGroupEntry!;
        String? committed;
        right.service.onGroupEntry = (peer, json) async {
          final applied = await ingest(peer, json);
          if (applied &&
              committed == null &&
              peer == alice &&
              (await member.messagesOf(
                room.space,
                channelId: room.channel,
              )).any((m) => m.body == body)) {
            link.cut();
            committed = json;
          }
          return applied;
        };
        expect(
          await owner.postMessage(room.space, body, channelId: room.channel),
          isTrue,
        );
        await waitFor(
          'post saved before $route ACK',
          () async => committed != null,
        );
        final sent = (await owner.messagesOf(
          room.space,
          channelId: room.channel,
        )).singleWhere((m) => m.body == body);
        expect(expected[room.space]!.add((sent.ref, sent.body)), isTrue);
        Future<Map<String, Uint8List>> pending() async => {
          for (final row in await left.store.pendingOutboxFrames())
            if (row.peerHex == bob.hex &&
                row.frameId.startsWith('grp:${room.space.hex}:'))
              row.frameId: Uint8List.fromList(row.wire),
        };
        final original = await pending();
        expect(original, isNotEmpty);
        final copy = original.entries.singleWhere(
          (entry) => WireEnvelope.decode(entry.value).body == committed,
        );
        expect(WireEnvelope.decode(copy.value).frameId, copy.key);
        if (fromVolunteer) {
          for (final path in temporaryPaths) {
            path.cut();
          }
          await temporary!.$1.stop();
        } else {
          await relay?.stop();
        }
        await waitFor(
          '$route gone',
          () async =>
              !(await a.client.peers()).any((p) => p.isActive) &&
              !(await b.client.peers()).any((p) => p.isActive),
        );
        if (fromVolunteer) {
          // The receiving process can re-ACK a committed frame from RAM.
          // Keep both nodes running and restore only the pre-registered
          // regular paths. No fresh invitation, flush or session callback.
          final refused = [for (final path in relayPaths) path.refused];
          // Outlast the generated client's one-minute reconnect cap.
          final until = clock.elapsed + const Duration(seconds: 75);
          while (clock.elapsed < until) {
            expect(await pending(), equals(original));
            for (final client in [a.client, b.client]) {
              expect((await client.peers()).where((p) => p.isActive), isEmpty);
            }
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          expect(await pending(), equals(original));
          for (final (index, path) in relayPaths.indexed) {
            expect(path.refused, greaterThan(refused[index]));
            expect(path.forwardedBytes, 0);
          }
          mark('regular paths open after prolonged outage');
          for (final path in relayPaths) {
            path.resume();
          }
          await verifyRelay();
          mark('regular relay reconnected automatically');
          await waitFor('regular relay drained volunteer replay', converged);
          await verifyRelay();
          right.service.onGroupEntry = ingest;
          return;
        }
        await close();
        await reopen();
        expect(await pending(), equals(original));
        final stored = (await member.messagesOf(
          room.space,
          channelId: room.channel,
        )).singleWhere((m) => m.body == body);
        expect(stored.ref, sent.ref);
        final replay = right.service.onGroupEntry!;
        var receivedAgain = false;
        right.service.onGroupEntry = (peer, json) async {
          final applied = await replay(peer, json);
          if (peer == alice && json == committed && applied) {
            receivedAgain = true;
          }
          return applied;
        };
        if (throughMail) {
          final before = Map.of(mailbox!.acceptedByLabel);
          mailbox.online = true;
          await openMail();
          await waitForRecovery(
            'committed direct post replayed via Nostr',
            () async => receivedAgain,
          );
          await waitForRecovery('Nostr receipt and no duplicate', converged);
          await verifyMailboxOnly(before);
          mailbox.online = false;
        } else {
          gate.resume();
          await reconnect();
          await waitFor(
            'same post replayed via Yggdrasil',
            () async => receivedAgain,
          );
          await waitFor('no duplicates on direct return', converged);
        }
      }

      if (temporary != null) {
        await replayAfterLostReceipt(fromVolunteer: true);
      }
      await replayAfterLostReceipt();
      if (mailbox != null) {
        await replayAfterLostReceipt(throughMail: true);
      }
      await close();
      await reopen();
      expect(await converged(), isTrue);
      mark('verified offline after recovery restart');
      // Revoke while disconnected. Only the decision may reach the former
      // member on the next session, including after both processes exit.
      for (final entry in streams.entries) {
        expect(
          await owner.addControlOp(
            entry.key,
            ControlOp.removeMember,
            target: bob,
          ),
          isTrue,
        );
        expect(
          await owner.postMessage(
            entry.key,
            'after removal',
            channelId: entry.value,
          ),
          isTrue,
        );
        expect((await member.stateOf(entry.key))!.isMember(bob), isTrue);
      }

      Future<bool> noticesQueued() => hasBoth(left.store, bob);

      await waitFor('removals queued', noticesQueued);
      await close();
      await reopen();
      expect(await noticesQueued(), isTrue);
      final beforeRemoval = mailbox == null
          ? null
          : Map.of(mailbox.acceptedByLabel);
      if (mailbox == null) {
        await reconnect();
      } else {
        mailbox.online = true;
        await openMail();
      }

      final removed = <NodeId>{};
      Future<bool> revoked() async {
        var complete = true;
        for (final id in streams.keys) {
          if ((await member.stateOf(id))?.isMember(bob) != false) {
            complete = false;
          } else if (removed.add(id)) {
            mark(
              id == gid
                  ? 'group removal received'
                  : 'community removal received',
            );
          }
        }
        return complete && await drained();
      }

      await waitForRecovery('both removals applied and acknowledged', revoked);
      if (mailbox != null) {
        await verifyMailboxOnly(beforeRemoval!);
        mailbox.online = false;
        mark('removals and receipts via Nostr alone');
      }
      await close();
      await reopen();
      expect(await revoked(), isTrue);
      for (final entry in streams.entries) {
        final id = entry.key, channel = entry.value;
        expect(
          (await owner.messagesOf(id, channelId: channel)).map((m) => m.body),
          contains('after removal'),
        );
        expect(
          (await member.messagesOf(id, channelId: channel)).map((m) => m.body),
          isNot(contains('after removal')),
        );
        expect(
          await member.postMessage(id, 'revoked reply', channelId: channel),
          isFalse,
        );
      }
      expect(await drained(), isTrue);
      mark('removals persisted and posting denied');
      await close();
    };
  }

  test(
    'partitioned group and channel converge after both Yggdrasil peers restart',
    partitionCase(viaRelay: false),
    skip: dylib == null || hv == null,
    timeout: Timeout(Duration(minutes: sustainCalls ? 6 : 3)),
  );
  test(
    'group recovery through Nostr after both Yggdrasil peers restart',
    partitionCase(viaRelay: false, viaNostr: true),
    skip:
        dylib == null ||
        hv == null ||
        Platform.environment['XVEIL_NOSTR_STAND_PORT'] == null,
    timeout: Timeout(
      Duration(minutes: Platform.environment['XV_YGG_LONG_OUTAGE'] == '1' ? 10 : 5),
    ),
  );
  test(
    'group recovery through a returning Veil relay after Yggdrasil loss',
    partitionCase(viaRelay: true),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'group recovery through a volunteer then regular relay and Yggdrasil',
    partitionCase(viaRelay: true, volunteerFirst: true),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'group attachment resumes through a returning Veil relay after Yggdrasil loss',
    partitionCase(viaRelay: true, attachmentRelay: _AttachmentRelay.regular),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  test(
    'group attachment resumes through a volunteer relay after Yggdrasil loss',
    partitionCase(viaRelay: true, attachmentRelay: _AttachmentRelay.volunteer),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'group attachment switches to relays when only the sender withdraws P2P',
    partitionCase(viaRelay: true, attachmentRelay: _AttachmentRelay.withdraw),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'group attachment switches to relays when only the receiver withdraws P2P',
    partitionCase(
      viaRelay: true,
      attachmentRelay: _AttachmentRelay.withdrawReceiver,
    ),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'group attachment resumes through two Veil relays after Yggdrasil loss',
    partitionCase(viaRelay: true, attachmentRelay: _AttachmentRelay.pair),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'group attachment resumes through two relays and returns to Yggdrasil',
    partitionCase(viaRelay: true, attachmentRelay: _AttachmentRelay.roundTrip),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'device history survives both profile restarts over system Yggdrasil',
    () => exerciseSystemDeviceHistory(
      verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!)),
    ),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  Future<void> Function() cloudCase(_CloudCase scenario) {
    return () async {
      final viaNostr = scenario == _CloudCase.nostr;
      final restartReceiver = scenario == _CloudCase.restartReceiver;
      final interrupt = restartReceiver || scenario == _CloudCase.interrupted;
      final concurrentEdits = scenario == _CloudCase.concurrentEdits;
      final env = Platform.environment;
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final stand = IsolatedChatStand(lib, [
        env['XV_YGG_A'] ?? '201::1',
        env['XV_YGG_B'] ?? '201::2',
      ]);
      final clock = Stopwatch()..start();
      void mark(String stage) => stdout.writeln(
        'Cloud stand $stage at ${clock.elapsedMilliseconds} ms',
      );
      Future<void> waitFor(String stage, Future<bool> Function() ready) async {
        final deadline = clock.elapsed + Duration(seconds: viaNostr ? 100 : 25);
        while (clock.elapsed < deadline) {
          if (await ready()) {
            mark(stage);
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        fail(stage);
      }

      final a = await stand.start(0);
      final b = await stand.start(
        1,
        listenPort: int.tryParse(env['XV_YGG_PORT'] ?? '') ?? 0,
      );
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      expect(await a.client.peers(), isEmpty);
      expect(await b.client.peers(), isEmpty);
      // Attach the app's inbound stream listener, but deny contact P2P.
      // Only verified device membership may open a direct content stream.
      final left = await stand.chatWithId(
        a.client,
        a.path,
        bob,
        p2pStreamAllowed: (_) async => false,
      );
      final right = await stand.chatWithId(
        b.client,
        b.path,
        alice,
        p2pStreamAllowed: (_) async => false,
      );
      final primary = await stand.groups(
        0,
        alice,
        a.client,
        left.store,
        left.service,
      );
      final secondary = await stand.groups(
        1,
        bob,
        b.client,
        right.store,
        right.service,
      );
      final destination = int.tryParse(env['XV_YGG_BRIDGE'] ?? '') ?? b.port;
      final gate = interrupt ? await StandGate.open(destination) : null;
      final partition = concurrentEdits
          ? await StandGate.open(destination)
          : null;
      final port = gate?.port ?? partition?.port ?? destination;
      final invite = BootstrapInvite(
        publicKey: b.invite.publicKey,
        nonce: b.invite.nonce,
        algo: b.invite.algo,
        transport: 'tcp://[::1]:$port',
      );
      await a.client.joinP2PEndpoint(invite.toUri());
      await waitFor(
        'connected',
        () async =>
            (await a.client.peerPnetStatus(bob.bytes)).admitted &&
            (await b.client.peerPnetStatus(alice.bytes)).admitted,
      );
      final phrase = veil.generateMasterPhrase();
      final encrypted = veil.createHybrid512SovereignBundle(phrase);
      await left.store.storeFile(
        GroupService.kSovereignBundleSetting,
        encrypted,
      );
      final signer = NativeSovereignGroupSigner.openBundle(encrypted, phrase);
      try {
        expect(await primary.linkDevice(bob, sovereign: signer), isTrue);
      } finally {
        signer.close();
      }
      final gid = NodeId.fromHex((await primary.deviceGroupIdHex())!);
      await waitFor(
        'device snapshot',
        () async => await secondary.load(gid) != null,
      );
      expect(await secondary.deviceGroupIdHex(), isNull);
      expect(await secondary.adoptDeviceGroup(gid), isTrue);
      expect(await secondary.localSovereignBundle(), encrypted);
      expect(await primary.isMyDeviceOrMaster(bob), isTrue);
      expect(await secondary.isMyDeviceOrMaster(alice), isTrue);
      final first = await openStandCloud(primary, left.service, left.store);
      final second = await openStandCloud(secondary, right.service, right.store);
      if (gate != null) {
        const size = 6 * 1024 * 1024 + 17;
        final bytes = Uint8List.fromList(
          List.generate(size, (i) => (i * 31 + (i >> 16)) & 255),
        );
        final item = await first.importContent(
          name: 'interrupted.bin',
          size: size,
          readRange: (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
        );
        final cid = item.contentId!;
        await waitFor(
          'file metadata',
          () async => (await second.listItems()).any((i) => i.contentId == cid),
        );
        final remote = (await second.listItems()).single;
        final cut = Completer<void>();
        final sub = right.service.contentProgress.listen((event) {
          if (event.contentId != cid ||
              event.done < 2 * 1024 * 1024 ||
              cut.isCompleted) {
            return;
          }
          gate.cut();
          mark('cut at ${event.done}/${event.total}');
          cut.complete();
        });
        addTearDown(sub.cancel);
        if (restartReceiver) {
          await second.setItemSelectedForReplication(item.id, selected: true);
          await second.setReplicationMode(CloudReplicationMode.selected);
        }
        final download = restartReceiver ? null : second.ensureLocal(remote);
        await cut.future.timeout(const Duration(seconds: 30));
        await waitFor(
          'direct route lost',
          () async =>
              !(await b.client.peerPnetStatus(alice.bytes)).admitted &&
              !(await a.client.peerPnetStatus(bob.bytes)).admitted,
        );
        expect(await right.store.hasFile(cid), isFalse);
        const piece = 256 * 1024;
        final prefix = await right.store.readFileRange(cid, 0, piece);
        expect(prefix, isNotNull);
        expect(prefix, Uint8List.sublistView(bytes, 0, piece));
        mark('verified partial file');
        var receiver = b;
        var chat = right;
        var replica = second;
        if (restartReceiver) {
          await sub.cancel();
          await second.close();
          await stand.closeGroups(right.service, secondary);
          await right.close();
          await b.stop();
          receiver = await stand.start(1, listenPort: b.port);
          chat = await stand.chatWithId(
            receiver.client,
            b.path,
            null,
            reopen: true,
            p2pStreamAllowed: (_) async => false,
          );
          final group = await stand.groups(
            1,
            bob,
            receiver.client,
            chat.store,
            chat.service,
          );
          expect(await group.deviceGroupIdHex(), gid.hex);
          expect(await chat.store.hasFile(cid), isFalse);
          expect(await chat.store.readFileRange(cid, 0, piece), prefix);
          replica = await openStandCloud(group, chat.service, chat.store);
          expect(replica.profile.wants(remote), isTrue);
          mark('partial file reopened');
        }
        final before = gate.forwardedBytes;
        gate.resume();
        await a.client.joinP2PEndpoint(invite.toUri());
        await waitFor(
          'direct session restored',
          () async =>
              (await a.client.peerPnetStatus(bob.bytes)).admitted &&
              (await receiver.client.peerPnetStatus(alice.bytes)).admitted,
        );
        left.service.onDirectSessionUp(bob);
        chat.service.onDirectSessionUp(alice);
        if (download != null) {
          expect(await download.timeout(const Duration(seconds: 55)), isTrue);
        } else {
          await waitFor(
            'selected file replicated automatically',
            () => chat.store.hasFile(cid),
          );
        }
        expect(await replica.verifyItem(remote), isTrue);
        expect((await replica.listItems()).single.id, item.id);
        expect(await chat.store.loadMessages(alice.hex), isEmpty);
        final resumed = gate.forwardedBytes - before;
        expect(resumed, greaterThan(0));
        expect(
          resumed,
          lessThan(size),
          reason: 'the full file crossed the restored route again',
        );
        mark(
          'file verified after interruption, $resumed bytes on restored link',
        );
        return;
      }
      Future<CloudItem> verify(
        CloudService target,
        CloudItem note,
        String body,
      ) async {
        await waitFor(
          'index revision ${note.revision}',
          () async => (await target.listItems()).any(
            (item) => item.id == note.id && item.contentId == note.contentId,
          ),
        );
        final row = (await target.listItems()).single;
        expect(row.revision, note.revision);
        expect(
          await target.loadTextNote(row).timeout(const Duration(seconds: 25)),
          body,
        );
        mark('body revision ${note.revision}');
        return row;
      }

      final note = await first.saveTextNote(title: 'Personal', body: 'first');
      final received = await verify(second, note, 'first');
      final edited = await second.saveTextNote(
        itemId: received.id,
        title: received.name,
        body: 'second',
        expectedRevision: received.revision,
        expectedContentId: received.contentId,
      );
      final current = await verify(first, edited, 'second');
      Future<bool> drained(HiddenVolumeStorage store, NodeId peer) async =>
          !(await store.pendingOutboxFrames()).any(
            (row) => row.peerHex == peer.hex,
          );
      await waitFor(
        'initial queues empty',
        () => deviceQueuesEmpty(left.store, right.store),
      );

      final relay = viaNostr
          ? await AndroidNostrStand.start(
              InternetAddress.loopbackIPv4,
              loopbackPort: int.parse(env['XVEIL_NOSTR_STAND_PORT']!),
            )
          : null;
      if (relay != null) {
        final events = NostrMailEvents.load(library: lib)!;
        final settings = (
          code: NostrChatCode.create(alice, bob),
          urls: relay.localUrl.toString(),
          alongsideRelays: false,
          groups: true,
          endpoints: false,
        );
        final ca = NostrChats(
          alice,
          left.store,
          a.client,
          left.service,
          events,
          a.handle,
        );
        final cb = NostrChats(
          bob,
          right.store,
          b.client,
          right.service,
          events,
          b.handle,
        );
        addTearDown(ca.close);
        addTearDown(cb.close);
        expect(await ca.save(bob, settings), isTrue);
        expect(await cb.save(alice, settings), isTrue);
        expect(ca.hasCheckpoint(bob) && cb.hasCheckpoint(alice), isTrue);
        ca.close();
        cb.close();
      }
      CloudItem? otherEdit;
      if (partition != null) {
        partition.cut();
        await waitFor(
          'devices partitioned',
          () async =>
              !(await a.client.peerPnetStatus(bob.bytes)).admitted &&
              !(await b.client.peerPnetStatus(alice.bytes)).admitted,
        );
        otherEdit = await second.saveTextNote(
          itemId: edited.id,
          title: edited.name,
          body: 'sibling branch',
          expectedRevision: edited.revision,
          expectedContentId: edited.contentId,
        );
        await waitFor(
          'sibling queued',
          () async => !await drained(right.store, alice),
        );
      }
      await second.close();
      await stand.closeGroups(right.service, secondary);
      await right.close();
      await b.stop();
      await waitFor(
        'sibling offline',
        () async => !(await a.client.peerPnetStatus(bob.bytes)).admitted,
      );
      // Cross two 256 KiB boundaries with a short final piece.
      final offlineBody = '0123456789abcdef' * 32768 + 'offline edit tail';
      final offline = await first.saveTextNote(
        itemId: current.id,
        title: current.name,
        body: offlineBody,
        expectedRevision: current.revision,
        expectedContentId: current.contentId,
      );
      await waitFor(
        'offline queue',
        () async => !await drained(left.store, bob),
      );
      await first.close();
      await stand.closeGroups(left.service, primary);
      await left.close();
      await a.stop();

      final source = await stand.start(0);
      final target = await stand.start(1, listenPort: b.port);
      expect(source.invite.nodeId, alice);
      expect(target.invite.nodeId, bob);
      final sender = await stand.chatWithId(
        source.client,
        a.path,
        null,
        reopen: true,
        p2pStreamAllowed: (_) async => false,
      );
      final recipient = await stand.chatWithId(
        target.client,
        b.path,
        null,
        reopen: true,
        p2pStreamAllowed: (_) async => false,
      );
      expect(await drained(sender.store, bob), isFalse);
      final master = await stand.groups(
        0,
        alice,
        source.client,
        sender.store,
        sender.service,
      );
      final sibling = await stand.groups(
        1,
        bob,
        target.client,
        recipient.store,
        recipient.service,
      );
      expect(await master.deviceGroupIdHex(), gid.hex);
      expect(await sibling.deviceGroupIdHex(), gid.hex);
      final origin = await openStandCloud(master, sender.service, sender.store);
      final replica = await openStandCloud(sibling, recipient.service, recipient.store);
      expect((await origin.listItems()).single.contentId, offline.contentId);
      expect(
        (await replica.listItems()).single.contentId,
        (otherEdit ?? edited).contentId,
      );
      if (otherEdit != null) {
        expect(await drained(recipient.store, alice), isFalse);
        expect(otherEdit.revision, offline.revision);
        expect(otherEdit.contentId, isNot(offline.contentId));
      }
      if (relay != null) {
        final events = NostrMailEvents.load(library: lib)!;
        final ca = NostrChats(
          alice,
          sender.store,
          source.client,
          sender.service,
          events,
          source.handle,
        );
        final cb = NostrChats(
          bob,
          recipient.store,
          target.client,
          recipient.service,
          events,
          target.handle,
        );
        addTearDown(ca.close);
        addTearDown(cb.close);
        expect(await ca.ready && await cb.ready, isTrue);
        expect(ca.settings(bob)?.groups, isTrue);
        expect(cb.settings(alice)?.groups, isTrue);
        expect(await source.client.peers(), isEmpty);
        expect(await target.client.peers(), isEmpty);
        relay.online = true;
        await waitFor(
          'first Nostr publication',
          () async => relay.accepted.isNotEmpty,
        );
        await waitFor(
          'Nostr revision',
          () async =>
              (await replica.listItems()).single.contentId == offline.contentId,
        );
        // Applying a snapshot may queue a reciprocal update just after
        // the first receipt. Keep Veil disconnected until both outboxes
        // and the relay have stayed quiet across multiple observations.
        int? lastCount;
        Duration? quietSince;
        await waitFor('Nostr receipts settled', () async {
          final empty = await deviceQueuesEmpty(sender.store, recipient.store);
          final count = relay.accepted.values.expand((ids) => ids).length;
          if (!empty || count != lastCount) quietSince = null;
          lastCount = count;
          if (!empty || count < 2) return false;
          quietSince ??= clock.elapsed;
          return clock.elapsed - quietSince! >= const Duration(seconds: 2);
        });
        final metadata = (await replica.listItems()).single;
        expect(metadata.id, offline.id);
        expect(metadata.revision, offline.revision);
        expect(replica.noteHeads(metadata), hasLength(1));
        expect(await recipient.store.hasFile(offline.contentId!), isFalse);
        expect(await source.client.peers(), isEmpty);
        expect(await target.client.peers(), isEmpty);
        expect(
          relay.accepted.values.expand((ids) => ids).length,
          greaterThanOrEqualTo(2),
        );
        relay.online = false;
        ca.close();
        cb.close();
        mark('metadata only before Yggdrasil');
      }
      partition?.resume();
      await source.client.joinP2PEndpoint(invite.toUri());
      await waitFor(
        'reconnected after cold start',
        () async =>
            (await source.client.peerPnetStatus(bob.bytes)).admitted &&
            (await target.client.peerPnetStatus(alice.bytes)).admitted,
      );
      sender.service.onDirectSessionUp(bob);
      recipient.service.onDirectSessionUp(alice);
      // Mirror the sibling recovery hook in p2p_endpoint_service.dart.
      await Future.wait([
        master.pullFromMyDevices(),
        sibling.pullFromMyDevices(),
      ]);
      if (otherEdit != null) {
        final branches = {
          offline.contentId!: offlineBody,
          otherEdit.contentId!: 'sibling branch',
        };
        for (final service in [origin, replica]) {
          await waitFor(
            'two concurrent versions',
            () async =>
                service.noteHeads((await service.listItems()).single).length ==
                2,
          );
          final heads = service.noteHeads((await service.listItems()).single);
          expect(heads.map((h) => h.contentId), unorderedEquals(branches.keys));
          for (final head in heads) {
            expect(
              await service
                  .loadTextNote(head)
                  .timeout(const Duration(seconds: 25)),
              branches[head.contentId],
            );
          }
          mark('both versions readable');
        }
        final base = (await replica.listItems()).single;
        const mergedBody = 'combined offline edits';
        final merged = await replica.saveTextNote(
          itemId: base.id,
          title: base.name,
          body: mergedBody,
          expectedRevision: base.revision,
          expectedContentId: base.contentId,
          mergeParentContentIds: branches.keys,
        );
        expect(merged.revision, offline.revision + 1);
        await verify(origin, merged, mergedBody);
        await Future.wait([
          master.pullFromMyDevices(),
          sibling.pullFromMyDevices(),
        ]);
        // Body verification posts a replica claim asynchronously. A single
        // empty snapshot can fall between that write and a reciprocal pull.
        Duration? settled;
        await waitFor('merged replicas and receipts settled', () async {
          if (origin.replicaCount(merged) != 2 ||
              replica.replicaCount(merged) != 2 ||
              !await deviceQueuesEmpty(sender.store, recipient.store)) {
            settled = null;
            return false;
          }
          settled ??= clock.elapsed;
          return clock.elapsed - settled! >= const Duration(seconds: 2);
        });
        for (final service in [origin, replica]) {
          final item = (await service.listItems()).single;
          expect(service.noteHeads(item).single.contentId, merged.contentId);
          expect(await service.loadTextNote(item), mergedBody);
        }
        expect(await sender.store.loadMessages(bob.hex), isEmpty);
        expect(await recipient.store.loadMessages(alice.hex), isEmpty);
        mark('both devices converged');
        // Verify persistence without allowing a peer to repair the index
        // or supply the merged body during the second cold start.
        partition!.cut();
        await origin.close();
        await replica.close();
        await stand.closeGroups(sender.service, master);
        await stand.closeGroups(recipient.service, sibling);
        await sender.close();
        await recipient.close();
        await source.stop();
        await target.stop();
        for (final (index, id, path, peer) in [
          (0, alice, a.path, bob),
          (1, bob, b.path, alice),
        ]) {
          final node = await stand.start(index);
          expect(node.invite.nodeId, id);
          final chat = await stand.chatWithId(
            node.client,
            path,
            null,
            reopen: true,
            p2pStreamAllowed: (_) async => false,
          );
          final devices = await stand.groups(
            index,
            id,
            node.client,
            chat.store,
            chat.service,
          );
          expect(await devices.deviceGroupIdHex(), gid.hex);
          expect(await chat.store.pendingOutboxFrames(), isEmpty);
          final local = await openStandCloud(devices, chat.service, chat.store);
          final row = (await local.listItems()).single;
          expect(row.id, merged.id);
          expect(row.revision, merged.revision);
          expect(local.noteHeads(row).single.contentId, merged.contentId);
          expect(await chat.store.hasFile(merged.contentId!), isTrue);
          expect(await local.loadTextNote(row), mergedBody);
          expect(
            (await node.client.peerPnetStatus(peer.bytes)).admitted,
            isFalse,
          );
          expect(local.replicaCount(row), 2);
          expect(await chat.store.pendingOutboxFrames(), isEmpty);
          await local.close();
          await stand.closeGroups(chat.service, devices);
          await chat.close();
          await node.stop();
          mark('merged note readable offline on device $index');
        }
        return;
      }
      final result = await verify(replica, offline, offlineBody);
      await waitFor(
        'queues empty after recovery',
        () => deviceQueuesEmpty(sender.store, recipient.store),
      );
      expect(replica.noteHeads(result), hasLength(1));
      expect((await origin.listItems()).single.contentId, result.contentId);
      expect(await sender.store.loadMessages(bob.hex), isEmpty);
      expect(await recipient.store.loadMessages(alice.hex), isEmpty);

      // As in the app, retire outstanding frames on a signed removal.
      master.onMemberRevoked = (peer) async {
        await sender.service.dropPendingFramesFor(peer);
      };
      final authority = NativeSovereignGroupSigner.openBundle(
        encrypted,
        phrase,
      );
      try {
        expect(await master.revokeDevice(bob, sovereign: authority), isTrue);
      } finally {
        authority.close();
      }
      expect(await master.isMyDeviceOrMaster(bob), isFalse);
      expect(await master.addressableOwnDevices(), isNot(contains(bob)));
      final privateEdit = await origin.saveTextNote(
        itemId: offline.id,
        title: offline.name,
        body: 'after removal',
        expectedRevision: offline.revision,
        expectedContentId: offline.contentId,
      );
      expect(await origin.loadTextNote(privateEdit), 'after removal');
      await master.pullFromMyDevices();
      // Even knowing the new content ID out of band, the removed sibling
      // must not obtain a new grant. Observe the holder's local decision.
      final decision = Completer<bool>();
      sender.service.onGroupContentRequest = (peer, json) async {
        final accepted = await master.handleContentRequest(json);
        if (peer == bob &&
            json.contains(privateEdit.contentId!) &&
            !decision.isCompleted) {
          decision.complete(accepted);
        }
      };
      expect(
        await sibling.requestGroupContent(gid, privateEdit.contentId!, alice),
        isTrue,
      );
      expect(
        await decision.future.timeout(const Duration(seconds: 15)),
        isFalse,
      );
      expect(await drained(sender.store, bob), isTrue);
      expect((await replica.listItems()).single.contentId, offline.contentId);
      expect(await recipient.store.hasFile(privateEdit.contentId!), isFalse);
      mark('revoked device excluded');
    };
  }

  test(
    'cloud metadata via Nostr and body via Yggdrasil after cold restart',
    cloudCase(_CloudCase.nostr),
    skip:
        dylib == null ||
        hv == null ||
        Platform.environment['XVEIL_NOSTR_STAND_PORT'] == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  test(
    'personal cloud sync via Yggdrasil without Veil relays',
    cloudCase(_CloudCase.offlineEdit),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'concurrent cloud edits across a Yggdrasil partition and cold restart',
    cloudCase(_CloudCase.concurrentEdits),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'interrupted cloud file transfer via Yggdrasil without Veil relays',
    cloudCase(_CloudCase.interrupted),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'interrupted cloud file with recipient restart via Yggdrasil without Veil relays',
    cloudCase(_CloudCase.restartReceiver),
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  Future<void> Function() triangle(_Triangle scenario) {
    return () async {
      final directory = scenario == _Triangle.directory;
      final attachment = scenario == _Triangle.attachment;
      final env = Platform.environment;
      final role = env['XV_YGG_ROLE']!;
      final dir = env['XV_YGG_TRIANGLE']!;
      const keys = ['A', 'B', 'C'];
      final index = keys.indexOf(role);
      final clock = Stopwatch()..start();
      Future<void> waitFor(String stage, Future<bool> Function() done) async {
        final deadline = clock.elapsed + const Duration(seconds: 35);
        while (clock.elapsed < deadline) {
          if (await done()) {
            stdout.writeln(
              'Triangle $role $stage at ${clock.elapsedMilliseconds} ms',
            );
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('$role timed out at $stage');
      }

      // Only public invites, group ID, control log length and barriers pass
      // through this private directory. Relay return uses its own loopback gate.
      File marker(String stage, String who) => File('$dir/$stage-$who');
      Future<void> publish(String stage, [String value = '']) async {
        final temp = await marker('$stage.tmp', role).writeAsString(value);
        await temp.rename(marker(stage, role).path);
      }

      Future<void> barrier(String stage, [String value = '']) async {
        await publish(stage, value);
        await waitFor(
          stage,
          () async => keys.every((key) => marker(stage, key).existsSync()),
        );
      }

      final stand = IsolatedChatStand(
        verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!)),
        [for (final key in keys) env['XV_YGG_$key']!],
      );
      var node = await stand.start(
        index,
        listenPort: int.parse(env['XV_YGG_PORT_$role']!),
      );
      expect(await node.client.peers(), isEmpty);
      await barrier('invite', node.invite.toUri());
      final invites = [
        for (final key in keys)
          BootstrapInvite.parse(await marker('invite', key).readAsString()),
      ];
      final ids = invites.map((inv) => inv.nodeId).toList();
      expect(ids.toSet(), hasLength(3));
      final peers = ids.toSet()..remove(ids[index]);
      final mode = env['XV_YGG_ATTACHMENT_MODE'];
      final legacy = mode == '--attachment-legacy-revoke' ||
          mode == '--attachment-legacy-restart';
      var chat = await stand.chatWithId(
        node.client,
        node.path,
        null,
        legacyReplica: legacy && index == 1,
        p2pStreamAllowed: attachment
            ? (peer) async => peers.contains(peer)
            : null,
      );
      for (final peer in peers) {
        await chat.store.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
      }
      var group = await stand.groups(
        index,
        ids[index],
        node.client,
        chat.store,
        chat.service,
        discovery: directory,
      );
      final next = (index + 1) % 3;
      final invite = invites[next];
      final port = int.parse(env['XV_YGG_BRIDGE_${keys[next]}']!);
      final outage = env['XV_YGG_ROOM_OUTAGE'] == '1';
      // B dials C and C dials A. Leave the A–B link untouched.
      final gate = attachment || (outage && index != 0)
          ? await StandGate.open(port)
          : null;
      Future<void> connectNext() => node.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: invite.publicKey,
          nonce: invite.nonce,
          algo: invite.algo,
          transport: 'tcp://[::1]:${gate?.port ?? port}',
        ).toUri(),
      );
      await connectNext();
      await waitFor('both peers admitted', () async {
        for (final peer in peers) {
          if (!(await node.client.peerPnetStatus(peer.bytes)).admitted) {
            return false;
          }
        }
        return true;
      });
      if (directory) {
        const name = 'YggGarden';
        const timeout = Duration(seconds: 3);
        await barrier('ready');
        if (index == 0) {
          final space = await group.createSpace(
            name,
            visibility: SpaceVisibility.public,
            discoverable: true,
          );
          final unlisted = await group.createSpace(
            'YggHidden',
            visibility: SpaceVisibility.public,
          );
          expect(
            await group.buildSpacePublicDiscoveryPublication(unlisted),
            isNull,
          );
          final result = await group.publishPublicSpaceDiscovery();
          expect(result.complete, isTrue);
          expect(result.spacesPublished, 1);
          await publish('exact', space.hex);
        }
        await barrier('published');
        if (index == 1) {
          final id = NodeId.fromHex(await marker('exact', 'A').readAsString());
          await waitFor('exact lookup', () async {
            final item = await group.resolvePublicSpaceDiscovery(
              id,
              timeout: timeout,
            );
            if (item == null) return false;
            expect(item.holders.map((h) => h.holder), [ids.first]);
            expect(item.descriptor.name, name);
            return await group.subscribeToPublicSpaceDiscovery(item) != null;
          });
        }
        if (index == 2) {
          await waitFor('owner alone is searchable', () async {
            final outcome = await group.searchPublicSpaceDiscoveryOutcome(
              name,
              timeout: timeout,
            );
            if (outcome.results.isEmpty) return false;
            final entry = outcome.results.single;
            expect(entry.holders.map((h) => h.holder), [ids.first]);
            expect(entry.descriptor.publisher, ids.first);
            return outcome.status == SpacePublicDiscoverySearchStatus.available;
          });
        }
        await barrier('single');
        if (index == 1) {
          final result = await group.publishPublicSpaceDiscovery();
          expect(result.complete, isTrue);
          expect(result.spacesPublished, 1);
        }
        await barrier('replicated');
        if (index == 2) {
          expect(await group.listSpaces(), isEmpty);
          late NodeId discovered;
          await waitFor('name quorum', () async {
            final outcome = await group.searchPublicSpaceDiscoveryOutcome(
              name.toLowerCase(),
              timeout: timeout,
              minimumIndependentHolders: 2,
            );
            if (outcome.results.isEmpty) return false;
            final entry = outcome.results.single;
            expect(
              entry.holders.map((h) => h.holder),
              unorderedEquals(ids.take(2)),
            );
            expect(entry.descriptor.name, name);
            expect(entry.descriptor.publisher, ids.first);
            discovered = entry.descriptor.spaceId;
            return await group.requestToJoinSpace(entry.descriptor.joinCode);
          });
          await waitFor(
            'joined from search',
            () async =>
                (await group.stateOf(discovered))?.isMember(ids.last) == true &&
                (await group.outgoingSpaceJoinRequests()).isEmpty,
          );
          expect((await group.listSpaces()).single.groupId, discovered);
        } else if (index == 0) {
          final id = NodeId.fromHex(await marker('exact', 'A').readAsString());
          await waitFor(
            'owner confirmed admission',
            () async => (await group.stateOf(id))?.isMember(ids.last) == true,
          );
        }
        await barrier('finished');
        return;
      }
      await barrier('ready');
      if (index == 0) {
        final gid = await group.createGroup('Triangle');
        for (final peer in ids.skip(1)) {
          expect(
            await group.addControlOp(
              gid,
              ControlOp.addMember,
              target: peer,
              role: GroupRole.member,
            ),
            isTrue,
          );
        }
        await publish('group', gid.hex);
        await publish('count', '${(await group.load(gid))!.control.length}');
      }
      await waitFor('group created', () async => marker('count', 'A').exists());
      final gid = NodeId.fromHex(await marker('group', 'A').readAsString());
      final count = int.parse(await marker('count', 'A').readAsString());
      await waitFor(
        'group received',
        () async => (await group.load(gid))?.control.length == count,
      );
      await barrier('joined');
      if (attachment) {
        final revoke = mode == '--attachment-revoke' ||
            mode == '--attachment-legacy-revoke';
        final restart = legacy || revoke || mode == '--attachment-restart';
        const size = 6 * 1024 * 1024 + 17;
        const filename = 'triangle.bin';
        final bytes = Uint8List(size);
        for (var i = 0; i < size; i++) {
          bytes[i] = (i * 31 + (i >> 16)) & 255;
        }
        final sources = <NodeId>{};
        void trackSources() {
          chat.service.onGroupContentVerifiedSources = (cid, verified) async {
            await group.handleVerifiedContentSources(cid, verified);
            sources.addAll(verified);
          };
        }

        trackSources();
        if (index == 0) {
          final cid = await chat.service.registerGroupContentStreaming(
            filename,
            size,
            (offset, length) async =>
                Uint8List.sublistView(bytes, offset, offset + length),
            close: () async {},
          );
          expect(
            await group.postMessage(
              gid,
              'attachment',
              attachment: MediaObject(
                kind: 'file',
                dataB64: 'QQ==',
                w: size,
                h: 1,
                cid: cid,
                name: filename,
              ),
            ),
            isTrue,
          );
        }
        await waitFor(
          'file reference',
          () async => (await group.messagesOf(gid)).isNotEmpty,
        );
        final message = (await group.messagesOf(gid)).single;
        expect(message.author, ids.first);
        expect(message.attachment!.name, filename);
        final cid = message.attachment!.contentId!;
        if (index != 0) expect(await chat.store.hasFile(cid), isFalse);
        // A fast replica can otherwise win every range before A even
        // streams a piece. Hold B's request until C is downloading from A.
        final delayed = Completer<String>();
        final denied = Completer<bool>();
        if (index == 1) {
          expect(await group.fetchGroupContent(gid, cid, ids.first), isTrue);
          await waitFor(
            'verified replica',
            () async => sources.contains(ids.first),
          );
          expect(await chat.store.loadFile(cid), bytes);
          if (legacy) {
            await stand.closeGroups(chat.service, group);
            await chat.close();
            chat = await stand.chatWithId(
              node.client,
              node.path,
              null,
              reopen: true,
              p2pStreamAllowed: (peer) async => peers.contains(peer),
            );
            group = await stand.groups(
              index,
              ids[index],
              node.client,
              chat.store,
              chat.service,
            );
            expect(await chat.store.getSetting('group-content:$cid'), isNull);
            expect(await chat.store.getSetting('contact-replica:$cid'), isNull);
            expect(await chat.store.loadFile(cid), bytes);
            expect((await group.messagesOf(gid)).single.ref, message.ref);
            expect(
              (await chat.store.getContact(ids.last))?.status,
              ContactStatus.accepted,
            );
            stdout.writeln('Triangle B reopened unmarked replica');
          }
          chat.service.onGroupContentRequest = (peer, request) {
            if (peer == ids.last && !delayed.isCompleted) {
              delayed.complete(request);
            }
          };
        }
        await barrier('replicated');
        final before = gate!.forwardedBytes;
        if (index == 2) {
          final cut = Completer<void>();
          Future<void>? started;
          final sub = chat.service.contentProgress.listen((event) {
            if (event.contentId != cid || cut.isCompleted) return;
            if (event.done >= 256 * 1024) started ??= publish('started');
            if (event.done < 2 * 1024 * 1024) return;
            gate.cut();
            stdout.writeln('Triangle C cut at ${event.done}/${event.total}');
            cut.complete();
          });
          addTearDown(sub.cancel);
          final download = group.fetchGroupContent(gid, cid, ids.first);
          await cut.future.timeout(const Duration(seconds: 30));
          await started;
          expect(await chat.store.hasFile(cid), isFalse);
          const piece = 256 * 1024;
          expect(
            await chat.store.readFileRange(cid, 0, piece),
            Uint8List.sublistView(bytes, 0, piece),
          );
          await publish('cut');
          if (restart) {
            await waitFor(
              'replica disconnected',
              () => marker('offline', 'B').exists(),
            );
            await sub.cancel();
            await stand.closeGroups(chat.service, group);
            await chat.close();
            final profile = node.path;
            await node.stop();
            await download;
            node = await stand.start(index, listenPort: node.port);
            expect(node.invite.nodeId, ids[index]);
            chat = await stand.chatWithId(
              node.client,
              profile,
              null,
              reopen: true,
              p2pStreamAllowed: (peer) async => peers.contains(peer),
            );
            group = await stand.groups(
              index,
              ids[index],
              node.client,
              chat.store,
              chat.service,
            );
            sources.clear();
            trackSources();
            expect(await chat.store.hasFile(cid), isFalse);
            expect(
              await chat.store.readFileRange(cid, 0, piece),
              Uint8List.sublistView(bytes, 0, piece),
            );
            expect((await group.messagesOf(gid)).single.ref, message.ref);
            await publish('reopened');
          } else {
            expect(await download, isTrue);
          }
        } else if (index == 0) {
          await waitFor('cut', () => marker('cut', 'C').exists());
          if (revoke) {
            await waitFor(
              'replica disconnected',
              () => marker('offline', 'B').exists(),
            );
            expect(
              await group.addControlOp(
                gid,
                ControlOp.removeMember,
                target: ids.last,
              ),
              isTrue,
            );
            await waitFor(
              'revocation applied',
              () => marker('removed', 'B').exists(),
            );
          }
          gate.cut();
        } else {
          await waitFor('started', () => marker('started', 'C').exists());
          final request = await delayed.future.timeout(
            const Duration(seconds: 10),
          );
          chat.service.onGroupContentRequest = (peer, json) =>
              group.handleContentRequest(json);
          if (restart) {
            // For removal, deliberately issue a lease before the control
            // update, while the recipient is already disconnected.
            gate.cut();
            bool hasLease() => chat.service.debugGroupServeGrants().any(
              (entry) => entry['peer'] == ids.last.hex && entry['cid'] == cid,
            );
            if (revoke) {
              expect(await group.handleContentRequest(request), isTrue);
              expect(hasLease(), isTrue);
            }
            await publish('offline');
            if (revoke) {
              await waitFor(
                'member removed',
                () async =>
                    (await group.stateOf(gid))?.isMember(ids.last) == false,
              );
              expect(hasLease(), isFalse);
              expect(await group.handleContentRequest(request), isFalse);
              chat.service.onGroupContentRequest = (peer, json) async {
                final granted = await group.handleContentRequest(json);
                if (peer == ids.last &&
                    json != request &&
                    !denied.isCompleted) {
                  denied.complete(!granted);
                }
              };
              await publish('removed');
            }
            await waitFor(
              'receiver restarted',
              () => marker('reopened', 'C').exists(),
            );
            gate.resume();
            await connectNext();
          } else {
            expect(await group.handleContentRequest(request), isTrue);
          }
        }
        await waitFor('author isolated', () async {
          for (final peer in peers) {
            final admitted = (await node.client.peerPnetStatus(
              peer.bytes,
            )).admitted;
            if (admitted != (index != 0 && peer != ids.first)) return false;
          }
          return true;
        });
        if (revoke) {
          if (index == 2) {
            // C still sees its old membership. B must enforce the new state.
            expect((await group.stateOf(gid))!.isMember(ids.last), isTrue);
            final retry = group.fetchGroupContent(gid, cid, ids.first);
            await waitFor(
              'new request rejected',
              () => marker('denied', 'B').exists(),
            );
            // Allow the independent direct stream probe to run. The offline
            // author's anonymous retries otherwise take several minutes.
            await Future.any([
              retry.then<void>((_) {}),
              Future<void>.delayed(const Duration(seconds: 12)),
            ]);
            expect(await chat.store.hasFile(cid), isFalse);
            expect(sources, isEmpty);
            await chat.service.cancelContentDownload(cid);
            await retry.timeout(const Duration(seconds: 10));
            expect(await chat.store.hasFile(cid), isFalse);
          } else if (index == 1) {
            expect(
              await denied.future.timeout(const Duration(seconds: 15)),
              isTrue,
            );
            await publish('denied');
          }
          await barrier('finished');
          if (index == 1) {
            final sent = gate.forwardedBytes - before;
            stdout.writeln(
              'Triangle B forwarded $sent bytes after removal test',
            );
            expect(sent, lessThan(256 * 1024));
          }
          return;
        }
        if (index == 2) {
          if (restart) {
            expect(await group.fetchGroupContent(gid, cid, ids.first), isTrue);
          }
          await waitFor(
            'verified after cut',
            () async => sources.contains(ids[1]),
          );
          expect(
            sources,
            restart ? contains(ids[1]) : unorderedEquals(ids.take(2)),
          );
          expect(await chat.store.loadFile(cid), bytes);
        }
        expect((await group.messagesOf(gid)).single.ref, message.ref);
        await barrier('finished');
        if (index == 1) {
          final sent = gate.forwardedBytes - before;
          stdout.writeln('Triangle B forwarded $sent bytes to C');
          expect(sent, inExclusiveRange(0, size));
        }
        return;
      }
      Future<void> isolateThird(bool offline) async {
        if (offline) {
          gate?.cut();
        } else {
          gate?.resume();
        }
      }

      // Admission alone cannot exclude an unrelated or relay-capable
      // session. Check the actual participants at each topology change.
      NodeId? currentRelay;
      Future<void> verifyRoomPeers(String stage) async {
        final expected = stage != 'isolated'
            ? {...peers, ?currentRelay}
            : index == 2
            ? <NodeId>{}
            : {ids[1 - index]};
        await waitFor('room peers at $stage', () async {
          final active = (await node.client.mailboxPeers())
              .where((peer) => peer.isActive)
              .toList();
          for (final peer in active) {
            expect(
              peers.contains(peer.nodeId) || peer.nodeId == currentRelay,
              isTrue,
            );
            expect(peer.relayCapable, peer.nodeId == currentRelay);
          }
          return active.length == expected.length &&
              expected.every((id) => active.any((peer) => peer.nodeId == id));
        });
      }

      Future<void> roomBarrier(String stage) async {
        if (const {
          'calls',
          'isolated',
          'readmitted',
          'backlog-drained',
          'with-relay',
          'relay-gone',
        }.contains(stage)) {
          await verifyRoomPeers(stage);
        }
        await barrier(stage);
      }

      final switchRelay = roomRelaySwitch(
        stand: stand,
        index: index,
        ids: ids,
        client: node.client,
        publish: publish,
        readPin: () => marker('veil-relay', 'A').readAsString(),
        barrier: barrier,
        wait: waitFor,
        verifyRoutes: (relay) async {
          currentRelay = relay;
          await verifyRoomPeers(relay == null ? 'relay-off' : 'relay-on');
        },
      );
      await exerciseMeshParticipant(
        setThirdPathOffline: outage ? isolateThird : null,
        setRoomRelay: env['XV_YGG_RETURN_RELAY'] == '1' ? switchRelay : null,
        stand: stand,
        group: group,
        client: node.client,
        index: index,
        ids: ids,
        gid: gid,
        video: env['XV_YGG_ROOM_VIDEO'] == '1',
        barrier: roomBarrier,
        waitFor: waitFor,
      );
    };
  }

  test(
    'three-way Yggdrasil directory with two independent holders',
    triangle(_Triangle.directory),
    skip: Platform.environment['XV_YGG_TRIANGLE'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'three-way Yggdrasil room keeps unrelated pairs live without Veil relays',
    triangle(_Triangle.room),
    skip: Platform.environment['XV_YGG_TRIANGLE'] == null,
    timeout: Timeout(
      Duration(
        minutes: soakRoom
            ? 40
            : sustainCalls
            ? 6
            : 3,
      ),
    ),
  );
  test(
    'three-way Yggdrasil attachment survives losing the original sender',
    triangle(_Triangle.attachment),
    skip: Platform.environment['XV_YGG_TRIANGLE'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'Nostr negotiates a direct Yggdrasil session after both profiles restart',
    () async {
      final env = Platform.environment;
      final coldCall = env['XV_NOSTR_COLD_CALL'] == '1';
      final requestOnly = env['XV_NOSTR_REQUEST_ONLY'] == '1';
      final coldFile = env['XV_NOSTR_COLD_FILE'] == '1';
      final resume = env['XV_NOSTR_FILE_RESUME'] == '1';
      if (resume) expect(coldFile && requestOnly, isTrue);
      int bridge() => int.parse(env['XV_YGG_BRIDGE']!);
      final fileGate = resume ? await StandGate.open(bridge()) : null;
      final coldRoom = env['XV_NOSTR_COLD_ROOM'] == '1';
      final relay = await AndroidNostrStand.start(
        InternetAddress.loopbackIPv4,
        loopbackPort: int.parse(env['XVEIL_NOSTR_STAND_PORT']!),
      );
      relay.online = true;
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final events = NostrMailEvents.load(library: lib)!;
      final stand = IsolatedChatStand(lib, [
        env['XV_YGG_A']!,
        env['XV_YGG_B']!,
      ]);
      Future<void> waitFor(String stage, Future<bool> Function() ready) async {
        final watch = Stopwatch()..start();
        final timeout =
            (coldCall && stage == 'video ringing') ||
                (coldRoom && stage == 'room ringing')
            ? const Duration(seconds: 12)
            : const Duration(seconds: 45);
        while (watch.elapsed < timeout) {
          if (await ready()) {
            stdout.writeln('P2P stand passed $stage');
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        fail(stage);
      }

      var a = await stand.start(0);
      var b = await stand.start(1);
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      String loopback(BootstrapInvite invite, int port) => BootstrapInvite(
        publicKey: invite.publicKey,
        nonce: invite.nonce,
        algo: invite.algo,
        transport: 'tcp://[::1]:$port',
      ).toUri();
      await a.client.joinP2PEndpoint(loopback(b.invite, b.port));
      Future<bool> direct() async =>
          (await a.client.peerPnetStatus(bob.bytes)).admitted &&
          (await b.client.peerPnetStatus(alice.bytes)).admitted;
      await waitFor('preparation session', direct);
      var left = await stand.chat(a.client, a.path, b.invite);
      var right = await stand.chat(b.client, b.path, a.invite);
      final settings = (
        code: NostrChatCode.create(alice, bob),
        urls: relay.localUrl.toString(),
        alongsideRelays: false,
        groups: !coldCall,
        endpoints: true,
      );
      final initialA = NostrChats(
        alice,
        left.store,
        a.client,
        left.service,
        events,
        a.handle,
      );
      final initialB = NostrChats(
        bob,
        right.store,
        b.client,
        right.service,
        events,
        b.handle,
      );
      addTearDown(initialA.close);
      addTearDown(initialB.close);
      expect(await initialA.save(bob, settings), isTrue);
      expect(await initialB.save(alice, settings), isTrue);
      expect(
        initialA.hasCheckpoint(bob) && initialB.hasCheckpoint(alice),
        isTrue,
      );
      initialA.close();
      initialB.close();
      final paths = (a.path, b.path);
      await left.close();
      await right.close();
      await a.stop();
      await b.stop();
      a = await stand.start(0);
      b = await stand.start(1, listenPort: int.parse(env['XV_YGG_PORT']!));
      var permitAlice = false, permitBob = requestOnly;
      left = await stand.chatWithId(
        a.client,
        paths.$1,
        bob,
        reopen: true,
        p2pStreamAllowed: (peer) async => permitAlice && peer == bob,
      );
      right = await stand.chatWithId(
        b.client,
        paths.$2,
        alice,
        reopen: true,
        p2pStreamAllowed: (peer) async => permitBob && peer == alice,
      );
      var revokeOnCheck = 0;
      final ca = NostrChats(
        alice,
        left.store,
        a.client,
        left.service,
        events,
        a.handle,
        endpointPolicy: (peer) async => permitAlice && peer == bob,
      );
      final cb = NostrChats(
        bob,
        right.store,
        b.client,
        right.service,
        events,
        b.handle,
        endpointPolicy: (peer) async {
          if (revokeOnCheck > 0 && --revokeOnCheck == 0) permitBob = false;
          return permitBob && peer == alice;
        },
      );
      addTearDown(ca.close);
      addTearDown(cb.close);
      expect(await ca.ready && await cb.ready, isTrue);
      expect(ca.settings(bob), settings);
      expect(cb.settings(alice), settings);
      expect(await a.client.peers(), isEmpty);
      expect(await b.client.peers(), isEmpty);
      final receiver = P2PEndpointService(
        left.service,
        localAllowsP2P: (p) async => p == bob,
        messagingAllowsP2P: (p) async => p == bob && permitAlice,
        yggdrasilListener: a.listener,
        yggdrasilBinding: () => _binding(0, a.invite, lib),
        myIdentity: () => a.invite,
        selfNode: a.client.nodeId,
        listenScheme: () => 'quic',
        listenPort: () => a.port,
        lanListenEnabled: () => true,
        localAddresses: () async => [],
        pnetStatus: a.client.peerPnetStatus,
        joinEndpoint: (uri) async {
          final candidate = BootstrapInvite.parse(uri);
          if (candidate.nodeId != bob ||
              candidate.transport != b.listener.transport) {
            throw StateError('unexpected Nostr endpoint');
          }
          await a.client.joinP2PEndpoint(
            loopback(candidate, fileGate?.port ?? bridge()),
          );
        },
      )..start();
      addTearDown(receiver.dispose);
      final sender = P2PEndpointService(
        right.service,
        localAllowsP2P: (p) async => p == alice,
        messagingAllowsP2P: (p) async => p == alice && permitBob,
        yggdrasilListener: b.listener,
        yggdrasilBinding: () => _binding(1, b.invite, lib),
        myIdentity: () => b.invite,
        selfNode: b.client.nodeId,
        listenScheme: () => 'quic',
        listenPort: () => b.port,
        lanListenEnabled: () => true,
        localAddresses: () async => [],
        acceptedPeers: () async => [alice],
        pnetStatus: b.client.peerPnetStatus,
        joinEndpoint: (_) async => throw StateError('no reverse adapter'),
      )..start();
      addTearDown(sender.dispose);
      receiver.onDirectSessionUp = left.service.onDirectSessionUp;
      sender.onDirectSessionUp = right.service.onDirectSessionUp;
      left.service.routeFor = receiver.routeFor;
      right.service.routeFor = sender.routeFor;
      left.service.prepareDirectRoute = (peer) =>
          unawaited(receiver.warmForMessaging(peer));
      right.service.prepareDirectRoute = (peer) {
        // Group setup sends receipts and can publish the responder's address
        // before the user action. In request-only runs leave the live responder
        // enabled, but do not initiate an exchange from that side.
        if (requestOnly && sender.knownEndpoints(peer).isEmpty) return;
        unawaited(sender.warmForMessaging(peer));
      };
      final route = right.service.nostrRouteFor!(alice)!;
      final inbound = left.service.nostrRouteFor!(bob)!;
      final offer = b.listener.invitationFor(b.invite, b.invite)!;
      Uint8List wire(int ts) => WireEnvelope.p2pEndpoints(
        jsonEncode({
          'v': 1,
          'ts': ts,
          'e': [offer.toUri()],
        }),
      ).withFrameId('p2p:ep:$ts').encode();
      final now = DateTime.now().millisecondsSinceEpoch;
      Future<void> poll() => inbound.drain(
        (msg) => left.service.deliverInbound(msg, waitForReceipts: false),
      );
      if (requestOnly) {
        expect(relay.accepted, isEmpty);
        expect(route.hasAcceptedDeposit, isFalse);
        expect(inbound.hasAcceptedDeposit, isFalse);
      } else {
        expect(await route.deposit(wire(now)), 0);
        permitBob = true;
        expect(await route.deposit(wire(now - 130000)), 0);
        expect(await route.deposit(wire(now + 60000)), 0);
        // Revoke between sealing and the last check on the opened socket.
        revokeOnCheck = 3;
        expect(await route.deposit(wire(now)), 0);
        expect(permitBob, isFalse);
        expect(relay.accepted, isEmpty);
        permitBob = true;
        await sender.announceLocalEndpoints();
        await waitFor(
          'sealed endpoint announcement',
          () async => relay.accepted.isNotEmpty,
        );
        await poll();
      }
      expect(receiver.knownEndpoints(bob), isEmpty);
      expect(await direct(), isFalse);
      Future<void> calls(
        Future<void> Function(String, Future<bool> Function()) wait,
      ) => exerciseDirectCalls(
        MeshCallMedia(a.client, lib),
        MeshCallMedia(b.client, lib),
        left.service,
        right.service,
        alice,
        bob,
        receiver,
        sender,
        () => permitAlice,
        () => permitBob,
        wait,
      );
      if (coldCall) {
        // No endpoint cache or live session. Neither side polls manually
        // after enabling consent. The normal mailbox period is 30 seconds.
        expect(sender.knownEndpoints(alice), isEmpty);
        expect((await a.client.peers()).where((p) => p.isActive), isEmpty);
        expect((await b.client.peers()).where((p) => p.isActive), isEmpty);
        if (requestOnly) {
          for (final (client, chats) in [(a.client, ca), (b.client, cb)]) {
            final sub = peerInventory(
              fetch: client.peers,
              sessionCounts: client.sessionCount(),
            ).listen(chats.observePeers);
            addTearDown(sub.cancel);
          }
          await waitFor('live address subscription', () async {
            return relay.openSubscriptions == 1;
          });
        }
        if (env['XV_NOSTR_CALL_HANDOVER'] == '1') {
          final (volunteer, port) = await _startVolunteer(stand);
          await b.client.joinInvite(loopback(volunteer.invite, port));
          await waitFor('callee joined temporary relay', () async {
            return (await b.client.peers()).any(
              (p) => p.nodeId == volunteer.invite.nodeId &&
                  p.isActive &&
                  p.relayCapable == true,
            );
          });
          final switchTime = Stopwatch()..start();
          await waitFor('subscriptions paused for Veil', () async {
            expect(switchTime.elapsed, lessThan(const Duration(seconds: 6)));
            return relay.openSubscriptions == 0;
          });
          await volunteer.stop();
          await waitFor('temporary relay retired', () async {
            return !(await b.client.peers()).any((p) => p.isActive);
          });
          switchTime.reset();
          await waitFor('subscriptions resumed without Veil', () async {
            expect(switchTime.elapsed, lessThan(const Duration(seconds: 6)));
            return relay.openSubscriptions == 1;
          });
          expect(relay.accepted, isEmpty);
          expect(receiver.knownEndpoints(bob), isEmpty);
          expect(sender.knownEndpoints(alice), isEmpty);
        }
        permitAlice = true;
        final started = Stopwatch()..start();
        await calls((stage, ready) async {
          if (stage == 'video ringing') {
            await waitFor(stage, ready);
            started.stop();
            expect(started.elapsed, lessThan(const Duration(seconds: 12)));
            expect(receiver.knownEndpoints(bob), contains(offer.toUri()));
            expect(await direct(), isTrue);
            if (requestOnly) {
              expect(inbound.hasAcceptedDeposit, isTrue);
              expect(route.hasAcceptedDeposit, isTrue);
              expect(sender.knownEndpoints(alice), isNotEmpty);
              final closing = Stopwatch()..start();
              await waitFor('subscriptions closed on direct session', () async {
                expect(closing.elapsed, lessThan(const Duration(seconds: 6)));
                return relay.openSubscriptions == 0;
              });
            }
            relay.online = false;
            stdout.writeln(
              'Cold Nostr ring in ${started.elapsedMilliseconds} ms',
            );
          } else {
            await waitFor(stage, ready);
          }
        });
        expect(await direct(), isTrue);
        return;
      }
      // While Alice still declines endpoint exchange, Nostr can carry a
      // group post and a holder hint. Start exactly one user download.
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
      final gid = await owner.createGroup('Nostr to Yggdrasil');
      Future<void> groupWait(String stage, Future<bool> Function() ready) =>
          waitFor(stage, () async {
            await route.drain(
              (msg) =>
                  right.service.deliverInbound(msg, waitForReceipts: false),
            );
            await poll();
            return ready();
          });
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
        'Nostr membership',
        () async => await member.load(gid) != null,
      );
      if (coldRoom) {
        expect(receiver.knownEndpoints(bob), isEmpty);
        expect(sender.knownEndpoints(alice), isEmpty);
        expect((await a.client.peers()).where((p) => p.isActive), isEmpty);
        expect((await b.client.peers()).where((p) => p.isActive), isEmpty);
        permitAlice = true;
        final started = Stopwatch()..start();
        await exerciseMeshRoom(stand, gid, owner, member, a.client, b.client, (
          stage,
          ready,
        ) async {
          await waitFor(stage, ready);
          if (stage != 'room ringing') return;
          expect(started.elapsed, lessThan(const Duration(seconds: 12)));
          expect(receiver.knownEndpoints(bob), contains(offer.toUri()));
          expect(await direct(), isTrue);
          if (requestOnly) expect(sender.knownEndpoints(alice), isNotEmpty);
          relay.online = false;
          stdout.writeln(
            'Cold Nostr room ring in ${started.elapsedMilliseconds} ms',
          );
        }, video: true);
        expect(await direct(), isTrue);
        return;
      }
      final reads = <(int, int)>[];
      final (groupCid, groupData) = await postStandAttachment(
        gid,
        coldFile ? right.service : left.service,
        coldFile ? member : owner,
        coldFile ? owner : member,
        groupWait,
        size: (resume ? 16 : 1) * 1024 * 1024 + 17,
        onRead: resume ? (offset, length) => reads.add((offset, length)) : null,
      );
      if (coldFile) {
        if (requestOnly) expect(sender.knownEndpoints(alice), isEmpty);
        relay.endpointReadsOnly = true;
        const cutAt = 4 * 1024 * 1024;
        final cut = Completer<void>();
        if (fileGate != null) {
          reads.clear();
          final sub = left.service.contentProgress.listen((event) {
            if (event.contentId != groupCid ||
                event.done < cutAt ||
                cut.isCompleted) {
              return;
            }
            fileGate.cut();
            cut.complete();
          });
          addTearDown(sub.cancel);
        }
        await fetchColdAttachment(
          gid: gid,
          groupCid: groupCid,
          groupData: groupData,
          owner: owner,
          holderId: bob,
          store: left.store,
          addresses: () => receiver.knownEndpoints(bob),
          permit: () => permitAlice = true,
          direct: direct,
          verifyRoute: (addresses) {
            expect(addresses, contains(offer.toUri()));
            if (requestOnly) expect(sender.knownEndpoints(alice), isNotEmpty);
          },
          disconnectRelay: () => relay.online = false,
          interrupt: fileGate == null
              ? null
              : () async {
                  await cut.future.timeout(const Duration(seconds: 45));
                  await waitFor(
                    'both endpoints disconnected',
                    () async =>
                        !(await a.client.peerPnetStatus(bob.bytes)).admitted &&
                        !(await b.client.peerPnetStatus(alice.bytes)).admitted,
                  );
                  expect(relay.online, isFalse);
                  expect(await left.store.hasFile(groupCid), isFalse);
                  expect(
                    await left.store.readFileRange(groupCid, 0, cutAt),
                    Uint8List.sublistView(groupData, 0, cutAt),
                  );
                  expect(reads, isNotEmpty);
                  reads.clear();
                  fileGate.resume();
                  await waitFor(
                    'automatic direct readmission without Nostr',
                    direct,
                  );
                },
          waitFor: waitFor,
        );
        if (fileGate != null) {
          expect(relay.online, isFalse);
          expect(await direct(), isTrue);
          expect(reads, isNotEmpty);
          final offset = reads.map((r) => r.$1).reduce((a, b) => a < b ? a : b);
          final bytes = reads.fold<int>(0, (n, r) => n + r.$2);
          stdout.writeln(
            'Nostr file resumed at $offset, read $bytes of ${groupData.length}',
          );
          expect(offset, greaterThanOrEqualTo(cutAt));
          var cursor = offset;
          for (final (start, length) in reads) {
            expect(start, cursor);
            cursor += length;
          }
          expect(cursor, groupData.length);
        }
        await stand.closeGroups(left.service, owner);
        await stand.closeGroups(right.service, member);
        return;
      }
      var offered = false;
      right.service.onGroupContentOffer = (peer, id) {
        if (peer == alice && id == groupCid) offered = true;
        member.noteContentOffer(peer, id);
      };
      final download = member.fetchGroupContent(gid, groupCid, alice);
      await groupWait(
        'Nostr holder reply and receipt before consent',
        () async =>
            offered &&
            !(await right.store.pendingOutboxFrames()).any(
              (row) => row.frameId.startsWith('gcr:'),
            ),
      );
      expect(await direct(), isFalse);
      expect(receiver.knownEndpoints(bob), isEmpty);
      expect(await right.store.hasFile(groupCid), isFalse);
      permitAlice = true;
      // A regular mailbox tick must recover the offer after local consent.
      await waitFor('Yggdrasil through Nostr', direct);
      expect(receiver.knownEndpoints(bob), contains(offer.toUri()));
      relay.online = false;
      expect(await download, isTrue);
      await waitFor(
        'group bytes after Nostr shutdown',
        () => right.store.hasFile(groupCid),
      );
      expect(await right.store.loadFile(groupCid), groupData);
      expect(
        (await member.messagesOf(gid)).single.attachment?.contentId,
        groupCid,
      );
      expect(
        (await right.store.loadMessages(alice.hex)).where((m) => m.isFile),
        isEmpty,
      );
      await stand.closeGroups(left.service, owner);
      await stand.closeGroups(right.service, member);
      final data = Uint8List.fromList(List.generate(65536, (i) => i % 251));
      await left.service.sendFile(bob, data, 'p2p.bin');
      await waitFor('direct attachment without Nostr', () async {
        final files = (await right.store.loadMessages(
          alice.hex,
        )).where((m) => m.isFile).toList();
        if (files.isEmpty) return false;
        expect(await right.store.loadFile(files.single.fileId!), data);
        return true;
      });
      await waitFor(
        'attachment receipt',
        () async => (await left.store.loadMessages(bob.hex)).any(
          (m) => m.fileName == 'p2p.bin' && m.status == MessageStatus.delivered,
        ),
      );
      final large = Uint8List(2 * 1024 * 1024 + 17);
      for (var i = 0; i < large.length; i++) {
        large[i] = (i ^ (i >> 7) ^ (i >> 14)) & 255;
      }
      await right.service.sendFile(alice, large, 'reverse.bin');
      String? cid;
      await waitFor('reverse manifest', () async {
        for (final m in await left.store.loadMessages(bob.hex)) {
          if (m.fileName == 'reverse.bin') cid = m.fileContentId;
        }
        return cid != null;
      });
      if (!await left.store.hasFile(cid!)) {
        await left.service.downloadContent(bob, cid!);
      }
      await waitFor(
        'verified reverse download',
        () => left.store.hasFile(cid!),
      );
      expect(await left.store.loadFile(cid!), orderedEquals(large));
      expect(
        (await left.store.loadMessages(
          bob.hex,
        )).where((m) => m.fileName == 'reverse.bin'),
        hasLength(1),
      );
      await calls(waitFor);
      expect(await direct(), isTrue);
    },
    skip:
        dylib == null ||
        hv == null ||
        Platform.environment['XV_YGG_BRIDGE'] == null ||
        Platform.environment['XVEIL_NOSTR_STAND_PORT'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );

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
            yggdrasilBinding: () => _binding(0, a.invite, stand.lib),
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
          final gid = await exerciseGroupChat(owner, member, bob, waitFor);
          await exerciseMeshRoom(
            stand,
            gid,
            owner,
            member,
            a.client,
            b.client,
            waitFor,
          );
          await stand.exerciseChannel(owner, member, bob, waitFor);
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
      final clients = [original.client, initialRecipient.client];
      await registerStandRelay(initialPin, original.client, alicePath);
      await registerStandRelay(initialPin, initialRecipient.client, bobPath);
      await expectOnlyStandRelay(clients, initialPin);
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
            yggdrasilBinding: () =>
                _binding(contact == bob ? 0 : 1, node.invite, lib),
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
      await expectOnlyStandRelay(clients, initialPin);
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
      await registerStandRelay(initialPin, a.client, alicePath);
      final left = await chat(
        a.client,
        original.path,
        initialRecipient.invite,
        reopen: true,
      );
      final b = await start(1, listenPort: initialRecipient.port);
      expect(b.invite.nodeId, bob);
      await registerStandRelay(initialPin, b.client, bobPath);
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
        yggdrasilBinding: () => _binding(0, a.invite, lib),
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
          groups: false,
          endpoints: false,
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
      await registerStandRelay(initialPin, resumed.client, bobPath);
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
      await expectOnlyStandRelay(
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
      await expectOnlyStandRelay([a.client, resumed.client], initialPin);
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
