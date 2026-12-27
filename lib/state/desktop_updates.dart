import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../data/node/mesh_dht.dart';
import '../data/update/desktop_channel.dart';
import 'app_controller.dart';
import 'app_update_controller.dart';
import 'call_slot.dart';
import 'hosted_calls.dart';
import 'messaging.dart';

enum DesktopPhase {
  loading,
  notManaged,
  idle,
  checking,
  current,
  unavailable,
  downloaded,
  restarting,
}

final desktopUpdates = NotifierProvider<DesktopUpdates, DesktopPhase>(
  DesktopUpdates.new,
);

class DesktopUpdates extends Notifier<DesktopPhase> {
  bool dht = false;
  bool automatic = false;
  String? version;
  bool _disposed = false;
  bool _checkingHost = false;
  int _generation = 0;
  MeshDht? _directory;
  DateTime? _last;
  Future<void>? _loading;
  final _host = DesktopHost.instance;

  @override
  DesktopPhase build() {
    ref.onDispose(() {
      _disposed = true;
      _directory?.close();
      if (_checkingHost) _host?.cancel().ignore();
    });
    if (_host == null) return DesktopPhase.notManaged;
    _loading = Future.microtask(_load);
    return DesktopPhase.loading;
  }

  Future<void> _load() async {
    try {
      final prefs = await ref.read(installUpdatePrefsProvider.future);
      if (_disposed) return;
      await migrateUpdatePrefs(ref);
      if (_disposed) return;
      dht = prefs.discoverUpdateMirrors;
      automatic = prefs.desktopAutomatic;
      state = DesktopPhase.idle;
    } catch (_) {
      if (!_disposed) state = DesktopPhase.unavailable;
    }
  }

  Future<bool> configure({required bool discovery, required bool auto}) async {
    await _loading;
    if (_disposed || state == DesktopPhase.restarting || _host == null) {
      return false;
    }
    ++_generation;
    state = DesktopPhase.loading;
    _directory?.close();
    await _host.cancel().catchError((Object _) {});
    if (_disposed) return false;
    try {
      final prefs = await ref.read(installUpdatePrefsProvider.future);
      if (_disposed) return false;
      if (!prefs.configureDesktop(dht: discovery, automatic: auto)) {
        state = DesktopPhase.unavailable;
        return false;
      }
    } catch (_) {
      if (!_disposed) state = DesktopPhase.unavailable;
      return false;
    }
    automatic = auto;
    dht = discovery;
    _last = null;
    version = null;
    state = DesktopPhase.idle;
    return true;
  }

  bool get eligible => _eligible;
  bool get _eligible =>
      !_disposed &&
      ref.read(appControllerProvider).phase == AppPhase.ready &&
      !ref.read(appControllerProvider.notifier).activeIsAnonymous;

  bool get safeToRestart {
    if (!_eligible ||
        state != DesktopPhase.downloaded ||
        ref.read(callSlotProvider).owner != null) {
      return false;
    }
    if (ref.read(messagingServiceProvider).busyForDesktopRestart) return false;
    for (final host in ref.read(hostedIdentitiesProvider)) {
      if (host.scope.read(messagingServiceProvider).busyForDesktopRestart) {
        return false;
      }
    }
    return true;
  }

  Future<void> check({bool manual = false}) async {
    await _loading;
    final host = _host;
    if (_disposed ||
        host == null ||
        !_eligible ||
        state == DesktopPhase.loading ||
        state == DesktopPhase.checking ||
        state == DesktopPhase.restarting) {
      return;
    }
    if (!manual) {
      if (!automatic || state == DesktopPhase.downloaded) return;
      final last = _last;
      if (last != null &&
          DateTime.now().difference(last).abs() < const Duration(hours: 4)) {
        return;
      }
    }
    final generation = ++_generation;
    _last = DateTime.now();
    state = DesktopPhase.checking;
    try {
      var peers = <DhtEndpoint>[];
      if (dht) {
        final lookup = MeshDht();
        _directory = lookup;
        try {
          peers = (await lookup.query('xveil-desktop-releases-v1')).peers;
        } catch (_) {
          /* Explicit mirrors remain usable. */
        } finally {
          lookup.close();
          _directory = null;
        }
      }
      if (_disposed || generation != _generation) return;
      if (!_eligible) {
        state = DesktopPhase.idle;
        return;
      }
      _checkingHost = true;
      final result = await host
          .check(peers)
          .whenComplete(() => _checkingHost = false);
      if (_disposed || generation != _generation) return;
      version = result.version;
      state = switch (result.status) {
        'current' => DesktopPhase.current,
        'downloaded' => DesktopPhase.downloaded,
        _ => DesktopPhase.unavailable,
      };
    } catch (_) {
      if (!_disposed && generation == _generation) {
        state = DesktopPhase.unavailable;
      }
    }
  }

  Future<void> restart() async {
    final host = _host;
    final pending = version;
    if (host == null || pending == null || !safeToRestart) return;
    final app = ref.read(appControllerProvider.notifier);
    state = DesktopPhase.restarting;
    try {
      await app.lock();
      if (_disposed ||
          ref.read(appControllerProvider).phase != AppPhase.locked ||
          !await host.restart(pending)) {
        throw StateError('Restart refused');
      }
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {
      await host.cancel().catchError((Object _) {});
      if (!_disposed) state = DesktopPhase.unavailable;
    }
  }
}
