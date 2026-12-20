import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/node/mainline_seeds.dart';
import '../../data/node/remembered_peers.dart';
import '../../data/node/rendezvous_settings.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/providers.dart';

class MainlineSeedsTile extends ConsumerWidget {
  const MainlineSeedsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(anonymityRevisionProvider);
    ref.watch(sessionWorkIdentityProvider);
    final node = ref.watch(realStackProvider)?.embeddedNode;
    if (node?.supportsMainlineContacts == false ||
        !ref.watch(storageProvider).isOpen ||
        ref.read(appControllerProvider.notifier).activeIsAnonymous) {
      return const SizedBox.shrink();
    }
    final l = AppL10n.of(context);
    return ListTile(
      dense: true,
      leading: const Icon(Icons.settings_ethernet),
      title: Text(l.mainlineSeedsTitle),
      subtitle: Text(l.mainlineSeedsSummary),
      onTap: () async {
        final controller = ref.read(appControllerProvider.notifier);
        final lease = controller.leaseIdentity();
        final storage = ref.read(storageProvider);
        bool current() =>
            context.mounted &&
            identical(storage, ref.read(storageProvider)) &&
            controller.holdsIdentity(lease) &&
            !controller.activeIsAnonymous;
        try {
          final scope = rememberedPeerScope(
            await rendezvousSettingsInSpace(storage),
          );
          if (!current()) return;
          if (scope == null) throw StateError('No discovery scope');
          var initial = '';
          try {
            initial = (await MainlineSeeds.read(storage, scope)).join('\n');
          } on FormatException {
            // Let the user replace a malformed value.
          }
          if (!current() || !context.mounted) return;
          final value = await showDialog<String>(
            context: context,
            builder: (_) => MainlineSeedsDialog(initial: initial),
          );
          if (value == null || !current()) return;
          if (scope !=
              rememberedPeerScope(await rendezvousSettingsInSpace(storage))) {
            throw StateError('Discovery scope changed');
          }
          if (!current()) return;
          await MainlineSeeds.save(storage, scope, value);
          if (current() && context.mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l.routeAppliesNextStart)));
          }
        } catch (_) {
          if (current() && context.mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l.meetingPointsSaveFailed)));
          }
        }
      },
    );
  }
}

class MainlineSeedsDialog extends StatefulWidget {
  const MainlineSeedsDialog({super.key, required this.initial});
  final String initial;
  @override
  State<MainlineSeedsDialog> createState() => _MainlineSeedsDialogState();
}

class _MainlineSeedsDialogState extends State<MainlineSeedsDialog> {
  late String value = widget.initial;
  bool invalid = false;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(l.mainlineSeedsTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.mainlineSeedsHelp),
          const SizedBox(height: 12),
          TextFormField(
            initialValue: value,
            minLines: 3,
            maxLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              hintText: '192.0.2.1:6881\n[2001:db8::1]:6881',
              errorText: invalid ? l.mainlineSeedsInvalid : null,
              errorMaxLines: 4,
            ),
            onChanged: (v) => setState(() {
              value = v;
              invalid = false;
            }),
          ),
          Text(l.routeAppliesNextStart),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () {
            try {
              Navigator.pop(context, MainlineSeeds.parse(value).join('\n'));
            } on FormatException {
              setState(() => invalid = true);
            }
          },
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}
