import 'dart:async';

/// Cancel logical waits without pretending that an accepted I/O operation
/// stopped. The actual owner still tracks its native/storage lifetime.
class AsyncReadScope {
  final _waiters = <void Function()>{};
  bool _closed = false;
  final _reads = <Object, Future<dynamic>>{};

  /// Share a read of the same immutable object while its actual operation is
  /// outstanding, including after a logical timeout.
  Future<T> read<T>(
    Object key,
    Future<T> Function() action,
    Duration deadline, {
    required T Function() onClosed,
  }) {
    if (_closed) return Future<T>.sync(onClosed);
    final actual =
        _reads.putIfAbsent(key, () {
              late final Future<T> work;
              work = Future<T>.sync(action).whenComplete(() {
                if (identical(_reads[key], work)) _reads.remove(key);
              });
              return work;
            })
            as Future<T>;
    return wait(actual, deadline, onClosed: onClosed);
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
