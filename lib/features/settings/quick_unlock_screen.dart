import '../../state/providers.dart' show prefsProvider;
import '../../state/startup_unlock.dart';
import '../../state/storage_router_providers.dart';
import '../../domain/storage_locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/safe_page_padding.dart';
import '../../core/local_authentication.dart';
import '../../core/quick_unlock_vault.dart'
    show
        QuickUnlockEnrollmentFailure,
        QuickUnlockVaultFailure,
        classifyQuickUnlockVaultFailure;
import '../../core/secure_screen.dart';
import '../../l10n/app_localizations.dart';
import '../../state/identity_guard.dart';
import '../../state/app_controller.dart' show IdentityLease;
import '../../state/screen_lock_controller.dart';
import '../common/help_label.dart';
import '../lock/pattern_pad.dart';

class QuickUnlockScreen extends ConsumerStatefulWidget {
  const QuickUnlockScreen({super.key});
  @override
  ConsumerState<QuickUnlockScreen> createState() => _QuickUnlockScreenState();
}

class _QuickUnlockScreenState extends ConsumerState<QuickUnlockScreen> {
  final _password = TextEditingController();
  late final IdentityLease _lease;
  int? _grid;
  bool _system = false;
  bool _busy = false;
  bool _startup = false;
  bool _startupTouched = false;
  String? _error;
  List<int> _first = [];
  List<int> _second = [];

  @override
  void initState() {
    super.initState();
    _lease = ref.leaseIdentity();
    final state = ref.read(screenLockProvider);
    _grid = state.patternGrid;
    _system = state.systemAuthentication;
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = AppL10n.of(context);
    final startupOptions = ref.read(startupUnlockOptionsProvider).asData?.value;
    if (_busy || !ref.holdsIdentity(_lease) || startupOptions == null) {
      return;
    }
    if ((_first.isNotEmpty || _second.isNotEmpty) &&
        (_first.length != _second.length ||
            List.generate(
              _first.length,
              (i) => _first[i] != _second[i],
            ).any((v) => v))) {
      setState(() => _error = l.quickUnlockMismatch);
      return;
    }
    final password = _password.text;
    final grid = _grid;
    final nodes = List<int>.unmodifiable(_first);
    final system = _system;
    final startupEnabled = _startup;
    // Existing consent and a selected method allow Save to retry an
    // incomplete enrollment. The vault still verifies the old entry before
    // replacing it.
    final updateStartup =
        _startupTouched ||
        startupOptions.enabled ||
        (startupOptions.requiresReview &&
            startupEnabled &&
            (system || grid != null));
    final locator = ref.read(storageAccessLocatorProvider);
    final managedSiblings = [
      for (final entry
          in ref.read(profileStorageRouterProvider)?.catalog.identities ?? [])
        entry.locator,
    ].whereType<ManagedStorageLocator>().toList(growable: false);
    // A screen-lock verifier cannot wrap the container password for startup.
    // Enabling biometrics must not depend on re-entering that existing pattern.
    // Keep it for the screen cover, and enroll only biometrics for startup
    // unless a startup pattern already exists or has been confirmed here.
    final startupGrid =
        system && grid != null && nodes.isEmpty && startupOptions.grid != grid
        ? null
        : grid;
    if (updateStartup && startupEnabled && grid == null && !system) {
      setState(() => _error = l.quickUnlockSaveFailed);
      return;
    }
    final lease = ref.leaseIdentity();
    setState(() {
      _busy = true;
      _error = null;
    });
    var saved = false;
    final authentication = ref.read(localScreenAuthenticationProvider);
    authentication.lastFailure = null;
    try {
      saved = await ref
          .read(screenLockProvider.notifier)
          .configureQuickUnlock(
            password: password,
            grid: grid,
            nodes: nodes,
            clearPattern: grid == null,
            system: system,
            reason: l.quickUnlockReason,
          );
    } catch (_) {
      /* retain the form; no credentials in diagnostics */
    }
    if (!mounted ||
        !ref.holdsIdentity(lease) ||
        ref.read(storageAccessLocatorProvider) != locator) {
      return;
    }
    if (saved) {
      bool stillCurrent() =>
          mounted &&
          ref.holdsIdentity(lease) &&
          ref.read(storageAccessLocatorProvider) == locator;
      if (!updateStartup) {
        Navigator.of(context).pop();
        return;
      }
      var startupError = startupEnabled
          ? l.startupUnlockConsentSaveFailed
          : l.startupUnlockDisableFailed;
      var configuringVault = false;
      try {
        final vault = ref.read(quickUnlockVaultProvider);
        if (startupEnabled) {
          if (grid == null && !system) throw StateError('No unlock method');
          final prefs = await ref.read(prefsProvider.future);
          // Mark consent before touching the OS store, so crash/wipe can also
          // find a partially configured credential. No marker exists by default.
          if (!await setStartupUnlockConsent(
            prefs,
            locator,
            managedSiblings: managedSiblings,
          )) {
            throw StateError('Consent not saved');
          }
          configuringVault = true;
          startupError = l.startupUnlockSaveFailed;
          await ref
              .read(screenLockProvider.notifier)
              .duringSystemPrompt(
                () => vault.configure(
                  password: password,
                  grid: startupGrid,
                  nodes: nodes,
                  system: system,
                  // The screen-lock controller already verified the password.
                  // Save authorizes replacing this identity's entry.
                  repairAndroidRecord: true,
                  stillCurrent: stillCurrent,
                ),
              );
        } else {
          final prefs = await ref.read(prefsProvider.future);
          if (startupUnlockConsented(prefs, locator)) {
            await vault.forgetAfterPassword(stillCurrent);
            startupError = l.startupUnlockConsentRemoveFailed;
            if (!await clearStartupUnlockConsent(
              prefs,
              locator,
              managedSiblings: managedSiblings,
            )) {
              throw StateError('Consent not removed');
            }
          }
        }
        ref.invalidate(startupUnlockOptionsProvider);
      } catch (error) {
        if (configuringVault) {
          startupError = switch (classifyQuickUnlockVaultFailure(error)) {
            QuickUnlockVaultFailure.cancelled => l.startupUnlockVaultCancelled,
            QuickUnlockVaultFailure.notEnrolled =>
              l.startupUnlockVaultNotEnrolled,
            QuickUnlockVaultFailure.lockedOut => l.startupUnlockVaultLockedOut,
            QuickUnlockVaultFailure.protectionChanged =>
              l.startupUnlockVaultProtectionChanged,
            QuickUnlockVaultFailure.unavailable =>
              l.startupUnlockVaultUnavailable,
            null => startupError,
          };
          if (error is QuickUnlockEnrollmentFailure) {
            startupError = '$startupError (${error.reference})';
          }
        }
        if (mounted && ref.holdsIdentity(lease)) {
          ref.invalidate(startupUnlockOptionsProvider);
          setState(() {
            _busy = false;
            _error = startupError;
          });
        }
        return;
      }
      if (!mounted || !ref.holdsIdentity(lease)) return;
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = switch (authentication.lastFailure) {
          LocalAuthenticationFailure.cancelled => l.quickUnlockAuthCancelled,
          LocalAuthenticationFailure.notEnrolled =>
            l.quickUnlockAuthNotEnrolled,
          LocalAuthenticationFailure.lockedOut => l.quickUnlockAuthLockedOut,
          LocalAuthenticationFailure.unavailable => l.quickUnlockUnavailable,
          LocalAuthenticationFailure.failed => l.quickUnlockAuthFailed,
          null => l.quickUnlockSaveFailed,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final available =
        ref.watch(localScreenAuthenticationAvailableProvider).asData?.value ??
        false;
    final startup = ref.watch(startupUnlockOptionsProvider).asData?.value;
    if (!_startupTouched && startup != null) {
      _startup = startup.enabled || startup.requiresReview;
    }
    return SecureScreenGuard(
      child: Scaffold(
        appBar: AppBar(title: Text(l.quickUnlockTitle)),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              padding: safePagePadding(context, const EdgeInsets.all(16)),
              children: [
                HelpLabel(title: l.quickUnlockMethods, help: l.quickUnlockHint),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _startup,
                  title: HelpLabel(
                    title: l.startupUnlockTitle,
                    help: l.startupUnlockHint,
                  ),
                  subtitle: Text(
                    startup?.requiresReview == true
                        ? l.startupUnlockReview
                        : l.startupUnlockBrief,
                  ),
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                          _startup = v;
                          _startupTouched = true;
                        }),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: _grid ?? 0,
                  decoration: InputDecoration(labelText: l.quickUnlockPattern),
                  items: [
                    DropdownMenuItem(value: 0, child: Text(l.screenLockOff)),
                    for (final grid in [3, 4, 5])
                      DropdownMenuItem(
                        value: grid,
                        child: Text('$grid × $grid'),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() {
                          _grid = value == 0 ? null : value;
                          _first = [];
                          _second = [];
                        }),
                ),
                if (_grid != null) ...[
                  const SizedBox(height: 12),
                  Text(l.quickUnlockDraw),
                  Center(
                    child: PatternPad(
                      key: ValueKey('setup-first-$_grid-$_padEpoch'),
                      grid: _grid!,
                      onChanged: (v) => _first = v,
                    ),
                  ),
                  Text(l.quickUnlockRepeat),
                  Center(
                    child: PatternPad(
                      key: ValueKey('setup-second-$_grid-$_padEpoch'),
                      grid: _grid!,
                      onChanged: (v) => _second = v,
                    ),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            // A fresh subtree clears both entered sequences.
                            _first = [];
                            _second = [];
                            _padEpoch++;
                          }),
                    child: Text(l.quickUnlockReset),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.quickUnlockSystem),
                  subtitle: Text(
                    available
                        ? l.quickUnlockSystemHint
                        : l.quickUnlockUnavailable,
                  ),
                  value: _system,
                  onChanged: _busy || (!available && !_system)
                      ? null
                      : (v) => setState(() => _system = v),
                ),
                if (_startup &&
                    _system &&
                    _grid != null &&
                    _first.isEmpty &&
                    startup != null &&
                    startup.grid != _grid)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(l.startupUnlockBiometricOnlyHint),
                  ),
                TextField(
                  controller: _password,
                  enabled: !_busy,
                  obscureText: true,
                  decoration: InputDecoration(labelText: l.lockPasswordHint),
                  onSubmitted: (_) => _save(),
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy || startup == null ? null : _save,
                  child: Text(l.actionSave),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  int _padEpoch = 0;
}
