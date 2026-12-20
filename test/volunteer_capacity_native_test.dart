import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_ffi.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/veil_stack.dart' show localEndpointPlanFor;
import 'package:xveil/domain/chat.dart';

import 'support/isolated_chat.dart';

Future<void> waitFor(String reason, Future<bool> Function() ready) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 35)) {
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  fail(reason);
}

void main() {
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
      final relay = await VolunteerRelay.startFixture(
        parent: parent,
        port: port,
        seconds: 240,
        lib: lib,
        permitted: () => true,
        identity: await File(
          'test/native/fixtures/ratchet_state_identity_2.toml',
        ).readAsString(),
      );
      addTearDown(relay.stop);
      final home = (await parent.list().single).path;
      final plan = localEndpointPlanFor(
        Platform.operatingSystem,
        runtimeDir: home,
      );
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
    },
    skip: library == null || hv == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
