import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'support/clock_stand_cases.dart';

void main() {
  const now = 1800000000;
  const window = deviceDelegationWindowSeconds;
  DeviceDelegationHealth at(int until) => checkDeviceDelegation(
    hasSovereignMaterial: true,
    readValidUntil: () => until,
    nowUnix: now,
  );

  test('fresh credential stays quiet until half of its window remains', () {
    expect(at(now + window).state, DeviceDelegationState.current);
    expect(at(now + window ~/ 2 + 1).state, DeviceDelegationState.current);
    expect(at(now + window ~/ 2).state, DeviceDelegationState.expiring);
  });

  test('expiry is a separate, actionable state at the exact boundary', () {
    expect(at(now + 1).state, DeviceDelegationState.expiring);
    expect(at(now).state, DeviceDelegationState.expired);
    expect(at(now - 1), (
      state: DeviceDelegationState.expired,
      validUntilUnix: now - 1,
    ));
  });

  test('verified local calendar bounds distinguish past and future clocks', () {
    for (final seconds in clockStandOffsets) {
      final reading = now + seconds;
      final health = checkDeviceDelegation(
        hasSovereignMaterial: true,
        readValidUntil: () => throw StateError('verified window owns the date'),
        readVerifiedWindow: () =>
            (notBeforeUnix: now - 60, validUntilUnix: now + window),
        nowUnix: reading,
        verifyCurrentDocument: () => true,
      );
      final expected = reading < now - 60
          ? DeviceDelegationState.notYetValid
          : reading >= now + window
          ? DeviceDelegationState.expired
          : now + window - reading <= deviceDelegationWarningSeconds
          ? DeviceDelegationState.expiring
          : DeviceDelegationState.current;
      expect(health.state, expected, reason: 'offset $seconds');
    }
  });

  test('unverified local window is unavailable, not a calendar diagnosis', () {
    final health = checkDeviceDelegation(
      hasSovereignMaterial: true,
      readValidUntil: () => now + window,
      readVerifiedWindow: () => throw StateError('bad document'),
      nowUnix: now - window,
    );
    expect(health.state, DeviceDelegationState.unavailable);
  });

  test(
    'witnessed credential health ignores the wall throughout the skew matrix',
    () {
      final until = now + window;
      DeviceDelegationState evaluate(int wall, VerifiedDelegationTime? time) =>
          checkDeviceDelegation(
            hasSovereignMaterial: true,
            readValidUntil: () => throw StateError('window owns the date'),
            readVerifiedWindow: () =>
                (notBeforeUnix: now - 60, validUntilUnix: until),
            verifyCurrentDocument: () => false,
            nowUnix: wall,
            requiresVerifiedTime: true,
            verifiedTime: time,
          ).state;
      for (final offset in clockStandOffsets) {
        final wall = now + offset;
        expect(
          evaluate(wall, (earliestUnix: now, latestUnix: now + 5)),
          DeviceDelegationState.current,
        );
        expect(evaluate(wall, null), DeviceDelegationState.timeUnavailable);
        expect(
          evaluate(wall, (earliestUnix: now - 61, latestUnix: now)),
          DeviceDelegationState.timeUnavailable,
        );
        expect(
          evaluate(wall, (earliestUnix: until, latestUnix: until)),
          DeviceDelegationState.expiring,
        );
        expect(
          evaluate(wall, (earliestUnix: until, latestUnix: until + 1)),
          DeviceDelegationState.timeUnavailable,
        );
        expect(
          evaluate(wall, (earliestUnix: until + 1, latestUnix: until + 2)),
          DeviceDelegationState.expired,
        );
      }
    },
  );

  test('standalone identity never reads a delegation it does not have', () {
    expect(
      checkDeviceDelegation(
        hasSovereignMaterial: false,
        readValidUntil: () => throw StateError('must not read'),
        nowUnix: now,
      ),
      noDeviceDelegation,
    );
  });

  test(
    'failed read or missing key of a sovereign device is not expiry or good health',
    () {
      expect(at(0).state, DeviceDelegationState.unavailable);
      expect(
        checkDeviceDelegation(
          hasSovereignMaterial: true,
          readValidUntil: () => throw StateError('unreadable'),
          nowUnix: now,
        ).state,
        DeviceDelegationState.unavailable,
      );
      expect(
        checkDeviceDelegation(
          hasSovereignMaterial: true,
          readValidUntil: () => now + window,
          nowUnix: now,
          verifyCurrentDocument: () => false,
        ).state,
        DeviceDelegationState.unavailable,
        reason: 'a promising timestamp is not a verified identity document',
      );
    },
  );
}
