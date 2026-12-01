import 'dart:async';
import 'dart:typed_data';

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

  test('closing the event source does not publish a late snapshot', () async {
    final actual = <int>[];
    final subscription = counts.listen(actual.add);
    addTearDown(subscription.cancel);
    final done = subscription.asFuture<void>();
    await pumpEventQueue();
    await changes.close();
    snapshot.complete(2);
    await done.timeout(const Duration(seconds: 1));
    expect(actual, isEmpty);
  });
}
