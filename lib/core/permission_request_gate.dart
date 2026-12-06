import 'dart:async';

/// An OS permission sheet may survive a Dart timeout. Bound how long callers
/// wait, but keep the native request owned until it really returns. In
/// particular, retries must not launch another sheet or grow a waiter queue.
class PermissionRequestGate<T> {
  PermissionRequestGate({required this.deadline, required this.unavailable});

  final Duration deadline;
  final T unavailable;
  Future<T>? _observation;

  Future<T> request(Future<T> Function() launch) {
    final pending = _observation;
    if (pending != null) return pending;

    late final Future<T> result;
    void release() {
      if (identical(_observation, result)) _observation = null;
    }

    // The native completion, not the timeout, retires the request slot.
    // Release before publishing a normal result so an immediate retry can
    // start a fresh request even after a synchronous platform error.
    final native = Future<T>.microtask(launch).then<T>(
      (value) {
        release();
        return value;
      },
      onError: (Object error) {
        release();
        return unavailable;
      },
    );
    result = native.timeout(deadline, onTimeout: () => unavailable);
    _observation = result;
    return result;
  }
}
