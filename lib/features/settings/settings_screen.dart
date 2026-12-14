import '../identity/profile_avatar.dart';
import '../../state/self_presentation.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/storage/profile_preferences.dart';
import '../../data/storage/app_profile.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../../state/messaging.dart';
import '../common/storage_acl_details.dart' show AcceptedAccessWarningButton;
import 'app_update_tile.dart';
import 'error_report.dart';
import 'settings_search.dart';

/// Settings root: the identity card + one tile per everyday category (each a
/// pushed subpage), then the update section, then a collapsed Advanced group.
/// The categories own the actual controls — see account/privacy/chats/storage/
/// appearance_settings_screen.
///
/// Advanced holds only what nobody goes looking for on the way to a setting:
/// the build details and the report to hand support. Collapsing them costs a
/// tap, not a hunt — the header names its contents, so the tiles are still
/// findable by reading the screen. Deliberately NOT in there: the pending
/// clear-request badge (see [_clearRequestsTile]) and the update switch, which
/// is an opt-out of an outbound connection and has to stay reachable without
/// unfolding anything.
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
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        actions: const [SettingsSearchButton(), AcceptedAccessWarningButton()],
        title: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _tapTitle,
          child: Text(l.settingsTitle),
        ),
      ),
      body: ListView(
        children: [
          ..._identityCard(),
          _category(
            icon: Icons.manage_accounts_outlined,
            title: l.settingsCatAccount,
            subtitle: l.settingsCatAccountHint,
            route: '/settings/account',
          ),
          _category(
            icon: Icons.lock_person_outlined,
            title: l.settingsCatPrivacy,
            subtitle: l.settingsCatPrivacyHint,
            route: '/settings/privacy',
          ),
          _category(
            icon: Icons.chat_outlined,
            title: l.settingsCatChats,
            subtitle: l.settingsCatChatsHint,
            route: '/settings/chats',
          ),
          _clearRequestsTile(l),
          _category(
            icon: Icons.sd_storage_outlined,
            title: l.settingsCatData,
            subtitle: l.settingsCatDataHint,
            route: '/settings/storage',
          ),
          _category(
            icon: Icons.hub_outlined,
            title: l.settingsConnectionTitle,
            subtitle: l.settingsConnectionHint,
            route: '/network',
          ),
          _category(
            icon: Icons.palette_outlined,
            title: l.settingsAppearance,
            subtitle: l.settingsCatAppearanceHint,
            route: '/settings/appearance',
          ),
          if (_revealed)
            _category(
              icon: Icons.switch_account_outlined,
              title: l.profileTitle,
              subtitle: l.profileSettingsHint,
              route: '/settings/profiles',
            ),
          const Divider(),
          _sectionHeader(l.updateSectionTitle),
          const AppUpdateTile(),
          const Divider(),
          _advanced(l),
          // "Lock now" moved to the navigation drawer's bottom menu (user
          // request): locking is a session action, not a setting.
        ],
      ),
    );
  }

  /// The signed-in identity, which doubles as the entry to the account page.
  /// Empty until a session is ready.
  List<Widget> _identityCard() {
    final identity = ref.watch(appControllerProvider.select((s) => s.identity));
    if (identity == null) return const [];
    final presentation = ref.watch(selfPresentationProvider);
    return [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Card(
          child: ListTile(
            onTap: () => context.push('/settings/account'),
            leading: const IdentityAvatar(
              radius: 26,
              fallback: Icon(Icons.person_outline),
            ),
            title: Text(presentation.label),
            subtitle: Text(
              identity.nodeId.hex,
              style: const TextStyle(fontFeatures: []),
            ),
          ),
        ),
      ),
    ];
  }

  /// A category tile: what it is, what it holds, where it goes.
  Widget _category({
    required IconData icon,
    required String title,
    required String subtitle,
    required String route,
    bool threeLine = false,
    Widget? trailing,
  }) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    isThreeLine: threeLine,
    trailing: trailing ?? const Icon(Icons.chevron_right),
    onTap: () => context.push(route),
  );

  /// Somewhere for an unanswered request to be SEEN. A chat set to ask before
  /// clearing is only telling the truth while this exists — the alternative is
  /// a policy that says "I will ask you" and behaves as "never". The count is
  /// what makes it findable without hunting, and it is the reason the default
  /// could move to asking at all. Hence this tile stays OUTSIDE Advanced:
  /// folded into a collapsed group it would stop being a promise at all.
  Widget _clearRequestsTile(AppL10n l) {
    final waiting = ref.watch(pendingClearRequestsProvider).value?.length ?? 0;
    return _category(
      icon: Icons.delete_sweep_outlined,
      title: l.clearRequestsTitle,
      subtitle: l.clearRequestsHint,
      route: '/settings/clear-requests',
      threeLine: true,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (waiting > 0) Badge(label: Text('$waiting')),
          const Icon(Icons.chevron_right),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );

  /// The technical tail: build details and the error report, behind a header
  /// that says what is inside. Nothing here routes or warns on its own, and no
  /// count depends on it, so the collapse hides clutter without hiding state.
  Widget _advanced(AppL10n l) => ExpansionTile(
    key: const ValueKey('settings-advanced'),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    leading: const Icon(Icons.tune),
    title: Text(l.settingsAdvanced),
    subtitle: Text(l.settingsAdvancedHint),
    children: [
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
