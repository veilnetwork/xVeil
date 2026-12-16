// MEASUREMENT PROBE (not part of the suite: no `_test` suffix).
//
// Boots real native nodes for several identities through the SAME
// MultiIdentitySession path the app uses, and reports per-identity wall time,
// failure causes, and the process's descriptor/thread cost. Run explicitly:
//
//   TMPDIR=/private/tmp \
//   VEIL_FFI_DYLIB=... XVEIL_HV_DYLIB=... \
//   flutter test test/native/boot_budget_probe.dart -r expanded
@Timeout(Duration(minutes: 20))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/core/descriptor_budget.dart';
import 'package:xveil/core/log.dart' show devLogDirectoryOverride;
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/managed_fs_platform.dart';
import 'package:xveil/data/storage/on_disk_blob_store.dart';
import 'package:xveil/data/storage/profile_storage_router.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/storage/worker_multi_space.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/roster.dart';
import 'package:xveil/domain/storage_protection.dart';
import 'package:xveil/state/multi_identity_session.dart';

int _fds() {
  // macOS /dev/fd is per-process and not listable from Dart here; lsof against
  // our own pid is the honest count (it includes sockets, files and kqueues).
  try {
    final out = Process.runSync('lsof', ['-p', '$pid', '-Fn']);
    return (out.stdout as String)
        .split('\n')
        .where((line) => line.startsWith('f'))
        .length;
  } catch (_) {
    return -1;
  }
}

String _limits() {
  try {
    final soft = Process.runSync('/bin/sh', ['-c', 'ulimit -Sn']);
    final hard = Process.runSync('/bin/sh', ['-c', 'ulimit -Hn']);
    return 'nofile=${(soft.stdout as String).trim()}'
        '/${(hard.stdout as String).trim()}';
  } catch (_) {
    return 'nofile=?';
  }
}

int _threads() {
  if (!Platform.isMacOS && !Platform.isLinux) return -1;
  try {
    final out = Process.runSync('ps', ['-M', '$pid']);
    return (out.stdout as String).trim().split('\n').length - 1;
  } catch (_) {
    return -1;
  }
}

String _cost() => 'fds=${_fds()} threads=${_threads()} ${_limits()}';

/// What the descriptors actually are, so a budget can be attributed rather
/// than guessed: kqueue/pipe pairs are runtime plumbing, unix/IPv4 are IPC and
/// network, REG are container and log files.
String _taxonomy() {
  try {
    final out = Process.runSync('lsof', ['-p', '$pid', '-Ft']);
    final counts = <String, int>{};
    for (final line in (out.stdout as String).split('\n')) {
      if (!line.startsWith('t')) continue;
      final type = line.substring(1).trim();
      counts[type] = (counts[type] ?? 0) + 1;
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.map((e) => '${e.key}=${e.value}').join(' ');
  } catch (_) {
    return 'taxonomy unavailable';
  }
}

/// Mirrors the session's own `_realBoot` argument for argument, so the probe
/// measures the shipped boot rather than a simplified one.
Future<IdentityNode> _probeBoot(IdentityBootSpec spec, Storage storage) async {
  final stack = await RealVeilStack.startDeniable(
    storage: storage,
    runtimeDirBase: spec.runtimeBase,
    listenPort: spec.listenPort,
    debugMetricsPort: 0,
    anonymous: spec.anonymous,
    lanListen: spec.lanListen,
    lazyMining: spec.lazyMining,
    bootstrapPeers: const <BootstrapPeerCfg>[],
    runtimeBootstrapPeers: spec.bootstrapPeers,
    udpReflectors: spec.udpReflectors,
    obfs4Psk: spec.obfs4Psk,
    proxy: spec.proxy,
    useBundledSeeds: spec.useBundledSeeds,
    meetingPoints: spec.meetingPoints,
    meetingPolicy: spec.meetingPolicy,
  );
  return IdentityNode(
    transport: stack.transport,
    stack: stack,
    dispose: stack.dispose,
  );
}

void _say(String line) {
  stdout.writeln('PROBE ${DateTime.now().toIso8601String()} $line');
}

Future<int> _freePortBase() async {
  for (var attempt = 0; attempt < 40; attempt++) {
    final held = <RawDatagramSocket>[];
    try {
      final first = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        reuseAddress: false,
      );
      final base = first.port;
      held.add(first);
      for (var i = 1; i <= 4; i++) {
        held.add(
          await RawDatagramSocket.bind(
            InternetAddress.loopbackIPv4,
            base + i,
            reuseAddress: false,
          ),
        );
      }
      for (final socket in held) {
        socket.close();
      }
      return base;
    } catch (_) {
      for (final socket in held) {
        socket.close();
      }
    }
  }
  throw StateError('no free port range');
}

/// Set `--dart-define=xveil.descriptorFix=false` to reproduce the original
/// failure under the host's inherited ceiling.
const bool applyDescriptorFix = bool.fromEnvironment(
  'xveil.descriptorFix',
  defaultValue: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('measure multi-identity boot budget and resource cost', () async {
    expect(ensureHiddenVolumeLoaded(), isTrue);
    // With the fix applied, as the app now does it before any node boots. The
    // failing runs behind this comparison were the same probe WITHOUT it.
    if (applyDescriptorFix) {
      _say('descriptor ceiling raised to ${raiseDescriptorLimitForNodes()}');
    }
    final fixture = Directory.systemTemp.createTempSync('xv-boot-probe-');
    devLogDirectoryOverride = fixture.path;
    _say('start ${_cost()} tmp=${fixture.path}');

    final profile = '${fixture.path}/visible-storage';
    final legacy = '${fixture.path}/xveil.store';
    final runtime = '${fixture.path}/rt';
    expect(const ManagedFsPlatform().createPrivateDirectory(profile), isTrue);

    final router = await ProfileStorageRouter.open(
      profileDirectory: profile,
      legacyPath: legacy,
      legacyFactory: () => HiddenVolumeStorage(
        hvSpaceOpener(
          legacy,
          argon: hv.ArgonPreset.min,
          paddingPreset: hv.PaddingPreset.none,
        ),
        keysOpener: hvKeysSpaceOpener(legacy),
      ),
    );

    const count = 3;
    final rows = <RosterEntry>[];
    for (var i = 0; i < count; i++) {
      final mode = StorageProtection.values[i];
      final watch = Stopwatch()..start();
      await router.create(mode);
      expect(
        await router.storage.open(
          password: 'synthetic child $i',
          createIfMissing: true,
        ),
        isTrue,
      );
      await router.storage.saveProfile(UserProfile(displayName: mode.name));
      // A FRESH identity has no node config, so its boot must mine one. That is
      // what "add an identity" does on a phone; the last row is left
      // unprovisioned on purpose to price the mining leg.
      if (i < count - 1) {
        await router.storage.saveNodeConfig(
          File(
            'test/native/fixtures/ratchet_state_identity_$i.toml',
          ).readAsStringSync(),
        );
      }
      rows.add(
        RosterEntry(
          label: mode.name,
          spaceKeys: await router.storage.exportSpaceKeys(),
          storageLocator: router.location,
        ),
      );
      _say('prepared ${mode.name} in ${watch.elapsedMilliseconds}ms');
    }
    await router.create(StorageProtection.encrypted);
    expect(
      await router.storage.open(
        password: 'synthetic master',
        createIfMissing: true,
      ),
      isTrue,
    );
    await router.storage.saveRoster(rows);
    await router.rememberAccess();
    await router.storage.close();
    await router.close();
    _say('roster ready ${_cost()}');

    final base = await _freePortBase();
    _say('port base $base');

    MultiIdentitySession build(List<RosterEntry> roster) {
      final timings = <String, int>{};
      return MultiIdentitySession(
        WorkerMultiSpaceBacking(legacy),
        runtimeDirBase: runtime,
        listenPortBase: base,
        blobRoot: blobRootFor(legacy),
        managedProfileDirectory: profile,
        boot: (spec, storage) async {
          final watch = Stopwatch()..start();
          _say('boot begin ${spec.label} port=${spec.listenPort} ${_cost()}');
          try {
            final node = await _probeBoot(spec, storage);
            timings[spec.label] = watch.elapsedMilliseconds;
            _say(
              'boot ok ${spec.label} ${watch.elapsedMilliseconds}ms ${_cost()}',
            );
            return node;
          } catch (error) {
            _say(
              'boot FAIL ${spec.label} ${watch.elapsedMilliseconds}ms '
              '${_cost()} -> $error',
            );
            rethrow;
          }
        },
      );
    }

    // S1 — cold boot of every identity, as an unlock does.
    var session = build(rows);
    var watch = Stopwatch()..start();
    await session.bootAll(rows);
    _say('S1 bootAll ${watch.elapsedMilliseconds}ms ${_cost()}');
    _say('S1 taxonomy ${_taxonomy()}');
    for (final label in session.labels) {
      _say('S1 $label failure=${session.bootFailureFor(label)}');
    }

    // S2 — the add-identity shape: tear the session down, then re-enter with
    // one more identity on the SAME port base, immediately.
    watch = Stopwatch()..start();
    await session.disposeAll();
    _say(
      'S2 disposeAll ${watch.elapsedMilliseconds}ms ${_cost()} '
      'lockReleased=${session.containerLockReleased} '
      'abandoned=${session.abandonedTeardowns}',
    );

    // S2/S3 — the add-identity shape: tear the session down and re-enter on the
    // SAME port base immediately, repeatedly. A roster edit re-boots every
    // identity, so this is the cycle the app performs on every add/switch.
    for (var cycle = 2; cycle <= 4; cycle++) {
      session = build(rows);
      watch = Stopwatch()..start();
      await session.bootAll(rows);
      _say('S$cycle bootAll ${watch.elapsedMilliseconds}ms ${_cost()}');
      for (final label in session.labels) {
        _say('S$cycle $label failure=${session.bootFailureFor(label)}');
      }
      watch = Stopwatch()..start();
      await session.disposeAll();
      _say(
        'S$cycle disposeAll ${watch.elapsedMilliseconds}ms ${_cost()} '
        'lockReleased=${session.containerLockReleased} '
        'abandoned=${session.abandonedTeardowns}',
      );
      _say('S$cycle taxonomy ${_taxonomy()}');
    }
    _say('end ${_cost()}');
    fixture.deleteSync(recursive: true);
  });
}
