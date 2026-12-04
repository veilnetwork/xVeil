import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/data/transport/veil_mailbox_network.dart';
import 'package:xveil/state/mailbox_orchestrator.dart';
import 'package:xveil/state/mailbox_service.dart';

Uint8List id(int i) => Uint8List.fromList(List.filled(32, i));
final a = NodeId(id(11));
final b = NodeId(id(12));
final me = NodeId(id(21));

Uint8List response(List<(int, List<int>)> entries) {
  final count = Uint8List(2)..buffer.asByteData().setUint16(0, entries.length);
  final out = BytesBuilder()..add(count);
  for (final (number, payload) in entries) {
    final header = Uint8List(76);
    header.setRange(0, 32, id(41));
    header.setRange(32, 64, id(number));
    header.buffer.asByteData().setUint32(72, payload.length);
    out
      ..add(header)
      ..add(payload);
  }
  return out.toBytes();
}

Uint8List slice(Uint8List cid, List<int> payload) {
  final header = Uint8List(44)..setRange(0, 32, cid);
  header.buffer.asByteData()
    ..setUint32(36, payload.length)
    ..setUint32(40, payload.length);
  return Uint8List.fromList([...header, ...payload]);
}

class FakeClient implements veil.VeilClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeApp implements veil.AppHandle {
  final incoming = StreamController<veil.IncomingMessage>.broadcast(sync: true);
  late FutureOr<void> Function(int relay, int endpoint, Uint8List request)
  onSend;

  @override
  Uint8List get appId => id(99);

  @override
  Stream<veil.IncomingMessage> messages() => incoming.stream;

  void reply(int source, Uint8List bytes) => incoming.add(
    veil.IncomingMessage(
      srcNodeId: id(source),
      srcAppId: id(90),
      data: bytes,
      provenance: veil.SenderProvenance.signed,
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #sendAnonymousAuthenticatedWithReply ||
        invocation.memberName == #sendAnonymousAuthenticatedDirectWithReply ||
        invocation.memberName == #sendAnonymousAuthenticated) {
      final args = invocation.namedArguments;
      return Future<void>.sync(
        () => onSend(
          (args[#dstNodeId] as Uint8List).first,
          args[#dstEndpointId] as int,
          args[#data] as Uint8List,
        ),
      );
    }
    return super.noSuchMethod(invocation);
  }
}

VeilNetworkMailboxRelay makeRelay(
  FakeApp app, {
  Duration fetchTimeout = const Duration(seconds: 1),
}) => VeilNetworkMailboxRelay(
  client: FakeClient(),
  fetchApp: app,
  srcApp: app,
  replyEndpointId: 7,
  fetchTimeout: fetchTimeout,
);

class _ServiceClient extends FakeClient {
  final events_ = StreamController<veil.VeilEvent>.broadcast();

  @override
  Stream<veil.VeilEvent> events() => events_.stream;

  @override
  Future<({Uint8List key, int validUntilUnix})?> lookupRelayX25519(
    Uint8List nodeId,
  ) async => (key: Uint8List(32), validUntilUnix: 0);

  @override
  Future<void> registerRendezvousPublisher({
    required Uint8List rendezvousNodeId,
    required Uint8List authCookie,
    required int validityWindowSecs,
    int relayKemAlgo = 0,
    Uint8List? relayKemPk,
    int relayKemValidUntilUnix = 0,
  }) async {}
}

void main() {
  test('the next poll accepts a reply to an in-flight FETCH', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app, fetchTimeout: const Duration(seconds: 2));
    final release = Completer<void>();
    var slowRequests = 0;
    var fastRequests = 0;
    final slowSent = Completer<void>();
    app.onSend = (origin, endpoint, _) async {
      expect(endpoint, kMailboxFetchEndpointId);
      if (origin == 11) {
        fastRequests++;
        app.reply(
          origin,
          response(
            fastRequests == 1
                ? [
                    (30, [7]),
                  ]
                : [],
          ),
        );
        return;
      }
      slowRequests++;
      if (slowRequests == 1) {
        await release.future;
        app.reply(
          origin,
          response([
            (31, [8]),
          ]),
        );
        slowSent.complete();
      } else {
        app.reply(
          origin,
          response([
            (31, [8]),
          ]),
        );
      }
    };
    Future<List<StoredMailboxBlob>> poll() =>
        relay.fetch(me: me, authCookie: Uint8List(0), knownRelays: [a, b]);
    try {
      expect((await poll()).single.blob, [7]);
      final next = poll();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(slowRequests, 1);
      release.complete();
      expect((await next).single.blob, [8]);
    } finally {
      if (!release.isCompleted) release.complete();
      await slowSent.future.timeout(const Duration(seconds: 2));
    }
    expect((await poll()).single.blob, [8]);
    expect(slowRequests, 2);
  });

  for (final sameRelay in [false, true]) {
    test(
      'a targeted wake interrupts mailbox slice collection (sameRelay=$sameRelay)',
      () async {
        final client = _ServiceClient();
        final urgentlyNotified = sameRelay ? b : a;
        final urgentOrigin = urgentlyNotified.bytes.first;
        final app = FakeApp();
        final crypto = LoopbackMailboxCrypto(senderForOpen: b);
        final urgent = await crypto.seal(
          recipient: me,
          appId: id(39),
          endpointId: 7,
          data: Uint8List.fromList([42]),
        );
        final held = List.generate(2, (_) => Completer<void>());
        final requested = List.generate(3, (_) => Completer<void>());
        final delivered = <int>[];
        final deliveredUrgent = Completer<void>();
        final allFetches = <int>[];
        var sliceRequests = 0;
        var haveUrgent = false;
        var urgentAcked = false;
        app.onSend = (origin, endpoint, request) async {
          switch (endpoint) {
            case kMailboxFetchEndpointId:
              allFetches.add(origin);
              app.reply(
                origin,
                response(
                  origin == 12 && sliceRequests == 0
                      ? [(30, [])]
                      : origin == urgentOrigin && haveUrgent && !urgentAcked
                      ? [(31, urgent)]
                      : [],
                ),
              );
            case kMailboxSliceEndpointId:
              final round = sliceRequests++;
              if (round >= requested.length) return;
              final offset = request.buffer
                  .asByteData(request.offsetInBytes)
                  .getUint32(32);
              requested[round].complete();
              if (round < held.length) await held[round].future;
              final payload = slice(id(30), [round]);
              payload.buffer.asByteData()
                ..setUint32(32, offset)
                ..setUint32(36, 3);
              app.reply(origin, payload);
            case kMailboxAckEndpointId:
              if (request.first == 31) urgentAcked = true;
          }
        };
        final service = MailboxService(
          client: client,
          me: me,
          orchestrator: MailboxOrchestrator(crypto, makeRelay(app)),
          drainInterval: const Duration(minutes: 5),
          deliver: (msg) async {
            delivered.add(msg.payload.single);
            deliveredUrgent.complete();
          },
        )..hotDrainInterval = const Duration(minutes: 5);
        try {
          await service.start(relays: [a, b]);
          await requested[0].future.timeout(const Duration(seconds: 3));
          final baseline = allFetches.length;
          haveUrgent = true;
          service.onDepositWake(relay: urgentlyNotified);
          await deliveredUrgent.future.timeout(const Duration(seconds: 1));
          expect(held.first.isCompleted, isFalse);
          expect(delivered, [42]);
          expect(allFetches.skip(baseline), contains(urgentOrigin));
        } finally {
          for (final gate in held) {
            if (!gate.isCompleted) gate.complete();
          }
          await service.dispose();
          await app.incoming.close();
          await client.events_.close();
        }
      },
    );
  }

  test(
    'targeted wake starts while an ACK from the previous drain is held',
    () async {
      final client = _ServiceClient();
      final app = FakeApp();
      final crypto = LoopbackMailboxCrypto(senderForOpen: b);
      Future<Uint8List> seal(int value) => crypto.seal(
        recipient: me,
        appId: id(39),
        endpointId: 7,
        data: Uint8List.fromList([value]),
      );
      final first = await seal(1), second = await seal(2);
      final ackEntered = Completer<void>(), releaseAck = Completer<void>();
      final emptyPolled = Completer<void>(),
          secondDelivered = Completer<void>();
      var haveFirst = false,
          gaveFirst = false,
          haveSecond = false,
          gaveSecond = false;
      app.onSend = (origin, endpoint, request) async {
        switch (endpoint) {
          case kMailboxFetchEndpointId:
            if (origin == 11 && haveFirst && !gaveFirst) {
              gaveFirst = true;
              app.reply(origin, response([(30, first)]));
            } else if (origin == 12 && haveSecond && !gaveSecond) {
              gaveSecond = true;
              app.reply(origin, response([(31, second)]));
            } else {
              if (origin == 11 && gaveFirst && !emptyPolled.isCompleted) {
                emptyPolled.complete();
              }
              app.reply(origin, response([]));
            }
          case kMailboxAckEndpointId:
            if (origin == 11 && request.first == 30) {
              if (!ackEntered.isCompleted) ackEntered.complete();
              await releaseAck.future;
            }
        }
      };
      final service = MailboxService(
        client: client,
        me: me,
        orchestrator: MailboxOrchestrator(
          crypto,
          makeRelay(app, fetchTimeout: const Duration(seconds: 4)),
        ),
        drainInterval: const Duration(minutes: 5),
        deliver: (msg) async {
          if (msg.payload.single == 2 && !secondDelivered.isCompleted) {
            secondDelivered.complete();
          }
        },
      )..hotDrainInterval = const Duration(minutes: 5);
      try {
        await service.start(relays: [a, b]);
        haveFirst = true;
        service.onDepositWake(relay: a);
        await ackEntered.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () => fail("first ACK was never sent"),
        );
        await emptyPolled.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () => fail("first drain never polled empty"),
        );
        await pumpEventQueue();
        haveSecond = true;
        service.onDepositWake(relay: b);
        await secondDelivered.future.timeout(const Duration(seconds: 2));
        expect(gaveSecond, isTrue);
        expect(releaseAck.isCompleted, isFalse);
      } finally {
        releaseAck.complete();
        await service.dispose();
        await app.incoming.close();
        await client.events_.close();
      }
    },
  );

  test(
    'a timed out ACK can be retried while the old send is pending',
    () async {
      final app = FakeApp();
      addTearDown(app.incoming.close);
      final relay = makeRelay(
        app,
        fetchTimeout: const Duration(milliseconds: 80),
      );
      final release = Completer<void>();
      var submissions = 0;
      app.onSend = (_, endpoint, _) async {
        expect(endpoint, kMailboxAckEndpointId);
        if (++submissions == 1) await release.future;
      };
      Future<void> ack() => relay.ack(
        me: me,
        contentId: id(42),
        authCookie: Uint8List(0),
        knownRelays: [a],
      );
      try {
        await ack().timeout(const Duration(seconds: 2));
        await ack().timeout(const Duration(seconds: 2));
        expect(submissions, 2);
        expect(release.isCompleted, isFalse);
        release.complete();
        await pumpEventQueue();
        await ack();
        expect(submissions, 3);
      } finally {
        if (!release.isCompleted) release.complete();
      }
    },
  );

  test('FETCH accepts a reply delivered before send returns', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    app.onSend = (origin, endpoint, _) {
      expect(endpoint, kMailboxFetchEndpointId);
      if (origin == 12) throw StateError('relay send failed');
      app.reply(
        origin,
        response([
          (30, [7]),
        ]),
      );
    };
    final delivered = await makeRelay(
      app,
    ).fetch(me: me, authCookie: Uint8List(0), knownRelays: [a, b]);
    expect(delivered.single.blob, [7]);
  });

  test('a malformed replica leaves the healthy reply available', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app);
    app.onSend = (origin, endpoint, _) {
      expect(endpoint, kMailboxFetchEndpointId);
      app.reply(
        origin,
        origin == 11
            ? response([
                (30, [7]),
              ])
            : Uint8List(1),
      );
    };
    final delivered = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a, b],
    );
    expect(delivered.single.blob, [7]);
  });

  test('an empty reply leaves time for a pending submission', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    app.onSend = (origin, _, _) async {
      if (origin == 11) {
        app.reply(origin, response([]));
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 850));
      app.reply(
        origin,
        response([
          (30, [7]),
        ]),
      );
    };
    final relay = makeRelay(app, fetchTimeout: const Duration(seconds: 3));
    final delivered = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a, b],
    );
    expect(delivered.single.blob, [7]);
  });

  test(
    'FETCH returns the healthy reply while another submission waits',
    () async {
      final app = FakeApp();
      addTearDown(app.incoming.close);
      final gate = Completer<void>();
      final healthyReply = Completer<void>();
      final relay = makeRelay(app);
      app.onSend = (origin, endpoint, _) async {
        expect(endpoint, kMailboxFetchEndpointId);
        if (origin == 11) {
          app.reply(
            origin,
            response([
              (30, [7]),
            ]),
          );
          healthyReply.complete();
          return;
        }
        await gate.future;
        app.reply(origin, response([]));
      };
      final pending = relay.fetch(
        me: me,
        authCookie: Uint8List(0),
        knownRelays: [a, b],
      );
      try {
        await healthyReply.future;
        final delivered = await pending.timeout(
          const Duration(milliseconds: 1100),
        );
        expect(delivered.single.blob, [7]);
        expect(gate.isCompleted, isFalse);
      } finally {
        gate.complete();
      }
    },
  );

  test('failed slice walks leave room for other announcements', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app);
    final requested = <int>[];
    app.onSend = (origin, endpoint, request) {
      if (endpoint == kMailboxFetchEndpointId) {
        app.reply(origin, response([(30, []), (31, []), (32, [])]));
      } else {
        expect(endpoint, kMailboxSliceEndpointId);
        requested.add(request.first);
        app.reply(
          origin,
          slice(
            Uint8List.sublistView(request, 0, 32),
            request.first == 32 ? [9] : [],
          ),
        );
      }
    };
    final first = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a],
    );
    expect(first, isEmpty);
    final second = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a],
    );
    expect(second.single.blob, [9]);
    expect(requested, [30, 31, 32]);
  });

  test('an inline message is yielded before a stalled slice walk', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app);
    final sliceAsked = Completer<void>();
    app.onSend = (origin, endpoint, _) {
      if (endpoint == kMailboxFetchEndpointId) {
        app.reply(
          origin,
          response([
            (30, [7]),
            (31, []),
          ]),
        );
      } else {
        expect(endpoint, kMailboxSliceEndpointId);
        sliceAsked.complete();
      }
    };
    final ready = Completer<void>();
    final done = relay
        .fetchBatches(me: me, knownRelays: [a], skip: [], neverCollect: {})
        .forEach((batch) {
          expect(batch.blobs.single.blob, [7]);
          ready.complete();
        });
    try {
      await ready.future.timeout(const Duration(seconds: 1));
      await sliceAsked.future.timeout(const Duration(seconds: 1));
    } finally {
      if (sliceAsked.isCompleted) app.reply(11, slice(id(31), []));
      await done;
    }
  });

  test('an invalid inline copy leaves the announced copy eligible', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    final sealed = await crypto.seal(
      recipient: me,
      appId: id(39),
      endpointId: 7,
      data: Uint8List.fromList([8, 9]),
    );
    var acknowledged = false;
    app.onSend = (origin, endpoint, _) {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          app.reply(
            origin,
            response(
              acknowledged
                  ? []
                  : [
                      (30, origin == 11 ? [0] : []),
                    ],
            ),
          );
        case kMailboxSliceEndpointId:
          app.reply(origin, slice(id(30), sealed));
        case kMailboxAckEndpointId:
          acknowledged = true;
      }
    };
    final drain = MailboxOrchestrator(crypto, makeRelay(app));
    final messages = await drain.drain(
      me: me,
      authCookie: Uint8List(0),
      ourCertVersion: 1,
      alreadyHave: (_) async => false,
      knownRelays: [a, b],
    );
    expect(messages.single.data, [8, 9]);
    expect(acknowledged, isTrue);
  });

  test('a pending ACK leaves the next message available immediately', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final ackEntered = Completer<void>();
    final releaseAck = Completer<void>();
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    Future<Uint8List> seal(int value) => crypto.seal(
      recipient: me, appId: id(39), endpointId: 7,
      data: Uint8List.fromList([value]),
    );
    final first = await seal(1);
    final second = await seal(2);
    var fetches = 0;
    app.onSend = (_, endpoint, request) async {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          app.reply(11, response(fetches++ == 0 ? [(30, first), (31, second)] : []));
        case kMailboxAckEndpointId:
          if (request.first == 30) {
            ackEntered.complete();
            await releaseAck.future;
          }
      }
    };
    final delivered = <int>[];
    final result = MailboxOrchestrator(crypto, makeRelay(app)).drain(
      me: me, authCookie: Uint8List(0), ourCertVersion: 1,
      alreadyHave: (_) async => false, knownRelays: [a],
      onMessage: (message) async {
        delivered.add(message.data.single);
        return true;
      },
    );
    try {
      await ackEntered.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(delivered, [1, 2]);
    } finally {
      releaseAck.complete();
      await result.timeout(const Duration(seconds: 3));
    }
    expect(delivered, [1, 2]);
  });

  test('a signed publisher response wins over a late send receipt', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(
      app,
      fetchTimeout: const Duration(milliseconds: 80),
    );
    final release = Completer<void>();
    app.onSend = (origin, endpoint, _) async {
      expect(endpoint, kMailboxFetchEndpointId);
      app.reply(origin, response([]));
      await release.future;
    };
    try {
      expect(await relay.confirmMailboxRelay(a, id(10)), isTrue);
      expect(release.isCompleted, isFalse);
    } finally {
      release.complete();
    }
    expect(await relay.confirmMailboxRelay(a, id(10)), isTrue);
  });

  test('a pending ACK to one replica leaves the next FETCH available', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final ackEntered = Completer<void>();
    final healthyAcked = Completer<void>();
    final releaseAck = Completer<void>();
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    Future<Uint8List> seal(int value) => crypto.seal(
      recipient: me,
      appId: id(39),
      endpointId: 7,
      data: Uint8List.fromList([value]),
    );
    final first = await seal(1);
    final second = await seal(2);
    var healthyFetches = 0;
    app.onSend = (origin, endpoint, request) async {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          if (origin == 11) {
            app.reply(origin, response([]));
          } else {
            app.reply(
              origin,
              response(switch (healthyFetches++) {
                0 => [(30, first)],
                1 => [(31, second)],
                _ => [],
              }),
            );
          }
        case kMailboxAckEndpointId:
          if (request.first == 30) {
            if (origin == 11) {
              ackEntered.complete();
              await releaseAck.future;
            } else {
              healthyAcked.complete();
            }
          }
      }
    };
    final delivered = <int>[];
    final secondDelivered = Completer<void>();
    final result = MailboxOrchestrator(crypto, makeRelay(app)).drain(
      me: me,
      authCookie: Uint8List(0),
      ourCertVersion: 1,
      alreadyHave: (_) async => false,
      knownRelays: [a, b],
      onMessage: (message) async {
        delivered.add(message.data.single);
        if (message.data.single == 2) secondDelivered.complete();
        return true;
      },
    );
    try {
      await ackEntered.future.timeout(const Duration(seconds: 2));
      await healthyAcked.future.timeout(const Duration(seconds: 2));
      await secondDelivered.future.timeout(const Duration(seconds: 1));
      expect(releaseAck.isCompleted, isFalse);
      expect(healthyFetches, greaterThan(1));
      expect(delivered, [1, 2]);
    } finally {
      releaseAck.complete();
      await result.timeout(const Duration(seconds: 3));
    }
    expect(delivered, [1, 2]);
  });

  test('cancelling a drain interrupts the active slice and starts no more', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final sliceEntered = Completer<void>();
    final releaseSlice = Completer<void>();
    final finishedSlice = Completer<void>();
    final offsets = <int>[];
    app.onSend = (_, endpoint, request) async {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          app.reply(11, response([(30, [])]));
        case kMailboxSliceEndpointId:
          final offset = ByteData.sublistView(request).getUint32(32);
          offsets.add(offset);
          if (offset == 0) {
            sliceEntered.complete();
            await releaseSlice.future;
          }
          final body = Uint8List(45)..setRange(0, 32, id(30));
          ByteData.sublistView(body)
            ..setUint32(32, offset)
            ..setUint32(36, 3)
            ..setUint32(40, 1);
          app.reply(11, body);
          if (offset == 0) finishedSlice.complete();
      }
    };
    var keepGoing = true;
    final cancelled = Completer<void>();
    final result = MailboxOrchestrator(
      LoopbackMailboxCrypto(senderForOpen: b), makeRelay(app),
    ).drain(
      me: me, authCookie: Uint8List(0), ourCertVersion: 1,
      alreadyHave: (_) async => false, knownRelays: [a],
      shouldContinue: () => keepGoing,
      cancelled: cancelled.future,
    );
    try {
      await sliceEntered.future.timeout(const Duration(seconds: 2));
      keepGoing = false;
      cancelled.complete();
      expect(await result.timeout(const Duration(milliseconds: 500)), isEmpty);
      expect(offsets, [0]);
    } finally {
      releaseSlice.complete();
      await finishedSlice.future;
    }
  });

  test('a healthy delayed relay can return its only copy during the reply window', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    Future<Uint8List> seal(int value) => crypto.seal(
      recipient: me, appId: id(39), endpointId: 7,
      data: Uint8List.fromList([value]),
    );
    final fast = [for (var index = 1; index <= 3; index++) await seal(index)];
    final later = await seal(9);
    final delayed = <Future<void>>[];
    var fastFetches = 0;
    var lateReplies = 0;
    final delivered = <int>[];
    app.onSend = (origin, endpoint, _) {
      if (endpoint != kMailboxFetchEndpointId) return;
      if (origin == 11) {
        final index = fastFetches++;
        app.reply(origin, response(index < fast.length
            ? [(30 + index, fast[index])] : []));
      } else {
        delayed.add(Future<void>.delayed(const Duration(milliseconds: 820), () {
          lateReplies++;
          app.reply(origin, response([(44, later)]));
        }));
      }
    };
    final relay = makeRelay(app, fetchTimeout: const Duration(seconds: 3));
    try {
      await MailboxOrchestrator(crypto, relay).drain(
        me: me, authCookie: Uint8List(0), ourCertVersion: 1,
        alreadyHave: (_) async => false, knownRelays: [a, b],
        shouldContinue: () => delivered.length < 2,
        onMessage: (message) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          delivered.add(message.data.single);
          return true;
        },
      ).timeout(const Duration(seconds: 8));
    } finally {
      await Future.wait(delayed);
    }
    expect(delivered, [1, 9]);
    expect(lateReplies, 1);
  });


  test('a delayed ACK does not block ACKs to healthy replicas', () {
    fakeAsync((clock) {
      final app = FakeApp();
      final relay = makeRelay(app);
      final gate = Completer<void>();
      final contacted = <int>[];
      app.onSend = (origin, endpoint, _) async {
        expect(endpoint, kMailboxAckEndpointId);
        contacted.add(origin);
        if (origin == 11) await gate.future;
      };
      var finished = false;
      relay
          .ack(
            me: me,
            contentId: id(30),
            authCookie: Uint8List(0),
            knownRelays: [a, b],
          )
          .then((_) => finished = true);
      clock.elapse(const Duration(seconds: 15));
      expect(contacted, [11, 12]);
      expect(finished, isTrue);
      gate.complete();
      clock.flushMicrotasks();
      expect(contacted, [11, 12]);
      expect(finished, isTrue);
      unawaited(app.incoming.close());
      clock.flushMicrotasks();
    });
  });
}
