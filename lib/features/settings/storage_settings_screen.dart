import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../common/help_label.dart';
import '../../core/storage_acl_vault.dart';
import '../bootstrap/startup_failed_app.dart'
    show reviewStorageOperationAccess, showStorageAccessReview;
import '../../data/storage/managed_fs_contract.dart';
import '../common/translation_models_tile.dart';
import '../common/whisper_model_tile.dart';
import 'compaction_offer_dialog.dart';
import '../../domain/storage_compaction_policy.dart';
import '../../domain/storage_locator.dart';
import '../../domain/storage_protection.dart';
import '../../domain/storage_usage.dart';
import '../../l10n/app_localizations.dart';
import 'data_folder_tile.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../common/model_sharing_tile.dart';

String fmtBytes(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(1)} MB';
  if (b >= 1 << 10) return '${(b / (1 << 10)).toStringAsFixed(0)} KB';
  return '$b B';
}

/// Settings → Data & storage: the encrypted container (size, compaction,
/// padding) and file auto-download rules. Was a bottom sheet — a full page
/// since the category split.
class StorageSettingsScreen extends ConsumerStatefulWidget {
  const StorageSettingsScreen({super.key});

  @override
  ConsumerState<StorageSettingsScreen> createState() =>
      _StorageSettingsScreenState();
}

class _StorageSettingsScreenState extends ConsumerState<StorageSettingsScreen> {
  int? _size;
  ManagedFsFailure? _usageFailure;

  /// The maintenance readout, or null when there is nothing honest to report
  /// (no real container, several identities, a backing that cannot measure).
  /// Null renders the size ALONE — never "0 B reclaimable".
  StorageReclaim? _reclaim;

  /// The container's kept hardening warning, or null when there is none and
  /// when it cannot be read. Shown here rather than announced: what it reports
  /// is a PAST commit whose disguise did not land, and nothing can repair that
  /// one. `Sync` is the exception and is announced on unlock, because it is
  /// the only variant with something the person can act on.
  String? _hardening;

  bool _autoCompact = false;
  bool _savingAutoCompact = false;
  bool _savingOffer = false;
  bool _leanPadding = true;
  bool _loaded = false;
  bool _reclaimingOwned = false;
  StorageUsageCancellation? _usageLoad;

  /// The two knobs behind the compaction offer. Defaults until [_load] answers,
  /// which is also what a container that will not open should show.
  CompactionOfferSettings _offer = const CompactionOfferSettings();

  /// The new verdict and its figures, or null when there is nothing to say.
  /// Replaces the old `worthCompacting` flag for deciding whether to nudge:
  /// that one answered from fixed thresholds and only for a lone identity, so
  /// it ignored the period and threshold the person chose and stayed silent on
  /// exactly the containers this feature was built for.
  ({CompactionOfferVerdict verdict, CompactionEstimate estimate})? _offerNow;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _usageLoad?.cancel();
    final usageLoad = _usageLoad = StorageUsageCancellation();
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    bool current() =>
        mounted && !usageLoad.isCancelled && ctrl.holdsIdentity(lease);
    ManagedFsFailure? usageFailure;
    final size = await ctrl.containerSizeBytes(
      onAccessFailure: (failure) => usageFailure = failure,
      cancellation: usageLoad,
    );
    if (!current()) return;
    final reclaim = await ctrl.storageReclaim();
    if (!current()) return;
    final autoCompact = await ctrl.autoCompactEnabled();
    if (!current()) return;
    final leanPadding = await ctrl.leanStoragePaddingEnabled();
    if (!current()) return;
    final offer = await ctrl.compactionOfferSettings();
    if (!current()) return;
    final offerNow = await ctrl.compactionOffer();
    if (!current()) return;
    final hardening = await ctrl.containerHardeningWarning();
    if (!current()) return;
    // Mark it the moment it is SHOWN, not when it is acted on. Otherwise the
    // period never starts, the nudge returns on every visit, and "ask no more
    // often than" is a setting that changes nothing.
    if (offerNow?.verdict == CompactionOfferVerdict.offer) {
      await ctrl.noteCompactionOffered();
    }
    if (!current()) return;
    setState(() {
      _hardening = hardening;
      _size = size;
      _usageFailure = usageFailure;
      _reclaim = reclaim;
      _autoCompact = autoCompact;
      _leanPadding = leanPadding;
      _offer = offer;
      _offerNow = offerNow;
      _loaded = true;
    });
  }

  @override
  void dispose() {
    _usageLoad?.cancel();
    super.dispose();
  }

  Future<void> _reviewUsageAccess(ManagedFsFailure failure) async {
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    final approved = await reviewStorageOperationAccess(
      context,
      failure,
      stillCurrent: () =>
          ctrl.holdsIdentity(lease) && identical(_usageFailure, failure),
    );
    if (approved && mounted && ctrl.holdsIdentity(lease)) await _load();
  }

  Future<void> _saveOffer(CompactionOfferSettings next) async {
    if (_savingOffer) return;
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    setState(() => _savingOffer = true);
    try {
      await ctrl.setCompactionOfferSettings(next);
      if (mounted && ctrl.holdsIdentity(lease)) setState(() => _offer = next);
    } catch (_) {
      if (mounted && ctrl.holdsIdentity(lease)) {
        final l = AppL10n.of(context);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.dhtServeSaveFailed)));
      }
    } finally {
      if (mounted) setState(() => _savingOffer = false);
    }
  }

  /// Days between offers. The choices are the ones a person actually means —
  /// "not more than weekly", not an arbitrary number typed into a box.
  Future<void> _pickPeriod(AppL10n l) async {
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    const options = [1, 3, 7, 14, 30];
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l.settingsCompactOfferPeriod),
        children: [
          for (final days in options)
            ListTile(
              title: Text(l.settingsCompactOfferDays(days)),
              trailing: _offer.period.inDays == days
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => Navigator.of(ctx).pop(days),
            ),
        ],
      ),
    );
    if (chosen == null || !mounted || !ctrl.holdsIdentity(lease)) return;
    await _saveOffer(_offer.copyWith(period: Duration(days: chosen)));
  }

  Future<void> _pickThreshold(AppL10n l) async {
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    const options = [256 << 20, 512 << 20, 1 << 30, 2 << 30, 5 << 30, 10 << 30];
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l.settingsCompactOfferThreshold),
        children: [
          for (final bytes in options)
            ListTile(
              title: Text(fmtBytes(bytes)),
              trailing: _offer.thresholdBytes == bytes
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => Navigator.of(ctx).pop(bytes),
            ),
        ],
      ),
    );
    if (chosen == null || !mounted || !ctrl.holdsIdentity(lease)) return;
    await _saveOffer(_offer.copyWith(thresholdBytes: chosen));
  }

  /// The multi-identity path: ask for the password in hand, then let the offer
  /// collect the rest. The manual button above cannot serve this container —
  /// one password there would keep one space and delete the others — so this
  /// is not a second way to do the same thing, it is the only safe way to do it
  /// at all.
  /// Turning auto-compaction ON is a statement about the container, so it is
  /// made as one.
  ///
  /// The app cannot check it — a deniable container is built so that it cannot
  /// see what it has no password for — and the cost of being wrong is another
  /// identity deleted by a maintenance job. A switch flipped in passing is not
  /// the right shape for that; turning it OFF needs no ceremony at all.
  Future<void> _setAutoCompact(AppL10n l, bool enable) async {
    if (_savingAutoCompact) return;
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    bool current() => mounted && ctrl.holdsIdentity(lease);
    setState(() => _savingAutoCompact = true);
    try {
      if (enable) {
        final agreed = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(l.settingsStorageAutoCompactConfirmTitle),
            content: SingleChildScrollView(
              child: Text(l.settingsStorageAutoCompactConfirmBody),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(d).pop(false),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(d).pop(true),
                child: Text(l.settingsStorageAutoCompactConfirmAction),
              ),
            ],
          ),
        );
        if (agreed != true) return;
      }
      if (!current() || !ctrl.canCompactStorage) return;
      var writeFailed = false;
      try {
        await ctrl.setAutoCompactEnabled(enable);
      } catch (_) {
        writeFailed = true;
      }
      if (!current()) return;
      final saved = await ctrl.autoCompactEnabled();
      if (!mounted || !ctrl.holdsIdentity(lease)) return;
      setState(() => _autoCompact = saved);
      if (writeFailed || saved != enable) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.dhtServeSaveFailed)));
      }
    } finally {
      if (mounted) setState(() => _savingAutoCompact = false);
    }
  }

  Future<void> _reclaimOwned(AppL10n l) async {
    if (_reclaimingOwned) return;
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    setState(() => _reclaimingOwned = true);
    try {
      await ctrl.reclaimOwnedStorage();
      if (!mounted || !ctrl.holdsIdentity(lease)) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.actionDone)));
      await _load();
    } catch (error) {
      if (!mounted || !ctrl.holdsIdentity(lease)) return;
      final access = appStorageFailure(error);
      if (access == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.settingsStorageCompactFailed)));
        return;
      }
      final remember = await showStorageAccessReview(
        context,
        access,
        explanation: access.aclWarnings.any((warning) => !warning.canContinue)
            ? l.storageAclMaintenanceBlocked
            : null,
      );
      if (!mounted || !ctrl.holdsIdentity(lease) || remember == null) return;
      for (final warning in access.aclWarnings) {
        if (!await recordStorageAclApproval(warning, remember: remember)) {
          if (mounted && ctrl.holdsIdentity(lease)) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l.startupAclApprovalFailed)));
          }
          return;
        }
      }
      if (mounted && ctrl.holdsIdentity(lease)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.storageAclRetryOperation)));
      }
    } finally {
      if (mounted) setState(() => _reclaimingOwned = false);
    }
  }

  Future<void> _compactAll(AppL10n l) async {
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    final access = ctrl.compactionAccessLocator;
    final passwordless =
        access is ManagedStorageLocator &&
        access.protection == StorageProtection.unencrypted;
    final pw = passwordless
        ? ''
        : await showDialog<String>(
            context: context,
            builder: (d) => CompactPasswordDialog(
              title: l.compactOfferTitle,
              hint: l.settingsStoragePasswordHint,
              confirmLabel: l.actionContinue,
              cancelLabel: l.actionCancel,
            ),
          );
    if (pw == null ||
        (!passwordless && pw.isEmpty) ||
        !mounted ||
        !ctrl.holdsIdentity(lease)) {
      return;
    }
    final offer = await ctrl.compactionOffer();
    if (offer == null || !mounted || !ctrl.holdsIdentity(lease)) return;
    final messenger = ScaffoldMessenger.of(context);
    final sizes = await showCompactionOffer(
      context,
      ref,
      estimate: offer.estimate,
      currentPassword: pw,
    );
    // Preparing/reopening can replace this route. The replacement loads its
    // own statistics; the old widget must not read ref or update its context.
    if (sizes == null || !mounted || !ctrl.holdsIdentity(lease)) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${l.settingsStorageCompactDone}: '
          '${fmtBytes(sizes.before)} → ${fmtBytes(sizes.after)}',
        ),
      ),
    );
    await _load();
  }

  Future<void> _compact(AppL10n l) async {
    final ctrl = ref.read(appControllerProvider.notifier);
    final lease = ctrl.leaseIdentity();
    final pw = await showDialog<String>(
      context: context,
      builder: (d) => CompactPasswordDialog(
        title: l.settingsStorageCompact,
        hint: l.settingsStoragePasswordHint,
        confirmLabel: l.settingsStorageCompact,
        cancelLabel: l.actionCancel,
      ),
    );
    if (pw == null || pw.isEmpty || !mounted || !ctrl.holdsIdentity(lease)) {
      return;
    }
    // THROUGH THE ROSTER, not with the one password that was typed.
    //
    // `compact_known` keeps exactly the spaces whose passwords it is given and
    // drops every other one, and this app CANNOT enumerate the others — a
    // deniable container is built so that it cannot. So a compaction with one
    // password is a deletion of whatever else is in there, and the only way to
    // keep a second identity is for the person to name it. The machinery for
    // that already existed and this button did not use it; reported from the
    // field as "сейчас сжатие другие личности стирает".
    //
    // The warning that stood in its place was honest and useless: it told
    // people what they were about to lose without offering the way to keep it.
    final offer = await ctrl.compactionOffer();
    if (!mounted || !ctrl.holdsIdentity(lease)) return;
    final size = await ctrl.containerSizeBytes();
    if (!mounted || !ctrl.holdsIdentity(lease)) return;
    // Capture the ROOT messenger BEFORE the await — compaction tears the
    // session down and re-opens (navigating away), so this context may be
    // unmounted by the time the result is ready.
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await showCompactionOffer(
        context,
        ref,
        estimate:
            offer?.estimate ??
            CompactionEstimate(
              fileBytes: size ?? 0,
              liveBytes: 0,
              identitiesCounted: 1,
              identitiesKnown: 1,
            ),
        currentPassword: pw,
      );
      if (r == null || !messenger.mounted || !ctrl.holdsIdentity(lease)) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${l.settingsStorageCompactDone}: ${fmtBytes(r.before)} → ${fmtBytes(r.after)}',
          ),
        ),
      );
    } catch (_) {
      if (!messenger.mounted || !ctrl.holdsIdentity(lease)) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l.settingsStorageCompactFailed)),
      );
    }
    // Re-read: the size and the dead share both just changed, and the nudge
    // has to disappear on its own once it has been acted on.
    if (mounted && ctrl.holdsIdentity(lease)) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final ctrl = ref.read(appControllerProvider.notifier);
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.settingsCatData),
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                // The decision is made ONCE, in AppController; the screen only
                // renders it. Re-deriving "is the file bloated?" from
                // thresholds here is how the two would drift apart.
                if (!ctrl.usesManagedStorage &&
                    _offerNow?.verdict == CompactionOfferVerdict.offer)
                  _BloatNudge(
                    reclaimableBytes: _offerNow!.estimate.reclaimableBytes,
                    // A container with more than one identity cannot take the
                    // single-password path: it would keep one space and delete
                    // the rest. Same nudge, the flow that fits.
                    onCompact: () =>
                        ctrl.canCompactStorage ? _compact(l) : _compactAll(l),
                  ),
                ListTile(
                  leading: const Icon(Icons.sd_storage_outlined),
                  title: Text(l.settingsStorage),
                  subtitle: Text(
                    _size == null
                        ? '—'
                        // No reclaim figure ⇒ show the size alone. "0 B
                        // reclaimable" would be a claim we cannot make.
                        : _reclaim == null
                        ? fmtBytes(_size!)
                        : '${fmtBytes(_size!)} · '
                              '${l.settingsStorageReclaimable(fmtBytes(_reclaim!.reclaimableBytes))}',
                  ),
                ),
                if (hasDesktopFolders) const DataFolderTile(),
                if (_usageFailure case final failure?)
                  ListTile(
                    leading: const Icon(Icons.warning_amber_outlined),
                    title: Text(l.storageAclReview),
                    onTap: () => _reviewUsageAccess(failure),
                  ),
                if (_hardening != null)
                  ListTile(
                    leading: Icon(
                      Icons.privacy_tip_outlined,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(l.settingsStorageHardening),
                    subtitle: Text(l.settingsStorageHardeningBody(_hardening!)),
                    // Dismissing is what acknowledges it, to the container as
                    // well: the record is sticky on purpose, and clearing it
                    // on RENDER would mean a warning shown to a screen nobody
                    // read counts as shown to a person.
                    trailing: TextButton(
                      onPressed: () async {
                        final failed = await ref
                            .read(appControllerProvider.notifier)
                            .acknowledgeHardeningWarning();
                        if (!context.mounted) return;
                        if (failed != null) {
                          // The container did not take it, so the warning is
                          // still there. Hiding it here would be this screen
                          // deciding on its own that a thing was dismissed.
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text(failed)));
                          return;
                        }
                        setState(() => _hardening = null);
                      },
                      child: Text(l.settingsStorageHardeningDismiss),
                    ),
                  ),
                if (ctrl.canCompactStorage)
                  ListTile(
                    leading: const Icon(Icons.compress),
                    title: HelpLabel(
                      title: l.settingsStorageCompact,
                      help: l.settingsStorageCompactBody,
                    ),
                    subtitle: Text(l.storageCompactBrief),
                    onTap: () => _compact(l),
                  ),
                if (ctrl.canCompactStorage)
                  // Opt-in ONLY: auto-compaction keeps just the unlocked
                  // space, so flipping this is the user's attestation that no
                  // other hidden identity lives in this container (same
                  // contract as the manual compact above).
                  SwitchListTile(
                    secondary: const Icon(Icons.compress_outlined),
                    title: HelpLabel(
                      title: l.settingsStorageAutoCompact,
                      help: l.settingsStorageAutoCompactBody,
                    ),
                    subtitle: Text(l.storageAutoCompactBrief),
                    value: _autoCompact,
                    onChanged: _savingAutoCompact
                        ? null
                        : (v) => _setAutoCompact(l, v),
                  ),
                if (!ctrl.usesManagedStorage && !ctrl.canCompactStorage)
                  ListTile(
                    leading: const Icon(Icons.compress),
                    title: Text(l.compactOfferTitle),
                    subtitle: Text(l.compactOfferPasswordsHint),
                    isThreeLine: true,
                    onTap: () => _compactAll(l),
                  ),
                if (ctrl.usesManagedStorage)
                  ListTile(
                    key: const Key('owned-storage-reclaim'),
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: HelpLabel(
                      title: l.storageOwnedReclaim,
                      help: l.storageOwnedReclaimHelp,
                    ),
                    subtitle: Text(l.storageOwnedCleanup),
                    trailing: _reclaimingOwned
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : null,
                    onTap: !_reclaimingOwned && ctrl.canReclaimOwnedStorage
                        ? () => _reclaimOwned(l)
                        : null,
                  ),
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: Text(l.settingsFiles),
                  subtitle: Text(l.settingsFilesHint),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/file-settings'),
                ),
                if (!ctrl.usesManagedStorage)
                  ExpansionTile(
                    key: const ValueKey('storage-details'),
                    leading: const Icon(Icons.tune),
                    title: Text(l.settingsAdvanced),
                    subtitle: Text(l.settingsStorageTuning),
                    children: [
                      SwitchListTile(
                        secondary: const Icon(
                          Icons.notifications_active_outlined,
                        ),
                        title: HelpLabel(
                          title: l.settingsCompactOffer,
                          help: l.settingsCompactOfferHint,
                        ),
                        value: _offer.enabled,
                        onChanged: _savingOffer
                            ? null
                            : (v) => _saveOffer(_offer.copyWith(enabled: v)),
                      ),
                      if (_offer.enabled) ...[
                        ListTile(
                          leading: const Icon(Icons.schedule_outlined),
                          title: Text(l.settingsCompactOfferPeriod),
                          trailing: Text(
                            l.settingsCompactOfferDays(_offer.period.inDays),
                          ),
                          onTap: _savingOffer ? null : () => _pickPeriod(l),
                        ),
                        ListTile(
                          leading: const Icon(Icons.data_usage_outlined),
                          title: Text(l.settingsCompactOfferThreshold),
                          trailing: Text(fmtBytes(_offer.thresholdBytes)),
                          onTap: _savingOffer ? null : () => _pickThreshold(l),
                        ),
                      ],
                      SwitchListTile(
                        secondary: const Icon(Icons.speed_outlined),
                        title: HelpLabel(
                          title: l.settingsStorageLeanPadding,
                          help: l.settingsStorageLeanPaddingBody,
                        ),
                        subtitle: Text(l.storagePaddingBrief),
                        value: _leanPadding,
                        onChanged: (v) {
                          setState(() => _leanPadding = v);
                          ctrl.setLeanStoragePaddingEnabled(v);
                        },
                      ),
                    ],
                  ),
                const WhisperModelTile(),
                const TranslationModelsTile(),
                // Last of the three on purpose: it governs both tiles above
                // it, and it reads as their shared footer rather than as a
                // property of whichever one it sat next to.
                const ModelSharingTile(),
              ],
            ),
    );
  }
}

/// The unprompted "your container is mostly padding" remark.
///
/// Inline and dismissible by acting on it, NOT a dialog: the container is fine,
/// the data is intact, and this is a note about disk space. It is styled from
/// the theme's *secondary* container rather than its error colours for the same
/// reason — an alarm here would be a lie about what is happening.
///
/// Tapping it opens the ordinary compaction flow, password prompt and all. It
/// never compacts by itself: that tears the session down and needs the
/// password, so it stays something the user asks for.
class _BloatNudge extends StatelessWidget {
  const _BloatNudge({required this.reclaimableBytes, required this.onCompact});

  final int reclaimableBytes;
  final VoidCallback onCompact;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      color: scheme.secondaryContainer,
      elevation: 0,
      child: ListTile(
        leading: Icon(Icons.compress, color: scheme.onSecondaryContainer),
        title: Text(
          l.settingsStorageBloatTitle(fmtBytes(reclaimableBytes)),
          style: TextStyle(color: scheme.onSecondaryContainer),
        ),
        subtitle: Text(
          l.settingsStorageBloatBody,
          style: TextStyle(color: scheme.onSecondaryContainer),
        ),
        isThreeLine: true,
        onTap: onCompact,
      ),
    );
  }
}

/// Password-entry dialog for storage compaction. A `StatefulWidget` so its
/// [TextEditingController] is owned by the element and disposed in
/// [State.dispose] — which runs only once the dialog route is fully removed
/// (after the close transition). This avoids the "TextEditingController used
/// after being disposed" / `_dependents.isEmpty` red screen that an
/// inline-disposed controller hits when the caller (compaction) tears the
/// widget tree down while the dialog is still animating out.
class CompactPasswordDialog extends StatefulWidget {
  const CompactPasswordDialog({
    super.key,
    required this.title,
    required this.hint,
    required this.confirmLabel,
    required this.cancelLabel,
  });

  final String title;
  final String hint;
  final String confirmLabel;
  final String cancelLabel;

  @override
  State<CompactPasswordDialog> createState() => _CompactPasswordDialogState();
}

class _CompactPasswordDialogState extends State<CompactPasswordDialog> {
  final _ctl = TextEditingController();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctl,
        obscureText: true,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.hint),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctl.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
