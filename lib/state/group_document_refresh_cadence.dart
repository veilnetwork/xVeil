/// Local refresh pacing for a cached identity document. The read itself and
/// all certificate/authorization checks are owned by the caller.
class GroupDocumentRefreshCadence {
  GroupDocumentRefreshCadence({Duration Function()? elapsed})
    : _elapsed = elapsed ?? _startElapsed();

  static Duration Function() _startElapsed() {
    final timer = Stopwatch()..start();
    return () => timer.elapsed;
  }

  final Duration Function() _elapsed;
  Duration? _lastRead;

  void readStarted() => _lastRead = _elapsed();

  bool due({required bool unresolved}) {
    final last = _lastRead;
    if (last == null) return true;
    final since = _elapsed() - last;
    return since >
        (unresolved ? const Duration(seconds: 3) : const Duration(minutes: 1));
  }
}
