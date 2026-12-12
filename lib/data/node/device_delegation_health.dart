/// Local admission evidence, not a guess made from a zero peer count.
enum DeviceDelegationState {
  notApplicable,
  current,
  expiring,
  expired,
  notYetValid,
  timeUnavailable,
  unavailable,
}

typedef DeviceDelegationHealth = ({
  DeviceDelegationState state,
  int? validUntilUnix,
});

/// Effective calendar bounds of the verified locally held identity document.
/// This is diagnostic metadata, not a live authorization decision.
typedef DeviceDelegationCalendarWindow = ({
  int notBeforeUnix,
  int validUntilUnix,
});

typedef VerifiedDelegationTime = ({int earliestUnix, int latestUnix});

const noDeviceDelegation = (
  state: DeviceDelegationState.notApplicable,
  validUntilUnix: null as int?,
);

/// Mirrors the established seven-day credential window only to warn at
/// halfway. The actual expiry always comes from the device document.
const int deviceDelegationWindowSeconds = 7 * 24 * 60 * 60;
const int deviceDelegationWarningSeconds = deviceDelegationWindowSeconds ~/ 2;

/// Routing cannot interpret an unreadable or unverifiable own-device
/// revocation document as "no revoked devices". Keep its cause distinct from
/// an ordinary transport or history error all the way to the report.
class OwnDeviceRevocationDocumentUnavailable extends StateError {
  OwnDeviceRevocationDocumentUnavailable()
    : super('Own-device revocation document unavailable');
}

/// A saved sovereign identity cannot be reconstructed for this boot.
/// Starting on a different transport identity would falsely report success.
class IdentityMaterialUnavailable implements Exception {
  const IdentityMaterialUnavailable();
  @override
  String toString() =>
      'Identity material unavailable; restore the identity from its recovery data';
}

/// A standalone node has no delegation. For a sovereign device, failure to
/// read the local document (or a document that no longer names its key) is
/// explicitly unknown, not an expired credential and not a healthy one.
DeviceDelegationHealth checkDeviceDelegation({
  required bool hasSovereignMaterial,
  required int Function() readValidUntil,
  required int nowUnix,
  bool Function()? verifyCurrentDocument,
  DeviceDelegationCalendarWindow Function()? readVerifiedWindow,
  bool requiresVerifiedTime = false,
  VerifiedDelegationTime? verifiedTime,
}) {
  if (!hasSovereignMaterial) return noDeviceDelegation;
  final int until;
  final DeviceDelegationCalendarWindow? window;
  try {
    window = readVerifiedWindow?.call();
    until = window?.validUntilUnix ?? readValidUntil();
  } catch (_) {
    return (state: DeviceDelegationState.unavailable, validUntilUnix: null);
  }
  if (until <= 0 ||
      (window != null &&
          (window.notBeforeUnix < 0 || window.notBeforeUnix > until))) {
    return (state: DeviceDelegationState.unavailable, validUntilUnix: null);
  }
  if (requiresVerifiedTime) {
    if (window == null) {
      return (state: DeviceDelegationState.unavailable, validUntilUnix: until);
    }
    final DeviceDelegationState state;
    if (verifiedTime == null ||
        verifiedTime.earliestUnix > verifiedTime.latestUnix) {
      state = DeviceDelegationState.timeUnavailable;
    } else if (verifiedTime.earliestUnix > until) {
      state = DeviceDelegationState.expired;
    } else if (verifiedTime.latestUnix < window.notBeforeUnix) {
      state = DeviceDelegationState.notYetValid;
    } else if (verifiedTime.earliestUnix < window.notBeforeUnix ||
        verifiedTime.latestUnix > until) {
      state = DeviceDelegationState.timeUnavailable;
    } else {
      state = until - verifiedTime.latestUnix <= deviceDelegationWarningSeconds
          ? DeviceDelegationState.expiring
          : DeviceDelegationState.current;
    }
    return (state: state, validUntilUnix: until);
  }
  if (window != null && nowUnix < window.notBeforeUnix) {
    return (state: DeviceDelegationState.notYetValid, validUntilUnix: until);
  }
  if (until > nowUnix && verifyCurrentDocument != null) {
    try {
      if (!verifyCurrentDocument()) {
        return (
          state: DeviceDelegationState.unavailable,
          validUntilUnix: until,
        );
      }
    } catch (_) {
      return (state: DeviceDelegationState.unavailable, validUntilUnix: until);
    }
  }
  final state = until <= nowUnix
      ? DeviceDelegationState.expired
      : until - nowUnix <= deviceDelegationWarningSeconds
      ? DeviceDelegationState.expiring
      : DeviceDelegationState.current;
  return (state: state, validUntilUnix: until);
}
