import 'package:flutter/services.dart' show MethodChannel;

import 'boot_session_clock_native.dart';
export 'boot_session_clock_native.dart';

/// Android can hide /proc's boot UUID from ordinary applications. The GUI
/// fallback pairs BOOT_COUNT with a non-backed-up installation nonce.
Future<BootSessionClock?> discoverBootSessionClock() =>
    discoverNativeBootSessionClock(
      androidFallback: () => const MethodChannel(
        'xveil/boot_clock',
      ).invokeMethod<String>('marker'),
    );

/// A local stored upper bound for a grant. The calendar expiry is part of
/// its identity; a mismatching boot or grant cannot acquire this bound.
class BootRelativeDeadline {
  const BootRelativeDeadline({
    required this.marker,
    required this.observedUs,
    required this.deadlineUs,
    required this.calendarExpiryMs,
  });
  final String marker;
  final int observedUs;
  final int deadlineUs;
  final int calendarExpiryMs;

  static BootRelativeDeadline? observe(
    BootSessionClock? boot,
    int calendarExpiryMs,
    Duration remaining,
  ) {
    final now = boot?.read();
    if (boot == null || now == null || remaining.isNegative) return null;
    final observed = now.inMicroseconds;
    final interval = remaining.inMicroseconds;
    if (observed < 0 || interval > 0x7fffffffffffffff - observed) return null;
    return BootRelativeDeadline(
      marker: boot.marker,
      observedUs: observed,
      deadlineUs: observed + interval,
      calendarExpiryMs: calendarExpiryMs,
    );
  }

  Duration? remaining(BootSessionClock? boot, int calendarExpiry) {
    if (boot == null ||
        boot.marker != marker ||
        calendarExpiry != calendarExpiryMs) {
      return null;
    }
    final now = boot.read()?.inMicroseconds;
    if (now == null || now < observedUs) return null;
    return Duration(microseconds: deadlineUs > now ? deadlineUs - now : 0);
  }

  Map<String, Object> toJson() => {
    'boot': marker,
    'at': observedUs,
    'until': deadlineUs,
    'exp': calendarExpiryMs,
  };

  static BootRelativeDeadline? parse(Object? raw) {
    if (raw is! Map ||
        raw['boot'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw['boot'] as String) ||
        raw['at'] is! int ||
        raw['until'] is! int ||
        raw['exp'] is! int) {
      return null;
    }
    final at = raw['at'] as int, until = raw['until'] as int;
    final expiry = raw['exp'] as int;
    if (at < 0 || until < at || expiry <= 0 || expiry > 8640000000000000) {
      return null;
    }
    return BootRelativeDeadline(
      marker: raw['boot'] as String,
      observedUs: at,
      deadlineUs: until,
      calendarExpiryMs: expiry,
    );
  }
}
