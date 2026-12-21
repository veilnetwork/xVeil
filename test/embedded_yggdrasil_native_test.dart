import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_native.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/p2p_policy.dart';

import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/ratchet_persistence.dart';
import 'support/isolated_chat.dart';
import 'support/fake_setting_storage.dart';

final worker = Platform.environment['XV_YGG_WORKER_TEST'];
final veil = Platform.environment['VEIL_FFI_DYLIB'];

void main() {
  test(
    'failed embedded boot never publishes the host address or replaces a damaged seed',
    () async {
      final store = FakeSettingStorage();
      await store.putSetting(yggdrasilSetting, '1');
      Future<String?> system(bool present) =>
          EmbeddedYggdrasil.systemPermission(store, workerPresent: present);
      expect(await system(false), '1');
      expect(await system(true), isNull);
      await store.putSetting('node.yggdrasil.seed.v1', 'damaged');
      expect(
        await EmbeddedYggdrasil.start(
          profile: store,
          anonymous: false,
          lanListen: true,
          executable: Platform.resolvedExecutable,
        ),
        isNull,
      );
      expect(await store.getSetting('node.yggdrasil.seed.v1'), 'damaged');
      expect(await system(false), isNull);
      await store.putSetting(yggdrasilSystemOnlySetting, '1');
      expect(await system(true), '1');
    },
  );
  test(
    'invalid worker handshake closes the child before boot returns',
    () async {
      final root = await Directory.systemTemp.createTemp('xv-worker-failure-');
      addTearDown(() => root.delete(recursive: true));
      final script = File('${root.path}/helper');
      await script.writeAsString(r'''#!/bin/sh
echo "$$" > "$0.pid"
echo INVALID
/bin/cat >/dev/null
''');
      expect(
        (await Process.run('/bin/chmod', ['700', script.path])).exitCode,
        0,
      );
      final store = FakeSettingStorage();
      await store.putSetting(yggdrasilSetting, '1');
      expect(
        await EmbeddedYggdrasil.start(
          profile: store,
          anonymous: false,
          lanListen: true,
          executable: script.path,
        ),
        isNull,
      );
      final pid = int.parse(
        (await File('${script.path}.pid').readAsString()).trim(),
      );
      expect(
        (await Process.run('/bin/ps', ['-p', '$pid', '-o', 'pid='])).exitCode,
        1,
      );
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'disabled, anonymous, system-only or denied P2P never provision keys',
    () async {
      final store = FakeSettingStorage();
      Future<EmbeddedYggdrasil?> start({
        bool anonymous = false,
        bool lanListen = true,
      }) => EmbeddedYggdrasil.start(
        profile: store,
        anonymous: anonymous,
        lanListen: lanListen,
        executable: Platform.resolvedExecutable,
      );
      expect(await start(), isNull);
      await store.putSetting(yggdrasilSetting, '1');
      expect(await start(anonymous: true), isNull);
      expect(await start(lanListen: false), isNull);
      await store.putSetting(kP2PGlobalPolicySettingKey, 'denied');
      expect(await start(), isNull);
      await store.putSetting(kP2PGlobalPolicySettingKey, 'broken');
      expect(await start(), isNull);
      store.settings.remove(kP2PGlobalPolicySettingKey);
      await store.putSetting(yggdrasilSystemOnlySetting, '1');
      expect(await start(), isNull);
      expect(
        store.settings.keys,
        unorderedEquals([yggdrasilSetting, yggdrasilSystemOnlySetting]),
      );
    },
  );

  test(
    'three profile workers retain concurrent sessions across peer loss and restore addresses on unlock',
    () async {
      expect(ensureVeilClientLoaded(dylibPath: veil!), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final lib = DynamicLibrary.open(veil!);
      final root = await Directory.systemTemp.createTemp('xv-ng-profile-');
      addTearDown(() => root.delete(recursive: true));
      final stores = <int, HiddenVolumeStorage>{};
      final stacks = <int, RealVeilStack>{};
      final stand = IsolatedChatStand(lib, const []);
      final chats = <int, MessagingService>{};
      final groups = <int, GroupService>{};
      Future<void> stopChat(int i) async {
        final chat = chats.remove(i);
        final group = groups.remove(i);
        if (chat == null) return;
        try {
          if (group != null && !group.isDisposed) {
            await stand.closeGroups(chat, group);
          }
        } finally {
          await chat.dispose();
        }
      }

      Future<void> stop(int index) async {
        await stopChat(index);
        final stack = stacks.remove(index);
        final mesh = stack?.embeddedYggdrasil;
        try {
          await stack?.dispose();
        } finally {
          await stores.remove(index)?.close();
        }
        if (mesh != null) {
          expect(mesh.running, isFalse);
          final status = await Process.run('/bin/ps', [
            '-p',
            '${mesh.pid}',
            '-o',
            'pid=',
          ]);
          expect(status.exitCode, 1);
          expect(status.stdout, isEmpty);
        }
      }

      addTearDown(() => stop(0));
      addTearDown(() => stop(1));
      addTearDown(() => stop(2));
      Future<RealVeilStack> boot(int i, {bool fresh = true}) async {
        final storage = stores[i] = HiddenVolumeStorage.async(
          workerSpaceOpener('${root.path}/$i.hv'),
        );
        expect(
          await storage.open(
            password: 'mesh-profile-fixture',
            createIfMissing: fresh,
          ),
          isTrue,
        );
        if (fresh) {
          await storage.saveNodeConfig(
            await File(
              'test/native/fixtures/ratchet_state_identity_$i.toml',
            ).readAsString(),
          );
          await storage.putSetting(yggdrasilSetting, '1');
        }
        final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        final port = socket.port;
        socket.close();
        final stack = stacks[i] = await RealVeilStack.startDeniable(
          storage: storage,
          runtimeDirBase: '${root.path}/rt$i',
          lib: lib,
          listenPort: port,
          lanListen: true,
          debugMetricsPort: 0,
          useBundledSeeds: false,
          meetingPoints: const [],
          yggdrasilWorkerForTest: worker,
        );
        expect(stack.embeddedYggdrasil?.running, isTrue);
        expect(stack.yggdrasilListener!.config, contains('tcp://[::1]:'));
        expect(
          stack.yggdrasilListener!.config,
          isNot(contains(stack.yggdrasilListener!.transport)),
        );
        return stack;
      }

      final a = await boot(0);
      final b = await boot(1);
      final left = a.embeddedYggdrasil!;
      final right = b.embeddedYggdrasil!;
      expect(left.pid, isNot(right.pid));
      expect(left.publicKey, isNot(right.publicKey));
      expect(
        Uri.parse(left.listener.transport).host,
        isNot(Uri.parse(right.listener.transport).host),
      );
      final caller = a.transport as VeilFlutterTransport;
      final callee = b.transport as VeilFlutterTransport;
      final remote = BootstrapInvite.parse(await callee.createInvite());
      final local = BootstrapInvite.parse(await caller.createInvite());
      final target = right.listener.invitationFor(remote, remote)!.toUri();
      await expectLater(caller.joinP2PEndpoint(target), throwsStateError);
      expect(left.listener.canAdvertise, isFalse);
      await left.pairLocal(right);
      expect(left.listener.canAdvertise, isTrue);
      await expectLater(
        left.forDial(left.listener.invitationFor(local, local)!.toUri()),
        throwsStateError,
      );
      await caller.joinP2PEndpoint(target);
      final timer = Stopwatch()..start();
      while (!(await caller.peerPnetStatus(remote.nodeId.bytes)).admitted ||
          !(await callee.peerPnetStatus(local.nodeId.bytes)).admitted) {
        if (timer.elapsed.inSeconds > 16) {
          fail('no direct session through profile workers');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final active = (await caller.mailboxPeers())
          .where((p) => p.isActive)
          .single;
      expect(active.transport, right.listener.transport);
      expect(active.relayCapable, isNot(true));
      final payload = const WireEnvelope.message(
        'embedded mesh',
        id: 'mesh-proof',
      ).encode();
      final received = callee
          .messages()
          .firstWhere((m) => m.src == local.nodeId)
          .timeout(const Duration(seconds: 10));
      await caller.send(remote.nodeId, payload);
      final inbound = await received;
      expect(inbound.provenance.isAuthenticated, isTrue);
      expect(inbound.payload, payload);
      // Add two more links while the first is carrying traffic. C shares
      // its host listener between two separately authorized inbound peers.
      final c = await boot(2);
      final third = c.embeddedYggdrasil!;
      final observer = c.transport as VeilFlutterTransport;
      final extra = BootstrapInvite.parse(await observer.createInvite());
      final toC = third.listener.invitationFor(extra, extra)!.toUri();
      await Future.wait([left.pairLocal(third), right.pairLocal(third)]);
      await expectLater(left.pairLocal(right), throwsStateError);
      await expectLater(
        left.forDial(third.listener.invitationFor(remote, remote)!.toUri()),
        throwsStateError,
      );
      await Future.wait([
        caller.joinP2PEndpoint(toC),
        callee.joinP2PEndpoint(toC),
      ]);
      timer.reset();
      final clients = [caller, callee, observer];
      final invites = [local, remote, extra];
      final meshes = [left, right, third];
      Future<void> checkRoster(int index, List<int> expected) async {
        final expectedRoutes = {
          for (final i in expected)
            invites[i].nodeId: meshes[i].listener.transport,
        };
        while (true) {
          final peers = (await clients[index].mailboxPeers())
              .where((p) => p.isActive)
              .toList();
          if (peers.length == expected.length || timer.elapsed.inSeconds > 16) {
            expect(
              {for (final peer in peers) peer.nodeId: peer.transport},
              expectedRoutes,
              reason: 'routes for profile $index',
            );
            expect(peers.any((p) => p.relayCapable == true), isFalse);
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      await Future.wait([
        checkRoster(0, [1, 2]),
        checkRoster(1, [0, 2]),
        checkRoster(2, [0, 1]),
      ]);
      for (var i = 0; i < clients.length; i++) {
        for (final peer in invites.where((item) => item != invites[i])) {
          while (!(await clients[i].peerPnetStatus(
            peer.nodeId.bytes,
          )).admitted) {
            if (timer.elapsed.inSeconds > 16) {
              fail('direct admission for profile $i');
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      }
      Future<void> startChat(int i) async {
        final store = stores[i]!;
        for (final invite in invites) {
          if (invite != invites[i]) {
            await store.upsertContact(
              Contact(nodeId: invite.nodeId, status: ContactStatus.accepted),
            );
          }
        }
        final chat = chats[i] =
            MessagingService(clients[i], store, anonymous: false)
              ..ratchet = ratchetPersistenceFor(stacks[i], store)
              ..start();
        groups[i] = await stand.groups(
          i,
          invites[i].nodeId,
          clients[i],
          store,
          chat,
        );
      }

      for (final i in [0, 1, 2]) {
        await startChat(i);
      }
      Future<void> until(String stage, Future<bool> Function() ready) async {
        final elapsed = Stopwatch()..start();
        while (!await ready()) {
          if (elapsed.elapsed.inSeconds > 25) {
            fail(stage);
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      // The direct transport accepts sends before delivery is known.
      // Exercise the same durable outbox and receipts as a cold app start.
      final pending = {
        for (final source in [0, 1, 2])
          for (final destination in [0, 1, 2])
            if (source != destination)
              (source, destination): 'mesh-$source-$destination',
      };
      final witnessed = <(int, int)>{};
      final taps = [
        for (var i = 0; i < clients.length; i++)
          clients[i].messages().listen((message) {
            final envelope = WireEnvelope.decode(message.payload);
            if (envelope.kind != WireKind.message ||
                !pending.containsValue(envelope.body)) {
              return;
            }
            final source = invites.indexWhere(
              (item) => item.nodeId == message.src,
            );
            expect(message.provenance.isAuthenticated, isTrue);
            expect(pending[(source, i)], envelope.body);
            witnessed.add((source, i));
          }),
      ];
      try {
        await Future.wait([
          for (final entry in pending.entries)
            chats[entry.key.$1]!.sendText(
              invites[entry.key.$2].nodeId,
              entry.value,
            ),
        ]);
        for (final entry in pending.entries) {
          final (from, to) = entry.key;
          final source = invites[from].nodeId.hex;
          final target = invites[to].nodeId.hex;
          await until('delivery receipt for ${entry.value}', () async {
            final sent = (await stores[from]!.loadMessages(
              target,
            )).where((m) => m.body == entry.value).single;
            if (sent.status != MessageStatus.delivered) return false;
            final inbox = await stores[to]!.loadMessages(source);
            final received = inbox.where((m) => m.body == entry.value).single;
            expect(received.id, sent.id);
            expect(received.author, source);
            expect(received.direction, MessageDirection.incoming);
            return true;
          });
        }
      } finally {
        for (final tap in taps) {
          await tap.cancel();
        }
      }
      expect(witnessed, unorderedEquals(pending.keys));
      stdout.writeln(
        'Six delivered messages through three concurrent mesh links',
      );
      final owner = groups[0]!;
      final gid = await owner.createGroup('Concurrent mesh');
      for (final invite in invites.skip(1)) {
        expect(
          await owner.addControlOp(
            gid,
            ControlOp.addMember,
            target: invite.nodeId,
            role: GroupRole.member,
          ),
          isTrue,
        );
      }
      for (final group in groups.values) {
        await until('full group roster', () async {
          final state = await group.stateOf(gid);
          return state != null &&
              invites.every((i) => state.isMember(i.nodeId));
        });
      }
      expect(await owner.postMessage(gid, 'before lock'), isTrue);
      for (final group in groups.values) {
        await until(
          'owner post',
          () async =>
              (await group.messagesOf(gid)).any((m) => m.body == 'before lock'),
        );
      }
      await stores[0]!.putSetting(yggdrasilSetting, '0');
      await expectLater(left.forDial(target), throwsStateError);
      expect(left.running, isFalse);
      expect(left.listener.canAdvertise, isFalse);
      await stores[0]!.putSetting(yggdrasilSetting, '1');
      await stop(0);
      expect(right.running, isTrue);
      expect(third.running, isTrue);
      timer.reset();
      await Future.wait([
        checkRoster(1, [2]),
        checkRoster(2, [1]),
      ]);
      expect(await groups[1]!.postMessage(gid, 'survivor-b'), isTrue);
      expect(await groups[2]!.postMessage(gid, 'survivor-c'), isTrue);
      for (final group in groups.values) {
        await until(
          'group posts after owner lock',
          () async => (await group.messagesOf(gid)).length >= 3,
        );
        expect(
          (await group.messagesOf(gid)).map((m) => m.body),
          unorderedEquals(['before lock', 'survivor-b', 'survivor-c']),
        );
      }
      final again = (await boot(0, fresh: false)).embeddedYggdrasil!;
      expect(again.publicKey, left.publicKey);
      expect(again.listener.transport, left.listener.transport);
      expect(
        Uri.parse(again.listener.transport).host,
        Uri.parse(left.listener.transport).host,
      );
      expect(again.pid, isNot(left.pid));
      // Both surviving processes and their listeners remain in place.
      clients[0] = stacks[0]!.transport as VeilFlutterTransport;
      meshes[0] = again;
      await startChat(0);
      await Future.wait([again.pairLocal(right), again.pairLocal(third)]);
      await Future.wait([
        clients[0].joinP2PEndpoint(target),
        clients[0].joinP2PEndpoint(toC),
      ]);
      timer.reset();
      await Future.wait([
        checkRoster(0, [1, 2]),
        checkRoster(1, [0, 2]),
        checkRoster(2, [0, 1]),
      ]);
      await groups[0]!.nudgeGroupSync(gid);
      await until(
        'missed posts at the returning owner',
        () async => (await groups[0]!.messagesOf(gid)).length >= 3,
      );
      await groups[0]!.nudgeGroupSync(gid);
      expect(await groups[0]!.postMessage(gid, 'after return'), isTrue);
      for (final group in groups.values) {
        await until(
          'post after return',
          () async => (await group.messagesOf(
            gid,
          )).any((m) => m.body == 'after return'),
        );
        expect(
          (await group.messagesOf(gid)).map((m) => m.body),
          unorderedEquals([
            'before lock',
            'survivor-b',
            'survivor-c',
            'after return',
          ]),
        );
      }
      stdout.writeln('Group converged on all profiles after owner restart');
      await stop(2);
      await stop(0);
      await stop(1);
      final cold = (await boot(0, fresh: false)).embeddedYggdrasil!;
      final reloaded = await boot(1, fresh: false);
      final restored = reloaded.embeddedYggdrasil!;
      expect(restored.listener.transport, right.listener.transport);
      await cold.pairLocal(restored);
      final restartedCaller = stacks[0]!.transport as VeilFlutterTransport;
      final restartedReceiver = reloaded.transport as VeilFlutterTransport;
      await restartedCaller.joinP2PEndpoint(target);
      timer.reset();
      while (!(await restartedCaller.peerPnetStatus(
        remote.nodeId.bytes,
      )).admitted) {
        if (timer.elapsed.inSeconds > 16) {
          fail('stored endpoint failed after cold unlock');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final reply = const WireEnvelope.message(
        'after cold unlock',
        id: 'mesh-reply',
      ).encode();
      final response = restartedCaller
          .messages()
          .firstWhere((m) => m.src == remote.nodeId)
          .timeout(const Duration(seconds: 10));
      await restartedReceiver.send(local.nodeId, reply);
      final delivered = await response;
      expect(delivered.provenance.isAuthenticated, isTrue);
      expect(delivered.payload, reply);
      await stop(0);
      await stop(1);
    },
    skip: worker == null || veil == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
