import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/continuous_elapsed_clock.dart';
import 'package:xveil/core/delegation_calendar_guard.dart';

void main() {
  test('continuous elapsed includes sleep even when the stopwatch pauses', () {
    var uptime = const Duration(hours: 100);
    var awake = Duration.zero;
    final elapsed = startContinuousElapsedClock(
      native: () => uptime,
      fallback: () => awake,
    );
    expect(elapsed(), Duration.zero);
    uptime += const Duration(seconds: 2);
    awake += const Duration(seconds: 2);
    expect(elapsed(), const Duration(seconds: 2));
    uptime += const Duration(hours: 12); // simulated suspend
    expect(elapsed(), const Duration(hours: 12, seconds: 2));
  });

  test(
    'a native failure keeps the elapsed origin and never goes backwards',
    () {
      Duration? uptime = const Duration(hours: 100);
      var awake = Duration.zero;
      final elapsed = startContinuousElapsedClock(
        native: () => uptime,
        fallback: () => awake,
      );
      uptime = uptime + const Duration(hours: 5);
      expect(elapsed(), const Duration(hours: 5));
      uptime = null;
      awake += const Duration(seconds: 3);
      expect(elapsed(), const Duration(hours: 5, seconds: 3));
      uptime = const Duration(hours: 200);
      awake += const Duration(seconds: 2);
      expect(elapsed(), const Duration(hours: 5, seconds: 5));
    },
  );

  test(
    'unavailable or discontinuous system uptime uses monotonic fallback',
    () {
      var awake = Duration.zero;
      final fallbackOnly = startContinuousElapsedClock(
        native: () => null,
        fallback: () => awake,
      );
      awake += const Duration(seconds: 4);
      expect(fallbackOnly(), const Duration(seconds: 4));

      var uptime = const Duration(hours: 10);
      final regressing = startContinuousElapsedClock(
        native: () => uptime,
        fallback: () => awake,
      );
      uptime += const Duration(minutes: 2);
      awake += const Duration(minutes: 2);
      expect(regressing(), const Duration(minutes: 2));
      uptime = Duration.zero;
      awake += const Duration(seconds: 1);
      expect(regressing(), const Duration(minutes: 2, seconds: 1));
    },
  );

  test('sleep is not a calendar discontinuity in credential renewal', () {
    var uptime = const Duration(hours: 50);
    final elapsed = startContinuousElapsedClock(
      native: () => uptime,
      fallback: () => Duration.zero,
    );
    var wall = DateTime.utc(2030, 1, 1);
    final guard = DelegationCalendarGuard(wall: () => wall, elapsed: elapsed);
    expect(guard.continuous, isTrue);
    uptime += const Duration(hours: 10);
    wall = wall.add(const Duration(hours: 10));
    expect(guard.continuous, isTrue);
    wall = wall.add(const Duration(minutes: 2));
    expect(guard.continuous, isFalse);
  });

  test('supported native continuous clock is available and advances', () async {
    final before = readContinuousUptime();
    if (Platform.isMacOS ||
        Platform.isAndroid ||
        (Platform.isWindows && Abi.current() != Abi.windowsIA32)) {
      expect(before, isNotNull);
    }
    final elapsed = startContinuousElapsedClock();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final after = readContinuousUptime();
    if (before != null && after != null) expect(after, greaterThan(before));
    expect(elapsed(), greaterThan(Duration.zero));
  });
}
