import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/battery_power.dart';
import '../../state/call_slot.dart';
import '../../state/nickname_controller.dart';
import '../../state/providers.dart';

class BatteryWarning extends ConsumerWidget {
  const BatteryWarning({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(appControllerProvider.select((s) => s.phase)) !=
        AppPhase.ready) {
      return const SizedBox.shrink();
    }
    ref.watch(miningRevisionProvider);
    final ctrl = ref.watch(appControllerProvider.notifier);
    final background = ctrl.activeLazyMining;
    final task = ref.watch(nicknameMiningProvider);
    if ((!background && task == null) ||
        ref.watch(batteryPowerProvider).asData?.value != true) {
      return const SizedBox.shrink();
    }
    final l = AppL10n.of(context);
    return IconButton(
      tooltip: l.batteryWarning,
      icon: const Icon(Icons.warning_amber_rounded, color: Colors.amber),
      onPressed: () async {
        final lease = ctrl.leaseIdentity();
        final messenger = ScaffoldMessenger.of(context);
        final apply = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            scrollable: true,
            title: Text(l.batteryWarning),
            content: Text(
              [
                if (background) l.batteryMining,
                if (task != null) l.batteryNickname,
              ].join('\n\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(l.batteryOptimize),
              ),
            ],
          ),
        );
        if (!context.mounted || apply != true || !ctrl.holdsIdentity(lease)) {
          return;
        }
        // Restarting the node would interrupt an active call.
        if (background && ref.read(callSlotProvider).owner != null) {
          messenger.showSnackBar(SnackBar(content: Text(l.batteryWaitForCall)));
          return;
        }
        if (task != null && identical(task, ref.read(nicknameMiningProvider))) {
          task();
        }
        if (!background || !ctrl.activeLazyMining) return;
        try {
          if (await ctrl.setSingleLazyMining(false)) return;
        } catch (_) {
          // The storage may have been closed during the edit.
        }
        if (messenger.mounted && ctrl.holdsIdentity(lease)) {
          messenger.showSnackBar(SnackBar(content: Text(l.batteryFailed)));
        }
      },
    );
  }
}
