typedef DelegationClockReading = ({DateTime wall, Duration elapsed});

/// Local continuity evidence only. It cannot prove the initial OS clock
/// correct; it prevents a detected jump during this process from silently
/// producing a new signed credential. Confirmation is bound to the reading
/// actually shown to the user.
class DelegationCalendarGuard {
  DelegationCalendarGuard({
    DateTime Function()? wall,
    Duration Function()? elapsed,
    this.tolerance = const Duration(minutes: 1),
  }) : _wall = wall ?? DateTime.now,
       _elapsed = elapsed ?? _startElapsed();

  static Duration Function() _startElapsed() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  final DateTime Function() _wall;
  final Duration Function() _elapsed;
  final Duration tolerance;
  DelegationClockReading? _anchor;

  DelegationClockReading read() => (wall: _wall(), elapsed: _elapsed());

  bool _matches(DelegationClockReading prior, DelegationClockReading next) {
    final elapsed = next.elapsed - prior.elapsed;
    if (elapsed.isNegative) return false;
    final drift = next.wall.difference(prior.wall) - elapsed;
    return drift.abs() <= tolerance;
  }

  bool get continuous {
    final next = read();
    final anchor = _anchor ??= next;
    return _matches(anchor, next);
  }

  bool confirm(DelegationClockReading shown) {
    final next = read();
    if (!_matches(shown, next)) return false;
    _anchor = next;
    return true;
  }
}
