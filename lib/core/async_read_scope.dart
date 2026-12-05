import 'dart:async';

/// Cancel logical waits without pretending that an accepted I/O operation
/// stopped. The actual owner still tracks its native/storage lifetime.
class AsyncReadScope {
  final _waiters = <void Function()>{};
  bool _closed = false;
  final _reads = <Object, _ReadFlight<dynamic>>{};

  /// Share the same logical read while its actual operation is
  /// outstanding, including after a logical timeout.
  Future<T> read<T>(
    Object key,
    Future<T> Function() action,
    Duration deadline, {
    required T Function() onClosed,
  }) {
    if (_closed) return Future<T>.sync(onClosed);
    final existing = _reads[key];
    final _ReadFlight<T> flight;
    if (existing != null) {
      flight = existing as _ReadFlight<T>;
    } else {
      flight = _ReadFlight<T>();
      _reads[key] = flight;
      // Only this continuation is attached to the raw I/O. A timed-out
      // logical waiter removes itself, even if the underlying read never ends.
      unawaited(
        Future<T>.sync(action).then<void>(
          (value) {
            _reads.remove(key);
            flight.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            _reads.remove(key);
            flight.fail(error, stack);
          },
        ),
      );
    }
    final result = Completer<T>();
    void cancel() {
      if (result.isCompleted) return;
      try {
        result.complete(onClosed());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    }

    if (_closed) {
      cancel();
    } else {
      flight.waiters.add(result);
      _waiters.add(cancel);
    }
    return result.future.timeout(deadline).whenComplete(() {
      flight.waiters.remove(result);
      _waiters.remove(cancel);
    });
  }

  Future<T> wait<T>(
    Future<T> actual,
    Duration deadline, {
    required T Function() onClosed,
  }) async {
    final result = Completer<T>();
    void cancel() {
      if (result.isCompleted) return;
      try {
        result.complete(onClosed());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    }

    // Attach even when closing: a late failure still belongs to this read.
    unawaited(
      actual.then<void>(
        (value) {
          if (!result.isCompleted) result.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!result.isCompleted) result.completeError(error, stack);
        },
      ),
    );
    if (_closed) {
      cancel();
    } else {
      _waiters.add(cancel);
    }
    try {
      return await result.future.timeout(deadline);
    } finally {
      _waiters.remove(cancel);
    }
  }

  void close() {
    _closed = true;
    for (final cancel in _waiters.toList()) {
      cancel();
    }
    _waiters.clear();
  }
}

class _ReadFlight<T> {
  final waiters = <Completer<T>>{};

  void complete(T value) {
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete(value);
    }
    waiters.clear();
  }

  void fail(Object error, StackTrace stack) {
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.completeError(error, stack);
    }
    waiters.clear();
  }
}
