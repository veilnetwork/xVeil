import '../identity/profile_avatar.dart';
import '../../state/self_presentation.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/storage/profile_preferences.dart';
import '../../data/storage/app_profile.dart';
import '../settings/battery_warning.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../../state/messaging.dart';
import '../../data/node/node_controller.dart' show NodePhase;
import '../../state/providers.dart'
    show nodeStatusProvider, sessionCountProvider;
import '../common/storage_acl_details.dart' show AcceptedAccessWarningButton;
import 'app_update_tile.dart';
import 'account_settings_screen.dart';
import 'error_report.dart';
import 'settings_search.dart';

/// The account card is the only account entry. Pending requests stay visible
/// even when the technical shortcuts are closed.
///
/// It also hides the profile switcher. Profiles are a maintenance tool, not a
/// feature to browse into: someone who has no reason to run two installations
/// should never meet a screen offering to split their data in half. Three taps
/// on the title reveal it, and the reveal is remembered so it is a one-time
/// gesture rather than a password.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const _tapsToReveal = 3;

  /// Taps must be deliberate: a stray tap now and another next week should not
  /// add up to a reveal.
  static const _tapWindow = Duration(seconds: 2);

  bool _revealed = false;
  int _taps = 0;
  Timer? _tapReset;

  @override
  void initState() {
    super.initState();
    _loadRevealed();
  }

  @override
  void dispose() {
    _tapReset?.cancel();
    super.dispose();
  }

  Future<void> _loadRevealed() async {
    final prefs = await profilePreferences();
    final revealed = prefs.getBool(AppProfiles.revealedPref) ?? false;
    if (!mounted || !revealed) return;
    setState(() => _revealed = true);
  }

  Future<void> _tapTitle() async {
    if (_revealed) return;
    _tapReset?.cancel();
    _taps++;
    if (_taps < _tapsToReveal) {
      _tapReset = Timer(_tapWindow, () => _taps = 0);
      return;
    }
    _taps = 0;
    final prefs = await profilePreferences();
    await prefs.setBool(AppProfiles.revealedPref, true);
    if (!mounted) return;
    setState(() => _revealed = true);
    final l = AppL10n.of(context);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l.profileRevealed)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final waiting = ref.watch(pendingClearRequestsProvider).value?.length ?? 0;
    final identity = ref.watch(appControllerProvider.select((s) => s.identity));
    final canSwitch = ref.watch(
      appControllerProvider.select(
        (s) => s.isMaster && s.identities.length > 1,
      ),
    );
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        actions: const [
          BatteryWarning(),
          SettingsSearchButton(),
          AcceptedAccessWarningButton(),
        ],
        title: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _tapTitle,
          child: Text(l.settingsTitle),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                if (identity == null)
                  _category(
                    Icons.manage_accounts_outlined,
                    l.settingsCatAccount,
                    '/settings/account',
                    hint: l.settingsCatAccountHint,
                  )
                else
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      leading: const IdentityAvatar(
                        radius: 24,
                        fallback: Icon(Icons.person_outline),
                      ),
                      title: Text(
                        ref.watch(selfPresentationProvider).label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(l.settingsCatAccount),
                      trailing: canSwitch
                          ? IconButton(
                              tooltip: l.settingsSwitchIdentity,
                              icon: const Icon(Icons.switch_account_outlined),
                              onPressed: () =>
                                  AccountSettingsScreen.switchIdentity(
                                    context,
                                    ref,
                                  ),
                            )
                          : const Icon(Icons.chevron_right),
                      onTap: () => context.push('/settings/account'),
                    ),
                  ),
                if (waiting > 0) _clearRequestsTile(l, waiting),
                _category(
                  Icons.chat_outlined,
                  l.settingsCatChats,
                  '/settings/chats',
                ),
                _category(
                  Icons.lock_person_outlined,
                  l.settingsCatPrivacy,
                  '/settings/privacy',
                  hint: l.settingsCatPrivacyHint,
                ),
                _category(
                  Icons.hub_outlined,
                  l.settingsConnectionTitle,
                  '/network',
                  hint: identity == null
                      ? l.settingsConnectionHint
                      : _connection(l),
                ),
                const Divider(),
                _category(
                  Icons.palette_outlined,
                  l.settingsAppearance,
                  '/settings/appearance',
                  hint: l.settingsCatAppearanceHint,
                ),
                _category(
                  Icons.sd_storage_outlined,
                  l.settingsCatData,
                  '/settings/storage',
                ),
                if (_revealed)
                  _category(
                    Icons.switch_account_outlined,
                    l.profileTitle,
                    '/settings/profiles',
                    hint: l.profileSettingsHint,
                  ),
                _advanced(l, waiting, ref.watch(selfPresentationProvider).nodeId),
                const Divider(),
                _sectionHeader(l.updateSectionTitle),
                const AppUpdateTile(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _connection(AppL10n l) {
    final status = ref.watch(nodeStatusProvider);
    final peers = ref.watch(sessionCountProvider).asData?.value;
    if (status.hasError) return l.networkStatusError;
    return switch (status.asData?.value.phase) {
      NodePhase.connected when peers != null && peers > 0 =>
        '${l.networkStatusConnected} · ${l.networkPeers(peers)}',
      NodePhase.connected when peers == 0 => l.networkStatusOffline,
      NodePhase.error => l.networkStatusError,
      NodePhase.stopped || NodePhase.offline => l.networkStatusOffline,
      _ => l.networkStatusConnecting,
    };
  }

  Widget _category(
    IconData icon,
    String title,
    String route, {
    String? hint,
    int count = 0,
  }) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: hint == null ? null : Text(hint),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (count > 0) Badge(label: Text('$count')),
        const Icon(Icons.chevron_right),
      ],
    ),
    onTap: () => context.push(route),
  );

  Widget _clearRequestsTile(AppL10n l, int waiting) => _category(
    Icons.delete_sweep_outlined,
    l.clearRequestsTitle,
    '/settings/clear-requests',
    count: waiting,
  );

  Widget _sectionHeader(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );

  Widget _advanced(AppL10n l, int waiting, String? id) => ExpansionTile(
    key: const ValueKey('settings-advanced'),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    leading: const Icon(Icons.tune),
    title: Text(l.settingsAdvanced),
    subtitle: Text(l.settingsAdvancedHint),
    children: [
      _category(Icons.people_outline, l.peersTitle, '/peers'),
      _category(Icons.dns_outlined, l.networkNodesTitle, '/nodes'),
      _category(Icons.vpn_lock_outlined, l.networkRouteTitle, '/route'),
      if (waiting == 0) _clearRequestsTile(l, waiting),
      if (id != null)
        ListTile(
          leading: const Icon(Icons.badge_outlined),
          title: Text(l.settingsIdentitySection),
          subtitle: SelectableText(id),
        ),
      ListTile(
        leading: const Icon(Icons.info_outline),
        title: Text(l.settingsAbout),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showAboutDialog(
          context: context,
          applicationName: 'xVeil',
          applicationVersion: kAppVersion,
          applicationIcon: const Padding(
            padding: EdgeInsets.all(4),
            child: Icon(Icons.shield_moon, size: 36),
          ),
          children: const [
            Text('veil: $kVeilBuildVersion'),
            Text('hidden-volume: $kHiddenVolumeBuildVersion'),
          ],
        ),
      ),
      const CopyErrorReportTile(phase: 'settings'),
    ],
  );
}
