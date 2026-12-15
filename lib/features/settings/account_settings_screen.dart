import '../identity/profile_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../common/safe_modal_sheet.dart';
import '../common/help_label.dart';
import '../../data/storage/storage.dart';
import '../settings/battery_warning.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../../state/device_silence.dart';
import '../../state/keep_all_online_controller.dart';
import '../../state/providers.dart';

/// Settings → Identities & account: everything about WHO you are on this
/// device — active identity anonymity, switching, adding/managing identities,
/// the decoy master and the all-online mode.
class AccountSettingsScreen extends ConsumerWidget {
  const AccountSettingsScreen({super.key});

  /// Bottom-sheet identity switcher (master mode). Tapping an identity calls
  /// switchIdentity — a fast view re-point in all-online mode, a node swap in
  /// one-active mode. The active identity is marked and a no-op.
  static Future<void> switchIdentity(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final state = ref.read(appControllerProvider);
    // All-online: every identity's storage is open, so we can show each one's
    // unread total — the signal for which identity to switch to.
    final session = ref.read(sessionProvider);
    final unread = <String, Future<int>>{
      for (final label in state.identities)
        if (label != state.activeIdentity)
          if (session?.storageFor(label) case final storage?)
            label: _unreadCount(storage),
    };
    final l = AppL10n.of(context);
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    await showAppModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        // StatefulBuilder so an in-place anonymity toggle re-renders the row.
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final label in state.identities)
                  ListTile(
                    leading: CircleAvatar(
                      child: Text(label.characters.first.toUpperCase()),
                    ),
                    title: Text(label),
                    subtitle: ctrl.isIdentityAnonymous(label)
                        ? Text(
                            l.settingsAnonymousRouting,
                            style: TextStyle(
                              color: Theme.of(ctx).colorScheme.primary,
                            ),
                          )
                        : null,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (label == state.activeIdentity)
                          const Icon(Icons.check)
                        else if (unread[label] case final count?)
                          FutureBuilder<int>(
                            future: count,
                            builder: (context, snapshot) {
                              final value = snapshot.data ?? 0;
                              return value > 0
                                  ? Badge(label: Text('$value'))
                                  : const SizedBox.shrink();
                            },
                          ),
                        IconButton(
                          tooltip: l.settingsAnonymousRouting,
                          icon: Icon(
                            ctrl.isIdentityAnonymous(label)
                                ? Icons.shield_moon
                                : Icons.shield_moon_outlined,
                          ),
                          color: ctrl.isIdentityAnonymous(label)
                              ? Theme.of(ctx).colorScheme.primary
                              : null,
                          onPressed: () async {
                            final next = !ctrl.isIdentityAnonymous(label);
                            bool ok = false;
                            try {
                              ok = await ctrl.setIdentityAnonymous(label, next);
                            } catch (_) {
                              ok = false;
                            }
                            // The toggle reboots the node → flips to the
                            // preparing route → tears this modal sheet down.
                            // Guard mounted BEFORE touching setSheetState (a
                            // disposed StateSetter throws the _dependents red
                            // screen — same class as the password-dialog fix).
                            if (!ctx.mounted) return;
                            setSheetState(() {});
                            if (!ok) return;
                            final appliesOnNextStart =
                                session == null &&
                                label != state.activeIdentity;
                            final hint = appliesOnNextStart
                                ? (next
                                      ? l.settingsAnonymousEnabledHint
                                      : l.settingsAnonymousDisabledHint)
                                : (next
                                      ? l.securityCenterAnonymousOn
                                      : l.securityCenterAnonymousOff);
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(content: Text('$label — $hint')),
                            );
                          },
                        ),
                      ],
                    ),
                    onTap: () {
                      Navigator.of(sheet).pop();
                      if (label != state.activeIdentity &&
                          ctrl.holdsIdentity(lease)) {
                        ctrl.switchIdentity(label);
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Future<int> _unreadCount(Storage storage) async {
    try {
      return (await storage.loadConversations()).fold<int>(
        0,
        (sum, conversation) => sum + conversation.unread,
      );
    } catch (_) {
      return 0;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final master = ref.watch(
      appControllerProvider.select((s) => (s.isMaster, s.activeIdentity)),
    );
    // Anonymity is read off the notifier below (roster flag / space setting),
    // not off AppState — so the toggle's own effect is invisible to the watch
    // above. This makes the three tiles that depend on it redraw.
    ref.watch(anonymityRevisionProvider);
    ref.watch(miningRevisionProvider);
    final controller = ref.read(appControllerProvider.notifier);
    final devicesHidden = master.$1
        ? (master.$2 == null || controller.isIdentityAnonymous(master.$2!))
        : controller.singleIdentityAnonymous;
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        actions: const [BatteryWarning()],
        title: Text(l.settingsCatAccount),
      ),
      body: ListView(
        children: [
          if (ref.watch(appControllerProvider.select((s) => s.identity)) !=
              null) ...[
            const EditIdentityAvatar(),
            const Divider(),
          ],
          // Explain the recovery credential and what the local export marker
          // knows. A missing marker does not prove that no backup exists.
          // Export remains available on the Devices screen.
          ref
              .watch(identityRecoveryProvider)
              .maybeWhen(
                data: (recovery) {
                  if (recovery == null) return const SizedBox.shrink();
                  final scheme = Theme.of(context).colorScheme;
                  final (icon, colour, status, text) = switch (recovery.state) {
                    IdentityRecoveryState.certificate => (
                      recovery.saved
                          ? Icons.verified_user_outlined
                          : Icons.shield_outlined,
                      recovery.saved ? scheme.primary : Colors.amber,
                      recovery.saved
                          ? l.settingsRecoverySaved
                          : l.settingsRecoveryCheck,
                      recovery.saved
                          ? l.settingsRecoveryByCertificate
                          : '${l.settingsRecoveryByCertificate} '
                                '${l.settingsRecoveryCertificateMissing}',
                    ),
                    IdentityRecoveryState.bundleNoCopy => (
                      Icons.shield_outlined,
                      Colors.amber,
                      l.settingsRecoveryNeedsCopy,
                      l.settingsRecoveryBundleNoCopy,
                    ),
                    IdentityRecoveryState.phraseOnly => (
                      Icons.password_outlined,
                      scheme.primary,
                      l.settingsRecoveryWords,
                      l.settingsRecoveryPhraseOnly,
                    ),
                    IdentityRecoveryState.nothing => (
                      Icons.key_off_outlined,
                      Colors.amber,
                      l.settingsRecoveryBackupNeeded,
                      l.settingsRecoveryNothing,
                    ),
                    IdentityRecoveryState.unavailable => (
                      Icons.warning_amber_rounded,
                      Colors.amber,
                      l.settingsRecoveryUnknown,
                      l.settingsRecoveryUnavailable,
                    ),
                  };
                  return ListTile(
                    leading: Icon(icon, color: colour),
                    title: Text(l.settingsRecoveryTitle),
                    subtitle: Text(status),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InlineHelpButton(
                          title: l.settingsRecoveryTitle,
                          help: text,
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: () => context.push(
                      devicesHidden ||
                              recovery.state == IdentityRecoveryState.nothing ||
                              recovery.state ==
                                  IdentityRecoveryState.unavailable
                          ? '/settings/transfer'
                          : '/settings/devices?recovery=1',
                    ),
                  );
                },
                orElse: () => const SizedBox.shrink(),
              ),
          Builder(
            builder: (_) {
              if (devicesHidden) return const SizedBox.shrink();
              // A device silent for a month is offered for unlinking here as
              // well, so the offer does not wait for someone to open the
              // devices screen.
              final away =
                  ref.watch(devicesToSuggestUnlinkingProvider).value?.length ??
                  0;
              return ListTile(
                leading: const Icon(Icons.devices_outlined),
                title: Text(l.settingsDevices),
                subtitle: away == 0
                    ? Text(l.settingsDevicesHint)
                    : Text(
                        l.settingsDevicesUnlinkOffer(away),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/devices'),
              );
            },
          ),
          // Anonymity toggle for the active identity. The subtitle describes
          // the selected state; a pending-restart message belongs only to an
          // action that has actually just been taken.
          Builder(
            builder: (_) {
              final ctrl = ref.read(appControllerProvider.notifier);
              final isMaster = master.$1;
              final active = master.$2;
              final anon = isMaster
                  ? (active != null && ctrl.isIdentityAnonymous(active))
                  : ctrl.singleIdentityAnonymous;
              return SwitchListTile(
                secondary: const Icon(Icons.shield_moon_outlined),
                title: Text(l.settingsAnonymousRouting),
                subtitle: Text(
                  anon
                      ? l.securityCenterAnonymousOn
                      : l.securityCenterAnonymousOff,
                ),
                isThreeLine: true,
                value: anon,
                onChanged: (isMaster && active == null)
                    ? null
                    : (v) => isMaster
                          ? ctrl.setIdentityAnonymous(active!, v)
                          : ctrl.setSingleIdentityAnonymous(v),
              );
            },
          ),
          if (master.$1)
            ListTile(
              leading: const Icon(Icons.switch_account_outlined),
              title: Text(l.settingsSwitchIdentity),
              subtitle: master.$2 != null ? Text(master.$2!) : null,
              trailing: const Icon(Icons.chevron_right),
              onTap: () => switchIdentity(context, ref),
            ),
          // Nickname (public @name) — SOVEREIGN identities only: a public
          // name is a linkability signal, so the entry is hidden for an
          // anonymous active identity (same policy as the P2P gate).
          Builder(
            builder: (_) {
              final ctrl = ref.read(appControllerProvider.notifier);
              final isMaster = master.$1;
              final active = master.$2;
              final anon = isMaster
                  ? (active == null || ctrl.isIdentityAnonymous(active))
                  : ctrl.singleIdentityAnonymous;
              if (anon) return const SizedBox.shrink();
              return ListTile(
                leading: const Icon(Icons.alternate_email),
                title: Text(l.settingsNickname),
                subtitle: Text(l.settingsNicknameHint),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/settings/nickname'),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.import_export),
            title: Text(l.transferTitle),
            subtitle: Text(l.settingsTransferHint),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/settings/transfer'),
          ),
          ListTile(
            leading: const Icon(Icons.person_add_alt_1_outlined),
            title: Text(l.settingsAddIdentity),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/add-identity'),
          ),
          if (master.$1)
            ListTile(
              leading: const Icon(Icons.manage_accounts_outlined),
              title: Text(l.settingsManageIdentities),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/manage-identities'),
            ),
          ExpansionTile(
            key: const ValueKey('account-details'),
            leading: const Icon(Icons.tune),
            title: Text(l.settingsAdvanced),
            subtitle: master.$1 ? Text(l.settingsKeepAllOnline) : null,
            children: [
              if (master.$1)
                SwitchListTile(
                  secondary: const Icon(Icons.wifi_tethering_outlined),
                  title: Text(l.settingsKeepAllOnline),
                  subtitle: Text(l.settingsKeepAllOnlineHint),
                  isThreeLine: true,
                  value: ref.watch(keepAllOnlineProvider),
                  onChanged: (v) =>
                      ref.read(keepAllOnlineProvider.notifier).set(v),
                ),
              // Optional background identity PoW for a single identity. This is
              // costly for a client and unnecessary for messaging, so it starts off.
              if (!master.$1)
                Builder(
                  builder: (_) {
                    final ctrl = ref.read(appControllerProvider.notifier);
                    final on = ctrl.activeLazyMining;
                    return SwitchListTile(
                      secondary: const Icon(Icons.memory_outlined),
                      title: Text(l.settingsLazyMining),
                      subtitle: Text(
                        on
                            ? l.settingsLazyMiningEnabledHint
                            : l.settingsLazyMiningDisabledHint,
                      ),
                      isThreeLine: true,
                      value: on,
                      onChanged: (enabled) async {
                        if (enabled) {
                          final lease = ctrl.leaseIdentity();
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (dialog) => AlertDialog(
                              scrollable: true,
                              title: Text(l.settingsMiningConfirm),
                              content: Text(l.settingsMiningDetails),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dialog, false),
                                  child: Text(l.actionCancel),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(dialog, true),
                                  child: Text(l.settingsMiningEnable),
                                ),
                              ],
                            ),
                          );
                          if (!context.mounted ||
                              confirmed != true ||
                              !ctrl.holdsIdentity(lease)) {
                            return;
                          }
                        }
                        await ctrl.setSingleLazyMining(enabled);
                      },
                    );
                  },
                ),
              if (master.$1)
                ListTile(
                  leading: const Icon(Icons.theater_comedy_outlined),
                  title: Text(l.settingsDecoyMaster),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/decoy-master'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
