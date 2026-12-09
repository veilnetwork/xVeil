/// Process-local clock for elapsed intervals. Its origin has the same shape
/// as a wall-clock DateTime, but it must not be used on the wire, persisted,
/// or compared to timestamps from a different clock.
DateTime Function() startElapsedClock() {
  final origin = DateTime.now();
  final elapsed = Stopwatch()..start();
  return () => origin.add(elapsed.elapsed);
}
