import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/local_expiry_bound.dart';

void main() {
  test(
    'a local bound requires both calendar validity and elapsed validity',
    () {
      final start = DateTime.utc(2030, 1, 1);
      var wall = start;
      var elapsed = Duration.zero;
      final bound = LocalExpiryBound(
        expiresAtMs: start
            .add(const Duration(hours: 24))
            .millisecondsSinceEpoch,
        wall: () => wall,
        elapsed: () => elapsed,
      );
      expect(bound.valid, isTrue);
      elapsed = const Duration(hours: 12);
      wall = start.add(const Duration(days: 3650));
      expect(bound.valid, isFalse);
      wall = start.add(elapsed);
      expect(bound.valid, isTrue);
      elapsed = const Duration(hours: 24);
      wall = start.add(elapsed);
      expect(bound.valid, isFalse);
      // Independent local elapsed upper bound is still exhausted.
      wall = start;
      expect(bound.valid, isFalse);
    },
  );
}
