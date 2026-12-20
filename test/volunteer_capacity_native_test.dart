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

Future<void> waitFor(String reason, Future<bool> Function() ready) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 35)) {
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
  final seconds = int.parse(
    Platform.environment['XV_VOLUNTEER_LOAD_SECONDS'] ?? '0',
  );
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
      final left = await stand.chat(alice.client, alice.path, bob.invite);
      final right = await stand.chat(bob.client, bob.path, alice.invite);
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
      await pending.service.reconcileOnConnect();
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
      if (seconds > 0) {
        expect(
          plan.loopbackTcp,
          isFalse,
          reason: 'Load accounting requires a Unix admin socket',
        );
        final watch = Stopwatch()..start();
        final before = await bandwidth(plan.adminSocket(home));
        final sent = <String>{first.body};
        while (watch.elapsed.inSeconds < seconds) {
          final payload = '${sent.length} ${'x' * 4000}';
          sent.add('A $payload');
          sent.add('B $payload');
          await Future.wait([
            left.service.sendText(ids[1], 'A $payload'),
            right.service.sendText(ids.first, 'B $payload'),
          ]);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          expect(await live(), occupied);
        }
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
        });
        final after = await bandwidth(plan.adminSocket(home));
        watch.stop();
        for (final side in ['inbound', 'outbound']) {
          int delta(String key) =>
              (after['${side}_$key'] as int) - (before['${side}_$key'] as int);
          final accepted = delta('total_bytes');
          final budget = 256000 + watch.elapsedMicroseconds * 128000 ~/ 1000000;
          stdout.writeln(
            '$side ${watch.elapsedMilliseconds} ms, ${sent.length - 1} messages, $accepted accepted bytes, ${delta('dropped_bytes')} dropped',
          );
          expect(accepted, inInclusiveRange(1, budget));
        }
        await checkRoute(0);
        await checkRoute(1);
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
