import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/background_node_settings.dart';
import '../../desktop/desktop_tray.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/chat_page_size_controller.dart';
import '../../state/close_to_tray_controller.dart';
import '../../state/notifications.dart';
import '../../state/providers.dart' show activeIdentityProvider;
import '../../state/reactions_visibility_controller.dart';

/// Settings → Chats & notifications: how messages reach you (notifications,
/// background delivery, close-to-tray) and how a chat loads.
class ChatsSettingsScreen extends ConsumerWidget {
  const ChatsSettingsScreen({super.key, this.showDetails = false});
  final bool showDetails;

  Future<void> _pickPreview(
    BuildContext context,
    WidgetRef ref,
    AppL10n l,
  ) async {
    final current = ref.read(notificationSettingsProvider).preview;
    final choice = await showDialog<NotificationPreview>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l.notificationsPreview),
        children: [
          for (final entry in <(NotificationPreview, String)>[
            (NotificationPreview.hidden, l.notificationsPreviewHidden),
            (NotificationPreview.full, l.notificationsPreviewFull),
          ])
            ListTile(
              title: Text(entry.$2),
              trailing: current == entry.$1 ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(context).pop(entry.$1),
            ),
        ],
      ),
    );
    if (choice == null) return;
    await ref.read(notificationSettingsProvider.notifier).setPreview(choice);
  }

  Future<void> _pickChatPageSize(
    BuildContext context,
    WidgetRef ref,
    AppL10n l,
  ) async {
    final current = ref.read(chatPageSizeProvider);
    final choice = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l.settingsChatPageSize),
        children: [
          for (final n in kChatPageSizeChoices)
            ListTile(
              title: Text('$n'),
              trailing: current == n ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(context).pop(n),
            ),
        ],
      ),
    );
    if (choice == null) return;
    await ref.read(chatPageSizeProvider.notifier).set(choice);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.settingsCatChats),
      ),
      body: ListView(
        children: [
          if (ref.watch(activeIdentityProvider) case final String label)
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(label),
              subtitle: Text(l.settingsIdentitySection),
            ),
          // Notifications: a deniability messenger defaults to HIDDEN previews
          // (no sender/text on the lock screen); the preview level is its own
          // row.
          Builder(
            builder: (_) {
              final ns = ref.watch(notificationSettingsProvider);
              return Column(
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.notifications_outlined),
                    title: Text(l.notificationsEnabled),
                    value: ns.enabled,
                    onChanged: (v) => ref
                        .read(notificationSettingsProvider.notifier)
                        .setEnabled(v),
                  ),
                  if (ns.enabled)
                    ListTile(
                      leading: const Icon(Icons.visibility_off_outlined),
                      title: Text(l.notificationsPreview),
                      subtitle: Text(
                        ns.preview == NotificationPreview.full
                            ? l.notificationsPreviewFull
                            : l.notificationsPreviewHidden,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _pickPreview(context, ref, l),
                    ),
                ],
              );
            },
          ),
          // Reactions: a local display preference for 1:1 chats AND groups —
          // hides the chips under bubbles and the quick-react bar in the
          // message menu. Reactions keep syncing; toggling back restores them.
          SwitchListTile(
            secondary: const Icon(Icons.add_reaction_outlined),
            title: Text(l.settingsShowReactions),
            subtitle: Text(l.settingsShowReactionsHint),
            isThreeLine: true,
            value: ref.watch(showReactionsProvider),
            onChanged: (v) => ref.read(showReactionsProvider.notifier).set(v),
          ),
          const Divider(),
          ListTile(
            title: Text(
              l.settingsLocalSection,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          // Desktop only: close the window to the tray (keep the node running)
          // vs quit. Hidden on mobile, where there is no desktop window.
          if (isDesktopTrayPlatform)
            SwitchListTile(
              secondary: const Icon(Icons.dock_outlined),
              title: Text(l.settingsCloseToTray),
              subtitle: Text(l.settingsCloseToTrayHint),
              isThreeLine: true,
              value: ref.watch(closeToTrayProvider),
              onChanged: (v) => ref.read(closeToTrayProvider.notifier).set(v),
            ),
          // Android only: keep the embedded node running when the app is
          // backgrounded / the screen is off. Runs a foreground service (wake
          // lock + persistent notification) and asks for the Doze battery
          // exemption. Off by default: the visible notification advertises the
          // app is running (a deniability trade-off).
          if (defaultTargetPlatform == TargetPlatform.android)
            BackgroundNodeSettings(
              icon: Icons.cloud_sync_outlined,
              title: Text(l.settingsKeepNodeBackground),
              subtitle: Text(l.settingsKeepNodeBackgroundHint),
            ),
          ExpansionTile(
            key: const ValueKey('chat-details'),
            initiallyExpanded: showDetails,
            leading: const Icon(Icons.tune),
            title: Text(l.settingsAdvanced),
            subtitle: Text(l.settingsChatPageSize),
            children: [
              // Chat pagination: how many recent messages a chat loads initially
              // (and the "load earlier" step). Bounds decrypt + list-build work.
              ListTile(
                leading: const Icon(Icons.format_list_numbered_outlined),
                title: Text(l.settingsChatPageSize),
                subtitle: Text(l.settingsChatPageSizeHint),
                trailing: Text(
                  '${ref.watch(chatPageSizeProvider)}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                onTap: () => _pickChatPageSize(context, ref, l),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
