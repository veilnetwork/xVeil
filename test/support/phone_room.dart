import 'dart:ffi';
import 'dart:io';

import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/call_bitrate_adapter.dart';
import 'package:xveil/state/group_service.dart';

import 'mesh_room_engine.dart';

Future<void> roomWait(String stage, Future<bool> Function() ready) async {
  final watch = Stopwatch()..start();
  while (!await ready()) {
    if (watch.elapsed.inSeconds >= 75) throw StateError('timeout at $stage');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

// Android is 0. The host processes are 1 (caller) and 2. Only invitations,
// the group ID and synchronization markers use the trusted test harness.
Future<void> phoneRoom({
  required int index,
  required DynamicLibrary lib,
  required EmbeddedYggdrasil mesh,
  required VeilFlutterTransport client,
  required HiddenVolumeStorage store,
  required GroupService group,
  required Future<List<String>> Function(String, String) sync,
}) async {
  await roomWait('uplink', () async => mesh.listener.canAdvertise);
  final me = BootstrapInvite.parse(await client.createInvite());
  final own = mesh.listener.invitationFor(me, me)!;
  final invites = (await sync(
    'invites',
    own.toUri(),
  )).map(BootstrapInvite.parse).toList();
  final ids = invites.map((i) => i.nodeId).toList();
  if (invites.length != 3 ||
      ids.toSet().length != 3 ||
      ids[index] != me.nodeId ||
      invites.any(
        (i) =>
            !isCanonicalYggdrasilEndpoint(i.transport!) ||
            Uri.parse(i.transport!).port != 9000,
      )) {
    throw StateError('room invitations');
  }
  final peers = {
    for (final i in invites)
      if (i.nodeId != me.nodeId) i.nodeId: i,
  };
  for (final entry in peers.entries) {
    await store.upsertContact(
      Contact(nodeId: entry.key, status: ContactStatus.accepted),
    );
    await mesh.acceptSignedEndpoint(entry.value, entry.key, () async => true);
  }
  await sync('configured', '');
  for (final invite in peers.values) {
    if (!mesh.listensFor(invite)) await client.joinP2PEndpoint(invite.toUri());
  }
  Future<bool> direct() async {
    final active = (await client.mailboxPeers()).where((p) => p.isActive);
    if (active.length != 2 || active.map((p) => p.nodeId).toSet().length != 2) {
      return false;
    }
    for (final p in active) {
      if (p.relayCapable == true ||
          !peers.containsKey(p.nodeId) ||
          peers[p.nodeId]!.transport != p.transport ||
          !await client.mailboxPeerAdmitted(p.nodeId)) {
        return false;
      }
    }
    return true;
  }

  await roomWait('two direct sessions', direct);
  await sync('admitted', '');
  String created = '';
  if (index == 1) {
    final gid = await group.createGroup('Phone room');
    for (final peer in peers.keys) {
      if (!await group.addControlOp(
        gid,
        ControlOp.addMember,
        target: peer,
        role: GroupRole.member,
      )) {
        throw StateError('add room member');
      }
    }
    created = gid.hex;
  }
  final gid = NodeId.fromHex((await sync('group', created))[1]);
  await roomWait('roster', () async {
    final state = await group.stateOf(gid);
    return state != null && ids.every(state.isMember);
  });
  final (calls, engine) = startMeshRoom(
    lib,
    group,
    client,
    (peer) async => peers.containsKey(peer),
  );
  try {
    await sync('ring', '');
    if (index == 1) {
      if (!await calls.startCall(gid, CallMedia(audio: true, video: true))) {
        throw StateError('start call');
      }
    } else {
      await roomWait(
        'ringing',
        () async => calls.current?.status == GroupCallStatus.ringing,
      );
      if (!await calls.join()) throw StateError('join call');
    }
    await roomWait(
      'channels',
      () async =>
          calls.current?.status == GroupCallStatus.active &&
          engine.videoRunning &&
          engine.peers.length == 2 &&
          peers.keys.every(engine.peers.containsKey),
    );
    final id = calls.current!.callId;
    final links = Map.of(engine.peers);
    void check() {
      if (calls.current?.callId != id ||
          calls.current?.status != GroupCallStatus.active ||
          !engine.videoRunning ||
          links.entries.any((e) => !identical(engine.peers[e.key], e.value))) {
        throw StateError('room or direct channel replaced');
      }
    }

    await sync('active', '');
    // Fixed payloads keep all senders at the same rate. The optional
    // stress run reproduces the original increasing packet sizes.
    final stress =
        const bool.fromEnvironment('PROBE_STRESS') ||
        Platform.environment['XV_ROOM_STRESS'] == 'true';
    const ticks = 250;
    // Drive the highest rung under pressure at the stand's 25 fps.
    // The test engine has no encoder, so size RTP payloads explicitly.
    final budget =
        CallBitrateAdapter(baseBitrateKbps: 150, baseFps: 25, initialLevel: 0)
          ..constrainSource(
            floor: false,
            paused: false,
            pressuredDirectPeers: links.length,
          );
    final videoBytes = 12 + budget.target.maxBitrateKbps * 1000 ~/ (8 * 25);
    int audio(int sender, int i) => stress ? 64 + sender * ticks + i : 96;
    int video(int sender, int i) =>
        stress ? 814 + sender * (ticks ~/ 2) + i ~/ 2 : videoBytes;
    int packet(int stream, int seq, int size) =>
        (stream << 28) | (seq << 12) | size;
    final clock = Stopwatch()..start();
    await paceMeshMedia(clock, ticks ~/ 50, (i) {
      check();
      for (final m in links.values) {
        m.sendRoomPacket(index + 1, i + 1, audio(index, i));
        if (i.isEven) {
          m.sendRoomPacket(index + 4, i ~/ 2 + 1, video(index, i));
        }
      }
    });
    await sync('sent', stress ? 'stress' : '$videoBytes');
    final drain = Stopwatch()..start();
    while (links.values.any((m) => m.received.length < 375) &&
        drain.elapsed < const Duration(seconds: 5)) {
      check();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final reports = <String>[];
    var complete = true;
    for (final entry in links.entries) {
      final sender = ids.indexOf(entry.key);
      final expected = {
        for (var i = 0; i < ticks; i++)
          packet(sender + 1, i + 1, audio(sender, i)),
        for (var i = 0; i < ticks; i += 2)
          packet(sender + 4, i ~/ 2 + 1, video(sender, i)),
      };
      final packets = entry.value.received;
      final missing = expected.difference(packets.toSet());
      reports.add(
        '$sender->$index received=${packets.length} missing=${missing.length} '
        'audio=${missing.where((p) => p >> 28 <= 3).length} '
        'video=${missing.where((p) => p >> 28 > 3).length}',
      );
      if (packets.length != expected.length || missing.isNotEmpty) {
        complete = false;
      }
    }
    await sync('received', reports.join(' '));
    if (!complete) throw StateError('RTP: ${reports.join(" ")}');
    check();
    if (!await direct()) throw StateError('lost direct route');
    await sync('verified', '');
    if (index == 0) {
      await calls.leave();
    } else {
      await roomWait(
        'phone left',
        () async => !engine.peers.containsKey(ids[0]),
      );
      if (engine.peers.length != 1 || calls.current?.callId != id) {
        throw StateError('remaining pair');
      }
    }
    await sync('pair', '');
    if (index == 2) await calls.leave();
    if (index == 1) {
      await roomWait('last member left', () async => engine.peers.isEmpty);
      await calls.leave();
    }
    await sync('finished', '');
  } finally {
    await calls.dispose();
    engine.releaseCallbacks();
  }
}
