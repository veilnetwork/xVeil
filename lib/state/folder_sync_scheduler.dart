import 'dart:async';

import '../domain/folder_sync.dart';

/// Decides WHEN a pair syncs, given things that happen to it.
///
/// Three things can mean "there may be work": the folder changed, the cloud
/// index changed, or enough time passed that neither signal can be trusted to
/// have arrived. All three funnel through one quiet period, for a reason that
/// is easy to miss: a pass WRITES files, so its own writes come straight back
/// as folder events. Reacting to each of them would have the mirror chase its
/// own tail. Waiting for the folder to fall silent turns a burst — a save, an
/// unpack, our own downloads — into exactly one pass.
class FolderSyncScheduler {
  /// Positional because Dart forbids a private NAMED parameter and these
  /// fields are internal: (run, quiet period, sweep interval).
  FolderSyncScheduler(this._run, this._quietPeriod, this._sweepInterval);

  final Future<void> Function(FolderSyncPair pair) _run;
  final Duration _quietPeriod;
  final Duration _sweepInterval;

  final Map<String, _PairSchedule> _pairs = {};
  Timer? _sweep;

  /// Direct registration, also useful for callers with an existing stream.
  void watch(FolderSyncPair pair, Stream<void> localEvents) =>
      _watch(pair, () => localEvents);

  /// Reconcile the configured pairs without resetting a quiet timer or an
  /// in-flight pass just because the controller refreshed its UI snapshot.
  /// Even a missing directory or an unavailable OS watcher gets a sweep.
  void reconcile(
    Iterable<FolderSyncPair> pairs,
    Stream<void> Function(FolderSyncPair) localEvents,
  ) {
    final desired = {for (final pair in pairs) pair.id: pair};
    for (final id in _pairs.keys.toList()) {
      if (!desired.containsKey(id)) unwatch(id);
    }
    for (final pair in desired.values) {
      _watch(pair, () => localEvents(pair), initialPass: true);
    }
  }

  void _watch(
    FolderSyncPair pair,
    Stream<void> Function() events, {
    bool initialPass = false,
  }) {
    final existing = _pairs[pair.id];
    if (existing != null) {
      final previous = existing.pair;
      final pathChanged = previous.localPath != pair.localPath;
      final changed =
          pathChanged ||
          previous.cloudFolderId != pair.cloudFolderId ||
          previous.deletePropagates != pair.deletePropagates ||
          previous.rootIdentity != pair.rootIdentity ||
          previous.rootApproval != pair.rootApproval;
      existing.pair = pair;
      existing.events = events;
      if (pathChanged) existing.detach();
      _attach(existing);
      if (changed) _touch(pair.id);
      return;
    }
    final schedule = _PairSchedule(pair, events);
    _pairs[pair.id] = schedule;
    _sweep ??= Timer.periodic(_sweepInterval, (_) => _sweepAll());
    _attach(schedule);
    if (initialPass) _touch(pair.id);
  }

  void _attach(_PairSchedule schedule) {
    if (schedule.subscription != null) return;
    final generation = ++schedule.watchGeneration;
    bool current() =>
        identical(_pairs[schedule.pair.id], schedule) &&
        generation == schedule.watchGeneration;
    void unavailable() {
      if (current()) schedule.detach();
    }

    try {
      final subscription = schedule.events().listen(
        (_) {
          if (current()) _touch(schedule.pair.id);
        },
        onError: (Object _, StackTrace _) => unavailable(),
        onDone: unavailable,
      );
      if (current()) {
        schedule.subscription = subscription;
      } else {
        _PairSchedule.cancel(subscription);
      }
    } catch (_) {
      // Watcher creation itself can fail. Keep the schedule and try again
      // on the next sweep instead of dropping this pair entirely.
      unavailable();
    }
  }

  /// A manual pass was still running when automatic work became due.
  void retryPair(String id) => _touch(id);

  void unwatch(String pairId) {
    final schedule = _pairs.remove(pairId);
    schedule?.dispose();
    if (_pairs.isEmpty) {
      _sweep?.cancel();
      _sweep = null;
    }
  }

  /// The cloud index moved. Nothing local happened, so this is the signal for
  /// another device's edit.
  void noteRemoteChange() {
    for (final id in _pairs.keys.toList()) {
      _touch(id);
    }
  }

  void _touch(String pairId) {
    final schedule = _pairs[pairId];
    if (schedule == null) return;
    schedule.quiet?.cancel();
    schedule.quiet = Timer(_quietPeriod, () => unawaited(_fire(schedule)));
  }

  void _sweepAll() {
    for (final schedule in _pairs.values.toList()) {
      _attach(schedule);
      // The sweep does not wait for quiet: nothing has happened, which is
      // exactly why it is running.
      unawaited(_fire(schedule));
    }
  }

  Future<void> _fire(_PairSchedule schedule) async {
    if (!identical(_pairs[schedule.pair.id], schedule)) return;
    schedule.quiet?.cancel();
    schedule.quiet = null;
    if (schedule.running) {
      // Something arrived while a pass was in flight. Remember it rather than
      // queue a second pass: the pass in flight may already be acting on a
      // stale picture, and one follow-up settles that whatever the burst size.
      schedule.again = true;
      return;
    }
    schedule.running = true;
    try {
      await _run(schedule.pair);
    } catch (_) {
      // A failed pass is reported by the pass itself; the schedule's job is
      // only to keep the next one coming.
    } finally {
      schedule.running = false;
      if (schedule.again && identical(_pairs[schedule.pair.id], schedule)) {
        schedule.again = false;
        _touch(schedule.pair.id);
      }
    }
  }

  void dispose() {
    for (final id in _pairs.keys.toList()) {
      unwatch(id);
    }
    _sweep?.cancel();
    _sweep = null;
  }
}

class _PairSchedule {
  _PairSchedule(this.pair, this.events);

  FolderSyncPair pair;
  Stream<void> Function() events;
  int watchGeneration = 0;
  StreamSubscription<void>? subscription;
  Timer? quiet;
  // No `pending` flag. There was one, set on every touch and cleared on every
  // fire, and nothing ever read it: whether a pass is owed is decided by the
  // quiet timer, and whether another is owed AFTER the one in flight is
  // `again`. A field that only ever records is a second answer to a question
  // this class already answers, waiting to disagree with the first
  // (report24, dead-code table).
  bool running = false;
  bool again = false;

  static void cancel(StreamSubscription<void>? subscription) {
    if (subscription == null) return;
    unawaited(
      Future<void>.sync(
        subscription.cancel,
      ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  void detach() {
    watchGeneration++;
    final previous = subscription;
    subscription = null;
    cancel(previous);
  }

  void dispose() {
    quiet?.cancel();
    detach();
  }
}
