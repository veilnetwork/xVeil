import 'dart:async';
import 'dart:io' show Platform;

import 'package:clock/clock.dart' as wall;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/log.dart';
import '../core/diagnostic_journal.dart';
import '../core/diagnostic_background.dart';
import '../data/veil_stack.dart';
import 'group_service_providers.dart';
import 'messaging_providers.dart';
import 'providers.dart';
import 'background_node_controller.dart';
import 'call_service.dart';
import 'group_call_service.dart';

/// Re-dial the overlay when the app comes back from the background.
///
/// The lifecycle half of the suspended-node defect (2026-08-17): an Android
/// node that loses its sessions while the app is backgrounded comes back
/// COMPLETELY dark — zero inbound from anyone, its own mailbox unreachable,
/// and senders' "live leg ok" a fiction, because the transport accepts frames
/// that then evaporate. Nothing in the runtime re-dials on its own; waking
/// the screen and foregrounding the app change nothing, and before this
/// observer only a full app restart revived the node.
///
/// On resume after a real absence the observer re-joins the boot's seed set
/// (joining a session that is still alive is a cheap no-op) and nudges the
/// mailbox drain, so queued mail surfaces the moment connectivity is back
/// rather than on the idle cadence.
///
/// The absence threshold keeps alt-tab flapping free: a resume within it is
/// ignored. Sessions survive short pauses; it is the minutes-long ones that
/// kill them.
const kResumeRedialAfter = Duration(seconds: 45);

final resumeReconnectProvider = Provider<void>((ref) {
  final observer = _ResumeReconnectObserver(ref);
  final binding = WidgetsBinding.instance;
  binding.addObserver(observer);
  ref.onDispose(() {
    binding.removeObserver(observer);
    observer.dispose();
  });
});

class _ResumeReconnectObserver with WidgetsBindingObserver {
  _ResumeReconnectObserver(this._ref);
  final Ref _ref;

  DateTime? _pausedAt;
  final _pending = Map<RealVeilStack, Duration>.identity();
  final _redialing = Set<RealVeilStack>.identity();
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _pending.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(sampleDiagnosticBackgroundState());
    diagnosticJournal.record(
      DiagnosticEvent.lifecycle,
      values: {DiagnosticMetric.state: state.index},
    );
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _pausedAt ??= wall.clock.now();
      case AppLifecycleState.resumed:
        final away = _pausedAt == null
            ? Duration.zero
            : wall.clock.now().difference(_pausedAt!);
        _pausedAt = null;
        if (Platform.isAndroid) {
          unawaited(
            _ref
                .read(backgroundNodeProvider.notifier)
                .recoverOnResume(
                  canRestart: () =>
                      !_disposed &&
                      WidgetsBinding.instance.lifecycleState ==
                          AppLifecycleState.resumed &&
                      _runningStacks().isNotEmpty &&
                      _ref.read(callServiceProvider).current?.isLive != true &&
                      _ref.read(groupCallServiceProvider)?.current?.isLive !=
                          true,
                ),
          );
        }
        if (away < kResumeRedialAfter) return;
        _requestRedial(away);
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  Set<RealVeilStack> _runningStacks() {
    final active = _ref.read(realStackProvider);
    final session = _ref.read(sessionProvider);
    return Set<RealVeilStack>.identity()..addAll([
      ?active,
      if (session != null)
        for (final label in session.labels) ?session.stackFor(label),
    ]);
  }

  void _requestRedial(Duration away) {
    if (_disposed) return;
    try {
      for (final stack in _runningStacks()) {
        _pending[stack] = away;
        if (_redialing.add(stack)) unawaited(_redial(stack));
      }
    } catch (error) {
      devLog(() => 'xVeil[bootstrap]: resume stack lookup failed: $error');
    }
  }

  Future<void> _redial(RealVeilStack stack) async {
    try {
      while (!_disposed) {
        final away = _pending.remove(stack);
        if (away == null) return;
        try {
          if (!_runningStacks().contains(stack)) return;
          devLog(
            () =>
                'xVeil[bootstrap]: resumed after ${away.inSeconds}s away — '
                're-dialing the overlay',
          );
          await stack.redialSeeds();
          if (!_disposed && !_pending.containsKey(stack)) _wakeIdentity(stack);
        } catch (error) {
          devLog(() => 'xVeil[bootstrap]: resume redial failed: $error');
        }
      }
    } finally {
      _redialing.remove(stack);
    }
  }

  void _wakeIdentity(RealVeilStack stack) {
    final active = identical(_ref.read(realStackProvider), stack);
    final session = _ref.read(sessionProvider);
    if (session != null) {
      for (final label in session.labels) {
        if (identical(session.stackFor(label), stack)) {
          session.messagingFor(label)?.nudgeMailboxDrain();
          if (active && _ref.read(activeIdentityProvider) == label) {
            _pullActiveDeviceHistory();
          }
          return;
        }
      }
    }
    if (!active) return;
    _ref.read(messagingServiceProvider).nudgeMailboxDrain();
    _pullActiveDeviceHistory();
  }

  void _pullActiveDeviceHistory() {
    final pull = _ref.read(groupServiceProvider)?.pullFromMyDevices();
    if (pull != null) {
      unawaited(
        pull.then<void>(
          (_) {},
          onError: (Object error) {
            devLog(() => 'xVeil[bootstrap]: resume device sync failed: $error');
          },
        ),
      );
    }
  }
}
