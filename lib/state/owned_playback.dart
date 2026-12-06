import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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

/// One user-visible media playback owner per application container. Native
/// call audio is deliberately outside this coordinator: playing a clip must
/// not hang up or change an in-progress call.
final class PlaybackClaim {
  PlaybackClaim._(this._revoke, this._drain);
  final void Function() _revoke;
  final Future<bool> Function() _drain;
  bool _active = true;
  bool _revokeFailed = false;
  bool get active => _active;
}

final class PlaybackCoordinator {
  PlaybackClaim? _current;
  bool _covered = false;
  Object _privacyEpoch = Object();
  Object get privacyEpoch => _privacyEpoch;
  final _retiring = <PlaybackClaim, Future<bool>?>{};

  PlaybackClaim acquire({
    required void Function() revoke,
    required Future<bool> Function() drain,
    Object? privacyEpoch,
  }) {
    if (_covered ||
        (privacyEpoch != null && !identical(privacyEpoch, _privacyEpoch))) {
      return PlaybackClaim._(revoke, drain).._active = false;
    }
    final previous = _current;
    final claim = _current = PlaybackClaim._(revoke, drain);
    if (previous != null) _retire(previous, revoke: true);
    return claim;
  }

  /// A local owner has already fenced its own UI and submitted native close.
  void release(PlaybackClaim claim) => _retire(claim, revoke: false);

  void cover() {
    _covered = true;
    stopForPrivacy();
  }

  void uncover() => _covered = false;

  void stopForPrivacy() {
    _privacyEpoch = Object();
    final current = _current;
    if (current != null) _retire(current, revoke: true);
  }

  void _retire(PlaybackClaim claim, {required bool revoke}) {
    if (!claim.active) return;
    claim._active = false;
    if (identical(_current, claim)) _current = null;
    _retiring[claim] = null;
    if (revoke) {
      try {
        claim._revoke();
      } catch (_) {
        // An unconfirmed retirement is not permission to start new audio.
        claim._revokeFailed = true;
        devLog(() => 'xVeil[playback]: owner retirement failed');
      }
    }
    unawaited(_drain(claim));
  }

  Future<bool> _drain(PlaybackClaim claim) {
    final pending = _retiring[claim];
    if (pending != null) return pending;
    final result = Completer<bool>();
    _retiring[claim] = result.future;
    unawaited(
      Future<bool>.sync(claim._drain).then<void>(
        (released) {
          final confirmed = released && !claim._revokeFailed;
          if (confirmed) {
            _retiring.remove(claim);
          } else {
            _retiring[claim] = null;
          }
          result.complete(confirmed);
        },
        onError: (Object _, StackTrace _) {
          _retiring[claim] = null;
          result.complete(false);
        },
      ),
    );
    return result.future;
  }

  /// Join actual native release, not a caller's observation timeout. A later
  /// claim cannot skip an earlier unresolved release by superseding a waiter.
  Future<bool> waitForAdmission(PlaybackClaim claim) async {
    if (!identical(_current, claim) || !claim.active) return false;
    final retired = _retiring.keys.toList();
    final results = await Future.wait(retired.map(_drain));
    return identical(_current, claim) &&
        claim.active &&
        results.every((released) => released) &&
        _retiring.isEmpty;
  }
}

final playbackCoordinatorProvider = Provider<PlaybackCoordinator>(
  (ref) => PlaybackCoordinator(),
);
