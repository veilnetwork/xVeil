import 'continuous_elapsed_clock.dart';

/// Process-local clock for elapsed intervals. Its origin has the same shape
/// as a wall-clock DateTime, but it must not be used on the wire, persisted,
/// or compared to timestamps from a different clock.
DateTime Function() startElapsedClock() {
  final origin = DateTime.now();
  final elapsed = startContinuousElapsedClock();
  return () => origin.add(elapsed());
}

/// The older local native media ABI expects Unix timestamps and independently
/// checks freshness. Project a measurement at the boundary, retaining its
/// actual elapsed age and the original start of any growth hold. A wall-clock
/// correction cannot turn an old measurement into a new one.
({DateTime sampledAt, DateTime? growthHoldStartedAt})?
projectElapsedMediaSample({
  required DateTime sampledAt,
  required DateTime? growthHoldStartedAt,
  required DateTime elapsedNow,
  required DateTime wallNow,
}) {
  if (sampledAt.isAfter(elapsedNow) ||
      (growthHoldStartedAt?.isAfter(sampledAt) ?? false)) {
    return null;
  }
  return (
    sampledAt: wallNow.subtract(elapsedNow.difference(sampledAt)),
    growthHoldStartedAt: growthHoldStartedAt == null
        ? null
        : wallNow.subtract(elapsedNow.difference(growthHoldStartedAt)),
  );
}
