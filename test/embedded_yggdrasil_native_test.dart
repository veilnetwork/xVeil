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
    'profile workers survive cold unlock with separate keys and stop on stack disposal',
    () async {
      expect(ensureVeilClientLoaded(dylibPath: veil!), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final lib = DynamicLibrary.open(veil!);
      final root = await Directory.systemTemp.createTemp('xv-ng-profile-');
      addTearDown(() => root.delete(recursive: true));
      final stores = <int, HiddenVolumeStorage>{};
      final stacks = <int, RealVeilStack>{};
      Future<void> stop(int index) async {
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
      await stores[0]!.putSetting(yggdrasilSetting, '0');
      await expectLater(left.forDial(target), throwsStateError);
      expect(left.running, isFalse);
      expect(left.listener.canAdvertise, isFalse);
      await stores[0]!.putSetting(yggdrasilSetting, '1');
      await stop(0);
      expect(right.running, isTrue);
      final again = (await boot(0, fresh: false)).embeddedYggdrasil!;
      expect(again.publicKey, left.publicKey);
      expect(again.listener.transport, left.listener.transport);
      expect(
        Uri.parse(again.listener.transport).host,
        Uri.parse(left.listener.transport).host,
      );
      expect(again.pid, isNot(left.pid));
      await stop(1);
      final reloaded = await boot(1, fresh: false);
      final restored = reloaded.embeddedYggdrasil!;
      expect(restored.listener.transport, right.listener.transport);
      await again.pairLocal(restored);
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
