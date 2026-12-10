import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/continuous_elapsed_clock.dart';
import '../core/log.dart';
import '../data/transport/veil_transport.dart';
import 'app_controller.dart';
import 'call_service.dart';
import 'group_call_service.dart';
import 'providers.dart';

/// Resource capacity is not a broken IPC connection. Automatic stack
/// replacement is only appropriate for lanes required for ordinary delivery.
bool hasRecoverableLocalIpcFailure(Map<LocalIpcLane, int?> failures) =>
    failures.entries.any(
      (entry) =>
          entry.value != 9 &&
          (entry.key == LocalIpcLane.chat ||
              entry.key == LocalIpcLane.realtime ||
              entry.key == LocalIpcLane.mailbox ||
              entry.key == LocalIpcLane.sibling ||
              entry.key == LocalIpcLane.files),
    );

/// Process-local cooldown, shared by successive stack replacements.
/// Calendar corrections neither extend it nor shorten it.
final class LocalIpcRecoveryCooldown {
  LocalIpcRecoveryCooldown({Duration Function()? elapsed})
    : _elapsed = elapsed ?? startContinuousElapsedClock();

  final Duration Function() _elapsed;
  Duration? _lastAttempt;
  static const interval = Duration(minutes: 2);

  bool tryBegin() {
    final now = _elapsed();
    final previous = _lastAttempt;
    if (previous != null && now - previous < interval) return false;
    _lastAttempt = now;
    return true;
  }
}

/// A terminal local IPC handle cannot be revived by another overlay redial.
/// Use the same fenced stack replacement as changes to node settings. Never
/// restart an all-online roster or interrupt a call automatically.
final localIpcRecoveryProvider = Provider<void>((ref) {
  Timer? pending;
  Object? attemptedStack;
  final cooldown = LocalIpcRecoveryCooldown();
  ref.onDispose(() => pending?.cancel());
  ref.listen(localIpcFailuresProvider, (_, next) {
    final failures = next.asData?.value;
    if (failures == null || !hasRecoverableLocalIpcFailure(failures)) {
      return;
    }
    final stack = ref.read(realStackProvider);
    if (stack == null || identical(stack, attemptedStack) || pending != null) {
      return;
    }
    pending = Timer(const Duration(seconds: 2), () async {
      pending = null;
      if (!ref.mounted ||
          !identical(ref.read(realStackProvider), stack) ||
          ref.read(appControllerProvider).phase != AppPhase.ready ||
          ref.read(sessionProvider) != null ||
          ref.read(callServiceProvider).current?.isLive == true ||
          ref.read(groupCallServiceProvider)?.current?.isLive == true) {
        return;
      }
      // Repeated terminal failures of replacement transports must not cause
      // a reboot loop. The explicit action remains available in settings.
      if (!cooldown.tryBegin()) return;
      attemptedStack = stack;
      try {
        final recovered = await ref
            .read(appControllerProvider.notifier)
            .rebootHostedNodes();
        devLog(() => 'xVeil[ipc]: bounded local recovery result=$recovered');
      } catch (error) {
        devLog(
          () => 'xVeil[ipc]: local recovery failed (${error.runtimeType})',
        );
      }
    });
  }, fireImmediately: true);
});
