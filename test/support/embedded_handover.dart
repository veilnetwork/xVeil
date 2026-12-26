import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/features/groups/group_routes.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';

import 'android_nostr.dart';
import 'isolated_chat.dart';
import 'stand_gate.dart';
import 'stand_relay.dart';

/// Keep both profiles running across route changes. Only the fixtures change
/// connectivity. Do not drain mail, wake the outbox or trigger a new sync.
Future<void> exerciseEmbeddedHandover({
  required IsolatedChatStand stand,
  required void Function(bool) denyFirstPull,
  required List<GroupService> groups,
  required List<VeilFlutterTransport> clients,
  required List<HiddenVolumeStorage> stores,
  required List<MessagingService> chats,
  required AndroidNostrStand nostr,
  required List<NostrChats> mail,
  required Future<void> Function(String) disconnect,
  required Future<void> Function() restoreMesh,
  required bool Function() meshUp,
  required bool Function() bothUp,
  required List<StandGate> inbound,
  required Future<String> Function(int)? probe,
  required Future<void> Function(
    Future<void> Function(GroupService, HiddenVolumeStorage) verify,
  )
  verifyOffline,
}) async {
  final clock = Stopwatch()..start();
  var nextTrace = Duration.zero;
  Future<void> trace({bool force = false}) async {
    if (probe == null || (!force && clock.elapsed < nextTrace)) return;
    nextTrace = clock.elapsed + const Duration(seconds: 1);
    for (final i in [0, 1]) {
      final status = await probe(i);
      final gate = inbound[i];
      stdout.writeln(
        'Mesh probe ${clock.elapsedMilliseconds}ms #$i $status '
        'links=${gate.links.length ~/ 2} serviceBytes=${gate.forwardedBytes}',
      );
    }
  }

  Future<void> until(String stage, Future<bool> Function() ready) async {
    final start = clock.elapsed;
    while (!await ready()) {
      if ((clock.elapsed - start).inSeconds >= 100) fail(stage);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    stdout.writeln('Handover ${clock.elapsed.inSeconds}s $stage');
  }

  final ids = [for (final g in groups) g.selfId];
  int accepted() =>
      nostr.accepted.values.fold(0, (n, events) => n + events.length);
  Future<void> checkNostr(bool allowed) async {
    for (final i in [0, 1]) {
      final route = chats[i].nostrRouteFor!(ids[1 - i])!;
      expect(route.groups, isTrue);
      expect(await route.allowed(), allowed);
    }
  }

  Future<void> meshOnly({bool online = false}) async {
    expect(nostr.online, online);
    for (final i in [0, 1]) {
      final peer = (await clients[i].mailboxPeers())
          .where((p) => p.isActive)
          .single;
      expect(peer.nodeId, ids[1 - i]);
      expect(isYggdrasilTransport(peer.transport), isTrue);
      expect(peer.relayCapable, isNot(true));
    }
    await checkNostr(false);
  }

  Future<void> noPeers() async {
    expect(meshUp(), isFalse);
    for (final client in clients) {
      expect((await client.mailboxPeers()).where((p) => p.isActive), isEmpty);
    }
  }

  await meshOnly();
  final gid = await groups.first.createGroup('Changing routes');
  expect(
    await groups.first.addControlOp(
      gid,
      ControlOp.addMember,
      target: ids.last,
      role: GroupRole.member,
    ),
    isTrue,
  );
  await until(
    'mesh membership',
    () async => (await groups.last.stateOf(gid))?.isMember(ids.last) == true,
  );
  final room = await stand.exerciseChannel(
    groups.first,
    groups.last,
    ids.last,
    until,
  );
  final streams = <NodeId, NodeId?>{gid: null, room.space: room.channel};
  // Use exactly the reader shown by the group and channel settings tile.
  Future<void> checkPanel({
    required bool mesh,
    required bool relay,
    bool denied = false,
    bool? pending,
  }) async {
    for (final i in [0, 1]) {
      for (final entry in streams.entries) {
        final routes = await GroupRoutes.read(
          service: groups[i],
          group: entry.key,
          channel: entry.value,
          client: clients[i],
          messaging: chats[i],
          chats: mail[i],
        );
        expect(routes, isNotNull);
        if (pending != null) {
          expect(routes!.syncPending, pending);
          expect(routes.community, entry.value != null);
        }
        expect(routes!.direct, mesh ? 1 : 0);
        expect(routes.yggdrasil, mesh ? 1 : 0);
        expect(routes.withoutDirect, mesh ? 0 : 1);
        expect(routes.relay, relay);
        expect(routes.filesUnknown, 0);
        expect(routes.filesDenied, denied && mesh && i == 0 ? 1 : 0);
        expect(routes.paused, relay ? 1 : 0);
        if (pending == true) {
          // A refused write can arrive between queuing and inspection.
          // The queued state remains visible with either relay outcome.
          expect(
            routes.mailboxes! + routes.rejected + routes.unconfirmed +
                routes.waiting,
            1,
          );
        } else {
          expect(routes.mailboxes, mesh || relay ? 0 : 1);
        }
      }
    }
    stdout.writeln('Handover panel mesh=$mesh relay=$relay denied=$denied');
  }

  final expected = <NodeId, Set<(String, String, NodeId)>>{};
  for (final entry in streams.entries) {
    final rows = await groups.first.messagesOf(
      entry.key,
      channelId: entry.value,
    );
    expect(rows, hasLength(entry.value == null ? 0 : 2));
    expected[entry.key] = {for (final m in rows) (m.ref, m.body, m.author)};
  }

  Future<void> post(String stage) async {
    for (final entry in streams.entries) {
      for (final i in [0, 1]) {
        final body = '$stage ${entry.value == null ? "group" : "channel"} $i';
        expect(
          await groups[i].postMessage(entry.key, body, channelId: entry.value),
          isTrue,
        );
        final row = (await groups[i].messagesOf(
          entry.key,
          channelId: entry.value,
        )).singleWhere((m) => m.body == body);
        expect(row.author, ids[i]);
        expect(expected[entry.key]!.add((row.ref, body, row.author)), isTrue);
      }
    }
  }

  Future<bool> matchesHistory(
    GroupService reader,
    HiddenVolumeStorage store,
  ) async {
    for (final entry in streams.entries) {
      final rows = await reader.messagesOf(entry.key, channelId: entry.value);
      final want = expected[entry.key]!;
      if (rows.length < want.length) return false;
      expect(rows.map((m) => (m.ref, m.body, m.author)), unorderedEquals(want));
    }
    return (await store.pendingOutboxFrames()).isEmpty;
  }

  Future<bool> converged() async {
    for (final i in [0, 1]) {
      if (!await matchesHistory(groups[i], stores[i])) return false;
    }
    return true;
  }

  denyFirstPull(true);
  await checkPanel(mesh: true, relay: false, denied: true);
  await post('mesh');
  await until('mesh histories and receipts', converged);
  await checkPanel(mesh: true, relay: false, denied: true);
  denyFirstPull(false);
  await meshOnly();
  await checkPanel(mesh: true, relay: false);
  // Keep the signed addresses and both uplinks. Fail only the inbound
  // loopback adapters, including any attempts in the opposite direction.
  expect(inbound.any((gate) => gate.links.isNotEmpty), isTrue);
  nostr.online = true;
  await meshOnly(online: true);
  for (final gate in inbound) {
    gate.cut();
  }
  await until('sessions lost with both neighbours online', () async {
    expect(bothUp(), isTrue);
    for (final client in clients) {
      if ((await client.mailboxPeers()).any((p) => p.isActive)) return false;
    }
    return true;
  });
  await checkNostr(true);
  final fallback = accepted();
  final partialStarted = clock.elapsed;
  final longOutage = Platform.environment['XV_NG_LONG_OUTAGE'] == '1';
  await post('partial');
  await until('partial outage Nostr histories and receipts', converged);
  expect(accepted(), greaterThan(fallback));
  await checkPanel(mesh: false, relay: false);
  if (longOutage) {
    // Outlive both the live inbox window and the slowest observed restart.
    // No OS network event, manual resubscription or outbox wake.
    for (final second in [35, 85]) {
      final due = partialStarted + Duration(seconds: second);
      while (clock.elapsed < due) {
        expect(bothUp(), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      await checkNostr(true);
      final previous = accepted();
      final start = clock.elapsed;
      await post('partial-$second');
      await until('Nostr after ${second}s without a session', () async {
        expect(bothUp(), isTrue);
        return converged();
      });
      expect(accepted(), greaterThan(previous));
      await checkPanel(mesh: false, relay: false);
      stdout.writeln(
        'Handover fallback at ${(start - partialStarted).inSeconds}s '
        'settled in ${(clock.elapsed - start).inMilliseconds}ms',
      );
    }
  }
  expect(bothUp(), isTrue);
  for (final gate in inbound) {
    gate.resume();
  }
  await until('direct sessions restored with Nostr online', () async {
    expect(bothUp(), isTrue);
    for (final i in [0, 1]) {
      if (!(await clients[i].peerPnetStatus(ids[1 - i].bytes)).admitted) {
        return false;
      }
    }
    return true;
  });
  await meshOnly(online: true);
  await checkPanel(mesh: true, relay: false);
  final restored = accepted();
  await post('recovered');
  await until('preferred mesh histories and receipts', converged);
  await meshOnly(online: true);
  expect(accepted(), restored);
  nostr.online = false;
  await disconnect('mesh disconnected before Nostr');
  await noPeers();
  final before = accepted();
  nostr.online = true;
  await checkNostr(true);
  final reads = nostr.endpointReads;
  final replies = nostr.liveReplies;
  final started = clock.elapsed;
  await post('nostr');
  await until('Nostr histories and receipts', converged);
  // Only test live renewal when the second outage lands well inside
  // the first 30-second window. Slower route changes use ordinary polling.
  if (started - partialStarted < const Duration(seconds: 20)) {
    expect(nostr.endpointReads - reads, greaterThanOrEqualTo(2));
    expect(clock.elapsed - started, lessThan(const Duration(seconds: 30)));
  }
  stdout.writeln(
    'Handover Nostr after full outage ${(clock.elapsed - started).inMilliseconds}ms '
    'recentReads=${nostr.endpointReads - reads} liveEvents=${nostr.liveReplies - replies}',
  );
  await noPeers();
  expect(accepted(), greaterThan(before));
  await checkPanel(mesh: false, relay: false);
  nostr.online = false;

  // No usable path during each outage. Keep the batches distinct
  // so stale confirmations cannot satisfy a later recovery.
  Future<void> queue(String stage) async {
    await noPeers();
    expect(nostr.online, isFalse);
    await post(stage);
    await until('$stage queued on both profiles', () async {
      for (final i in [0, 1]) {
        final pending = await stores[i].pendingOutboxFrames();
        for (final id in streams.keys) {
          if (!pending.any(
            (r) =>
                r.peerHex == ids[1 - i].hex &&
                r.frameId.startsWith('grp:${id.hex}:'),
          )) {
            return false;
          }
        }
      }
      return true;
    });
    await noPeers();
    await checkPanel(mesh: false, relay: false, pending: true);
    for (final entry in streams.entries) {
      for (final i in [0, 1]) {
        final rows = await groups[i].messagesOf(
          entry.key,
          channelId: entry.value,
        );
        final visible = expected[entry.key]!.where(
          (m) => m.$3 == ids[i] || !m.$2.startsWith('$stage '),
        );
        expect(
          rows.map((m) => (m.ref, m.body, m.author)),
          unorderedEquals(visible),
        );
      }
    }
  }

  // Cut WSS after successful delivery, then require actual negative OK
  // responses. Neither a stale subscription nor a new user send can rescue
  // the next batch. Only the outbox and the normal inbox schedule are live.
  final rejectedBefore = Map.of(nostr.refusedByLabel);
  final acceptedBefore = accepted();
  await queue('nostr-return');
  await until(
    'Nostr refused offline writes',
    () async =>
        nostr.refusedByLabel.entries
            .where((e) => e.value - (rejectedBefore[e.key] ?? 0) >= 2)
            .length >=
        2,
  );
  expect(accepted(), acceptedBefore);
  await noPeers();
  final retryStarted = clock.elapsed;
  final retryReads = nostr.endpointReads;
  nostr.online = true;
  await until('Nostr alone drained offline queues', converged);
  await noPeers();
  expect(accepted() - acceptedBefore, greaterThanOrEqualTo(4));
  // Leave room for the first ordinary outbox retry in the existing window.
  if (retryStarted - partialStarted < const Duration(seconds: 15)) {
    expect(nostr.endpointReads - retryReads, greaterThanOrEqualTo(2));
    expect(clock.elapsed - retryStarted, lessThan(const Duration(seconds: 30)));
  }
  stdout.writeln(
    'Handover Nostr queue recovery ${(clock.elapsed - retryStarted).inMilliseconds}ms '
    'recentReads=${nostr.endpointReads - retryReads}',
  );
  await checkPanel(mesh: false, relay: false);
  nostr.online = false;

  final parent = await Directory.systemTemp.createTemp('xv-temporary-');
  addTearDown(() => parent.delete(recursive: true));
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv6, 0);
  final port = socket.port;
  await socket.close();
  final temporary = await VolunteerRelay.startFixture(
    parent: parent,
    port: port,
    seconds: 180,
    identity: await File(
      'test/native/fixtures/ratchet_state_identity_2.toml',
    ).readAsString(),
    permitted: () => true,
    lib: stand.lib,
  );
  addTearDown(temporary.stop);
  await queue('temporary');
  final temporaryPaths = <StandGate>[];
  for (final client in clients) {
    final path = await StandGate.open(port);
    temporaryPaths.add(path);
    await registerStandRelay(temporary.invite, client, path);
  }
  await expectOnlyStandRelay(clients, temporary.invite);
  await checkNostr(false);
  await until('temporary relay histories and receipts', converged);
  await expectOnlyStandRelay(clients, temporary.invite);
  await checkPanel(mesh: false, relay: true);
  for (final path in temporaryPaths) {
    path.cut();
  }
  await temporary.stop();
  Future<bool> disconnected() async {
    for (final client in clients) {
      if ((await client.mailboxPeers()).any((p) => p.isActive)) return false;
    }
    return true;
  }

  await until('temporary relay gone', disconnected);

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
  expect(regular.invite.nodeId, isNot(temporary.invite.nodeId));
  final paths = <StandGate>[];
  for (final client in clients) {
    final gate = await StandGate.open(regular.port);
    paths.add(gate);
    gate.cut();
    await registerStandRelay(regular.invite, client, gate);
  }
  await until(
    'both relay dials refused',
    () async => paths.every((p) => p.refused > 0),
  );
  await queue('regular');
  for (final path in paths) {
    path.resume();
  }
  await expectOnlyStandRelay(clients, regular.invite);
  await checkNostr(false);
  await until('Veil histories and receipts', converged);
  await expectOnlyStandRelay(clients, regular.invite);
  expect(meshUp(), isFalse);
  expect(nostr.online, isFalse);
  await checkPanel(mesh: false, relay: true);
  for (final path in paths) {
    path.cut();
  }
  await regular.stop();
  await until('regular relay gone', disconnected);
  final deposits = accepted();
  await queue('return');
  await trace(force: true);
  await restoreMesh();
  stdout.writeln(
    'Handover ${clock.elapsed.inSeconds}s both neighbours restored',
  );
  await until('mesh readmitted without relays', () async {
    await trace();
    if (!meshUp()) return false;
    for (final i in [0, 1]) {
      if (!(await clients[i].peerPnetStatus(ids[1 - i].bytes)).admitted) {
        return false;
      }
    }
    return true;
  });
  await meshOnly();
  await trace(force: true);
  await until('restored mesh histories and receipts', converged);
  await meshOnly();
  await checkPanel(mesh: true, relay: false, pending: false);
  expect(accepted(), deposits);
  expect(expected[gid], hasLength(longOutage ? 20 : 16));
  expect(expected[room.space], hasLength(longOutage ? 22 : 18));
  await verifyOffline((group, store) async {
    expect(await matchesHistory(group, store), isTrue);
  });
  stdout.writeln(
    'Handover ${clock.elapsed.inSeconds}s offline histories and empty queues',
  );
}
