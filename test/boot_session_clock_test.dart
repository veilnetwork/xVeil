import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/boot_session_clock.dart';

void main() {
  test('elapsed age is bound to the saved calendar field and boot', () {
    final marker = 'a' * 64;
    var uptime = const Duration(hours: 100);
    final date = DateTime.utc(2026, 12, 9).millisecondsSinceEpoch;
    final saved = BootElapsedStamp.observe(
      BootSessionClock(marker, () => uptime),
      date,
    )!;
    final restored = BootElapsedStamp.parse(saved.toJson())!;
    uptime += const Duration(days: 15);
    final same = BootSessionClock(marker, () => uptime);
    expect(restored.age(same, date), const Duration(days: 15));
    expect(restored.age(same, date + 1), isNull);
    expect(
      restored.age(BootSessionClock('b' * 64, () => uptime), date),
      isNull,
    );
    expect(
      restored.age(BootSessionClock(marker, () => Duration.zero), date),
      isNull,
    );
  });

  test('an elapsed grant retains its original expiry in a new process', () {
    final marker = 'a' * 64;
    var uptime = const Duration(hours: 100);
    final first = BootSessionClock(marker, () => uptime);
    final expiry = DateTime.utc(2030).millisecondsSinceEpoch;
    final saved = BootRelativeDeadline.observe(
      first,
      expiry,
      const Duration(hours: 24),
    )!;
    final restored = BootRelativeDeadline.parse(saved.toJson())!;
    uptime += const Duration(hours: 20);
    final next = BootSessionClock(marker, () => uptime);
    expect(restored.remaining(next, expiry), const Duration(hours: 4));
    uptime += const Duration(hours: 4);
    expect(restored.remaining(next, expiry), Duration.zero);
    expect(restored.remaining(next, expiry + 1), isNull);
    expect(
      restored.remaining(BootSessionClock('b' * 64, () => uptime), expiry),
      isNull,
    );
  });

  test('regressed or unavailable uptime establishes no boot continuity', () {
    final marker = 'a' * 64;
    var uptime = const Duration(hours: 100);
    final first = BootSessionClock(marker, () => uptime);
    final expiry = DateTime.utc(2030).millisecondsSinceEpoch;
    final saved = BootRelativeDeadline.observe(
      first,
      expiry,
      const Duration(hours: 24),
    )!;
    uptime -= const Duration(hours: 1);
    expect(saved.remaining(first, expiry), isNull);
    uptime += const Duration(hours: 3);
    expect(saved.remaining(first, expiry), isNull);
    expect(
      saved.remaining(BootSessionClock(marker, () => null), expiry),
      isNull,
    );
  });

  test('macOS provides a stable local boot marker', () async {
    final first = await discoverBootSessionClock();
    final second = await discoverBootSessionClock();
    final direct = discoverNativeBootSessionClockSync();
    if (Platform.isMacOS) {
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(direct, isNotNull);
      expect(direct?.marker, first?.marker);
      expect(direct?.read(), isNotNull);
    }
    if (first != null && second != null) {
      expect(first.marker, second.marker);
      expect(first.read(), isNotNull);
      expect(second.read(), isNotNull);
    }
  });
}
