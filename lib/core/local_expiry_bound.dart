/// An additional process-local upper bound on a calendar-expiring grant.
/// The authenticated calendar expiry remains mandatory; elapsed time prevents
/// a local clock correction from lengthening an already observed lifetime.
/// This cannot establish elapsed time across a process/power-off restart.
class LocalExpiryBound {
  LocalExpiryBound({
    required this.expiresAtMs,
    required DateTime Function() wall,
    required Duration Function() elapsed,
    Duration? deadline,
  }) : _wall = wall,
       _elapsed = elapsed,
       deadline =
           deadline ??
           projectedDeadline(
             expiresAtMs,
             wall().millisecondsSinceEpoch,
             elapsed(),
           );

  /// A calendar value outside Dart's representable dates cannot establish
  /// a valid lifetime. Limit the arithmetic before constructing a Duration.
  static Duration projectedDeadline(int expiry, int wallMs, Duration elapsed) {
    const maxCalendarMs = 8640000000000000;
    if (expiry <= wallMs ||
        expiry > maxCalendarMs ||
        expiry <= 0 ||
        wallMs < -maxCalendarMs ||
        elapsed.isNegative ||
        elapsed.inMilliseconds >= maxCalendarMs) {
      return elapsed;
    }
    final remaining = expiry - wallMs;
    final limit = maxCalendarMs - elapsed.inMilliseconds;
    return elapsed +
        Duration(milliseconds: remaining < limit ? remaining : limit);
  }

  final int expiresAtMs;
  final Duration deadline;
  final DateTime Function() _wall;
  final Duration Function() _elapsed;

  bool get valid =>
      _wall().millisecondsSinceEpoch < expiresAtMs && _elapsed() < deadline;
}
