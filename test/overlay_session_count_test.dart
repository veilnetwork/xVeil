import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';

VeilEvent _sessions(List<int> payload) => VeilEvent(
  kind: VeilEventKind.sessionsChanged,
  rawKind: VeilEventKind.sessionsChanged.wireByte,
  payload: Uint8List.fromList(payload),
);

void main() {
  late Completer<int> snapshot;
  late StreamController<VeilEvent> changes;
  late Stream<int> counts;

  setUp(() {
    changes = StreamController<VeilEvent>.broadcast();
    snapshot = Completer<int>();
    counts = observeOverlaySessionCount(
      changes: () => changes.stream,
      snapshot: () => snapshot.future,
    );
  });

  tearDown(() async {
    if (!snapshot.isCompleted) snapshot.complete(2);
    await changes.close();
  });

  test(
    'IPC termination invalidates an old peer count without inventing an outage',
    () async {
      final actual = <int>[];
      final errors = <Object>[];
      final done = Completer<void>();
      final subscription = counts.listen(
        actual.add,
        onError: errors.add,
        onDone: done.complete,
      );
      addTearDown(subscription.cancel);
      changes.add(_sessions([0, 3]));
      await pumpEventQueue();
      final data = ByteData(26)
        ..setUint8(0, 1)
        ..setUint8(1, 1);
      changes.add(
        VeilEvent(
          kind: VeilEventKind.sdkReceiveStatus,
          rawKind: 14,
          payload: data.buffer.asUint8List(),
        ),
      );
      snapshot.complete(5);
      await changes.close();
      await done.future;
      expect(actual, [3]);
      expect(errors, hasLength(1));
      expect(errors.single.toString(), contains('local IPC connection closed'));
    },
  );

  test('lag notice refreshes a stale count and invalidates an earlier read', () async {
    final events = StreamController<VeilEvent>.broadcast();
    final older = Completer<int>();
    var reads = 0;
    final observed = <int>[];
    final sub = observeOverlaySessionCount(
      changes: () => events.stream,
      snapshot: () => ++reads == 1 ? older.future : Future.value(2),
    ).listen(observed.add, onError: (Object _) {});
    try {
      events.add(_sessions([0, 4]));
      await pumpEventQueue();
      events.add(VeilEvent(kind: VeilEventKind.eventsLagged, rawKind: 8, payload: Uint8List(0)));
      await pumpEventQueue();
      older.complete(9);
      await pumpEventQueue();
      expect(observed, [4, 2]);
      expect(reads, 2);
    } finally {
      await sub.cancel();
      await events.close();
    }
  });

  test('an outage and recovery are observed during the first read', () async {
    final actual = <int>[];
    final subscription = counts.listen(actual.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    changes
      ..add(_sessions([0, 0]))
      ..add(_sessions([0, 1]));
    await pumpEventQueue();
    // The read captured an old state, before the two changes above.
    snapshot.complete(2);
    await pumpEventQueue();
    expect(actual, [0, 1]);
  });

  test(
    'a malformed event cannot invent an outage or suppress the snapshot',
    () async {
      final actual = <int>[];
      final subscription = counts.listen(actual.add);
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      changes.add(_sessions([]));
      snapshot.complete(2);
      await pumpEventQueue();
      changes
        ..add(_sessions([0]))
        ..add(_sessions([0, 3]));
      await pumpEventQueue();
      expect(actual, [2, 3]);
    },
  );

  test('a failed snapshot leaves later events available', () async {
    final actual = <int>[];
    final subscription = counts.listen(actual.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    snapshot.completeError(StateError('node reconnected while reading peers'));
    await pumpEventQueue();
    changes.add(_sessions([0, 1]));
    await pumpEventQueue();
    expect(actual, [1]);
  });

  test('a failed event subscription takes a new snapshot when it recovers', () {
    fakeAsync((clock) {
      final events = StreamController<VeilEvent>.broadcast();
      var attempts = 0;
      var reads = 0;
      var nativeCount = 0;
      final actual = <int>[];
      final errors = <Object>[];
      final sub = observeOverlaySessionCount(
        changes: () {
          if (++attempts < 3) throw StateError('event handler unavailable');
          return events.stream;
        },
        snapshot: () async {
          reads++;
          return nativeCount;
        },
      ).listen(actual.add, onError: (Object error) => errors.add(error));

      clock.flushMicrotasks();
      expect(actual, [0]);
      nativeCount = 1;
      clock.elapse(const Duration(seconds: 1));
      expect(attempts, 2);
      expect(actual, [0, 1]);
      nativeCount = 2;
      clock.elapse(const Duration(seconds: 2));
      expect(attempts, 3);
      expect(actual, [0, 1, 2]);
      events.add(_sessions([0, 3]));
      clock.flushMicrotasks();
      expect(actual, [0, 1, 2, 3]);
      expect(errors, isEmpty);
      clock.elapse(const Duration(minutes: 1));
      expect(reads, 3);

      unawaited(sub.cancel());
      unawaited(events.close());
      clock.flushMicrotasks();
    });
  });

  test('attaching the watcher invalidates a stalled fallback snapshot', () {
    fakeAsync((clock) {
      final events = StreamController<VeilEvent>.broadcast();
      final initial = Completer<int>();
      final reattached = Completer<int>();
      final counts = <int>[];
      var attempts = 0;
      var reads = 0;
      final sub = observeOverlaySessionCount(
        changes: () {
          if (++attempts == 1) throw StateError('event handler unavailable');
          return events.stream;
        },
        snapshot: () => ++reads == 1 ? initial.future : reattached.future,
      ).listen(counts.add, onError: (Object _) {});

      clock.elapse(const Duration(seconds: 1));
      expect(reads, 2);
      events.add(_sessions([0, 1]));
      reattached.complete(0);
      initial.complete(5);
      clock.flushMicrotasks();
      expect(counts, [1]);

      unawaited(sub.cancel());
      unawaited(events.close());
      clock.flushMicrotasks();
    });
  });

  test('cancel stops pending registration and snapshot retries', () {
    fakeAsync((clock) {
      var attempts = 0;
      var reads = 0;
      final subscription = observeOverlaySessionCount(
        changes: () {
          attempts++;
          throw StateError('event handler unavailable');
        },
        snapshot: () async {
          reads++;
          throw StateError('peer count unavailable');
        },
      ).listen((_) => fail('no count was obtained'));

      clock.flushMicrotasks();
      expect((attempts, reads), (1, 1));
      unawaited(subscription.cancel());
      clock.elapse(const Duration(minutes: 1));
      expect((attempts, reads), (1, 1));
      expect(clock.nonPeriodicTimerCount, 0);
    });
  });

  test('a failed snapshot recovers even when the session count stays stable', () {
    fakeAsync((clock) {
      var attempts = 0;
      final actual = <int>[];
      final subscription = observeOverlaySessionCount(
        changes: () => changes.stream,
        snapshot: () async {
          if (++attempts == 1) throw StateError('peers temporarily unavailable');
          return 3;
        },
      ).listen(actual.add);

      clock.flushMicrotasks();
      expect(attempts, 1);
      expect(actual, isEmpty);
      clock.elapse(const Duration(seconds: 1));
      expect(attempts, 2);
      expect(actual, [3]);
      clock.elapse(const Duration(minutes: 1));
      expect(attempts, 2);
      unawaited(subscription.cancel());
      clock.flushMicrotasks();
    });
  });

  test('a session event cancels the scheduled snapshot retry', () {
    fakeAsync((clock) {
      final actual = <int>[];
      var attempts = 0;
      final subscription = observeOverlaySessionCount(
        changes: () => changes.stream,
        snapshot: () async {
          attempts++;
          throw StateError('peers temporarily unavailable');
        },
      ).listen(actual.add);

      clock.flushMicrotasks();
      changes.add(_sessions([0, 2]));
      clock.flushMicrotasks();
      clock.elapse(const Duration(minutes: 1));
      expect(actual, [2]);
      expect(attempts, 1);
      unawaited(subscription.cancel());
      clock.flushMicrotasks();
    });
  });

  test('cancel does not wait for a stalled snapshot', () async {
    final actual = <int>[];
    final subscription = counts.listen(actual.add);
    try {
      await pumpEventQueue();
      await subscription.cancel().timeout(const Duration(seconds: 1));
      expect(changes.hasListener, isFalse);
      snapshot.completeError(StateError('late native failure'));
      await pumpEventQueue();
      expect(actual, isEmpty);
    } finally {
      if (!snapshot.isCompleted) snapshot.complete(2);
      await subscription.cancel();
    }
  });

  test(
    'closing the event source reports failure and rejects a late snapshot',
    () async {
      final actual = <int>[];
      final errors = <Object>[];
      final done = Completer<void>();
      final subscription = counts.listen(
        actual.add,
        onError: errors.add,
        onDone: done.complete,
      );
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      await changes.close();
      snapshot.complete(2);
      await done.future.timeout(const Duration(seconds: 1));
      expect(actual, isEmpty);
      expect(errors, hasLength(1));
      expect(
        errors.single.toString(),
        contains('local IPC connection closed'),
      );
    },
  );

  test('expected retirement does not report a local IPC failure', () async {
    final retirement = StreamController<void>.broadcast();
    final errors = <Object>[];
    final done = Completer<void>();
    final subscription = observeOverlaySessionCount(
      changes: () => changes.stream,
      snapshot: () => snapshot.future,
      retirement: retirement.stream,
    ).listen((_) {}, onError: errors.add, onDone: done.complete);
    addTearDown(subscription.cancel);
    await retirement.close();
    await done.future;
    snapshot.complete(2);
    expect(errors, isEmpty);
  });
}
