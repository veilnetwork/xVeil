/// Local-only evidence that two process lifetimes share the same OS boot.
/// It is not an absolute time authority and must never be sent to a peer.
class BootSessionClock {
  BootSessionClock(this.marker, this._read);
  final String marker;
  final Duration? Function() _read;
  Duration? _last;
  bool _unavailable = false;

  Duration? read() {
    if (_unavailable) return null;
    try {
      final now = _read();
      if (now == null || now.isNegative || (_last != null && now < _last!)) {
        _unavailable = true;
        return null;
      }
      return _last = now;
    } catch (_) {
      _unavailable = true;
      return null;
    }
  }
}

/// Local elapsed-age evidence bound to the calendar stamp of a durable
/// operation. It is not a calendar authority and must not leave local state.
final class BootElapsedStamp {
  const BootElapsedStamp._(this.marker, this.observedUs, this.calendarStampMs);
  final String marker;
  final int observedUs;
  final int calendarStampMs;

  static BootElapsedStamp? observe(
    BootSessionClock? boot,
    int calendarStampMs,
  ) {
    final uptime = boot?.read();
    if (boot == null || uptime == null) return null;
    return BootElapsedStamp._(
      boot.marker,
      uptime.inMicroseconds,
      calendarStampMs,
    );
  }

  Duration? age(BootSessionClock? boot, int calendarStampMs) {
    if (boot == null ||
        boot.marker != marker ||
        calendarStampMs != this.calendarStampMs) {
      return null;
    }
    final now = boot.read()?.inMicroseconds;
    if (now == null || now < observedUs) return null;
    return Duration(microseconds: now - observedUs);
  }

  Map<String, Object> toJson() => {
    'boot': marker,
    'at': observedUs,
    'wall': calendarStampMs,
  };

  static BootElapsedStamp? parse(Object? raw) {
    if (raw is! Map ||
        raw['boot'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw['boot'] as String) ||
        raw['at'] is! int ||
        raw['wall'] is! int) {
      return null;
    }
    final at = raw['at'] as int;
    final wall = raw['wall'] as int;
    if (at < 0 || wall < -8640000000000000 || wall > 8640000000000000) {
      return null;
    }
    return BootElapsedStamp._(raw['boot'] as String, at, wall);
  }
}
