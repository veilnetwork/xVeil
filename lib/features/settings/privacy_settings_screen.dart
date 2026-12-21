import 'quick_unlock_screen.dart';
import 'volunteer_relay_tile.dart';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/clipboard_secret.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/backup_exclusion.dart';
import '../../domain/chat.dart' show SignaturePolicy;
import '../../data/node/yggdrasil.dart';
import '../../domain/p2p_policy.dart';
import '../../domain/screen_lock.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/identity_guard.dart';
import '../../state/providers.dart'
    show activeIdentityProvider, realStackProvider, storageProvider;
import '../../state/incoming_call_policy.dart';
import '../../state/api_server.dart';
import '../../state/p2p_policy_controller.dart';
import '../../state/protected_screen_capture.dart';
import '../../state/screen_lock_controller.dart';
import '../../state/signature_policy_controller.dart';
import '../lock/screen_lock_overlay.dart' show screenLockTimeoutLabel;
import '../../state/messaging.dart' show messagingServiceProvider;

String p2pPolicyLabel(AppL10n l, P2PGlobalPolicy p) => switch (p) {
  P2PGlobalPolicy.allowAll => l.p2pPolicyAllowAll,
  P2PGlobalPolicy.contacts => l.p2pPolicyContacts,
  P2PGlobalPolicy.selected => l.p2pPolicySelected,
  P2PGlobalPolicy.denied => l.p2pPolicyDenied,
};

/// Settings → Privacy: cross-cutting policies about what leaves this device —
/// direct-P2P consent and authorship-signature requests.
class PrivacySettingsScreen extends ConsumerWidget {
  const PrivacySettingsScreen({
    super.key,
    this.showDetails = false,
    this.pickDirectory,
  });
  final bool showDetails;

  /// Injected by tests, which have no native folder picker to show.
  final Future<String?> Function()? pickDirectory;

  String _signaturePolicyLabel(AppL10n l, SignaturePolicy p) => switch (p) {
    SignaturePolicy.ask => l.signaturePolicyAsk,
    SignaturePolicy.auto => l.signaturePolicyAuto,
    SignaturePolicy.refuse => l.signaturePolicyRefuse,
  };

  Future<void> _pickP2PPolicy(
    BuildContext context,
    WidgetRef ref,
    AppL10n l,
  ) async {
    // Taken BEFORE the dialog, checked before the write. See IdentityGuard.
    final lease = ref.leaseIdentity();
    final current = ref.read(p2pPolicyProvider);
    final choice = await showDialog<P2PGlobalPolicy>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l.settingsP2PPolicy),
        children: [
          for (final p in P2PGlobalPolicy.values)
            ListTile(
              title: Text(p2pPolicyLabel(l, p)),
              trailing: current == p ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(context).pop(p),
            ),
        ],
      ),
    );
    if (choice == null) return;
    // The switch may have happened while the dialog was open: nothing
    // unmounts in all-online mode, so this would set B's posture from a
    // question put to A.
    if (!ref.holdsIdentity(lease)) return;
    final saved = await ref.read(p2pPolicyProvider.notifier).set(choice);
    // A posture that silently reverts on the next start is worse than one that
    // refuses to change: the person believes their answer stands.
    if (!saved && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.settingsP2PPolicyNotSaved)));
    }
  }

  Future<void> _pickSignaturePolicy(
    BuildContext context,
    WidgetRef ref,
    AppL10n l,
  ) async {
    // Taken BEFORE the dialog, checked before the write. See IdentityGuard.
    final lease = ref.leaseIdentity();
    final current = ref.read(signaturePolicyProvider);
    final choice = await showDialog<SignaturePolicy>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l.settingsSignaturePolicy),
        children: [
          for (final p in SignaturePolicy.values)
            ListTile(
              title: Text(_signaturePolicyLabel(l, p)),
              trailing: current == p ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(context).pop(p),
            ),
        ],
      ),
    );
    if (choice == null) return;
    // The switch may have happened while the dialog was open: nothing
    // unmounts in all-online mode, so this would set B's posture from a
    // question put to A.
    if (!ref.holdsIdentity(lease)) return;
    await ref.read(signaturePolicyProvider.notifier).set(choice);
  }

  Future<void> _pickScreenLockTimeout(
    BuildContext context,
    WidgetRef ref,
    AppL10n l,
  ) async {
    // Taken BEFORE the dialog, checked before the write. See IdentityGuard.
    final lease = ref.leaseIdentity();
    final current = ref.read(screenLockProvider).timeout;
    final choice = await showDialog<ScreenLockTimeout>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(l.settingsScreenLock),
        children: [
          for (final value in ScreenLockTimeout.values)
            ListTile(
              title: Text(screenLockTimeoutLabel(l, value)),
              trailing: current == value ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(context).pop(value),
            ),
        ],
      ),
    );
    if (choice == null || !context.mounted || !ref.holdsIdentity(lease)) return;
    final saved = await ref
        .read(screenLockProvider.notifier)
        .setTimeout(choice);
    if (!saved && context.mounted && ref.holdsIdentity(lease)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.settingsScreenLockSaveFailed)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.settingsCatPrivacy),
      ),
      body: ListView(
        children: [
          const BackupExclusionWarning(),
          const _IncomingCallsTile(),
          const _RecommendationPrivacySwitch(),
          // The screen, not the volume: the container stays open behind the
          // prompt so messages keep arriving and notifications keep working.
          // The hint says so, because a lock that silently stopped delivery
          // would be discovered the hard way.
          Builder(
            builder: (_) {
              final timeout = ref.watch(
                screenLockProvider.select((s) => s.timeout),
              );
              return ListTile(
                key: const ValueKey('screen-lock-timeout'),
                leading: const Icon(Icons.lock_clock_outlined),
                title: Text(l.settingsScreenLock),
                subtitle: Text(l.settingsScreenLockHint),
                trailing: Text(screenLockTimeoutLabel(l, timeout)),
                onTap: () => _pickScreenLockTimeout(context, ref, l),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.fingerprint),
            title: Text(l.quickUnlockTitle),
            subtitle: Text(l.quickUnlockMenuHint),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const QuickUnlockScreen(),
              ),
            ),
          ),
          if (supportsCapturePreference) const _ProtectedScreenCaptureSwitch(),
          if (supportsFocusPreference) const _FocusShieldSwitch(),
          ExpansionTile(
            key: const ValueKey('privacy-peer-details'),
            initiallyExpanded: showDetails,
            leading: const Icon(Icons.link_outlined),
            title: Text(l.settingsPeerPrivacy),
            children: [
              Builder(
                builder: (_) {
                  final p2p = ref.watch(p2pPolicyProvider);
                  final anon = ref
                      .read(p2pPolicyProvider.notifier)
                      .localAnonymous;
                  return ListTile(
                    leading: const Icon(Icons.link_outlined),
                    title: Text(l.settingsCommunication),
                    subtitle: Text(
                      anon
                          ? l.settingsP2PPolicyAnonymousHint
                          : l.settingsP2PPolicyHint,
                    ),
                    trailing: Text(p2pPolicyLabel(l, p2p)),
                    onTap: () => _pickP2PPolicy(context, ref, l),
                  );
                },
              ),
              if (!kIsWeb &&
                  !ref.read(p2pPolicyProvider.notifier).localAnonymous)
                const _YggdrasilSwitch(),
              if (!kIsWeb) const VolunteerRelayTile(),
              // Manage the "Only selected" contact set. Shown only under that
              // policy — for the others the per-contact override in each chat is
              // the finer control (this screen just batches it).
              if (ref.watch(p2pPolicyProvider) == P2PGlobalPolicy.selected)
                ListTile(
                  leading: const Icon(Icons.checklist_outlined),
                  title: Text(l.p2pSelectedTitle),
                  subtitle: Text(l.p2pSelectedHint),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/settings/p2p-selected'),
                ),
              // Author-side answer to "please sign this message" requests from
              // peers: ask each time / sign automatically / always refuse.
              ListTile(
                leading: const Icon(Icons.verified_user_outlined),
                title: Text(l.settingsSignaturePolicy),
                subtitle: Text(l.settingsSignaturePolicyHint),
                trailing: Text(
                  _signaturePolicyLabel(l, ref.watch(signaturePolicyProvider)),
                ),
                onTap: () => _pickSignaturePolicy(context, ref, l),
              ),
            ],
          ),
          const Divider(),
          // Local automation API (REST API epic): off by default; a permanently
          // open port is discoverable, so the user opts in here. When on it binds
          // 127.0.0.1 only and needs the bearer token shown below.
          _apiSection(context, ref, l),
        ],
      ),
    );
  }

  /// OFF, the automation API is a developer affordance on a screen about
  /// privacy, so it waits inside the collapsed Advanced tile instead of sitting
  /// in the reader's path. ON, the section stands open on its own: a listening
  /// socket and the credentials that reach it are state, and a collapse is for
  /// clutter, never for state.
  Widget _apiSection(BuildContext context, WidgetRef ref, AppL10n l) {
    final cfg = ref.watch(apiServerControllerProvider);
    final ctrl = ref.read(apiServerControllerProvider.notifier);
    const toggle = _ApiSwitch();
    if (!cfg.enabled) {
      return ExpansionTile(
        key: const ValueKey('privacy-api-advanced'),
        leading: const Icon(Icons.tune),
        title: Text(l.settingsAdvanced),
        subtitle: Text(l.settingsApiHint),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: const [toggle],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        toggle,
        for (final t in cfg.tokens)
          ListTile(
            leading: Icon(
              t.readOnly ? Icons.visibility_outlined : Icons.key_outlined,
            ),
            title: Text(t.name),
            subtitle: Text(
              '${t.token.substring(0, 8)}…'
              '${t.readOnly ? ' · ${l.settingsApiReadOnly}' : ''}'
              '${t.fileRoots.isEmpty ? '' : ' · 📁${t.fileRoots.length}'}',
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Read-only tokens cannot POST at all, so there is no local
                // file send for them to be granted.
                if (!t.readOnly)
                  IconButton(
                    icon: const Icon(Icons.folder_outlined),
                    tooltip: l.settingsApiFileFolders,
                    onPressed: () => _editFileRoots(context, ref, l, t.id),
                  ),
                IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: l.settingsApiCopyToken,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: t.token));
                    // A write-capable credential on the system-wide
                    // clipboard (audit report10 X-07). Taken back off after
                    // a bounded window, and the window is stated here rather
                    // than applied silently — something else copied inside
                    // it is lost, and that cost is only fair if the person
                    // knows about it before it starts.
                    unawaited(clearClipboardLater());
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l.settingsApiTokenCopiedClears(
                              kClipboardSecretLifetime.inSeconds,
                            ),
                          ),
                        ),
                      );
                    }
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: l.settingsApiRevoke,
                  onPressed: () => ctrl.revokeToken(t.id),
                ),
              ],
            ),
          ),
        ListTile(
          leading: const Icon(Icons.add),
          title: Text(l.settingsApiAddToken),
          onTap: () => _addToken(context, ref, l),
        ),
      ],
    );
  }

  Future<void> _addToken(BuildContext context, WidgetRef ref, AppL10n l) async {
    // The dialog returns BOTH answers, so the caller never reaches back into a
    // controller the dialog owns. Reading `nameCtrl.text` after the await was
    // the reason the controller had to outlive the dialog in the first place.
    // Taken BEFORE the dialog, checked before the write: a token minted for
    // the identity that was asked must not land in another one's list.
    final lease = ref.leaseIdentity();
    final result = await showDialog<({String name, bool readOnly})>(
      context: context,
      builder: (ctx) => _AddTokenDialog(l: l),
    );
    if (result == null || !context.mounted || !ref.holdsIdentity(lease)) return;
    await ref
        .read(apiServerControllerProvider.notifier)
        .addToken(result.name, readOnly: result.readOnly);
  }

  /// Grant/withdraw the folders one token may send local files from (audit
  /// XV-08). Lives OUTSIDE the API on purpose: a token that could widen its
  /// own reach would not be narrower than the one this replaces.
  Future<void> _editFileRoots(
    BuildContext context,
    WidgetRef ref,
    AppL10n l,
    String tokenId,
  ) async {
    final ctrl = ref.read(apiServerControllerProvider.notifier);
    // The folder picker is a second await inside the dialog, and the identity
    // can change while either is open. See IdentityGuard.
    final lease = ref.leaseIdentity();
    await showDialog<void>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, dialogRef, _) {
          final token = dialogRef
              .watch(apiServerControllerProvider)
              .tokens
              .where((t) => t.id == tokenId)
              .firstOrNull;
          if (token == null) return const SizedBox.shrink();
          return AlertDialog(
            title: Text(l.settingsApiFileFolders),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.settingsApiFileFoldersHint,
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                if (token.fileRoots.isEmpty)
                  Text(
                    l.settingsApiFileFoldersNone,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                for (final root in token.fileRoots)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(root, style: const TextStyle(fontSize: 12)),
                    trailing: IconButton(
                      // Removing a folder narrows what an API token may send.
                      // The icon alone never said which way it cut.
                      tooltip: AppL10n.of(ctx).actionRemove,
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: () => ctrl.setTokenFileRoots(tokenId, [
                        for (final other in token.fileRoots)
                          if (other != root) other,
                      ]),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  final picked =
                      await (pickDirectory ?? FilePicker.getDirectoryPath)();
                  if (picked == null || picked.isEmpty) return;
                  if (!ctx.mounted || !ref.holdsIdentity(lease)) return;
                  if (token.fileRoots.contains(picked)) return;
                  await ctrl.setTokenFileRoots(tokenId, [
                    ...token.fileRoots,
                    picked,
                  ]);
                },
                child: Text(l.settingsApiAddFolder),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(l.actionDone),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The API on/off switch.
///
/// It owns the one thing the inline tile could not: the fact that a change is
/// already in flight. Binding (or closing) the socket is an await, and a second
/// tap inside it started a second enable/disable pair against the first one's
/// result. The value is read at tap time rather than captured at build time, so
/// a rebuild during the await cannot make the next tap mean the opposite.
class _ApiSwitch extends ConsumerStatefulWidget {
  const _ApiSwitch();

  @override
  ConsumerState<_ApiSwitch> createState() => _ApiSwitchState();
}

class _ApiSwitchState extends ConsumerState<_ApiSwitch> {
  bool _busy = false;

  Future<void> _change() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ctrl = ref.read(apiServerControllerProvider.notifier);
      // The controller checks its own owner across these awaits; nothing here
      // writes on its behalf afterwards.
      if (ref.read(apiServerControllerProvider).enabled) {
        await ctrl.disable();
      } else {
        await ctrl.enable();
      }
    } finally {
      // The tile moves out of the Advanced collapse when the API comes on, so
      // this State can be gone by the time the socket is up.
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final cfg = ref.watch(apiServerControllerProvider);
    final ctrl = ref.read(apiServerControllerProvider.notifier);
    // The port actually bound, not the one asked for: a status line that names
    // a socket nobody is listening on is worse than no status line.
    final port = ctrl.boundPort ?? kApiPort;
    return SwitchListTile(
      key: const ValueKey('privacy-api-switch'),
      secondary: const Icon(Icons.api_outlined),
      title: Text(l.settingsApiTitle),
      subtitle: Text(cfg.enabled ? '127.0.0.1:$port' : l.settingsApiHint),
      value: cfg.enabled,
      onChanged: _busy ? null : (_) => _change(),
    );
  }
}

class _FocusShieldSwitch extends ConsumerWidget {
  const _FocusShieldSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final allowed = ref.watch(showUnfocusedProvider).asData?.value;
    return SwitchListTile(
      secondary: const Icon(Icons.visibility_off_outlined),
      title: Text(l.hideOnFocusLoss),
      subtitle: Text(l.hideOnFocusLossHint),
      value: allowed != true,
      onChanged: allowed == null ? null : (hide) async {
        final saved = await ref.read(showUnfocusedProvider.notifier).set(!hide);
        if (!saved && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l.hideOnFocusLossError)),
          );
        }
      },
    );
  }
}

class _ProtectedScreenCaptureSwitch extends ConsumerStatefulWidget {
  const _ProtectedScreenCaptureSwitch();

  @override
  ConsumerState<_ProtectedScreenCaptureSwitch> createState() =>
      _ProtectedScreenCaptureSwitchState();
}

class _ProtectedScreenCaptureSwitchState
    extends ConsumerState<_ProtectedScreenCaptureSwitch> {
  bool _busy = false;

  Future<void> _change(bool allowed) async {
    if (_busy) return;
    final lease = ref.leaseIdentity();
    final l = AppL10n.of(context);
    setState(() => _busy = true);
    try {
      if (allowed) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l.protectedScreenCaptureTitle),
            content: Text(l.protectedScreenCaptureWarning),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l.protectedScreenCaptureAllow),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
      }
      if (!mounted || !ref.holdsIdentity(lease)) return;
      final saved = await ref
          .read(protectedScreenCaptureProvider.notifier)
          .set(allowed);
      if (!saved && mounted) {
        _showSaveFailure(l);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showSaveFailure(AppL10n l) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l.protectedScreenCaptureSaveFailed)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final capture = ref.watch(protectedScreenCaptureProvider);
    final allowed = capture.isLoading ? null : capture.asData?.value;
    return SwitchListTile(
      secondary: const Icon(Icons.screenshot_outlined),
      title: Text(l.protectedScreenCaptureTitle),
      subtitle: defaultTargetPlatform == TargetPlatform.macOS
          ? Text(l.macCaptureLimit)
          : null,
      value: allowed != true,
      onChanged: _busy || allowed == null ? null : (block) => _change(!block),
    );
  }
}

class _RecommendationPrivacySwitch extends ConsumerStatefulWidget {
  const _RecommendationPrivacySwitch();

  @override
  ConsumerState<_RecommendationPrivacySwitch> createState() =>
      _RecommendationPrivacySwitchState();
}

class _RecommendationPrivacySwitchState
    extends ConsumerState<_RecommendationPrivacySwitch> {
  bool? _enabled;

  @override
  void initState() {
    super.initState();
    Future<void>(() async {
      final value = await ref
          .read(messagingServiceProvider)
          .spaceRecommendationsEnabled();
      if (mounted) setState(() => _enabled = value);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return SwitchListTile(
      key: const ValueKey('space-recommendations-privacy'),
      secondary: const Icon(Icons.share_outlined),
      title: Text(l.spaceRecommendationReceive),
      subtitle: Text(l.spaceRecommendationReceiveHint),
      value: _enabled ?? true,
      onChanged: _enabled == null
          ? null
          : (value) async {
              setState(() => _enabled = value);
              await ref
                  .read(messagingServiceProvider)
                  .setSpaceRecommendationsEnabled(value);
            },
    );
  }
}

/// A warning shown when the device is NOT keeping xVeil's data out of its
/// backup.
///
/// Nothing more than a warning, on purpose. The audit's remedy for the same
/// finding was to block writes or block the unlock; that takes a working app
/// away from someone over a filesystem condition they cannot fix from inside
/// it, and the container is encrypted either way. What a backup actually costs
/// is deniability of its EXISTENCE, plus the chance to attack a copy of it at
/// leisure — which is worth saying plainly and letting the person act on.
///
/// Empty on every platform that does not answer the channel: Android seals the
/// same data with `allowBackup=false` and data-extraction rules in the
/// manifest, and no desktop has an OS backup service in this loop.
class BackupExclusionWarning extends StatefulWidget {
  const BackupExclusionWarning({super.key, this.exclusion});

  /// Injected by tests, which have no runner to answer the channel.
  final BackupExclusion? exclusion;

  @override
  State<BackupExclusionWarning> createState() => _BackupExclusionWarningState();
}

class _BackupExclusionWarningState extends State<BackupExclusionWarning> {
  String? _reason;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  Future<void> _ask() async {
    final reason = await (widget.exclusion ?? const BackupExclusion())
        .problem();
    if (!mounted || reason == null) return;
    setState(() => _reason = reason);
  }

  @override
  Widget build(BuildContext context) {
    final reason = _reason;
    if (reason == null) return const SizedBox.shrink();
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('backup-not-excluded'),
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.cloud_off_outlined, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.backupNotExcludedTitle,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l.backupNotExcludedBody(reason),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Names a new API token and says what it may do.
///
/// Owns its controller AND its switch state, which used to be a
/// `StatefulBuilder` beside a controller the caller both read and never
/// disposed. Returning a record rather than a bool removes the reason the
/// caller held the controller at all.
class _AddTokenDialog extends StatefulWidget {
  const _AddTokenDialog({required this.l});

  final AppL10n l;

  @override
  State<_AddTokenDialog> createState() => _AddTokenDialogState();
}

class _AddTokenDialogState extends State<_AddTokenDialog> {
  final TextEditingController _name = TextEditingController();
  bool _readOnly = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    return AlertDialog(
      title: Text(l.settingsApiAddToken),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(hintText: l.settingsApiTokenName),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.settingsApiReadOnly),
            // What the switch REFUSES, which is the part worth knowing
            // before handing a token to a bot. "Read-only" alone leaves
            // the reader to guess whether it stops sending messages or
            // only stops changing settings; the string saying so was
            // written and then never attached to anything.
            subtitle: Text(l.settingsApiReadOnlyHint),
            value: _readOnly,
            onChanged: (v) => setState(() => _readOnly = v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(
            context,
          ).pop((name: _name.text, readOnly: _readOnly)),
          child: Text(l.settingsApiAddToken),
        ),
      ],
    );
  }
}

class _IncomingCallsTile extends ConsumerWidget {
  const _IncomingCallsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(incomingCallPolicyProvider);
    final l = AppL10n.of(context);
    final defaults = policy.defaults;
    Widget controls(IncomingCallPolicy target, {bool personal = false}) {
      return ListenableBuilder(
        listenable: target,
        builder: (context, _) {
          final calls = target.value;
          if (calls == null) {
            return target.busy
                ? const LinearProgressIndicator()
                : TextButton(
                    onPressed: target.retry,
                    child: Text(l.identityCallsRetry),
                  );
          }
          return Column(
            children: [
              if (personal && defaults != null)
                SwitchListTile(
                  title: Text(l.identityCallsInherit),
                  value: target.inherits,
                  onChanged: target.busy || defaults.value == null
                      ? null
                      : (useDefaults) =>
                            useDefaults ? target.inherit() : target.update(),
                ),
              if (!target.inherits) ...[
                SwitchListTile(
                  title: Text(l.identityCallsDirect),
                  subtitle: Text(l.identityCallsDirectHint),
                  value: calls.direct,
                  onChanged: target.busy
                      ? null
                      : (v) => target.update(direct: v),
                ),
                SwitchListTile(
                  title: Text(l.identityCallsGroup),
                  subtitle: Text(l.identityCallsGroupHint),
                  value: calls.groups,
                  onChanged: target.busy
                      ? null
                      : (v) => target.update(groups: v),
                ),
              ],
              if (target.failed)
                Text(
                  l.identityCallsSaveFailed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          );
        },
      );
    }

    return Column(
      children: [
        if (defaults != null)
          ExpansionTile(
            leading: const Icon(Icons.phone_in_talk_outlined),
            title: Text(l.spaceCallsTitle),
            subtitle: Text(l.navCalls),
            children: [controls(defaults)],
          ),
        ExpansionTile(
          leading: const Icon(Icons.phone_callback_outlined),
          title: Text(l.identityCallsTitle),
          subtitle: defaults == null
              ? null
              : Text(ref.watch(activeIdentityProvider) ?? ''),
          children: [controls(policy, personal: true)],
        ),
      ],
    );
  }
}

final _yggdrasilEnabled = FutureProvider.autoDispose<bool>((ref) async {
  final storage = ref.watch(storageProvider);
  return await storage.getSetting(yggdrasilSetting) == '1';
});

class _YggdrasilSwitch extends ConsumerStatefulWidget {
  const _YggdrasilSwitch();

  @override
  ConsumerState<_YggdrasilSwitch> createState() => _YggdrasilSwitchState();
}

class _YggdrasilSwitchState extends ConsumerState<_YggdrasilSwitch> {
  bool saving = false;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final enabled = ref.watch(_yggdrasilEnabled);
    return SwitchListTile(
      title: const Text('Yggdrasil'),
      subtitle: Text(enabled.hasError ? l.yggdrasilError : l.yggdrasilHint),
      value: enabled.asData?.value ?? false,
      onChanged: saving || enabled.asData == null
          ? null
          : (value) async {
              final storage = ref.read(storageProvider);
              final mesh = ref.read(realStackProvider)?.embeddedYggdrasil;
              setState(() => saving = true);
              try {
                await Future.wait([
                  storage.putSetting(yggdrasilSetting, value ? '1' : '0'),
                  if (!value && mesh != null) mesh.close(),
                ]);
                if (mounted) ref.invalidate(_yggdrasilEnabled);
              } catch (_) {
                if (context.mounted &&
                    identical(storage, ref.read(storageProvider))) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(l.yggdrasilError)));
                }
              } finally {
                if (mounted) setState(() => saving = false);
              }
            },
    );
  }
}
