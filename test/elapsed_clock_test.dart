import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/elapsed_clock.dart';

import 'support/clock_stand_cases.dart';

void main() {
  final origin = DateTime.utc(2026, 12, 9);
  for (final seconds in clockStandOffsets) {
    test(
      'native media sample preserves elapsed age at wall offset $seconds',
      () {
        final elapsed = origin.add(const Duration(seconds: 2));
        final wall = elapsed.add(Duration(seconds: seconds));
        final result = projectElapsedMediaSample(
          sampledAt: elapsed.subtract(const Duration(milliseconds: 300)),
          growthHoldStartedAt: origin,
          elapsedNow: elapsed,
          wallNow: wall,
        )!;
        expect(
          wall.difference(result.sampledAt),
          const Duration(milliseconds: 300),
        );
        expect(
          wall.difference(result.growthHoldStartedAt!),
          const Duration(seconds: 2),
        );
        expect(
          result.sampledAt.difference(result.growthHoldStartedAt!),
          const Duration(milliseconds: 1700),
        );
      },
    );
  }
  test('inconsistent elapsed sample is not projected to native media', () {
    expect(
      projectElapsedMediaSample(
        sampledAt: origin.add(const Duration(seconds: 1)),
        growthHoldStartedAt: null,
        elapsedNow: origin,
        wallNow: origin,
      ),
      isNull,
    );
  });
}
