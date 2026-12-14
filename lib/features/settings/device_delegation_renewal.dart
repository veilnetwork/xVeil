import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/secure_screen.dart';
import '../../data/node/sovereign_identity_material.dart' as material;
import '../../data/veil_stack.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/device_delegation_health.dart';
import '../../state/group_service_providers.dart';
import '../../state/providers.dart';
import '../../state/screen_lock_controller.dart';
import '../../state/trusted_device_renewal.dart';
import '../../data/node/device_delegation_health.dart';
import 'sovereign_secret_dialog.dart';

final _renewalOffers = Provider<Set<IdentityLease>>((ref) => {});

final trustedDeviceStateProvider =
    FutureProvider.autoDispose<TrustedDeviceState>((ref) async {
      final identity = ref.watch(sessionWorkIdentityProvider);
      final stack = ref.watch(realStackProvider);
      final storage = ref.watch(storageProvider);
      final binding = stack?.trustedRenewalBinding;
      if (identity == null || !storage.isOpen) {
        return TrustedDeviceState.off;
      }
      final store = ref.read(trustedDeviceRenewalStoreProvider);
      return store.status(
        storage,
        binding,
        current: () =>
            ref.mounted &&
            ref.read(sessionWorkIdentityProvider) == identity &&
            identical(ref.read(realStackProvider), stack) &&
            identical(ref.read(storageProvider), storage),
      );
    });

Future<void> configureTrustedDeviceRenewal(
  BuildContext context,
  WidgetRef ref, {
  required bool enabled,
}) async {
  if (enabled) {
    await offerDeviceDelegationRenewal(context, ref, configureTrust: true);
    return;
  }
  final identity = ref.read(sessionWorkIdentityProvider);
  if (identity == null) return;
  final controller = ref.read(appControllerProvider.notifier);
  final lease = controller.leaseIdentity();
  final storage = ref.read(storageProvider);
  final store = ref.read(trustedDeviceRenewalStoreProvider);
  bool current() =>
      context.mounted &&
      controller.holdsIdentity(lease) &&
      ref.read(sessionWorkIdentityProvider) == identity &&
      identical(ref.read(storageProvider), storage);
  final removed = await store.disable(storage, current: current);
  if (!current()) return;
  ref.invalidate(trustedDeviceStateProvider);
  if (!context.mounted) return;
  final l = AppL10n.of(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        removed ? l.trustedDeviceForgotten : l.trustedDeviceForgetFailed,
      ),
    ),
  );
}

enum DeviceRenewalOutcome {
  failed,
  applied,
  savedRestartRequired,
  sessionEnded,
}

/// Saving a new document and getting it accepted by the live node are two
/// separate results. A lost acknowledgement is not a reason to ask for the
/// recovery secret again or to say that the durable renewal failed.
Future<DeviceRenewalOutcome> renewAndApplyDeviceDelegation({
  required Future<bool> Function() renew,
  required Future<bool> Function() apply,
  required bool Function() stillCurrent,
}) async {
  if (!stillCurrent()) return DeviceRenewalOutcome.sessionEnded;
  final bool saved;
  try {
    saved = await renew();
  } catch (_) {
    return stillCurrent()
        ? DeviceRenewalOutcome.failed
        : DeviceRenewalOutcome.sessionEnded;
  }
  if (!stillCurrent()) return DeviceRenewalOutcome.sessionEnded;
  if (!saved) return DeviceRenewalOutcome.failed;
  bool applied = false;
  try {
    applied = await apply();
  } catch (_) {
    // The renewed document is already durable. Do not mask that fact.
  }
  if (!stillCurrent()) return DeviceRenewalOutcome.sessionEnded;
  return applied
      ? DeviceRenewalOutcome.applied
      : DeviceRenewalOutcome.savedRestartRequired;
}

/// The actual recovery action, shared by the post-unlock offer, network
/// status and the device settings. Only an admitted identity may request its
/// own secret. A switch/lock abandons the dialog without using the answer.
Future<void> offerDeviceDelegationRenewal(
  BuildContext context,
  WidgetRef ref, {
  bool expired = false,
  bool automaticOnly = false,
  bool configureTrust = false,
}) async {
  final identity = ref.read(sessionWorkIdentityProvider);
  if (identity == null) return;
  final lock = ref.read(screenLockProvider);
  if (lock.locked || lock.backgroundReentry) return;
  final controller = ref.read(appControllerProvider.notifier);
  final lease = controller.leaseIdentity();
  final offers = ref.read(_renewalOffers);
  if (!offers.add(lease)) return;
  try {
    await _offerRenewal(
      context,
      ref,
      lease,
      expired,
      automaticOnly: automaticOnly,
      configureTrust: configureTrust,
    );
  } finally {
    offers.remove(lease);
  }
}

Future<void> _offerRenewal(
  BuildContext context,
  WidgetRef ref,
  IdentityLease lease,
  bool expired, {
  required bool automaticOnly,
  required bool configureTrust,
}) async {
  final identity = ref.read(sessionWorkIdentityProvider);
  if (identity == null) return;
  final controller = ref.read(appControllerProvider.notifier);
  final storage = ref.read(storageProvider);
  final stack = ref.read(realStackProvider);
  if (!storage.isOpen || stack == null) return;

  bool current() =>
      context.mounted &&
      controller.holdsIdentity(lease) &&
      ref.read(sessionWorkIdentityProvider) == identity &&
      identical(ref.read(realStackProvider), stack) &&
      identical(ref.read(storageProvider), storage);
  bool visible() =>
      current() &&
      !ref.read(screenLockProvider).locked &&
      !ref.read(screenLockProvider).backgroundReentry;

  final l = AppL10n.of(context);
  final store = ref.read(trustedDeviceRenewalStoreProvider);
  final calendar = ref.read(delegationCalendarGuardProvider);
  final publicationTime = ref.read(delegationPublicationTimeProvider);
  bool timeSourceCurrent() =>
      visible() &&
      ref.read(delegationPublicationTimeProvider) == publicationTime &&
      (publicationTime == null || !controller.activeIsAnonymous);
  bool calendarAgrees() => publicationTime != null || calendar.continuous;
  final binding = stack.trustedRenewalBinding;
  if (publicationTime == null) await calendar.ready;
  if (!context.mounted || !visible()) return;
  void notice(String message) {
    if (visible()) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  if (configureTrust && binding == null) {
    notice(l.trustedDeviceSetupFailed);
    return;
  }
  final localHealth = publicationTime == null && !configureTrust
      ? stack.ownDeviceDelegationHealth().state
      : null;
  if (localHealth == DeviceDelegationState.notYetValid) {
    if (!automaticOnly) notice(l.deviceDelegationNotYetValidDetail);
    return;
  }
  // Continuity since launch cannot prove an already expired local reading.
  // A holder ACK is scoped to storage and cannot authorize a new delegation.
  // Ordinary early renewal of an active trusted device remains automatic.
  if (!configureTrust &&
      (!calendarAgrees() || localHealth == DeviceDelegationState.expired)) {
    if (automaticOnly) return;
    final shown = calendar.read();
    final localizations = MaterialLocalizations.of(context);
    final date = localizations.formatFullDate(shown.wall);
    final time = localizations.formatTimeOfDay(
      TimeOfDay.fromDateTime(shown.wall),
    );
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Consumer(
        builder: (context, dialogRef, _) {
          final covered = dialogRef.watch(
            screenLockProvider.select((s) => s.locked || s.backgroundReentry),
          );
          if (covered ||
              dialogRef.watch(sessionWorkIdentityProvider) != identity ||
              !controller.holdsIdentity(lease)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted &&
                  ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            });
            return const SizedBox.shrink();
          }
          return AlertDialog(
            title: Text(l.deviceDelegationClockChangedTitle),
            content: Text(
              '${l.deviceDelegationClockChangedBody}\n\n$date $time',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(localizations.cancelButtonLabel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l.deviceDelegationClockConfirm),
              ),
            ],
          );
        },
      ),
    );
    if (accepted != true || !visible() || !calendar.confirm(shown)) return;
  }
  final trusted = !configureTrust && binding != null
      ? await store.read(storage, binding, current: visible)
      : null;
  if (!visible() || (automaticOnly && trusted == null)) return;

  final bool certificate;
  final Uint8List? credential;
  try {
    // Recovery is local. Do not require the device-group service to have a
    // signer before showing its fix: an expired credential can make that
    // service unavailable at exactly this point after unlock.
    final read = await material
        .readSovereignCredential(storage)
        .timeout(const Duration(seconds: 6));
    if (!current()) return;
    if (read.corrupt) throw StateError('recovery credential unreadable');
    credential =
        read.bundle ??
        await ref
            .read(groupServiceProvider)
            ?.localSovereignBundle()
            .timeout(const Duration(seconds: 6));
    if (credential == null) {
      if (stack.myInvite.algo != 'ed25519') {
        throw StateError('hybrid recovery credential missing');
      }
      certificate = false; // legacy classic identity restored by its phrase
    } else {
      final magic = credential.length < 4
          ? ''
          : ascii.decode(credential.sublist(0, 4), allowInvalid: true);
      if (magic != 'XVSB' && magic != 'XVRC') {
        throw StateError('recovery credential format unknown');
      }
      certificate = magic == 'XVRC';
    }
  } catch (_) {
    if (!automaticOnly) notice(l.deviceDelegationRecoveryUnavailable);
    return;
  }
  if (!context.mounted || !visible()) return;

  Future<DeviceRenewalOutcome> perform(
    String secret, {
    bool Function()? authorized,
  }) async {
    // The recovery dialog may have been open while the device clock was
    // corrected. Re-read the live local window before signing a new one.
    if (!timeSourceCurrent()) return DeviceRenewalOutcome.sessionEnded;
    if (!calendarAgrees()) {
      if (!automaticOnly) notice(l.deviceDelegationClockChangedBody);
      return DeviceRenewalOutcome.sessionEnded;
    }
    if (publicationTime == null &&
        stack.ownDeviceDelegationHealth().state ==
            DeviceDelegationState.notYetValid) {
      if (!automaticOnly) notice(l.deviceDelegationNotYetValidDetail);
      return DeviceRenewalOutcome.sessionEnded;
    }
    final result = await renewAndApplyDeviceDelegation(
      stillCurrent: current,
      renew: () => RealVeilStack.renewOwnDelegation(
        storage,
        secret: secret,
        stagingBase: Directory.systemTemp.path,
        credential: credential,
        publicationTimeConfig: publicationTime,
        stillCurrent: () =>
            timeSourceCurrent() &&
            calendarAgrees() &&
            (authorized?.call() ?? true),
      ),
      apply: () async {
        if (!await stack.refreshSovereignIdentity(storage)) return false;
        if (!current()) return false;
        await ref
            .read(groupServiceProvider)
            ?.refreshOwnIdentityDocument
            ?.call();
        return true;
      },
    );
    if (result == DeviceRenewalOutcome.failed && !calendarAgrees()) {
      if (!automaticOnly) notice(l.deviceDelegationClockChangedBody);
      return DeviceRenewalOutcome.sessionEnded;
    }
    return result;
  }

  void report(DeviceRenewalOutcome result, {bool automatic = false}) {
    if (!current() || result == DeviceRenewalOutcome.sessionEnded) return;
    ref.invalidate(deviceDelegationHealthProvider);
    if (!visible()) return;
    notice(switch (result) {
      DeviceRenewalOutcome.applied =>
        automatic ? l.trustedDeviceRenewed : l.devicesRenewed,
      DeviceRenewalOutcome.savedRestartRequired =>
        l.deviceDelegationRenewedRestart,
      DeviceRenewalOutcome.failed => l.devicesRenewFailed,
      DeviceRenewalOutcome.sessionEnded => '',
    });
  }

  if (trusted != null && trusted.stillTrusted()) {
    final result = await perform(
      trusted.secret,
      authorized: trusted.stillTrusted,
    );
    if (result != DeviceRenewalOutcome.failed) {
      report(result, automatic: true);
      return;
    }
    // A missing/replaced OS key or changed credential never becomes an
    // unauthenticated renewal. On expiry retain the ordinary manual recovery.
    if (automaticOnly || !visible()) return;
  }
  if (automaticOnly || !context.mounted || !visible()) return;

  var trustOnRenewal = false;
  final secret = await showDialog<String>(
    context: context,
    builder: (dialogContext) => Consumer(
      builder: (context, dialogRef, _) {
        final covered = dialogRef.watch(
          screenLockProvider.select((s) => s.locked || s.backgroundReentry),
        );
        if (covered ||
            dialogRef.watch(sessionWorkIdentityProvider) != identity ||
            !controller.holdsIdentity(lease)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.of(context).pop();
            }
          });
          return const SizedBox.shrink();
        }
        return SecureScreenGuard(
          child: SovereignSecretDialog(
            title: configureTrust
                ? l.trustedDeviceTitle
                : expired
                ? l.deviceDelegationExpiredHeadline
                : l.devicesRenewNow,
            explanation: configureTrust
                ? '${l.trustedDeviceDescription}\n\n${l.trustedDeviceRisk}'
                : expired
                ? l.deviceDelegationExpiredDetail
                : null,
            confirmLabel: configureTrust
                ? l.trustedDeviceEnable
                : l.devicesRenewNow,
            fieldLabel: certificate ? l.devicesRecoveryCode : l.devicesPhrase,
            helperText: certificate
                ? l.devicesRecoveryCodeHint
                : l.devicesPhraseHint,
            isRecoveryCode: certificate,
            credentialKind: material.sovereignCredentialKindOf(credential),
            additionalChoice: !configureTrust && binding != null
                ? StatefulBuilder(
                    builder: (context, setState) => CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      key: const ValueKey('renewal-trusted-device'),
                      value: trustOnRenewal,
                      onChanged: (value) =>
                          setState(() => trustOnRenewal = value == true),
                      title: Text(l.trustedDeviceEnable),
                      subtitle: Text(
                        '${l.trustedDeviceDescription}\n\n${l.trustedDeviceRisk}',
                      ),
                    ),
                  )
                : null,
          ),
        );
      },
    ),
  );
  if (secret == null || secret.isEmpty || !visible()) return;

  if (configureTrust || trustOnRenewal) {
    if (!verifiesTrustedRenewalSecret(
          secret: secret,
          identity: identity,
          credential: credential,
        ) ||
        !visible()) {
      notice(l.devicesRenewFailed);
      return;
    }
    final enabled = await store.enable(
      storage,
      binding!,
      secret,
      current: visible,
    );
    if (!current()) return;
    ref.invalidate(trustedDeviceStateProvider);
    notice(enabled ? l.trustedDeviceEnabled : l.trustedDeviceSetupFailed);
    if (!visible()) return;
    if (!enabled && configureTrust) return;
    final health = ref.read(deviceDelegationHealthProvider).state;
    if (configureTrust &&
        health != DeviceDelegationState.expiring &&
        health != DeviceDelegationState.expired &&
        !(publicationTime != null &&
            health == DeviceDelegationState.notYetValid)) {
      return;
    }
  }
  report(await perform(secret));
}
