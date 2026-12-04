import 'startup_quick_unlock.dart';
import 'storage_wipe_confirmation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../core/storage_acl_vault.dart';
import '../../data/storage/storage_acl_approval.dart';
import '../../data/storage/async_kv_log_store.dart'
    show managedStorageFailureReason;
import '../../data/storage/managed_fs_contract.dart';
import '../common/storage_acl_details.dart' show AcceptedAccessWarningButton;
import '../bootstrap/startup_failed_app.dart'
    show
        reviewStorageOperationAccess,
        preferencesFailureText,
        StorageAclDetails;
import '../../state/app_controller.dart';
import '../../core/error_journal.dart';
import '../../domain/storage_locator.dart';
import '../../domain/storage_protection.dart';
import '../../state/storage_router_providers.dart';
import '../settings/error_report.dart';

class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  final _ctrl = TextEditingController();
  bool _busy = false;
  bool _typingPassword = false;

  // Managed storage needs the whole-profile erasure owner, even when its
  // visible catalog is empty: it may still hold hidden data. A bare router
  // must never offer legacy container deletion as the fallback.
  // The confirmation captures this scope; the controller still validates
  // ownership and persists its recovery intent before deleting anything.
  bool get _canWipe =>
      ref.read(profileStorageRouterOwnerProvider) != null ||
      ref.read(profileStorageRouterProvider) == null;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_busy) return;
    final router = ref.read(profileStorageRouterProvider);
    if (router?.selectionRequired == true) return;
    final access = router?.access;
    final plain =
        access is ManagedStorageLocator &&
        access.protection == StorageProtection.unencrypted;
    if (!plain && _ctrl.text.trim().isEmpty) {
      return;
    }
    setState(() => _busy = true);
    await ref
        .read(appControllerProvider.notifier)
        .unlock(plain ? '' : _ctrl.text);
    if (mounted) setState(() => _busy = false);
  }

  void _choosePassword() {
    if (!_typingPassword) setState(() => _typingPassword = true);
  }

  Future<void> _select(IdentityStorageLocator? locator) async {
    if (locator == null || _busy) return;
    setState(() => _busy = true);
    final selected = await ref
        .read(appControllerProvider.notifier)
        .selectStorageIdentity(locator);
    if (!mounted) return;
    _ctrl.clear();
    setState(() {
      _busy = false;
      _typingPassword = false;
    });
    if (!selected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).storageSelectionFailed)),
      );
    }
  }

  Future<void> _reviewStorageAccess(ManagedFsFailure failure) =>
      reviewStorageOperationAccess(
        context,
        failure,
        stillCurrent: () => identical(
          ref.read(appControllerProvider).storageAccessFailure,
          failure,
        ),
      );

  Future<void> _startOver() async {
    final l = AppL10n.of(context);
    final choice = await showDialog<_StartOverChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.lockStartOver),
        content: Text(l.lockStartOverBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_StartOverChoice.cancel),
            child: Text(l.actionCancel),
          ),
          // Surface the irreversible delete right here: "start over" keeps the
          // container (deniability), so a user who actually wants a clean slate
          // would otherwise never find the corner-tucked wipe.
          if (_canWipe)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error,
              ),
              onPressed: () => Navigator.of(ctx).pop(_StartOverChoice.delete),
              child: Text(l.lockWipe),
            ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(_StartOverChoice.keep),
            child: Text(l.lockStartOver),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case _StartOverChoice.keep:
        try {
          await ref.read(appControllerProvider.notifier).startOver();
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l.quickUnlockSaveFailed)));
          }
        }
      case _StartOverChoice.delete:
        await _wipe(); // phrase-gated irreversible delete
      case _StartOverChoice.cancel:
      case null:
        break;
    }
  }

  Future<void> _wipe() async {
    final confirmed = await showStorageWipeConfirmation(
      context,
      wholeProfile: ref.read(profileStorageRouterOwnerProvider) != null,
    );
    if (confirmed == true) await _runWipe();
  }

  /// Starts the wipe. Deliberately does NOT wait around for the verdict.
  ///
  /// `wipeContainers` checks by RE-STATING rather than by trusting `delete()`,
  /// and hands back what is still on disk. This screen used to raise the dialog
  /// for that list itself and a person whose container survived was shown
  /// nothing at all — which, in an app whose whole promise is deniability, is
  /// the worst direction for a silence to point: the one thing it hides is the
  /// thing that can convict you.
  ///
  /// Worth being exact about WHY, because the obvious reading is wrong. The
  /// suspect was the `if (!mounted) return` that stood here, on the theory that
  /// the wipe's last act — flipping the phase to onboarding — had the router
  /// unmount this widget first. It does not: the flip lands during an async
  /// gap, the router redirects on the NEXT FRAME, and `mounted` was measured
  /// true every time. The dialog really was raised.
  ///
  /// It was then destroyed. `showDialog` PUSHES A ROUTE, and a route pushed
  /// over a page-based one belongs to that page: when the redirect swapped
  /// `/lock` out, Flutter's navigator took the dialog with it, and the pending
  /// `showDialog` future completed with `null` as if the person had dismissed
  /// it. No exception, no log, nothing to see. So the depth matters — anything
  /// that answers this with a ROUTE, on any navigator, is the same bug wearing
  /// a different hat, including a post-frame push that merely races the
  /// redirect instead of losing to it outright.
  ///
  /// The answer is therefore published by [WipeReportController], which a route
  /// change cannot dispose, and painted by [WipeReportHost], which is a WIDGET
  /// above the router. All that is left here is to ask.
  Future<void> _runWipe() => ref.read(wipeReportProvider.notifier).runWipe();

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    ref.watch(storageRouteRevisionProvider);
    final router = ref.watch(profileStorageRouterProvider);
    final access = router?.access;
    final selected = router == null || router.selectionRequired
        ? null
        : access is LegacyStorageLocator ||
              router.catalog.identities.any((entry) => entry.locator == access)
        ? access
        : null;
    final choiceRequired = router != null && selected == null;
    final plain =
        !choiceRequired &&
        access is ManagedStorageLocator &&
        access.protection == StorageProtection.unencrypted;
    final canWipe = _canWipe;
    final failure = ref.watch(
      appControllerProvider.select((s) => s.unlockFailure),
    );
    final accessFailure = ref.watch(
      appControllerProvider.select((state) => state.storageAccessFailure),
    );
    final storageError = switch (failure) {
      UnlockFailure.storageBusy => l.lockStorageBusy,
      UnlockFailure.storageUnavailable =>
        accessFailure == null
            ? l.lockStorageOpenFailed
            : preferencesFailureText(
                    l,
                    managedStorageFailureReason(accessFailure),
                  ) ??
                  l.lockStorageOpenFailed,
      UnlockFailure.wrongPassword || null => null,
    };
    final canCopyReport = failure != null || errorJournal.entries.isNotEmpty;
    final incomplete = ref
        .read(appControllerProvider.notifier)
        .lastTeardown
        .incomplete;
    final teardownWarnings = [
      if (incomplete.contains('node') ||
          errorJournal.teardownLeftSomethingRunning)
        l.lockTeardownIncomplete,
      if (incomplete.contains('notifications'))
        l.lockNotificationClearIncomplete,
    ];
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (constraints.maxHeight - 48).clamp(
                  0,
                  double.infinity,
                ),
              ),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!plain)
                      const Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: AcceptedAccessWarningButton(),
                      ),
                    const Spacer(),
                    Icon(Icons.lock_outline, size: 56, color: scheme.primary),
                    const SizedBox(height: 24),
                    Text(
                      l.lockTitle,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 32),
                    if (router != null) ...[
                      DropdownButtonFormField<IdentityStorageLocator>(
                        key: ValueKey((router.access, selected)),
                        initialValue: selected,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: l.storageChooseIdentity,
                        ),
                        items: [
                          DropdownMenuItem(
                            value: const LegacyStorageLocator(),
                            child: Text(l.storageHiddenTitle),
                          ),
                          for (final entry in router.catalog.identities)
                            DropdownMenuItem(
                              value: entry.locator,
                              child: Text(
                                '${entry.protection == StorageProtection.encrypted ? l.storageEncryptedTitle : l.storageUnencryptedTitle} · ${entry.id.value.substring(0, 8)}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _busy ? null : _select,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (!plain)
                      TextField(
                        controller: _ctrl,
                        obscureText: true,
                        autofocus:
                            defaultTargetPlatform != TargetPlatform.android,
                        onTap: _choosePassword,
                        onChanged: (_) => _choosePassword(),
                        onSubmitted: (_) => _unlock(),
                        decoration: InputDecoration(
                          labelText: l.lockPasswordHint,
                          errorText: failure == UnlockFailure.wrongPassword
                              ? l.lockWrong
                              : null,
                        ),
                      ),
                    if (storageError != null) ...[
                      if (!plain) const SizedBox(height: 8),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          storageError,
                          style: TextStyle(color: scheme.error),
                        ),
                      ),
                    ],
                    if (accessFailure != null) ...[
                      if (accessFailure.path case final path?)
                        SelectableText(path),
                      if (accessFailure.aclWarnings.isNotEmpty)
                        OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _reviewStorageAccess(accessFailure),
                          child: Text(l.storageAclReview),
                        ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy || choiceRequired ? null : _unlock,
                      child: _busy
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(plain ? l.storageOpenPlain : l.lockUnlock),
                    ),
                    if (!plain && !choiceRequired)
                      StartupQuickUnlock(
                        key: ValueKey(access),
                        allowAutomatic: !_busy && !_typingPassword,
                      ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _busy ? null : _startOver,
                      child: Text(l.lockStartOver),
                    ),
                    const Spacer(flex: 2),
                    // A LOCK THAT DID NOT FINISH SAYS SO.
                    //
                    // "Locked" is published as soon as the keys are gone,
                    // which is the right order — holding them through a stuck
                    // teardown is the worse outcome — but it is a claim about
                    // the network too, and a node that outlived its stop still
                    // holds its sockets while a tunnel that never confirmed may
                    // still be routing. Both were recorded and neither was ever
                    // shown; the person read "locked" and had no way to learn
                    // otherwise (reported 2026-08-18).
                    for (final warning in teardownWarnings)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_outlined,
                              size: 16,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                warning,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    // The report belongs HERE and not only in Settings: an app
                    // that will not unlock is exactly the failure worth
                    // reporting, and Settings is on the other side of the lock.
                    // Shown only once something has actually gone wrong, so a
                    // working lock screen stays a lock screen.
                    Wrap(
                      alignment: !canCopyReport
                          ? WrapAlignment.end
                          : canWipe
                          ? WrapAlignment.spaceBetween
                          : WrapAlignment.start,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (canCopyReport)
                          TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () =>
                                      copyErrorReport(context, phase: 'locked'),
                            icon: const Icon(
                              Icons.bug_report_outlined,
                              size: 16,
                            ),
                            label: Text(
                              l.settingsCopyErrors,
                              style: const TextStyle(fontSize: 12),
                            ),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                          ),
                        // Low-emphasis destructive action, gated by a typed
                        // phrase to prevent accidental deletion.
                        if (canWipe)
                          TextButton.icon(
                            onPressed: _busy ? null : _wipe,
                            icon: Icon(
                              Icons.delete_forever_outlined,
                              size: 16,
                              color: scheme.error.withValues(alpha: 0.7),
                            ),
                            label: Text(
                              l.lockWipe,
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.error.withValues(alpha: 0.7),
                              ),
                            ),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Outcome of the "start over" dialog: keep the container (deniable reset),
/// delete it for good (routes to the phrase-gated wipe), or back out.
enum _StartOverChoice { keep, delete, cancel }

/// Paints [WipeReportController]'s verdict over whatever the phase flip landed
/// on. Mounted in `MaterialApp.builder` (see `app.dart`), which is the one part
/// of the tree the router cannot take away.
///
/// A widget rather than a `showDialog`, and that is the whole of it — see
/// `_LockScreenState._runWipe` for the measurement. A dialog is a ROUTE, a
/// route pushed over a page goes when that page goes, and the wipe's own last
/// act is what takes the page away. Moving the same `showDialog` up to the root
/// navigator would only have made the failure quieter. This is painted above
/// the router instead, so it does not care what the router is doing and nothing
/// about it depends on winning a race with a redirect.
///
/// Still UNDER the screen-lock cover and the task-switcher shield, which wrap
/// this whole builder: what a wipe left behind is not something to show over a
/// locked screen or leak into the app-switcher snapshot.
class WipeReportHost extends ConsumerWidget {
  const WipeReportHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = ref.watch(wipeReportProvider);
    if (report == null) return const SizedBox.shrink();
    return Positioned.fill(
      // Nothing behind this is reachable while it is up — the same three
      // meanings of "unreachable" the screen lock spells out: the barrier eats
      // the pointer, and this drops what is underneath from the semantics tree
      // so a screen reader cannot read past it either.
      child: BlockSemantics(
        child: Stack(
          children: [
            // NOT dismissible by tapping outside. This is the outcome of the
            // one action in the app that cannot be undone, and an accidental
            // tap on the scrim must not be how it goes unread.
            const ModalBarrier(dismissible: false, color: Color(0x99000000)),
            _WipeLeftoverDialog(
              key: ObjectKey(report),
              remaining: report.remaining,
              stopped: report.stopped,
              storageAccessFailure: report.storageAccessFailure,
              onApprove: switch (report.storageAccessFailure) {
                ManagedFsFailure(:final erasureReview?) => (_) async {
                  if (!identical(ref.read(wipeReportProvider), report)) {
                    return false;
                  }
                  approveStorageAcl(erasureReview.fingerprint);
                  return true;
                },
                final failure?
                    when failure.aclWarnings.isNotEmpty &&
                        failure.aclWarnings.every(
                          (warning) => warning.canContinue,
                        ) =>
                  (remember) async {
                    for (final warning in failure.aclWarnings) {
                      if (!context.mounted ||
                          !identical(ref.read(wipeReportProvider), report) ||
                          !await recordStorageAclApproval(
                            warning,
                            remember: remember,
                          )) {
                        return false;
                      }
                    }
                    return true;
                  },
                _ => null,
              },
              onDone: () => ref.read(wipeReportProvider.notifier).dismiss(),
              onRetry: () => ref.read(wipeReportProvider.notifier).runWipe(),
            ),
          ],
        ),
      ),
    );
  }
}

/// What a wipe could not delete, named — and a Retry that runs it again.
///
/// Names the survivors rather than saying something went wrong: "the container
/// is still on this device" is a fact a person can act on (delete it, unmount
/// the volume, stop the backup agent), and "an error occurred" is not. The
/// second line is what makes the first bearable and is equally true: everything
/// else really is gone.
///
/// Answers through callbacks rather than by popping a route: it is rendered
/// directly by [WipeReportHost], which has no navigator of its own to pop.
class _WipeLeftoverDialog extends StatefulWidget {
  const _WipeLeftoverDialog({
    super.key,
    required this.remaining,
    required this.stopped,
    this.storageAccessFailure,
    this.onApprove,
    required this.onDone,
    required this.onRetry,
  });

  /// The person has read it; the report is cleared.
  final VoidCallback onDone;
  final Future<bool> Function(bool remember)? onApprove;

  /// Run the whole wipe again. A user gesture with no bound on how many times
  /// it can be pressed, and each pass starts from a fresh call.
  final VoidCallback onRetry;

  /// The codes `wipeContainers` returns for what it re-stat'd and found still
  /// present. Kept as codes rather than sentences precisely so the sentence can
  /// be a translated one.
  final List<String> remaining;

  /// The wipe threw instead of returning. Nothing was verified, so this cannot
  /// claim the rest was destroyed — it says only what is honestly known.
  final bool stopped;
  final ManagedFsFailure? storageAccessFailure;

  @override
  State<_WipeLeftoverDialog> createState() => _WipeLeftoverDialogState();
}

class _WipeLeftoverDialogState extends State<_WipeLeftoverDialog> {
  bool _saving = false;
  bool? _approved;

  Future<void> _approve(bool remember) async {
    setState(() => _saving = true);
    final approved = await widget.onApprove!(remember);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _approved = approved;
    });
    if (approved && widget.storageAccessFailure?.erasureReview != null) {
      widget.onRetry();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final remaining = widget.remaining;
    final stopped = widget.stopped;
    final container = remaining.contains('container');
    final files = remaining.contains('files');
    // One line per surviving thing rather than one sentence for the whole
    // outcome. The two model deletes were added to the survivor list after
    // this dialog was written, and a combinatorial sentence cannot grow: with
    // four codes it is fifteen strings a language for four facts. It also read
    // as "the deletion stopped partway" — the honest-about-nothing message —
    // whenever the container was fine and only a model was left behind.
    final lines = <String>[
      if (container && files)
        l.lockWipeLeftBoth
      else if (container)
        l.lockWipeLeftContainer
      else if (files)
        l.lockWipeLeftFiles,
      if (remaining.contains('quick-unlock')) l.wipeLeftQuickUnlock,
      if (remaining.contains('container-rewrite')) l.lockWipeLeftRewrite,
      if (remaining.contains('container-rewrite-unknown'))
        l.lockWipeLeftRewriteUnknown,
      if (remaining.contains('speech-model')) l.lockWipeLeftSpeechModel,
      if (remaining.contains('translations')) l.lockWipeLeftTranslations,
      // Could-not-check is its own line, not silence. Folding it into the
      // reassurance below would make "everything else is gone" a claim about
      // a place nobody looked.
      if (remaining.contains('speech-model-unknown'))
        l.lockWipeLeftSpeechModelUnknown,
      if (remaining.contains('translations-unknown'))
        l.lockWipeLeftTranslationsUnknown,
      // Not a file: the tunnel, the node, the session or the container's lock
      // did not confirm they were finished. A wipe that destroyed every byte
      // on disk while the node kept its sockets and its network identity is
      // not the wipe the confirmation promised (report17 XV17-M14).
      if (remaining.contains('network')) l.lockWipeLeftNetwork,
    ];
    // Nothing was verified: either the wipe threw, or it came back with codes
    // this build has no sentence for. Saying "everything else is gone" over
    // either would be a guess dressed as a reassurance.
    final nothingKnown = stopped || lines.isEmpty;
    return AlertDialog(
      icon: Icon(Icons.warning_amber_rounded, color: scheme.error),
      title: Text(l.lockWipeLeftTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (nothingKnown)
              Text(l.lockWipeStopped)
            else
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line),
                ),
            if (widget.storageAccessFailure case final failure?) ...[
              if (preferencesFailureText(
                    l,
                    managedStorageFailureReason(failure),
                  )
                  case final reason?)
                Text(reason),
              if (failure.aclWarnings.isEmpty && failure.path != null)
                SelectableText(failure.path!),
              for (final warning in failure.aclWarnings)
                StorageAclDetails(warning),
              if (failure.erasureReview case final review?) ...[
                Text(l.profileEraseExtraFiles),
                SizedBox(
                  width: 360,
                  height: 160,
                  child: ListView.builder(
                    primary: false,
                    itemCount: review.paths.length,
                    itemBuilder: (context, index) =>
                        SelectableText(review.paths[index]),
                  ),
                ),
              ] else if (widget.onApprove != null)
                Text(l.startupAclCorrectionHint),
              if (_approved case final approved?)
                Text(
                  approved
                      ? l.storageAclRetryOperation
                      : l.startupAclApprovalFailed,
                ),
            ],
            // Only when the wipe ran to the end. After a throw nothing was
            // verified, so "everything else was destroyed" would be a guess
            // dressed as a reassurance.
            if (!stopped) ...[
              const SizedBox(height: 12),
              Text(
                l.lockWipeLeftRest,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : widget.onDone,
          child: Text(l.actionDone),
        ),
        if (widget.onApprove != null && _approved != true) ...[
          OutlinedButton(
            onPressed: _saving ? null : () => _approve(false),
            child: Text(
              widget.storageAccessFailure?.erasureReview == null
                  ? l.profileAclAllowSession
                  : l.profileAclContinueOnce,
            ),
          ),
          if (widget.storageAccessFailure?.erasureReview == null)
            OutlinedButton(
              onPressed: _saving ? null : () => _approve(true),
              child: Text(l.profileAclRememberChoice),
            ),
        ],
        FilledButton(
          onPressed: _saving ? null : widget.onRetry,
          child: Text(l.lockWipeRetry),
        ),
      ],
    );
  }
}
