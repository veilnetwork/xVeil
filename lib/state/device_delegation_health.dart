import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/boot_session_clock.dart';
import '../core/delegation_calendar_guard.dart';
import '../data/node/device_delegation_health.dart';
import '../data/node/publication_time.dart';
import 'app_controller.dart'
    show appControllerProvider, sessionWorkIdentityProvider;
import 'providers.dart';

export '../core/delegation_calendar_guard.dart';

/// A single profile-local observation, not an identity setting. It contains
/// no identity ID, key, renewal state, or network data and is not synced.
const delegationCalendarWitnessPreference = 'local.delegation-calendar.v1';

final delegationCalendarGuardProvider = Provider<DelegationCalendarGuard>(
  (_) => DelegationCalendarGuard(),
);

final delegationPublicationTimeProvider = Provider<String?>((ref) {
  const config = configuredPublicationTime;
  if (config.isEmpty || ref.watch(sessionWorkIdentityProvider) == null) {
    return null;
  }
  ref.watch(anonymityRevisionProvider);
  final stack = ref.watch(realStackProvider);
  return stack?.allowsDirectPublicationTime == true &&
          !ref.read(appControllerProvider.notifier).activeIsAnonymous
      ? config
      : null;
});

/// Production startup calls this before any identity is selected or unlocked.
/// The bound preference view cannot migrate a late write into another profile.
DelegationCalendarGuard persistentDelegationCalendarGuard(
  Future<SharedPreferences> prefs, {
  Future<BootSessionClock?> Function()? bootClock,
  DateTime Function()? wall,
  Duration Function()? elapsed,
}) => DelegationCalendarGuard(
  wall: wall,
  elapsed: elapsed,
  store: prefs.then(
    (value) => DelegationCalendarWitnessStore(
      read: () => value.getString(delegationCalendarWitnessPreference),
      write: (witness) =>
          value.setString(delegationCalendarWitnessPreference, witness),
    ),
  ),
  bootClock: bootClock ?? discoverBootSessionClock,
);

/// Read only the admitted identity's live stack. Time itself can expire a
/// delegation, so refresh while there is an authenticated observer, even
/// when zero peer events arrive. No network requests or private data leave
/// the stack.
final deviceDelegationHealthProvider =
    Provider.autoDispose<DeviceDelegationHealth>((ref) {
      if (ref.watch(sessionWorkIdentityProvider) == null) {
        return noDeviceDelegation;
      }
      final stack = ref.watch(realStackProvider);
      if (stack == null) {
        if (ref.watch(nodeBootStateProvider)?.identityMaterialUnavailable ==
            true) {
          return (
            state: DeviceDelegationState.unavailable,
            validUntilUnix: null,
          );
        }
        return noDeviceDelegation;
      }
      if (stack.identityDir == null) return noDeviceDelegation;
      // Observe while the identity is in use, not just at renewal time.
      ref.read(delegationCalendarGuardProvider).continuous;
      final timer = Timer(const Duration(seconds: 30), ref.invalidateSelf);
      ref.onDispose(timer.cancel);
      return stack.ownDeviceDelegationHealth();
    });

enum DelegationRenewalOffer { none, automaticOnly, interactive }

/// Each certificate gets at most one interactive prompt per admitted session.
/// A transient vault/refresh failure must not suppress automatic renewal for
/// the entire remainder of a 30-day window. The caller supplies monotonic
/// time so device clock corrections cannot postpone a retry indefinitely.
class DelegationRenewalSchedule<T> {
  DelegationRenewalSchedule({this.retryInterval = const Duration(minutes: 30)});

  final Duration retryInterval;
  ({T lease, int? validUntil})? _prompted;
  ({T lease, int? validUntil, bool expired})? _attempted;
  Duration _retryAt = Duration.zero;

  DelegationRenewalOffer choose({
    required T lease,
    required DeviceDelegationHealth health,
    required bool canPrompt,
    required Duration now,
    bool canVerifyPublicationTime = false,
  }) {
    final expired = health.state == DeviceDelegationState.expired;
    final needsRecovery =
        expired ||
        (canVerifyPublicationTime &&
            health.state == DeviceDelegationState.notYetValid);
    if (!needsRecovery && health.state != DeviceDelegationState.expiring) {
      return DelegationRenewalOffer.none;
    }
    // With witness time the local status can remain wrong even after the
    // saved certificate changes. Keep the retry budget for that session.
    final validUntil = canVerifyPublicationTime && needsRecovery
        ? null
        : health.validUntilUnix;
    final prompt = (lease: lease, validUntil: validUntil);
    final attempt = (
      lease: lease,
      validUntil: validUntil,
      expired: needsRecovery,
    );
    // A user's manual opportunity is independent of a previous silent
    // attempt made while they were writing a message or in another dialog.
    if (needsRecovery && canPrompt && _prompted != prompt) {
      _prompted = prompt;
      _attempted = attempt;
      _retryAt = now + retryInterval;
      return DelegationRenewalOffer.interactive;
    }
    if (_attempted == attempt && now < _retryAt) {
      return DelegationRenewalOffer.none;
    }
    _attempted = attempt;
    _retryAt = now + retryInterval;
    return DelegationRenewalOffer.automaticOnly;
  }

  /// A cover can retire either the secret dialog or its in-flight renewal
  /// before it completed. No answer from that attempt survives the cover.
  void interrupted() {
    _prompted = null;
    _attempted = null;
    _retryAt = Duration.zero;
  }
}
