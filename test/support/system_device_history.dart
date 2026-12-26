import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';

import 'device_cloud.dart';
import 'isolated_chat.dart';
import 'mesh_history.dart';
import 'stand_gate.dart';

Future<void> exerciseSystemDeviceHistory(DynamicLibrary lib) async {
  final env = Platform.environment;
  final stand = IsolatedChatStand(lib, [
    env['XV_YGG_A'] ?? '201::1',
    env['XV_YGG_B'] ?? '201::2',
  ]);
  final clock = Stopwatch()..start();
  Future<void> wait(String stage, Future<bool> Function() ready) async {
    final until = clock.elapsed + const Duration(seconds: 60);
    while (!await ready()) {
      if (clock.elapsed >= until) fail(stage);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    stdout.writeln('Device history $stage at ${clock.elapsedMilliseconds} ms');
  }

  final paths = <String>[];
  final ids = <NodeId>[];
  late NodeId gid;
  late Map<String, Uint8List> queued;
  for (var round = 0; round < 3; round++) {
    final nodes = [
      await stand.start(0),
      await stand.start(
        1,
        listenPort: int.tryParse(env['XV_YGG_PORT'] ?? '') ?? 0,
      ),
    ];
    if (round == 0) {
      paths.addAll(nodes.map((n) => n.path));
      ids.addAll(nodes.map((n) => n.invite.nodeId));
    }
    final chats = [
      for (final (i, node) in nodes.indexed)
        await stand.chatWithId(
          node.client,
          paths[i],
          ids[1 - i],
          reopen: round != 0,
        ),
    ];
    final left = chats.first.store;
    final right = chats.last.store;
    final profiles = <MeshHistory>[];
    for (final (i, node) in nodes.indexed) {
      expect(node.invite.nodeId, ids[i]);
      expect(await node.client.peers(), isEmpty);
      // Distinct plugin instances for two profiles sharing a single isolate.
      // Rebuild both with empty defaults to verify journal replay.
      SharedPreferences.setMockInitialValues({});
      if (round == 0 && i == 0) await MeshHistory.seed(left);
      final profile = await MeshHistory.open(
        lib,
        await File(
          'test/native/fixtures/ratchet_state_identity_$i.toml',
        ).readAsString(),
        ids[i],
        node.client,
        chats[i].store,
        chats[i].service,
        preferences: await SharedPreferences.getInstance(),
      );
      addTearDown(profile.scope.dispose);
      profiles.add(profile);
    }
    final source = profiles.first, replica = profiles.last;
    final primary = source.group, secondary = replica.group;
    Future<bool> drained() => deviceQueuesEmpty(left, right);
    Future<Map<String, Uint8List>> frames() async => {
      for (final frame in await right.pendingOutboxFrames())
        if (frame.peerHex == ids.first.hex &&
            frame.frameId.startsWith('grp:${gid.hex}:'))
          frame.frameId: frame.wire,
    };
    final gate = await StandGate.open(
      int.tryParse(env['XV_YGG_BRIDGE'] ?? '') ?? nodes.last.port,
    );
    Future<void> connect() async {
      final endpoint = nodes.last.invite;
      final port = gate.port;
      await nodes.first.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: endpoint.publicKey,
          nonce: endpoint.nonce,
          algo: endpoint.algo,
          transport: 'tcp://[::1]:$port',
        ).toUri(),
      );
      await wait('direct session', () async {
        for (final (i, node) in nodes.indexed) {
          if (!(await node.client.peerPnetStatus(ids[1 - i].bytes)).admitted) {
            return false;
          }
          expect(
            (await node.client.peers())
                .where((p) => p.isActive)
                .map((p) => p.nodeId),
            [ids[1 - i]],
          );
        }
        return true;
      });
      for (final (i, chat) in chats.indexed) {
        chat.service.onDirectSessionUp(ids[1 - i]);
      }
    }

    Future<void> requestHistory() async {
      final key = 'device.history.served.v1:${ids.last.hex}';
      final floor = int.parse(await left.getSetting(key) ?? '0');
      expect(await replica.request(ids.first), isTrue);
      // The service writes this before walking the conversation. Check
      // the actual projection and receipts separately after it advances.
      await wait(
        'source accepted fresh history request',
        () async => int.parse(await left.getSetting(key) ?? '0') > floor,
      );
    }

    Future<void> checkBoth() async {
      await wait(
        'bidirectional history and receipts round $round',
        () async =>
            await MeshHistory.mismatch(left, 3, updated: true) == null &&
            await MeshHistory.mismatch(right, 3, updated: true) == null &&
            profiles.every((p) => p.russian && p.reactionsHidden) &&
            await drained(),
      );
    }

    if (round == 0) {
      await connect();
      await linkStandDevices(primary, secondary, left, wait);
      gid = NodeId.fromHex((await primary.deviceGroupIdHex())!);
      expect(replica.russian, isFalse);
      await source.setLocale();
      await wait(
        'initial projection',
        () async =>
            replica.russian &&
            await MeshHistory.mismatch(right, 2) == null &&
            await drained(),
      );
      gate.cut();
      await wait(
        'partition',
        () async =>
            !(await nodes.last.client.peerPnetStatus(
              ids.first.bytes,
            )).admitted &&
            !(await nodes.first.client.peerPnetStatus(ids.last.bytes)).admitted,
      );
      await MeshHistory.seed(left, extra: true);
      await replica.hideReactions();
      await wait(
        'offline preference queued',
        () async => (await frames()).isNotEmpty,
      );
      queued = await frames();
      expect(await MeshHistory.mismatch(right, 2), isNull);
    } else {
      for (final profile in profiles) {
        expect(await profile.group.deviceGroupIdHex(), gid.hex);
      }
      if (round == 1) {
        final restored = await frames();
        for (final entry in queued.entries) {
          expect(restored[entry.key], orderedEquals(entry.value));
        }
        expect(source.reactionsHidden, isFalse);
        expect(await MeshHistory.mismatch(left, 3), isNull);
        expect(await MeshHistory.mismatch(right, 2), isNull);
        await wait(
          'offline settings restored',
          () async => replica.russian && replica.reactionsHidden,
        );
        await connect();
        await requestHistory();
        await wait(
          'missing unread message and setting',
          () async =>
              await MeshHistory.mismatch(right, 3) == null &&
              source.reactionsHidden &&
              await drained(),
        );
        // A repeated history request must keep the original message IDs
        // and the new read position after the second offline restart.
        await replica.updateOnPhone();
        await checkBoth();
        await requestHistory();
        var since = clock.elapsed;
        await wait('repeat receipts settled', () async {
          if (!await drained()) since = clock.elapsed;
          return clock.elapsed - since >= const Duration(seconds: 2);
        });
      }
      await checkBoth();
      if (round == 2) {
        for (final node in nodes) {
          expect(await node.client.peers(), isEmpty);
        }
      }
    }
    for (final profile in profiles) {
      profile.scope.dispose();
    }
    for (final chat in chats) {
      await chat.close();
    }
    for (final node in nodes) {
      await node.stop();
    }
  }
}
