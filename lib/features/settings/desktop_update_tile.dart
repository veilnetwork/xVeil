import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../l10n/app_localizations.dart';
import '../../state/desktop_updates.dart';

class DesktopUpdateButton extends ConsumerWidget {
  const DesktopUpdateButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(desktopUpdates) != DesktopPhase.downloaded) {
      return const SizedBox.shrink();
    }
    final manager = ref.read(desktopUpdates.notifier);
    if (!manager.eligible) return const SizedBox.shrink();
    final l = AppL10n.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
      child: FilledButton.icon(
        icon: const Icon(Icons.system_update_alt),
        label: Text('${l.desktopRestart} · ${manager.version}'),
        onPressed: () async {
          if (manager.safeToRestart) {
            await manager.restart();
          } else {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l.desktopBusy)));
          }
        },
      ),
    );
  }
}

class DesktopUpdateTile extends ConsumerWidget {
  const DesktopUpdateTile({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final phase = ref.watch(desktopUpdates);
    final manager = ref.read(desktopUpdates.notifier);
    if (phase == DesktopPhase.notManaged) {
      return ListTile(
        title: Text(l.desktopChannel),
        subtitle: Text(l.desktopLauncher),
      );
    }
    final busy =
        phase == DesktopPhase.loading || phase == DesktopPhase.restarting;
    Future<void> save(bool auto, bool discovery) async {
      if (!await manager.configure(discovery: discovery, auto: auto) &&
          context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.updateCheckChoiceNotSaved)));
      }
    }

    return Column(
      children: [
        SwitchListTile(
          title: Text(l.desktopAuto),
          subtitle: Text(l.desktopTrust),
          value: manager.automatic,
          onChanged: busy ? null : (v) => save(v, manager.dht),
        ),
        SwitchListTile(
          title: Text(l.desktopDht),
          value: manager.dht,
          onChanged: busy ? null : (v) => save(manager.automatic, v),
        ),
        ListTile(
          title: Text(
            !manager.eligible
                ? l.desktopPaused
                : switch (phase) {
                    DesktopPhase.checking => l.updateChecking,
                    DesktopPhase.unavailable => l.updateCouldNotCheck,
                    DesktopPhase.current => l.updateUpToDate,
                    DesktopPhase.downloaded => l.updateAvailable(
                      manager.version!,
                    ),
                    _ => l.updateNotChecked,
                  },
          ),
        ),
        if (phase == DesktopPhase.downloaded)
          const DesktopUpdateButton()
        else
          OutlinedButton(
            onPressed:
                busy || !manager.eligible || phase == DesktopPhase.checking
                ? null
                : () => manager.check(manual: true),
            child: Text(l.updateCheckNow),
          ),
      ],
    );
  }
}
