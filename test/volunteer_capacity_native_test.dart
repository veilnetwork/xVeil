import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_ffi.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/veil_stack.dart' show localEndpointPlanFor;
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/volunteer_session.dart';

import 'support/isolated_chat.dart';

Future<void> waitFor(
  String reason,
  Future<bool> Function() ready, {
  int timeout = 35,
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < Duration(seconds: timeout)) {
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  fail(reason);
}

// The local admin protocol reports the live dispatcher gates. Neither the
// config text nor the advertised relay speed proves what a reload installed.
Future<Map<String, dynamic>> bandwidth(String path) async {
  final socket = await Socket.connect(
    InternetAddress(path, type: InternetAddressType.unix),
    0,
    timeout: const Duration(seconds: 3),
  );
  try {
    socket.writeln(
      jsonEncode({
        'version': 1,
        'command': {'command': 'bandwidth'},
      }),
    );
    await socket.flush();
    final line = await socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 3));
    final response = jsonDecode(line) as Map;
    expect(response['error'], isNull);
    final stats = response['result'] as Map<String, dynamic>;
    expect(stats['type'], 'bandwidth');
    // Despite their legacy names, both limits are in KiB/s.
    for (final direction in ['inbound', 'outbound']) {
      expect(
        stats['${direction}_limit_kbps'],
        125,
        reason: '$direction must allow 128000 bytes per second',
      );
    }
    return stats;
  } finally {
    socket.destroy();
  }
}

void main() {
  final burst = Platform.environment['XV_VOLUNTEER_SATURATE'] ?? '0';
  if (!['0', '1', 'restart'].contains(burst)) {
    throw ArgumentError('Use 0, 1 or restart for XV_VOLUNTEER_SATURATE');
  }
  final saturate = burst != '0';
  final seconds = int.parse(
    Platform.environment['XV_VOLUNTEER_LOAD_SECONDS'] ?? '0',
  );
  if (saturate && seconds != 0) {
    throw ArgumentError('Choose either a burst or a sustained load');
  }
  if (seconds != 0) RangeError.checkValueInInterval(seconds, 30, 480);
  final library = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  test(
    'full volunteer forwards chat and admits a waiting peer after a departure',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(library!));
      final parent = await Directory.systemTemp.createTemp('xv-cap-');
      addTearDown(() => parent.delete(recursive: true));
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv6, 0);
      final port = socket.port;
      await socket.close();
      var plugged = true;
      late VolunteerRelay relay;
      final session = VolunteerSession(
        power: () async => plugged,
        regular: () async => null,
        join: (_) async {},
        delay: Duration.zero,
        boot: (_, allowed) async => relay = await VolunteerRelay.startFixture(
          parent: parent,
          port: port,
          seconds: 240 + seconds,
          lib: lib,
          permitted: allowed,
          identity: await File(
            'test/native/fixtures/ratchet_state_identity_2.toml',
          ).readAsString(),
        ),
      );
      addTearDown(() async {
        await session.stop();
        session.dispose();
      });
      await session.start(InternetAddress.loopbackIPv6);
      expect(session.phase, VolunteerPhase.running);
      final home = (await parent.list().single).path;
      final plan = localEndpointPlanFor(
        Platform.operatingSystem,
        runtimeDir: home,
      );
      if (!plan.loopbackTcp) await bandwidth(plan.adminSocket(home));
      final control = await veil.VeilClient.connect(plan.ipcSocket(home));
      addTearDown(control.close);
      expect(NodeId(await control.nodeId()), relay.invite.nodeId);

      Future<Set<NodeId>> live() async {
        final rows = await control.peers();
        expect(rows.length, lessThanOrEqualTo(8));
        return {
          for (final p in rows)
            if (p.state == veil.VeilPeerState.active) NodeId(p.nodeId),
        };
      }

      final stand = IsolatedChatStand(
        lib,
        List.generate(9, (i) => '201::${i + 1}'),
      );
      const fixtures = [
        'native/fixtures/ratchet_state_identity_0',
        'native/fixtures/ratchet_state_identity_1',
        'native/fixtures/public_discovery_identity_0',
        'native/fixtures/public_discovery_identity_1',
        'native/fixtures/public_discovery_identity_2',
        'native/fixtures/cloud_document_identity',
        'e2e/fixtures/relay_identity_0',
        'e2e/fixtures/relay_identity_1',
        'e2e/fixtures/relay_identity_2',
      ];
      final clients = [
        for (var i = 0; i < fixtures.length; i++)
          await stand.start(i, identityFixture: 'test/${fixtures[i]}.toml'),
      ];
      Future<void> checkRoute(int index) async {
        final peers = await clients[index].client.peers();
        expect(peers.where((p) => p.isActive).map((p) => p.nodeId), [
          relay.invite.nodeId,
        ]);
      }

      final ids = clients.map((n) => n.invite.nodeId).toList();
      expect({...ids, relay.invite.nodeId}, hasLength(10));
      for (final n in clients.take(8)) {
        await n.client.joinInvite(relay.invite.toUri());
      }
      await waitFor(
        'Eight clients could not join',
        () async => (await live()).length == 8,
      );
      final occupied = ids.take(8).toSet();
      expect(await live(), occupied);
      final alice = clients.first, bob = clients[1], waiting = clients.last;
      var left = await stand.chat(alice.client, alice.path, bob.invite);
      var right = await stand.chat(bob.client, bob.path, alice.invite);
      final pending = await stand.chat(
        waiting.client,
        waiting.path,
        alice.invite,
      );
      await left.store.upsertContact(
        Contact(nodeId: ids.last, status: ContactStatus.accepted),
      );
      await waiting.client.joinInvite(relay.invite.toUri());
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(await live(), occupied);
      }
      await pending.service.sendText(ids.first, 'waiting for capacity');
      final queued = (await pending.store.loadMessages(ids.first.hex)).single;
      expect(queued.status, isNot(MessageStatus.delivered));
      expect(await left.store.loadMessageById(ids.last.hex, queued.id), isNull);

      await left.service.sendText(ids[1], 'at capacity');
      final first = (await left.store.loadMessages(ids[1].hex)).single;
      await waitFor(
        'Chat interrupted at capacity',
        () async =>
            (await right.store.loadMessageById(
                  ids.first.hex,
                  first.id,
                ))?.body ==
                first.body &&
            (await left.store.loadMessageById(ids[1].hex, first.id))?.status ==
                MessageStatus.delivered,
      );
      expect(await live(), occupied);

      await checkRoute(0);
      await checkRoute(1);
      await clients[7].stop();
      await waitFor(
        'Slot did not reopen',
        () async => !(await live()).contains(ids[7]),
      );
      await waitFor(
        'Waiting client was not admitted',
        () async => (await live()).contains(ids.last),
      );
      occupied
        ..remove(ids[7])
        ..add(ids.last);
      expect(await live(), occupied);
      // Admission must resume delivery before the explicit replay below.
      await waitFor(
        'Queued message or receipt lost',
        () async =>
            (await left.store.loadMessageById(ids.last.hex, queued.id))?.body ==
                queued.body &&
            (await pending.store.loadMessageById(
                  ids.first.hex,
                  queued.id,
                ))?.status ==
                MessageStatus.delivered,
      );
      await pending.service.reconcileOnConnect();
      expect(
        (await left.store.loadMessages(ids.last.hex)).single.id,
        queued.id,
      );
      await checkRoute(0);
      await checkRoute(clients.length - 1);
      expect(await live(), occupied);
      if (seconds > 0 || saturate) {
        expect(
          plan.loopbackTcp,
          isFalse,
          reason: 'Load accounting requires a Unix admin socket',
        );
        final watch = Stopwatch()..start();
        final before = await bandwidth(plan.adminSocket(home));
        final sent = <String>{first.body};
        int checkCounters(Map<String, dynamic> sample, {bool report = false}) {
          final budget = 256000 + watch.elapsedMicroseconds * 128000 ~/ 1000000;
          var dropped = 0;
          for (final side in ['inbound', 'outbound']) {
            int delta(String key) =>
                (sample['${side}_$key'] as int) -
                (before['${side}_$key'] as int);
            final accepted = delta('total_bytes');
            final rejected = delta('dropped_bytes');
            expect(accepted, inInclusiveRange(0, budget));
            expect(rejected, greaterThanOrEqualTo(0));
            dropped += rejected;
            if (report) {
              expect(accepted, greaterThan(0));
              stdout.writeln(
                '$side ${watch.elapsedMilliseconds} ms, ${sent.length - 1} messages, $accepted accepted bytes, $rejected dropped',
              );
            }
          }
          return dropped;
        }

        var drops = 0;
        var pairs = 0;
        while (saturate ? pairs < 120 : watch.elapsed.inSeconds < seconds) {
          final payload = '${sent.length} ${'x' * 4000}';
          sent.add('A $payload');
          sent.add('B $payload');
          await Future.wait([
            left.service.sendText(ids[1], 'A $payload'),
            right.service.sendText(ids.first, 'B $payload'),
          ]);
          pairs++;
          if (saturate) {
            if (pairs % 4 != 0) continue;
            final current = await bandwidth(plan.adminSocket(home));
            drops = checkCounters(current);
            if (drops > 0) break;
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
          expect(await live(), occupied);
        }
        // Ordinary chat retries are persisted as sent rows in the conversation.
        // pendingOutboxFrames() covers separate control traffic.
        Future<Set<String>> unacknowledged() async {
          final pendingIds = <String>{};
          for (final (store, peer) in [
            (left.store, ids[1]),
            (right.store, ids.first),
          ]) {
            final rows = await store.loadMessages(peer.hex);
            for (final m in rows) {
              if (m.direction == MessageDirection.outgoing &&
                  m.status == MessageStatus.sent) {
                pendingIds.add(m.id);
              }
            }
          }
          return pendingIds;
        }

        if (saturate) {
          final waitingIds = await unacknowledged();
          stdout.writeln(
            'Burst: $pairs pairs in ${watch.elapsedMilliseconds} ms, $drops bytes dropped, ${waitingIds.length} messages awaiting receipts',
          );
          expect(
            drops,
            greaterThan(0),
            reason: 'Burst did not reach the relay limit',
          );
          expect(waitingIds, isNotEmpty, reason: 'No queued retries observed');
          expect(await live(), occupied);
          if (burst == 'restart') {
            await Future.wait([left.close(), right.close()]);
            await Future.wait([alice.stop(), bob.stop()]);
            await waitFor('Old sessions still active', () async {
              final active = await live();
              return !active.contains(ids[0]) && !active.contains(ids[1]);
            });
            for (var i = 0; i < 2; i++) {
              clients[i] = await stand.start(
                i,
                identityFixture: 'test/${fixtures[i]}.toml',
              );
              expect(clients[i].invite.nodeId, ids[i]);
              expect(await clients[i].client.peers(), isEmpty);
            }
            left = await stand.chat(
              clients[0].client,
              alice.path,
              bob.invite,
              reopen: true,
            );
            right = await stand.chat(
              clients[1].client,
              bob.path,
              alice.invite,
              reopen: true,
            );
            final recovered = await unacknowledged();
            stdout.writeln(
              'After restart offline: ${recovered.length} messages awaiting receipts',
            );
            expect(recovered, isNotEmpty);
            expect(waitingIds, containsAll(recovered));
            // An ACK can arrive while closing. It must never retire a row
            // whose counterpart has not been committed on the receiving side.
            final a = await left.store.loadMessages(ids[1].hex);
            final b = await right.store.loadMessages(ids[0].hex);
            final outgoing = <String>[];
            for (final (source, destination) in [(a, b), (b, a)]) {
              final received = {
                for (final m in destination)
                  if (m.direction == MessageDirection.incoming) m.id: m.body,
              };
              for (final m in source) {
                if (m.direction != MessageDirection.outgoing) continue;
                outgoing.add(m.body);
                if (!recovered.contains(m.id)) {
                  expect(m.status, MessageStatus.delivered);
                  expect(received[m.id], m.body);
                }
              }
            }
            expect(outgoing, unorderedEquals(sent));
            for (final n in clients.take(2)) {
              await n.client.joinInvite(relay.invite.toUri());
            }
            await waitFor(
              'Restarted peers could not rejoin',
              () async => (await live()).length == 8,
            );
          }
        }
        // No explicit reconciliation or resend after the burst.
        await waitFor('Incomplete bidirectional chat under load', () async {
          for (final messages in [
            await left.store.loadMessages(ids[1].hex),
            await right.store.loadMessages(ids.first.hex),
          ]) {
            if (messages.length < sent.length) return false;
            expect(messages.map((m) => m.body), unorderedEquals(sent));
            if (messages.any(
              (m) =>
                  m.status != MessageStatus.delivered &&
                  m.direction == MessageDirection.outgoing,
            )) {
              return false;
            }
          }
          return true;
        }, timeout: saturate ? 110 : 35);
        final after = await bandwidth(plan.adminSocket(home));
        watch.stop();
        checkCounters(after, report: true);
        expect(await live(), occupied);
        await checkRoute(0);
        await checkRoute(1);
        if (saturate) {
          final history = await left.store.loadMessages(ids[1].hex);
          final expected = {for (final m in history) m.id: m.body};
          expect(expected, hasLength(sent.length));
          await left.close();
          await right.close();
          for (final (node, path, peer) in [
            (clients[0], alice.path, bob.invite),
            (clients[1], bob.path, alice.invite),
          ]) {
            final chat = await stand.chat(
              node.client,
              path,
              peer,
              reopen: true,
            );
            final rows = await chat.store.loadMessages(peer.nodeId.hex);
            expect(rows, hasLength(expected.length));
            expect({for (final m in rows) m.id: m.body}, expected);
            expect(
              rows
                  .where((m) => m.direction == MessageDirection.outgoing)
                  .map((m) => m.status),
              everyElement(MessageStatus.delivered),
            );
            expect(
              (await chat.store.pendingOutboxFrames()).where(
                (f) => f.peerHex == peer.nodeId.hex,
              ),
              isEmpty,
            );
            await chat.close();
          }
        }
      }
      plugged = false;
      await waitFor(
        'Lease did not stop after simulated power loss',
        () async => session.phase == VolunteerPhase.power,
      );
      expect(relay.stopping, isTrue);
      expect(await Directory(home).exists(), isFalse);
      await (await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        port,
      )).close();
    },
    skip: library == null || hv == null,
    timeout: Timeout(Duration(seconds: 300 + seconds)),
  );
}
