import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil_flutter/veil_flutter.dart' show VeilBackground;
import '../core/background_service_lifetime.dart';

export '../core/background_service_lifetime.dart' show BackgroundServiceActions;

import 'providers.dart';
import '../core/diagnostic_journal.dart';
import '../core/error_journal.dart';
import '../core/diagnostic_background.dart';

const kKeepNodeBackgroundPrefKey = 'keep_node_background';
const kBackgroundCommandTimeout = Duration(seconds: 8);

/// The requested in-memory choice is not confirmed durable. It may differ
/// after restart even if the service has already been changed this session.
class BackgroundPreferenceWriteFailed implements Exception {
  const BackgroundPreferenceWriteFailed();
}

/// The two platform calls this controller makes, behind a seam.
///
/// A seam rather than a direct static call because the interesting failure is
/// the one where the platform REFUSES: from Android 12 `startForeground()`
/// throws for an app the system does not consider eligible. Off-Android
/// `VeilBackground` is a no-op that cannot throw, so without this the "the
/// choice survives a refusal" test would pass on code that loses it — the same
/// shape as `vpnBackendProvider` and `vpnTransportPreflightProvider`.
final backgroundServiceProvider = Provider<BackgroundServiceActions>(
  (_) => BackgroundServiceActions.platform(),
);

enum BackgroundNodeHealth { running, inactive, restricted, unknown }

BackgroundNodeHealth classifyBackgroundNode(Map<Object?, Object?>? state) {
  if (state == null) return BackgroundNodeHealth.unknown;
  if (state['serviceForeground'] == false ||
      state['wakeLockHeld'] == false ||
      state['nodeRetentionActive'] == false) {
    return BackgroundNodeHealth.inactive;
  }
  if (state['serviceForeground'] != true || state['wakeLockHeld'] != true) {
    return BackgroundNodeHealth.unknown;
  }
  if (state['backgroundRestricted'] == true ||
      state['batteryExempt'] == false ||
      state['powerSave'] == true ||
      state['restrictBackgroundStatus'] == 3) {
    return BackgroundNodeHealth.restricted;
  }
  return BackgroundNodeHealth.running;
}

final backgroundNodeHealthProbeProvider =
    Provider<Future<BackgroundNodeHealth> Function()>(
      (_) => () async {
        try {
          final state = await VeilBackground.diagnosticState().timeout(
            const Duration(seconds: 1),
          );
          return classifyBackgroundNode(state);
        } catch (_) {
          return BackgroundNodeHealth.unknown;
        }
      },
    );

/// Whether the node should keep running when the app is backgrounded (Android),
/// via veil_flutter's foreground service. Persisted; default **false**.
///
/// OFF (default) is the deniability-safe choice: a foreground service REQUIRES a
/// persistent, visible notification, which advertises that the app is running —
/// undesirable under observation. ON trades that for availability: the embedded
/// node (and therefore the SOCKS5 proxy AND offline-message delivery) keeps
/// working after you switch away from the app, instead of the OS suspending the
/// process. No-op on non-Android platforms (desktop already keeps running; iOS
/// has no equivalent always-on mechanism here).
class BackgroundNodeController extends Notifier<bool> {
  bool _userSet = false;
  late Future<void> _loaded;
  int _applyGeneration = 0;
  int _choiceGeneration = 0;
  Future<void> _preferenceWrites = Future<void>.value();
  bool _serviceApplying = false;
  _BackgroundApply? _pendingApply;

  @override
  bool build() {
    _loaded = _load();
    return false;
  }

  Future<void> _load() async {
    try {
      final prefs = await ref.read(prefsProvider.future);
      if (!_userSet) state = prefs.getBool(kKeepNodeBackgroundPrefKey) ?? false;
    } catch (_) {
      // No prefs (tests) — safe default off.
    }
  }

  Future<void> set(bool value) async {
    final generation = ++_applyGeneration;
    final choice = ++_choiceGeneration;
    _userSet = true;
    state = value;

    // Capture the current profile before queuing the write. Accepted writes
    // must settle in order even when the observer times out; a newer OFF
    // must not be overwritten by a late ON from an earlier toggle.
    final captured =
        Future<SharedPreferences>.sync(
          () => ref.read(prefsProvider.future),
        ).then<SharedPreferences?>(
          (prefs) => prefs,
          onError: (Object error, StackTrace stack) {
            errorJournal.record(
              kind: 'background-preference',
              error: error,
              stack: stack,
              atMs: DateTime.now().millisecondsSinceEpoch,
            );
            return null;
          },
        );
    final write = _preferenceWrites.then((_) async {
      if (!ref.mounted || choice != _choiceGeneration) return;
      final prefs = await captured;
      if (!ref.mounted || choice != _choiceGeneration) return;
      if (prefs == null ||
          !await prefs.setBool(kKeepNodeBackgroundPrefKey, value)) {
        throw const BackgroundPreferenceWriteFailed();
      }
    });
    _preferenceWrites = write.then<void>((_) {}, onError: (_, _) {});
    var saved = true;
    try {
      await write.timeout(kBackgroundCommandTimeout);
    } catch (error, stack) {
      saved = false;
      errorJournal.record(
        kind: 'background-preference',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
    if (!ref.mounted || choice != _choiceGeneration) return;

    // A disk failure must not stop an explicit OFF from being applied in
    // this session. But it also cannot be reported as a remembered choice.
    // A concurrent node boot/teardown may already own the service change.
    (Object, StackTrace)? serviceFailure;
    if (generation == _applyGeneration) {
      final nodeUp =
          ref.read(realStackProvider) != null ||
          ref.read(sessionProvider) != null;
      final service = ref.read(backgroundServiceProvider);
      try {
        if (value && nodeUp) {
          await _scheduleService(service, true, nodeUp, generation);
        } else if (!value) {
          await _scheduleService(service, false, nodeUp, generation);
        }
      } catch (error, stack) {
        serviceFailure = (error, stack);
      }
    }
    if (!ref.mounted || choice != _choiceGeneration) return;
    if (!saved) throw const BackgroundPreferenceWriteFailed();
    if (serviceFailure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Start/stop the foreground service to match the current setting — called by
  /// app_controller after the node boots and on teardown.
  Future<void> applyIfNodeUp({required bool nodeUp}) async {
    final generation = ++_applyGeneration;
    final service = ref.read(backgroundServiceProvider);
    // An unread preference is not OFF. Teardown need not wait for a read.
    if (nodeUp) await _loaded.timeout(kBackgroundCommandTimeout);
    if (!ref.mounted || generation != _applyGeneration) return;
    await _scheduleService(service, state && nodeUp, nodeUp, generation);
  }

  bool _checkingResume = false;

  /// The persisted choice is not proof Android retained the service.
  /// Reapply only the existing opt-in, on a foreground return, and never
  /// replace a call's notification/media service.
  Future<void> recoverOnResume({required bool Function() canRestart}) async {
    if (_checkingResume || !state) return;
    _checkingResume = true;
    final generation = _applyGeneration;
    try {
      if (!canRestart()) return;
      final health = await ref.read(backgroundNodeHealthProbeProvider)();
      if (!ref.mounted ||
          generation != _applyGeneration ||
          !state ||
          health != BackgroundNodeHealth.inactive ||
          !canRestart()) {
        return;
      }
      final service = ref.read(backgroundServiceProvider);
      await _scheduleService(
        service,
        true,
        true,
        ++_applyGeneration,
        canStart: canRestart,
      );
    } catch (_) {
      // Respect the saved preference and let the settings show current health.
    } finally {
      _checkingResume = false;
    }
  }

  Future<void> _scheduleService(
    BackgroundServiceActions service,
    bool start,
    bool nodeUp,
    int generation, {
    bool Function()? canStart,
  }) {
    final next = _BackgroundApply(service, start, nodeUp, generation, canStart);
    // Keep at most one queued intent. Native ownership stays with the
    // accepted command until it settles; a caller's deadline is not proof
    // that Android stopped or that an opposite command may overtake it.
    _pendingApply?.result.complete();
    _pendingApply = next;
    final result = next.result.future.timeout(kBackgroundCommandTimeout);
    if (!_serviceApplying) unawaited(_drainService());
    return result;
  }

  Future<void> _drainService() async {
    _serviceApplying = true;
    try {
      while (_pendingApply != null) {
        final next = _pendingApply!;
        _pendingApply = null;
        try {
          if (next.generation == _applyGeneration &&
              (!next.start ||
                  (ref.mounted && next.canStart?.call() != false))) {
            await _applyService(next.service, next.start, next.nodeUp);
          }
          next.result.complete();
        } catch (error, stack) {
          next.result.completeError(error, stack);
        }
      }
    } finally {
      _serviceApplying = false;
    }
  }

  Future<void> _applyService(
    BackgroundServiceActions service,
    bool start,
    bool nodeUp,
  ) async {
    var success = false;
    try {
      if (start) {
        await service.start();
      } else {
        await service.stop();
      }
      success = true;
    } finally {
      diagnosticJournal.record(
        DiagnosticEvent.backgroundService,
        values: {
          DiagnosticMetric.success: success ? 1 : 0,
          DiagnosticMetric.enabled: start ? 1 : 0,
          DiagnosticMetric.nodeUp: nodeUp ? 1 : 0,
        },
      );
      // start() returning means the intent was accepted, not that Android has
      // completed onStartCommand. Later lifecycle/export snapshots confirm it.
      unawaited(sampleDiagnosticBackgroundState());
    }
  }
}

class _BackgroundApply {
  _BackgroundApply(
    this.service,
    this.start,
    this.nodeUp,
    this.generation,
    this.canStart,
  );
  final BackgroundServiceActions service;
  final bool start, nodeUp;
  final int generation;
  final bool Function()? canStart;
  final result = Completer<void>();
}

final backgroundNodeProvider = NotifierProvider<BackgroundNodeController, bool>(
  BackgroundNodeController.new,
);
