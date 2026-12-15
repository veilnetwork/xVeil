import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/chat_folder.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/providers.dart';
import '../../state/screen_lock_controller.dart';
import '../../state/unified_inbox.dart';

/// Sections backed by one store switch the actual owner. Aggregated sections
/// supply a local filter callback and may also offer the All entry.
class IdentityTitle extends ConsumerWidget {
  const IdentityTitle(
    this.title, {
    super.key,
    required this.section,
    this.filter,
    this.onFilter,
    this.unread = const {},
    this.totalUnread = 0,
  });

  final String title;
  final String section;
  final String? filter;
  final ValueChanged<String?>? onFilter;
  final Map<String, int> unread;
  final int totalUnread;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final labels = ref.watch(unifiedInboxIdentitiesProvider);
    if (labels.length < 2 ||
        ref.watch(screenLockProvider.select((s) => s.locked))) {
      return Text(title, overflow: TextOverflow.ellipsis);
    }
    final l = AppL10n.of(context);
    final choice = onFilter == null
        ? ref.watch(activeIdentityProvider)
        : filter;
    final selected = labels.contains(choice) ? choice : null;
    return PopupMenuButton<({String? label})>(
      key: ValueKey('$section-picker'),
      tooltip: onFilter == null ? l.settingsSwitchIdentity : l.trayIdentities,
      onSelected: (item) {
        final next = item.label;
        if (!identical(labels, ref.read(unifiedInboxIdentitiesProvider)) ||
            ref.read(screenLockProvider).locked) {
          return;
        }
        if (onFilter != null) {
          onFilter!(next);
        } else if (next != null && next != selected) {
          ref.read(appControllerProvider.notifier).switchIdentity(next);
        }
      },
      itemBuilder: (_) {
        PopupMenuEntry<({String? label})> item(
          String? label,
          int count,
        ) => CheckedPopupMenuItem<({String? label})>(
          key: ValueKey(('$section-filter', label)),
          checked: selected == label,
          value: (label: label),
          child: Text(
            '${label ?? l.chatsFolderAll}${count > 0 ? ' · ${unreadBadgeText(count)}' : ''}',
            overflow: TextOverflow.ellipsis,
          ),
        );
        return [
          if (onFilter != null) item(null, totalUnread),
          for (final label in labels) item(label, unread[label] ?? 0),
        ];
      },
      child: SizedBox(
        height: 48,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                selected == null ? title : '$title · $selected',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }
}
