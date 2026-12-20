import 'dart:async';
import 'login_logo.dart';
import 'pattern_pad.dart';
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

enum _Method { password, pattern, biometric }

class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key, this.onSetup});
  final VoidCallback? onSetup;

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  Timer? _hintTimer;
  bool _hintExpired = false;

  @override
  void initState() {
    super.initState();
    if (widget.onSetup == null) return;
    _hintTimer = Timer(const Duration(seconds: 5), () {
      setState(() => _hintExpired = true);
    });
  }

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
    _hintTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  _Method _method = _Method.password;
  bool _visible = false;
  bool _quickUnavailable = false;
  bool _selectionFailed = false;
  bool _reopenFailed = false;
  int _grid = 3;
  int _attempt = 0;
  List<int> _nodes = const [];

  void _resetPattern() {
    _nodes = const [];
    _attempt++;
  }

  Future<void> _unlock() async {
    if (_busy) return;
    final password = _ctrl.text;
    final controller = ref.read(appControllerProvider.notifier);
    setState(() => _busy = true);
    try {
      if (widget.onSetup != null) {
        if (password.isEmpty) {
          widget.onSetup!();
        } else {
          _reopenFailed = !await controller.reopenExistingContainer(password);
        }
      } else {
        await controller.unlockFromLogin(password);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
      _quickUnavailable = false;
      _selectionFailed = !selected;
    });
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
    final quick =
        widget.onSetup == null &&
        router?.selectionRequired != true &&
        !(access is ManagedStorageLocator &&
            access.protection == StorageProtection.unencrypted);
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
    return StartupQuickUnlock(
      key: ValueKey(access),
      enabled: quick && !_busy,
      allowAutomatic: !_typingPassword && _method == _Method.password,
      builder: (authBusy, system, pattern, failureText, clearFailure) {
        final error = _quickUnavailable
            ? (_method == _Method.biometric
                  ? l.startupUnlockBiometricFailed
                  : l.startupUnlockFailed)
            : failureText;
        final busy = _busy || authBusy;
        void biometric() {
          if (quick) {
            system();
          } else {
            setState(() => _quickUnavailable = true);
          }
        }

        Widget tab(_Method method, IconData icon, String label) {
          final selected = _method == method;
          return Expanded(
            child: Semantics(
              selected: selected,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: selected
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                  backgroundColor: selected ? scheme.primaryContainer : null,
                  padding: const EdgeInsets.symmetric(
                    vertical: 8,
                    horizontal: 2,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: busy
                    ? null
                    : () {
                        clearFailure();
                        FocusScope.of(context).unfocus();
                        setState(() {
                          _method = method;
                          _quickUnavailable = false;
                          _visible = false;
                          _resetPattern();
                          _typingPassword = true;
                        });
                        if (method == _Method.biometric) biometric();
                      },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 25),
                    const SizedBox(height: 3),
                    FittedBox(child: Text(label)),
                  ],
                ),
              ),
            ),
          );
        }

        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Row(
                  children: [
                    Tooltip(
                      message: widget.onSetup == null
                          ? l.loginSetup
                          : l.loginHint,
                      child: IconButton(
                        iconSize: 34,
                        onPressed: busy
                            ? null
                            : widget.onSetup ??
                                  () => ref
                                      .read(appControllerProvider.notifier)
                                      .showSetupChoices(),
                        icon: const Icon(Icons.add),
                      ),
                    ),
                    if (widget.onSetup != null) ...[
                      const Spacer(),
                      TextButton(
                        onPressed: busy ? null : widget.onSetup,
                        child: Text(l.actionContinue),
                      ),
                    ] else ...[
                      const Spacer(),
                      const AcceptedAccessWarningButton(),
                      if (router != null &&
                          router.catalog.identities.isNotEmpty)
                        PopupMenuButton<IdentityStorageLocator>(
                          enabled: !busy,
                          tooltip: l.storageChooseIdentity,
                          onSelected: _select,
                          itemBuilder: (_) => [
                            // Always offer the legacy route in the menu without
                            // checking whether any hidden space actually exists.
                            PopupMenuItem(
                              value: const LegacyStorageLocator(),
                              child: Text(l.storageHiddenTitle),
                            ),
                            for (final entry in router.catalog.identities)
                              PopupMenuItem(
                                value: entry.locator,
                                child: Text(
                                  '${entry.protection == StorageProtection.encrypted ? l.storageEncryptedTitle : l.storageUnencryptedTitle} · ${entry.id.value.substring(0, 8)}',
                                ),
                              ),
                          ],
                        ),
                    ],
                  ],
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, bounds) {
                      final drawing = _method == _Method.pattern;
                      final compact = drawing && bounds.maxHeight < 580;
                      final logoSize = drawing
                          ? (bounds.maxHeight - 360).clamp(48.0, 76.0)
                          : 76.0;
                      final logo = SizedBox(
                        height: logoSize + 8,
                        child: Center(
                          child: _nodes.isEmpty
                              ? LoginLogo(size: logoSize)
                              : TextButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () => setState(_resetPattern),
                                  icon: const Icon(Icons.restart_alt, size: 32),
                                  label: Text(l.loginClear),
                                ),
                        ),
                      );
                      final submit = FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(50),
                        ),
                        onPressed: busy
                            ? null
                            : switch (_method) {
                                _Method.password => _unlock,
                                _Method.biometric => biometric,
                                _Method.pattern =>
                                  _nodes.isEmpty
                                      ? null
                                      : () {
                                          final nodes = _nodes;
                                          setState(_resetPattern);
                                          if (quick) {
                                            pattern(_grid, nodes);
                                          } else {
                                            setState(
                                              () => _quickUnavailable = true,
                                            );
                                          }
                                        },
                              },
                        child: _busy
                            ? const SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(l.lockUnlock),
                      );
                      final notices = <Widget>[
                        if (_selectionFailed)
                          Text(
                            l.storageSelectionFailed,
                            style: TextStyle(color: scheme.error),
                          ),
                        if (storageError != null) ...[
                          const SizedBox(height: 8),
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
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

                        if (canCopyReport)
                          TextButton.icon(
                            onPressed: busy
                                ? null
                                : () =>
                                      copyErrorReport(context, phase: 'locked'),
                            icon: const Icon(Icons.bug_report_outlined),
                            label: Text(l.settingsCopyErrors),
                          ),
                      ];
                      if (drawing) {
                        return Center(
                          child: SizedBox(
                            width: 392,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 4,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  logo,
                                  if (!compact) ...[
                                    Text(
                                      'xVeil',
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                    const SizedBox(height: 12),
                                  ],

                                  SegmentedButton<int>(
                                    segments: [
                                      for (final grid in [3, 4, 5])
                                        ButtonSegment(
                                          value: grid,
                                          label: Text('$grid × $grid'),
                                        ),
                                    ],
                                    selected: {_grid},
                                    onSelectionChanged: busy
                                        ? null
                                        : (values) => setState(() {
                                            _grid = values.single;
                                            _resetPattern();
                                          }),
                                  ),
                                  Flexible(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: Center(
                                        heightFactor: 1,
                                        child: AspectRatio(
                                          aspectRatio: 1,
                                          child: IgnorePointer(
                                            ignoring: busy,
                                            child: PatternPad(
                                              key: ValueKey(_attempt),
                                              grid: _grid,
                                              onChanged: (nodes) => setState(
                                                () => _nodes = nodes,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (error != null || notices.isNotEmpty)
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: bounds.maxHeight * .18,
                                      ),
                                      child: SingleChildScrollView(
                                        child: Column(
                                          children: [
                                            if (error != null)
                                              Text(
                                                error,
                                                style: TextStyle(
                                                  color: scheme.error,
                                                ),
                                              ),
                                            ...notices,
                                          ],
                                        ),
                                      ),
                                    ),
                                  submit,
                                ],
                              ),
                            ),
                          ),
                        );
                      }
                      final form = Center(
                        child: SingleChildScrollView(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          child: SizedBox(
                            width: 360,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                logo,
                                Text(
                                  'xVeil',
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineMedium
                                      ?.copyWith(fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 22),
                                if (_method == _Method.password)
                                  TextField(
                                    controller: _ctrl,
                                    obscureText: !_visible,
                                    enabled: !busy,
                                    autofocus:
                                        widget.onSetup == null &&
                                        defaultTargetPlatform !=
                                            TargetPlatform.android,
                                    onTap: _choosePassword,
                                    onChanged: (_) => _choosePassword(),
                                    onSubmitted: (_) => _unlock(),
                                    decoration: InputDecoration(
                                      labelText: l.lockPasswordHint,
                                      suffixIcon: IconButton(
                                        tooltip: _visible
                                            ? l.loginHide
                                            : l.loginShow,
                                        onPressed: () => setState(
                                          () => _visible = !_visible,
                                        ),
                                        icon: Icon(
                                          _visible
                                              ? Icons.visibility_off_outlined
                                              : Icons.visibility_outlined,
                                        ),
                                      ),
                                      errorText:
                                          _reopenFailed ||
                                              failure ==
                                                  UnlockFailure.wrongPassword
                                          ? l.lockWrong
                                          : null,
                                    ),
                                  ),
                                if (_method == _Method.biometric)
                                  Icon(
                                    Icons.fingerprint,
                                    size: 72,
                                    color: scheme.primary,
                                  ),
                                if (_method != _Method.password &&
                                    error != null)
                                  Semantics(
                                    liveRegion: true,
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(
                                        error,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(color: scheme.error),
                                      ),
                                    ),
                                  ),

                                const SizedBox(height: 16),
                                submit,
                                const SizedBox(height: 12),
                                ...notices,
                              ],
                            ),
                          ),
                        ),
                      );
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          form,
                          if (widget.onSetup != null &&
                              !_hintExpired &&
                              !busy &&
                              !_typingPassword &&
                              _method == _Method.password &&
                              bounds.maxHeight >= 420)
                            Positioned(
                              left: 30,
                              right: 12,
                              top: 0,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  CustomPaint(
                                    size: const Size(72, 42),
                                    painter: _SetupArrow(scheme.onSurface),
                                  ),
                                  Flexible(
                                    child: TextButton(
                                      onPressed: widget.onSetup,
                                      child: Text(l.loginSetup),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: Row(
                    children: [
                      if (canWipe) ...[
                        IconButton(
                          tooltip: l.lockWipe,
                          onPressed: busy ? null : _wipe,
                          icon: Icon(Icons.delete_outline, color: scheme.error),
                        ),
                        const SizedBox(
                          height: 32,
                          child: VerticalDivider(width: 12),
                        ),
                      ],
                      Expanded(
                        child: Center(
                          child: SizedBox(
                            width: 432,
                            child: Row(
                              children: [
                                tab(
                                  _Method.password,
                                  Icons.lock_outline,
                                  l.sshUsePassword,
                                ),
                                tab(
                                  _Method.pattern,
                                  Icons.apps,
                                  l.loginPattern,
                                ),
                                tab(
                                  _Method.biometric,
                                  Icons.fingerprint,
                                  l.loginBio,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (canWipe && MediaQuery.sizeOf(context).width >= 570)
                        const SizedBox(width: 60),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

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
              missingPlan: report.missingPlan,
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
    required this.missingPlan,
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
  final bool missingPlan;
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
            if (widget.missingPlan)
              Text(l.lockWipeMissingPlan)
            else if (nothingKnown && widget.storageAccessFailure?.erasureReview == null)
              Text(l.lockWipeStopped)
            else
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line),
                ),
            if (widget.storageAccessFailure case final failure?) ...[
              if (failure.erasureReview == null)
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
        if (!widget.missingPlan && widget.storageAccessFailure?.erasureReview == null)
          FilledButton(
            onPressed: _saving ? null : widget.onRetry,
            child: Text(l.lockWipeRetry),
          ),
      ],
    );
  }
}

/// A curved stroke pointing back to the add button in the header.
class _SetupArrow extends CustomPainter {
  const _SetupArrow(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(70, 29)
      ..cubicTo(62, 44, 18, 38, 4, 3)
      ..moveTo(3, 21)
      ..quadraticBezierTo(1, 13, 4, 3)
      ..lineTo(21, 8);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2.8,
    );
  }

  @override
  bool shouldRepaint(_SetupArrow oldDelegate) => oldDelegate.color != color;
}
