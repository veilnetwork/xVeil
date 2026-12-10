import 'dart:math';

import '../../core/boot_session_clock_native.dart';
import '../../core/continuous_elapsed_clock.dart';

// Local to this process/device. The GUI can preload Android's optional boot
// evidence BEFORE opening message storage. Native/headless callers need no
// asynchronous probe on the ordered message-write path.
final _nativeBootClock = discoverNativeBootSessionClockSync();
BootSessionClock? _guiBootClock;

Future<void> preloadHistoryRetentionBootClock(
  Future<BootSessionClock?> Function() reader,
) async {
  if (_nativeBootClock != null || _guiBootClock != null) return;
  try {
    _guiBootClock = await reader().timeout(const Duration(seconds: 2));
  } catch (_) {
    // Optional local evidence; startup and storage remain available.
  }
}

BootSessionClock? _makeProcessClock() {
  try {
    final random = Random.secure();
    final marker = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return BootSessionClock(marker, startContinuousElapsedClock());
  } catch (_) {
    return null;
  }
}

final _processClock = _makeProcessClock();

/// Local housekeeping, not peer time, message ordering or a protocol expiry
/// authority. An observation anchors the ORIGINAL stored post date to the
/// elapsed clock at its first local publication. On an unknown boot or a
/// legacy row, use the existing calendar policy.
class LocalHistoryRetentionClock {
  LocalHistoryRetentionClock({
    DateTime Function()? wallClock,
    BootSessionClock? bootClock,
  }) : _wallClock = wallClock ?? DateTime.now,
       _boot = bootClock ?? _nativeBootClock ?? _guiBootClock;

  final DateTime Function() _wallClock;
  final BootSessionClock? _boot;

  BootElapsedStamp? observe() {
    final wall = _wallClock().millisecondsSinceEpoch;
    return BootElapsedStamp.observe(_boot, wall) ??
        BootElapsedStamp.observe(_processClock, wall);
  }

  LocalHistoryRetentionSample sample() {
    final boot = _boot;
    final elapsed = boot?.read()?.inMicroseconds;
    final process = _processClock;
    final processElapsed = process?.read()?.inMicroseconds;
    return LocalHistoryRetentionSample(
      _wallClock(),
      boot?.marker,
      elapsed,
      process?.marker,
      processElapsed,
    );
  }
}

class LocalHistoryRetentionSample {
  const LocalHistoryRetentionSample(
    this.wall,
    this._bootMarker,
    this._bootUs,
    this._processMarker,
    this._processUs,
  );

  final DateTime wall;
  final String? _bootMarker;
  final int? _bootUs;
  final String? _processMarker;
  final int? _processUs;

  /// Elapsed age of local evidence only, independent of the wall reading.
  Duration? elapsedSince(BootElapsedStamp observation) {
    final nowUs = observation.marker == _bootMarker
        ? _bootUs
        : observation.marker == _processMarker
        ? _processUs
        : null;
    if (nowUs == null || nowUs < observation.observedUs) return null;
    return Duration(microseconds: nowUs - observation.observedUs);
  }

  bool expired(
    DateTime posted,
    Duration retention,
    BootElapsedStamp? observation,
  ) {
    if (observation != null) {
      final nowUs = observation.marker == _bootMarker
          ? _bootUs
          : observation.marker == _processMarker
          ? _processUs
          : null;
      if (nowUs != null && nowUs >= observation.observedUs) {
        // Preserve age already held at admission, including an old imported
        // post and the allowed small future date. No edit or subsequent wall
        // correction refreshes this original post's local age.
        final initialAgeMs =
            observation.calendarStampMs - posted.millisecondsSinceEpoch;
        final elapsedUs = nowUs - observation.observedUs;
        final ageMs =
            initialAgeMs + elapsedUs ~/ Duration.microsecondsPerMillisecond;
        // Keep the original strict cutoff and avoid multiplying the full
        // DateTime range into a potentially overflowing microsecond integer.
        return ageMs > retention.inMilliseconds ||
            (ageMs == retention.inMilliseconds &&
                elapsedUs % Duration.microsecondsPerMillisecond != 0);
      }
    }
    return posted.isBefore(wall.subtract(retention));
  }
}
