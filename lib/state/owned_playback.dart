import 'dart:async';

import '../core/log.dart';

/// A playback request owns its observations, not the platform's completion
/// time. Retiring a request invalidates every wait and disposes late resources
/// instead of publishing them under a replacement message/identity.
final class PlaybackAttempt {
  static const deadline = Duration(seconds: 5);
  bool _active = true;
  final _observers = <void Function()>{};
  Future<void> _commands = Future.value();
  int revision = 0;
  int _pendingCommands = 0;

  bool get active => _active;
  bool get hasCommands => _pendingCommands != 0;

  void retire() {
    if (!active) return;
    _active = false;
    for (final abandon in _observers.toList()) {
      abandon();
    }
    _observers.clear();
  }

  Future<T?> observe<T>(
    Future<T> Function() run, {
    void Function(T value)? discardLate,
    Duration timeout = deadline,
  }) {
    if (!active) return Future.value(null);
    final observed = Completer<T?>();
    void abandon() {
      if (!observed.isCompleted) observed.complete(null);
    }

    final timer = Timer(timeout, abandon);
    _observers.add(abandon);
    unawaited(
      Future<T>.sync(run).then<void>(
        (value) {
          if (observed.isCompleted || !active) {
            discardLate?.call(value);
            abandon();
          } else {
            observed.complete(value);
          }
        },
        onError: (Object _, StackTrace _) {
          if (!observed.isCompleted) observed.complete(null);
        },
      ),
    );
    return observed.future.whenComplete(() {
      timer.cancel();
      _observers.remove(abandon);
    });
  }

  /// Order mutating controls, but retire their observers as soon as this
  /// message no longer owns the player. A sample taken before a seek/pause
  /// cannot overwrite the newer position or pause state.
  Future<void> enqueue(Future<void> Function() run) {
    if (!active) return Future.value();
    revision++;
    _pendingCommands++;
    final next = _commands.then((_) async {
      if (active) await run();
    });
    _commands = next.then<void>(
      (_) => _pendingCommands--,
      onError: (Object _, StackTrace _) => _pendingCommands--,
    );
    return next;
  }
}

/// Do not let new audio start ahead of a still-owned native player. Failure
/// or timeout does not certify disposal; the next admission can retry it.
final class PlaybackRetirements<T extends Object> {
  PlaybackRetirements(this._dispose);
  final Future<void> Function(T) _dispose;
  final _owned = Map<T, Future<bool>?>.identity();

  Future<bool> retire(T resource) {
    final pending = _owned[resource];
    if (pending != null) return pending;
    final done = Completer<bool>();
    _owned[resource] = done.future;
    unawaited(
      Future<void>.sync(() => _dispose(resource)).then<void>(
        (_) {
          _owned.remove(resource);
          done.complete(true);
        },
        onError: (Object _, StackTrace _) {
          _owned[resource] = null;
          devLog(() => 'xVeil[playback]: native disposal failed');
          done.complete(false);
        },
      ),
    );
    return done.future;
  }

  Future<bool> drain() async {
    final resources = _owned.keys.toList();
    final results = await Future.wait(resources.map(retire));
    return results.every((released) => released) && _owned.isEmpty;
  }
}
