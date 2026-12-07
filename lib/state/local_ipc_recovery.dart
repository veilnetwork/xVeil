import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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

/// A terminal local IPC handle cannot be revived by another overlay redial.
/// Use the same fenced stack replacement as changes to node settings. Never
/// restart an all-online roster or interrupt a call automatically.
final localIpcRecoveryProvider = Provider<void>((ref) {
  Timer? pending;
  Object? attemptedStack;
  DateTime? lastAttempt;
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
      final now = DateTime.now();
      if (lastAttempt != null &&
          now.difference(lastAttempt!) < const Duration(minutes: 2)) {
        return;
      }
      attemptedStack = stack;
      lastAttempt = now;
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
