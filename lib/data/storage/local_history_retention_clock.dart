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

  /// A warm message fold needs only the clock selector and two integers.
  /// Do not retain one copy of the boot marker string per message. Keep an
  /// explicit unusable witness for an earlier boot, so a later replay of the
  /// same post cannot turn it into a new observation.
  LocalRetentionObservation? compactObservation(Object? raw) {
    final stamp = BootElapsedStamp.parse(raw);
    if (stamp == null) return null;
    final kind = stamp.marker == _boot?.marker
        ? _RetentionClockKind.boot
        : stamp.marker == _processClock?.marker
        ? _RetentionClockKind.process
        : _RetentionClockKind.unavailable;
    if (kind == _RetentionClockKind.unavailable) {
      return const LocalRetentionObservation._(
        _RetentionClockKind.unavailable,
        0,
        0,
      );
    }
    return LocalRetentionObservation._(
      kind,
      stamp.observedUs,
      stamp.calendarStampMs,
    );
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

enum _RetentionClockKind { boot, process, unavailable }

/// Compact, process-local representation for the live message fold. It is
/// never serialized or carried to another storage owner or boot.
final class LocalRetentionObservation {
  const LocalRetentionObservation._(this._kind, this._atUs, this._wallMs);
  final _RetentionClockKind _kind;
  final int _atUs;
  final int _wallMs;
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
    LocalRetentionObservation? observation,
  ) {
    if (observation != null) {
      final nowUs = switch (observation._kind) {
        _RetentionClockKind.boot => _bootUs,
        _RetentionClockKind.process => _processUs,
        _RetentionClockKind.unavailable => null,
      };
      if (nowUs != null && nowUs >= observation._atUs) {
        // Preserve age already held at admission, including an old imported
        // post and the allowed small future date. No edit or subsequent wall
        // correction refreshes this original post's local age.
        final initialAgeMs =
            observation._wallMs - posted.millisecondsSinceEpoch;
        final elapsedUs = nowUs - observation._atUs;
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
