import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/network_reconnect.dart';

class _Connectivity implements Connectivity {
  final events = StreamController<List<ConnectivityResult>>.broadcast(
    sync: true,
  );
  Future<List<ConnectivityResult>> Function() read = () async => [
    ConnectivityResult.wifi,
  ];
  @override
  Future<List<ConnectivityResult>> checkConnectivity() => read();
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => events.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = 'xveil/default_network';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Connectivity connectivity;
  late NetworkObservationSource source;
  late Future<Object?> Function() current;
  late List<String> streamCalls;

  Future<void> flush() => Future<void>.delayed(Duration.zero);
  Future<void> event(String kind, int revision, {bool? metered}) async {
    await messenger.handlePlatformMessage(
      '$channel/events',
      const StandardMethodCodec().encodeSuccessEnvelope({
        'kind': kind,
        'revision': revision,
        'metered': ?metered,
      }),
      (_) {},
    );
    await flush();
  }

  Future<void> failNativeStream() => messenger.handlePlatformMessage(
    '$channel/events',
    const StandardMethodCodec().encodeErrorEnvelope(
      code: 'network_observation',
    ),
    (_) {},
  );

  setUp(() {
    connectivity = _Connectivity();
    current = () async => {'kind': 'wifi', 'revision': 1};
    streamCalls = [];
    messenger.setMockMethodCallHandler(
      const MethodChannel(channel),
      (_) => current(),
    );
    messenger.setMockMethodCallHandler(const MethodChannel('$channel/events'), (
      call,
    ) async {
      streamCalls.add(call.method);
      return null;
    });
    source = NetworkObservationSource(connectivity, isAndroid: true);
  });
  tearDown(() async {
    await source.dispose();
    await connectivity.events.close();
    messenger.setMockMethodCallHandler(const MethodChannel(channel), null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('$channel/events'),
      null,
    );
  });

  test('Linux cancellation retires a parked connect and its deadline', () {
    fakeAsync((clock) {
      final connected = Completer<void>();
      var closes = 0;
      final subscription = watchLinuxDefaultConnection(
        connect: () => connected.future,
        changes: () => const Stream.empty(),
        read: () async => [ConnectivityResult.wifi],
        close: () async => closes++,
      ).listen((_) => fail('retired observer published a snapshot'));
      clock.flushMicrotasks();
      expect(clock.nonPeriodicTimerCount, 1);
      unawaited(subscription.cancel());
      clock.flushMicrotasks();
      expect(clock.nonPeriodicTimerCount, 0);
      expect(closes, 1);
      connected.complete();
      clock.flushMicrotasks();
      expect(closes, 2, reason: 'close the late native connection too');
    });
  });

  test(
    'Linux cancellation retires a pending snapshot without publishing it',
    () {
      fakeAsync((clock) {
        final changes = StreamController<List<String>>();
        final snapshot = Completer<List<ConnectivityResult>>();
        var closes = 0;
        final subscription = watchLinuxDefaultConnection(
          connect: () async {},
          changes: () => changes.stream,
          read: () => snapshot.future,
          close: () async => closes++,
        ).listen((_) => fail('retired observer published a snapshot'));
        clock.flushMicrotasks();
        changes.add(['PrimaryConnection']);
        clock.flushMicrotasks();
        expect(clock.nonPeriodicTimerCount, 1);
        unawaited(subscription.cancel());
        clock.flushMicrotasks();
        expect(clock.nonPeriodicTimerCount, 0);
        snapshot.complete([ConnectivityResult.wifi]);
        clock.flushMicrotasks();
        expect(closes, 1);
        unawaited(changes.close());
      });
    },
  );

  test('a lost fallback subscription attaches to its replacement', () async {
    final streams = _RestartableConnectivity();
    final fallback = NetworkObservationSource(streams, isAndroid: false);
    final observations = <NetworkAttachment>[];
    final subscription = fallback.changes.listen((value) {
      observations.add(value.attachment);
    });
    try {
      streams.first.add([ConnectivityResult.wifi]);
      await flush();
      streams.streamsExposed = 1;
      await streams.first.close();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(streams.second.hasListener, isTrue);
      streams.second.add([ConnectivityResult.ethernet]);
      expect(observations.last, NetworkAttachment.ethernet);
    } finally {
      await subscription.cancel();
      await fallback.dispose();
      await streams.second.close();
    }
  });

  test('a parked fallback snapshot expires and permits another snapshot', () {
    fakeAsync((clock) {
      final streams = _RestartableConnectivity();
      final fallback = NetworkObservationSource(streams, isAndroid: false);
      final gate = Completer<List<ConnectivityResult>>();
      streams.read = () => gate.future;
      Object? failure;
      NetworkObservation? recovered;
      unawaited(fallback.current().then<void>((_) {}, onError: (Object error) {
        failure = error;
      }));
      clock.elapse(const Duration(seconds: 4));
      expect(failure, isA<TimeoutException>());
      streams.read = () async => [ConnectivityResult.ethernet];
      unawaited(fallback.current().then((value) => recovered = value));
      clock.flushMicrotasks();
      expect(recovered?.attachment, NetworkAttachment.ethernet);
      expect(streams.readCalls, 2);
      gate.complete([ConnectivityResult.wifi]);
      unawaited(fallback.dispose());
      unawaited(streams.first.close());
      unawaited(streams.second.close());
      clock.flushMicrotasks();
    });
  });

  test(
    'replacement during IPC retains newest revision without overlapping notifications',
    () async {
      final gate = Completer<void>();
      final attempts = <int>[];
      var inFlight = 0;
      final observer = NetworkReconnect.observations(
        current: source.current,
        changes: source.changes,
        notify: (_, revision) async {
          expect(++inFlight, 1);
          attempts.add(revision);
          if (attempts.length == 1) await gate.future;
          inFlight--;
        },
      );
      await observer.start();
      await event('wifi', 2);
      await event('wifi', 3);
      await event('wifi', 3);
      expect(attempts, [1]);
      gate.complete();
      await flush();
      expect(attempts, [1, 3]);
      await observer.dispose();
    },
  );

  test(
    'late native snapshot cannot overwrite a newer default network',
    () async {
      final query = Completer<Object?>();
      current = () => query.future;
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect.observations(
        current: source.current,
        changes: source.changes,
        notify: (attachment, _) async => observed.add(attachment),
      );
      final starting = observer.start();
      await flush();
      await event('cellular', 2);
      query.complete({'kind': 'wifi', 'revision': 1});
      await starting;
      expect(observed, [NetworkAttachment.cellular]);
      await observer.dispose();
    },
  );

  test(
    'metering changes on the same default network do not reconnect it',
    () async {
      final received = <bool?>[];
      final notified = <NetworkAttachment>[];
      final subscription = source.changes.listen(
        (observation) => received.add(observation.metered),
      );
      final observer = NetworkReconnect.observations(
        current: source.current,
        changes: source.changes,
        notify: (attachment, _) async => notified.add(attachment),
      );
      try {
        await observer.start();
        await event('wifi', 1, metered: true);
        await event('wifi', 1, metered: false);
        await event('cellular', 2, metered: false);
        expect(received, [true, false, false]);
        expect(notified, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      } finally {
        await subscription.cancel();
        await observer.dispose();
      }
    },
  );

  test(
    'native observation is authoritative over duplicate legacy type events',
    () async {
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect.observations(
        current: source.current,
        changes: source.changes,
        notify: (attachment, _) async => observed.add(attachment),
      );
      await observer.start();
      connectivity.events.add([ConnectivityResult.mobile]);
      await flush();
      expect(observed, [NetworkAttachment.wifi]);
      await event('cellular', 2);
      await event('cellular', 2);
      expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      await observer.dispose();
    },
  );

  test(
    'native refusal retains legacy observation and bounded retry semantics',
    () async {
      current = () async =>
          throw PlatformException(code: 'network_observation');
      var reads = 0;
      connectivity.read = () async {
        reads++;
        return [ConnectivityResult.wifi];
      };
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect.observations(
        current: source.current,
        changes: source.changes,
        notify: (attachment, _) async => observed.add(attachment),
      );
      await observer.start();
      await flush();
      expect(reads, 1);
      connectivity.events.add([ConnectivityResult.mobile]);
      await flush();
      expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(streamCalls, contains('cancel'));
      await observer.dispose();
    },
  );

  test(
    'dispose cancels the native subscription and discards queued events',
    () async {
      final received = <NetworkObservation>[];
      final subscription = source.changes.listen(received.add);
      await flush();
      await event('wifi', 1);
      await source.dispose();
      await event('cellular', 2);
      expect(received, hasLength(1));
      expect(streamCalls, ['listen', 'cancel']);
      await subscription.cancel();
    },
  );

  test('late fallback seed cannot regress a newer legacy event', () async {
    final received = <NetworkAttachment>[];
    final subscription = source.changes.listen(
      (value) => received.add(value.attachment),
    );
    await source.current();
    final query = Completer<List<ConnectivityResult>>();
    connectivity.read = () => query.future;
    await failNativeStream();
    await flush();
    connectivity.events.add([ConnectivityResult.mobile]);
    query.complete([ConnectivityResult.wifi]);
    await flush();
    expect(received, [NetworkAttachment.cellular]);
    await subscription.cancel();
  });

  test(
    'fallback retries a failed snapshot without a new network event',
    () async {
      await source.dispose();
      fakeAsync((clock) {
        final fallback = NetworkObservationSource(
          connectivity,
          isAndroid: true,
        );
        final notified = <NetworkAttachment>[];
        final reads = <int>[];
        final observer = NetworkReconnect.observations(
          current: fallback.current,
          changes: fallback.changes,
          notify: (attachment, _) async => notified.add(attachment),
        );
        unawaited(observer.start());
        clock.flushMicrotasks();
        expect(notified, [NetworkAttachment.wifi]);

        connectivity.read = () async {
          reads.add(clock.elapsed.inSeconds);
          if (reads.length < 3) throw StateError('connectivity unavailable');
          return [ConnectivityResult.mobile];
        };
        unawaited(failNativeStream());
        clock.flushMicrotasks();
        expect(reads, [0]);
        clock.elapse(const Duration(minutes: 1));
        expect(reads, [0, 1, 3]);
        expect(notified, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
        unawaited(observer.dispose());
        unawaited(fallback.dispose());
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);
      });
    },
  );

  test('legacy events and disposal cancel pending fallback reads', () async {
    await source.dispose();
    fakeAsync((clock) {
      for (final receiveEvent in [true, false]) {
        final fallback = NetworkObservationSource(
          connectivity,
          isAndroid: true,
        );
        final observed = <NetworkAttachment>[];
        final subscription = fallback.changes.listen(
          (value) => observed.add(value.attachment),
        );
        var reads = 0;
        connectivity.read = () async {
          reads++;
          throw StateError('connectivity unavailable');
        };
        unawaited(failNativeStream());
        clock.flushMicrotasks();
        expect(reads, 1);
        expect(clock.pendingTimers, hasLength(1));
        if (receiveEvent) {
          connectivity.events.add([ConnectivityResult.mobile]);
        } else {
          unawaited(fallback.dispose());
        }
        clock.flushMicrotasks();
        clock.elapse(const Duration(minutes: 1));
        expect(reads, 1);
        expect(observed, [if (receiveEvent) NetworkAttachment.cellular]);
        expect(clock.pendingTimers, isEmpty);
        unawaited(subscription.cancel());
        unawaited(fallback.dispose());
        clock.flushMicrotasks();
      }
    });
  });

  test('the wire validates the category, revision and metering flag', () {
    for (final bad in [
      null,
      {},
      {'kind': 'wifi'},
      {'kind': 'wifi', 'revision': -1},
      {'kind': 'secret-canary', 'revision': 1},
      {'kind': 'wifi', 'revision': 'secret-canary'},
      {'kind': 'wifi', 'revision': 1, 'metered': 'true'},
      {'kind': 'wifi', 'revision': 1, 'validated': 1},
    ]) {
      expect(() => NetworkObservation.decode(bad), throwsFormatException);
    }
    final value = NetworkObservation.decode({'kind': 'wifi', 'revision': 2});
    expect(value.attachment, NetworkAttachment.wifi);
    expect(value.revision, 2);
    expect(value.metered, isNull);
    expect(value.validated, isNull);
    for (final signal in [true, false]) {
      expect(
        NetworkObservation.decode({
          'kind': 'wifi',
          'revision': 2,
          'validated': signal,
        }).validated,
        signal,
      );
    }
  });
}

class _RestartableConnectivity implements Connectivity {
  final first = StreamController<List<ConnectivityResult>>.broadcast(sync: true);
  final second = StreamController<List<ConnectivityResult>>.broadcast(sync: true);
  int streamsExposed = 0;
  int readCalls = 0;
  Future<List<ConnectivityResult>> Function() read = () async => [ConnectivityResult.wifi];
  @override
  Future<List<ConnectivityResult>> checkConnectivity() {
    readCalls++;
    return read();
  }
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
    streamsExposed == 0 ? first.stream : second.stream;
}
