/// Shared availability matrix, in elapsed seconds (year = 365 days).
/// Offsets are applied only to test clocks, never to the host clock.
const clockStandMagnitudes = [
  120, // 2 minutes
  300, // 5 minutes (previous regression)
  1800, // 30 minutes (previous regression)
  3600, // 1 hour
  86400, // 1 day
  365 * 86400, // 1 year
  3650 * 86400, // 10 years
];

Iterable<int> get clockStandOffsets sync* {
  for (final seconds in clockStandMagnitudes) {
    yield -seconds;
    yield seconds;
  }
}
