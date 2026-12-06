import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/folder_sync.dart';
import 'package:xveil/state/folder_sync_scheduler.dart';

const _pair = FolderSyncPair(id: 'p1', localPath: '/local');

void main() {
  late List<String> ran;
  late StreamController<void> events;
  late FolderSyncScheduler scheduler;
  Completer<void>? gate;

  setUp(() {
    ran = [];
    gate = null;
    events = StreamController<void>.broadcast();
  });
  tearDown(() {
    scheduler.dispose();
    events.close();
  });

  FolderSyncScheduler build({
    Duration quiet = const Duration(milliseconds: 40),
    Duration sweep = const Duration(seconds: 30),
  }) => scheduler = FolderSyncScheduler((pair) async {
    ran.add(pair.id);
    final held = gate;
    if (held != null) await held.future;
  }, quiet, sweep);

  test('a burst of folder events becomes exactly one pass', () {
    // A save, an unpack, and our OWN downloads all arrive as a stream of
    // events. Reacting to each would have the mirror chase its own tail.
    //
    // Fake time again: twenty real 1 ms sleeps against a 40 ms window is a
    // race with the machine's load, and what is being asserted has nothing to
    // do with wall clocks.
    fakeAsync((async) {
      build().watch(_pair, events.stream);

      for (var i = 0; i < 20; i++) {
        events.add(null);
        async.elapse(const Duration(milliseconds: 1));
      }
      expect(ran, isEmpty, reason: 'the burst is still arriving');

      async.elapse(const Duration(milliseconds: 60));
      expect(ran, ['p1']);
    });
  });

  test('quiet is measured from the LAST event, not the first', () {
    // Driven with `fakeAsync` rather than real sleeps. Written with them, this
    // test failed under the full suite and passed alone: a 30 ms
    // `Future.delayed` can take longer than the 40 ms quiet period when the
    // machine is busy, the pass fires early, and the gate reddens over nothing.
    // A debounce is about ORDER, and a fake clock is how you assert order.
    fakeAsync((async) {
      build().watch(_pair, events.stream);

      events.add(null);
      async.elapse(const Duration(milliseconds: 30));
      expect(ran, isEmpty, reason: 'the folder is still busy');

      // The second event restarts the window: 30 ms after it, the first
      // event is 60 ms old and STILL must not have triggered a pass.
      events.add(null);
      async.elapse(const Duration(milliseconds: 30));
      expect(ran, isEmpty, reason: 'the window restarts from the last event');

      async.elapse(const Duration(milliseconds: 20));
      expect(ran, ['p1']);
    });
  });

  test('events during a pass cause ONE follow-up, not one per event', () async {
    build().watch(_pair, events.stream);
    gate = Completer<void>();

    events.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(ran, ['p1'], reason: 'the first pass is now in flight');

    for (var i = 0; i < 10; i++) {
      events.add(null);
    }
    gate!.complete();
    gate = null;
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(ran, ['p1', 'p1']);
  });

  test('the sweep never starts a second pass on top of a running one', () async {
    // The quiet period collapses a burst of EVENTS on its own, so it is the
    // sweep — which deliberately does not wait for quiet — that can arrive
    // mid-pass. Two passes over one folder would each read a base the other is
    // about to rewrite. Verified by breaking it: without the guard this runs
    // once per sweep tick.
    build(sweep: const Duration(milliseconds: 30)).watch(_pair, events.stream);
    gate = Completer<void>();

    // ~6 sweep ticks land while the pass is held. Exactly one pass exists.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(ran, ['p1'], reason: 'one pass in flight, sweeps piling up behind');

    gate!.complete();
    gate = null;
    // Nothing is asserted about the rate AFTER release: at a 30 ms sweep the
    // ticks are supposed to keep coming, and pinning a number here would be
    // measuring the test's own timings rather than the guard.
  });

  test('a remote change triggers a pass with nothing local happening',
      () async {
    build().watch(_pair, events.stream);

    scheduler.noteRemoteChange();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(ran, ['p1']);
  });

  test('the periodic sweep runs even when nothing at all happens', () async {
    // The signal that matters most is the one that never arrives: a watcher
    // that died, or a cloud change this device was not told about.
    build(sweep: const Duration(milliseconds: 60)).watch(_pair, events.stream);

    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(ran.length, greaterThanOrEqualTo(2));
  });

  test('a dead watcher does not stop the pair from syncing', () {
    fakeAsync((async) {
      build(sweep: const Duration(milliseconds: 60)).watch(_pair, events.stream);

      events.addError(StateError('watcher died'));
      async.elapse(const Duration(milliseconds: 200));

      expect(
        ran,
        isNotEmpty,
        reason: 'the sweep is what keeps a pair alive after its watcher fails',
      );
    });
  });

  test('reconcile does not discard queued events or overlap a pass', () {
    fakeAsync((async) {
      final s = build();
      var attachments = 0;
      Stream<void> attach(FolderSyncPair _) {
        attachments++;
        return events.stream;
      }

      s.reconcile([_pair], attach);
      gate = Completer<void>();
      async.elapse(const Duration(milliseconds: 40));
      expect(ran, ['p1']);
      events.add(null);
      async.elapse(const Duration(milliseconds: 20));
      s.reconcile([_pair], attach);
      async.elapse(const Duration(milliseconds: 40));
      expect(ran, ['p1']);
      expect(attachments, 1);
      gate!.complete();
      gate = null;
      async.elapse(const Duration(milliseconds: 60));
      expect(ran, ['p1', 'p1']);
    });
  });

  test('a missing watcher still schedules work and recovers later', () {
    fakeAsync((async) {
      final s = build(sweep: const Duration(milliseconds: 100));
      var available = false;
      var attempts = 0;
      s.reconcile([_pair], (_) {
        attempts++;
        if (!available) throw StateError('fixture watcher unavailable');
        return events.stream;
      });
      async.elapse(const Duration(milliseconds: 40));
      expect(ran, ['p1']);
      expect(attempts, 1);
      available = true;
      async.elapse(const Duration(milliseconds: 60));
      expect(attempts, 2);
      expect(ran, ['p1', 'p1']);
      events.add(null);
      async.elapse(const Duration(milliseconds: 40));
      expect(ran, ['p1', 'p1', 'p1']);
      s.reconcile([], (_) => events.stream);
      async.elapse(const Duration(milliseconds: 200));
      expect(ran, hasLength(3));
    });
  });

  test('unwatching stops everything for that pair', () {
    fakeAsync((async) {
      build(sweep: const Duration(milliseconds: 40)).watch(_pair, events.stream);
      scheduler.unwatch(_pair.id);

      events.add(null);
      // Well past both the quiet period and the sweep: after unwatch, no
      // amount of elapsed time may produce a pass.
      async.elapse(const Duration(milliseconds: 150));

      expect(ran, isEmpty);
    });
  });
}
