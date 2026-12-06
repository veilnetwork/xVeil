import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('headless messaging uses its live stack to authorize peer devices', () {
    final source = File(
      'lib/headless/headless_runtime.dart',
    ).readAsStringSync();
    final binding = source.indexOf(
      'final Object? deviceAuthority = stack.ratchetState;',
    );
    final construct = source.indexOf('MessagingService(', binding);
    final start = source.indexOf('messaging.start();', construct);
    expect(binding, greaterThanOrEqualTo(0));
    expect(binding, lessThan(construct));
    expect(
      source.substring(construct, start),
      matches(
        r'deviceAuthorization:\s*deviceAuthority is PeerDeviceAuthorizationHandle\s*\? deviceAuthority\s*:\s*null',
      ),
      reason:
          'Verified sovereign devices must be checked against the live '
          'authority, rather than rejected for a missing verifier.',
    );
  });
}
