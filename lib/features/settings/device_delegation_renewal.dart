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
import 'sovereign_secret_dialog.dart';

final _renewalOffers = Provider<Set<IdentityLease>>((ref) => {});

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
    await _offerRenewal(context, ref, lease, expired);
  } finally {
    offers.remove(lease);
  }
}

Future<void> _offerRenewal(
  BuildContext context,
  WidgetRef ref,
  IdentityLease lease,
  bool expired,
) async {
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
    if (context.mounted && visible()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l.deviceDelegationRecoveryUnavailable)),
      );
    }
    return;
  }
  if (!context.mounted || !visible()) return;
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
            title: expired
                ? l.deviceDelegationExpiredHeadline
                : l.devicesRenewNow,
            explanation: expired ? l.deviceDelegationExpiredDetail : null,
            confirmLabel: l.devicesRenewNow,
            fieldLabel: certificate ? l.devicesRecoveryCode : l.devicesPhrase,
            helperText: certificate
                ? l.devicesRecoveryCodeHint
                : l.devicesPhraseHint,
            isRecoveryCode: certificate,
          ),
        );
      },
    ),
  );
  if (secret == null || secret.isEmpty || !visible()) return;

  final result = await renewAndApplyDeviceDelegation(
    stillCurrent: current,
    renew: () => RealVeilStack.renewOwnDelegation(
      storage,
      secret: secret,
      stagingBase: Directory.systemTemp.path,
      credential: credential,
    ),
    apply: () async {
      if (!await stack.refreshSovereignIdentity(storage)) return false;
      if (!current()) return false;
      await ref.read(groupServiceProvider)?.refreshOwnIdentityDocument?.call();
      return true;
    },
  );
  if (!context.mounted ||
      !current() ||
      result == DeviceRenewalOutcome.sessionEnded) {
    return;
  }
  ref.invalidate(deviceDelegationHealthProvider);
  if (!visible()) return;
  final message = switch (result) {
    DeviceRenewalOutcome.applied => l.devicesRenewed,
    DeviceRenewalOutcome.savedRestartRequired =>
      l.deviceDelegationRenewedRestart,
    DeviceRenewalOutcome.failed => l.devicesRenewFailed,
    DeviceRenewalOutcome.sessionEnded => '',
  };
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
