import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/ratchet_persistence.dart';
import 'package:xveil/state/yggdrasil_binding.dart';

import 'android_nostr.dart';
import 'isolated_chat.dart';
import 'mesh_calls.dart';
import 'stand_gate.dart';
import 'stand_relay.dart';

/// One Flutter process per recipient because Veil registers media receive
/// callbacks by remote sender. Only fixture invitations, disposable
/// chat codes, the group ID and progress markers cross the scratch directory.
Future<void> exerciseEmbeddedRoom({
  required IsolatedChatStand stand,
  required String directory,
  required int index,
  required Future<(RealVeilStack, HiddenVolumeStorage)> Function(bool) boot,
  required Future<void> Function() stop,
}) async {
  const members = [0, 1, 2];
  final others = members.where((i) => i != index).toList();
  File marker(String stage, int who) => File('$directory/$stage-${"ABC"[who]}');
  Future<void> publish(String stage, [String value = '']) async {
    final tmp = await marker('$stage.tmp', index).writeAsString(value);
    await tmp.rename(marker(stage, index).path);
  }

  Future<void> wait(String stage, Future<bool> Function() ready) async {
    final watch = Stopwatch()..start();
    while (!await ready()) {
      if (watch.elapsed.inSeconds > (stage == "boot" ? 120 : 45)) {
        fail('profile $index timed out at $stage');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> barrier(String stage) async {
    await publish(stage);
    await wait(
      stage,
      () async => members.every((i) => marker(stage, i).existsSync()),
    );
  }

  final relay = await AndroidNostrStand.start(
    InternetAddress.loopbackIPv4,
    loopbackPort: int.parse(Platform.environment['XVEIL_NOSTR_STAND_PORT']!),
  );
  relay.online = true;
  final events = NostrMailEvents.load(library: stand.lib)!;
  var (stack, store) = await boot(true);
  var client = stack.transport as VeilFlutterTransport;
  final original = BootstrapInvite.parse(await client.createInvite());
  await publish(
    'invite',
    BootstrapInvite(
      publicKey: original.publicKey,
      nonce: original.nonce,
      algo: original.algo,
      transport: 'quic://127.0.0.1:${stack.listenPort}',
    ).toUri(),
  );
  await barrier('boot');
  final invites = [
    for (final i in members)
      BootstrapInvite.parse(await marker('invite', i).readAsString()),
  ];
  final ids = invites.map((i) => i.nodeId).toList();
  final peers = others.map((i) => ids[i]).toSet();
  for (final i in others) {
    await store.upsertContact(
      Contact(nodeId: ids[i], status: ContactStatus.accepted),
    );
    if (index < i) {
      await publish('code-$i', NostrChatCode.create(ids[index], ids[i]));
      await client.joinP2PEndpoint(invites[i].toUri());
    }
  }
  Future<bool> admitted() async {
    for (final peer in peers) {
      if (!(await client.peerPnetStatus(peer.bytes)).admitted) return false;
    }
    return true;
  }

  await wait('checkpoint sessions', admitted);
  late MessagingService chat;
  late NostrChats mail;
  void start() {
    chat = MessagingService(client, store, anonymous: false)
      ..ratchet = ratchetPersistenceFor(stack, store)
      ..start();
    mail = NostrChats(
      ids[index],
      store,
      client,
      chat,
      events,
      stack.ratchetState as FfiRatchetStateHandle,
      endpointPolicy: (peer) async => peers.contains(peer),
    );
  }

  start();
  try {
    for (final i in others) {
      final code =
          await (index < i
                  ? marker('code-$i', index)
                  : marker('code-$index', i))
              .readAsString();
      expect(
        await mail.save(ids[i], (
          code: code,
          urls: relay.localUrl.toString(),
          alongsideRelays: false,
          groups: true,
          endpoints: true,
        )),
        isTrue,
      );
      expect(mail.hasCheckpoint(ids[i]), isTrue);
    }
    await barrier('checkpoints');
  } finally {
    mail.close();
    await chat.dispose();
  }
  await stop();
  await barrier('stopped');
  (stack, store) = await boot(false);
  client = stack.transport as VeilFlutterTransport;
  final invite = BootstrapInvite.parse(await client.createInvite());
  expect(invite.nodeId, ids[index]);
  expect((await client.mailboxPeers()).where((p) => p.isActive), isEmpty);
  final quicPair = Platform.environment['XV_NG_QUIC_PAIR'] == '1';
  String? pairTransport;
  if (quicPair) {
    // Model an already connected trusted pair after the checkpoint restart.
    // C receives no extra invitation and still has to discover A and B.
    if (index == 1) {
      pairTransport = 'quic://0.0.0.0:${stack.listenPort}';
      await publish(
        'pair',
        BootstrapInvite(
          publicKey: invite.publicKey,
          nonce: invite.nonce,
          algo: invite.algo,
          transport: 'quic://127.0.0.1:${stack.listenPort}',
        ).toUri(),
      );
    }
    await barrier('pair-ready');
    if (index == 0) {
      final target = BootstrapInvite.parse(
        await marker('pair', 1).readAsString(),
      );
      expect(target.nodeId, ids[1]);
      expect(Uri.parse(target.transport!).host, '127.0.0.1');
      pairTransport = target.transport;
      await client.joinP2PEndpoint(target.toUri());
    }
    if (index != 2) {
      await wait('direct QUIC pair', () async {
        return (await client.peerPnetStatus(ids[1 - index].bytes)).admitted;
      });
    }
    await barrier('pair-admitted');
  }
  start();
  addTearDown(chat.dispose);
  addTearDown(mail.close);
  expect(await mail.ready, isTrue);
  await wait(
    'routing neighbour',
    () async => stack.yggdrasilListener!.canAdvertise,
  );
  final endpoints = P2PEndpointService(
    chat,
    localAllowsP2P: (p) async => peers.contains(p),
    messagingAllowsP2P: (p) async => peers.contains(p),
    yggdrasilListener: stack.yggdrasilListener,
    embeddedYggdrasil: stack.embeddedYggdrasil,
    yggdrasilBinding: () async => YggdrasilBinding(
      NativeGroupSigner(
        identityToml: (await store.loadNodeConfig())!,
        selfId: ids[index],
        selfPubKey: invite.publicKey,
        lib: stand.lib,
      ),
    ),
    myIdentity: () => invite,
    selfNode: client.nodeId,
    listenScheme: () => stack.listenScheme,
    listenPort: () => stack.listenPort,
    lanListenEnabled: () => true,
    localAddresses: () async => [],
    acceptedPeers: () async => peers.toList(),
    pnetStatus: client.peerPnetStatus,
    joinEndpoint: client.joinP2PEndpoint,
  )..start();
  addTearDown(endpoints.dispose);
  endpoints.onDirectSessionUp = chat.onDirectSessionUp;
  chat.routeFor = endpoints.routeFor;
  await barrier('ready');
  await endpoints.announceLocalEndpoints();
  await wait('signed offers', () async {
    for (final peer in peers) {
      await chat.nostrRouteFor!(peer)!.drain(
        (msg) => chat.deliverInbound(msg, waitForReceipts: false),
      );
    }
    if (!peers.every((p) => endpoints.knownEndpoints(p).isNotEmpty)) {
      return false;
    }
    return admitted();
  });
  Future<void> verifyRoutes([NodeId? relayId]) async {
    final active = (await client.mailboxPeers())
        .where((p) => p.isActive)
        .toList();
    if (relayId != null) {
      expect(
        active.singleWhere((p) => p.nodeId == relayId).relayCapable,
        isTrue,
      );
      active.removeWhere((p) => p.nodeId == relayId);
    }
    expect(active.map((p) => p.nodeId), unorderedEquals(peers));
    for (final peer in active) {
      expect(peer.relayCapable, isNot(true));
      final signed = endpoints.knownEndpoints(peer.nodeId).single;
      final target = BootstrapInvite.parse(signed).transport!;
      expect(Uri.parse(target).port, 9000);
      expect(isCanonicalYggdrasilEndpoint(target), isTrue);
      if (quicPair && index != 2 && peer.nodeId == ids[1 - index]) {
        // The dialer reports the exact loopback destination. The accepting
        // node reports its local QUIC listener rather than a remote URI.
        expect(
          peer.direction,
          index == 0 ? PeerDirection.outbound : PeerDirection.inbound,
        );
        expect(peer.transport, pairTransport);
      } else {
        expect(peer.transport, target);
      }
    }
    if (quicPair) stdout.writeln('Mixed room routes verified for $index');
  }

  await verifyRoutes();
  await barrier('admitted');
  relay.online = false;
  final group = await stand.groups(index, ids[index], client, store, chat);
  await barrier('groups');
  if (index == 0) {
    final gid = await group.createGroup('Embedded video');
    for (final peer in peers) {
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
  }
  await wait('group ID', () => marker('group', 0).exists());
  final gid = NodeId.fromHex(await marker('group', 0).readAsString());
  await wait('roster', () async {
    final state = await group.stateOf(gid);
    return state != null && ids.every(state.isMember);
  });
  Future<void> isolateThird(bool offline) async {
    final pause = File(Platform.environment['XV_YGG_DISCONNECT']!);
    if (index == 2) {
      if (offline) {
        await pause.create();
        await wait(
          'uplink lost',
          () async => !stack.yggdrasilListener!.canAdvertise,
        );
      } else {
        await pause.delete();
      }
    }
  }

  late StandGate path;
  late Future<void> Function() stopRelay;
  late BootstrapInvite pin;
  Future<void> setRoomRelay(bool online) async {
    expect(relay.online, isFalse);
    if (online) {
      if (index == 0) {
        final regular =
            await IsolatedChatStand(stand.lib, const [
              '201::1',
              '201::2',
              '201::3',
            ]).start(
              2,
              regularRelay: true,
              identityFixture:
                  'test/native/fixtures/public_discovery_identity_0.toml',
            );
        stopRelay = regular.stop;
        await publish(
          'veil-relay',
          BootstrapInvite(
            publicKey: regular.invite.publicKey,
            nonce: regular.invite.nonce,
            algo: regular.invite.algo,
            transport: 'tcp://[::1]:${regular.port}',
          ).toUri(),
        );
      }
      await barrier('relay-started');
      pin = BootstrapInvite.parse(await marker('veil-relay', 0).readAsString());
      final target = Uri.parse(pin.transport!);
      expect(target.scheme, 'tcp');
      expect(target.host, '::1');
      expect(ids, isNot(contains(pin.nodeId)));
      path = await StandGate.open(target.port);
      await registerStandRelay(pin, client, path);
    } else {
      path.cut();
      await barrier('relay-cut');
      if (index == 0) await stopRelay();
    }
    await wait('relay online=$online', () async {
      final live = (await client.mailboxPeers()).where((p) => p.isActive);
      return live.any((p) => p.nodeId == pin.nodeId) == online;
    });
    await verifyRoutes(online ? pin.nodeId : null);
    await barrier(online ? 'relay-admitted' : 'relay-removed');
  }

  await exerciseMeshParticipant(
    setRoomRelay: Platform.environment['XV_NG_RETURN_RELAY'] == '1'
        ? setRoomRelay
        : null,
    setThirdPathOffline: Platform.environment['XV_NG_ROOM_OUTAGE'] == '1'
        ? isolateThird
        : null,
    stand: stand,
    group: group,
    client: client,
    index: index,
    ids: ids,
    gid: gid,
    video: true,
    barrier: barrier,
    waitFor: wait,
  );
  await verifyRoutes();
  await barrier('verified');
}
