import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/device_delegation_health.dart';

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
