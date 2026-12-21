import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/ratchet_persistence.dart';

NodeId _id(int tag) => NodeId(Uint8List(32)..fillRange(0, 32, tag));

class _HeldReservation extends Fake implements RatchetPersistence {
  final release = Completer<void>();

  @override
  bool get degraded => false;

  @override
  Future<void> reserveBeforePublish(NodeId peer) => release.future;

  @override
  Future<int> flush({String why = 'unknown', bool now = false}) async => 0;

  @override
  Future<int> close() async => 0;
}

class _Transport implements VeilTransport, RelayRetryTransport {
  final inbound = StreamController<InboundMessage>.broadcast();
  final sessions = StreamController<int>.broadcast();
  final messagesSent = <({NodeId peer, String? id})>[];
  final framesSent = <({NodeId peer, String? id})>[];
  final relayRetries = <({NodeId peer, String? id})>[];
  Future<void>? Function(NodeId peer, WireEnvelope frame)? onSend;

  @override
  Future<NodeId> nodeId() async => _id(1);
  @override
  Future<void> send(
    NodeId peer,
    Uint8List bytes, {
    bool anonymous = false,
  }) async {
    final frame = WireEnvelope.decode(bytes);
    framesSent.add((peer: peer, id: frame.frameId));
    if (frame.kind == WireKind.message) {
      messagesSent.add((peer: peer, id: frame.id));
    }
    final handoff = onSend?.call(peer, frame);
    if (handoff != null) await handoff;
    // Deliberately lose delivery and ACKs; retries retain their original ID.
  }

  @override
  Future<void> sendRetryViaRelay(NodeId peer, Uint8List bytes) {
    relayRetries.add((peer: peer, id: WireEnvelope.decode(bytes).id));
    return send(peer, bytes);
  }

  @override
  Future<void> sendWithReply(NodeId peer, Uint8List bytes) => send(peer, bytes);
  @override
  Future<void> sendReply(int replyId, Uint8List bytes) async {}
  @override
  Stream<InboundMessage> messages() => inbound.stream;
  @override
  Stream<int> sessionCount() => sessions.stream;
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async {
    await inbound.close();
    await sessions.close();
  }
}

/// Actual service/storage/ingress, with timers parked so a periodic retry
/// cannot accidentally satisfy the route-up assertion. No wall-clock sleeps.
class _Fixture {
  _Fixture(this.time);
  final FakeAsync time;
  final transport = _Transport();
  final storage = HiddenVolumeStorage(
    ({required password, required create}) => FakeKvLogStore(),
  );
  late MessagingService service;
  var clock = DateTime.now();
  var wallClockOffset = Duration.zero;
  var inboundSequence = 0;

  T finish<T>(Future<T> future) {
    var done = false;
    late T result;
    Object? failure;
    StackTrace? trace;
    future.then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object error, StackTrace stack) {
        failure = error;
        trace = stack;
        done = true;
      },
    );
    drain();
    expect(
      done,
      isTrue,
      reason: 'in-memory operation must finish without time',
    );
    if (failure != null) Error.throwWithStackTrace(failure!, trace!);
    return result;
  }

  void drain() {
    time.flushMicrotasks();
    time.elapse(Duration.zero);
  }

  void open({bool anonymous = false}) {
    finish(storage.open(password: 'fixture', createIfMissing: true));
    for (final peer in [_id(2), _id(3)]) {
      finish(
        storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        ),
      );
    }
    service = MessagingService(
      transport,
      storage,
      anonymous: anonymous,
      now: () => clock.add(time.elapsed + wallClockOffset),
      retryNow: () => clock.add(time.elapsed),
    )..start();
    drain();
  }

  Future<void> close() async {
    // Stream close futures can belong to either zone. Drain both while joining
    // each owner; behavior assertions above never advance the timer clock.
    Future<void> join(Future<void> work, String owner) async {
      var done = false;
      work.then((_) => done = true);
      for (var i = 0; i < 100 && !done; i++) {
        drain();
        await Future<void>.value();
      }
      expect(done, isTrue, reason: '$owner must release its in-memory work');
      await work;
    }

    await join(service.dispose(), 'service');
    await join(transport.dispose(), 'transport');
    await join(storage.close(), 'storage');
  }

  void hear(NodeId peer) {
    final sequence = ++inboundSequence;
    final id = 'activity-$sequence';
    transport.inbound.add(
      InboundMessage(
        src: peer,
        provenance: SenderProvenance.sessionPeer,
        payload: WireEnvelope.message(
          'peer activity',
          id: id,
          seq: sequence,
        ).encode(),
      ),
    );
    drain();
    expect(
      finish(storage.loadMessages(peer.hex)).map((m) => m.id),
      contains(id),
      reason: 'the authenticated inbound must actually have been processed',
    );
  }

  String queue(NodeId peer, {Duration age = Duration.zero}) {
    final id = appendPending(peer, age: age);
    finish(service.flushOutbox());
    expect(copies(id), 1, reason: 'the message must already be on its ladder');
    return id;
  }

  String appendPending(NodeId peer, {Duration age = Duration.zero}) {
    final id = 'pending-${peer.short}';
    finish(
      storage.appendMessage(
        Message(
          id: id,
          conversationId: peer.hex,
          direction: MessageDirection.outgoing,
          body: 'pending retry',
          timestamp: clock.subtract(age),
          author: _id(1).hex,
          seq: 1,
        ),
      ),
    );
    return id;
  }

  int copies(String id) =>
      transport.messagesSent.where((m) => m.id == id).length;

  String queueControl(NodeId peer) {
    final id = 'test:deferred-${peer.short}';
    finish(service.sendDurable(peer, id, const WireEnvelope.reconnect('')));
    expect(frameCopies(id), 1);
    expect(
      finish(storage.pendingOutboxFrames()).map((row) => row.frameId),
      contains(id),
      reason: 'the control frame must actually be pending',
    );
    return id;
  }

  int frameCopies(String id) =>
      transport.framesSent.where((frame) => frame.id == id).length;

  void advanceNudgeClock() => clock = clock.add(const Duration(seconds: 4));

  void routeUp(NodeId peer) {
    service.onDirectSessionUp(peer);
    drain();
  }

  void reportSessions(int count) {
    transport.sessions.add(count);
    drain();
  }
}

Future<void> _withFixture(
  void Function(_Fixture) run, {
  bool anonymous = false,
}) async {
  late _Fixture fixture;
  try {
    fakeAsync((time) {
      fixture = _Fixture(time)..open(anonymous: anonymous);
      run(fixture);
    });
  } finally {
    await fixture.close();
  }
}

void main() {
  test(
    'a manual retry and periodic retry share the same elapsed deadline',
    () => _withFixture((f) {
      final id = withClock(
        Clock.fixed(f.clock.add(const Duration(hours: 1))),
        () => f.queue(_id(2)),
      );
      f.time.elapse(const Duration(seconds: 3));
      expect(f.copies(id), 2);
    }),
  );

  test(
    'changing the wall clock does not consume or bypass route recovery grace',
    () => _withFixture((f) {
      final peer = _id(2);
      final id = f.queue(peer);
      f.routeUp(peer);
      expect(f.copies(id), 2);
      f.wallClockOffset = const Duration(minutes: 1);
      f.routeUp(peer);
      expect(f.copies(id), 2);
      f.wallClockOffset = const Duration(minutes: -1);
      f.advanceNudgeClock();
      f.routeUp(peer);
      expect(f.copies(id), 3);
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  test(
    'fresh short messages try both routes at the next retry ticks then back off',
    () => _withFixture((f) {
      final peer = _id(2);
      final id = f.queue(peer);
      expect(f.transport.relayRetries, [(peer: peer, id: id)]);
      for (var attempt = 2; attempt <= 4; attempt++) {
        f.time.elapse(const Duration(seconds: 3));
        expect(f.copies(id), attempt);
      }
      expect(f.transport.relayRetries, [
        (peer: peer, id: id),
        (peer: peer, id: id),
      ]);
      f.time.elapse(const Duration(seconds: 23));
      expect(f.copies(id), 4);
      f.time.elapse(const Duration(seconds: 1));
      expect(f.copies(id), 5);
    }),
  );

  for (final anonymous in [false, true]) {
    test(
      'the early retry window leaves ${anonymous ? 'anonymous' : 'older'} messages on the normal backoff',
      () => _withFixture((f) {
        final id = f.queue(
          _id(2),
          age: anonymous ? Duration.zero : const Duration(minutes: 1),
        );
        f.time.elapse(const Duration(seconds: 6));
        expect(f.copies(id), 2);
        f.time.elapse(const Duration(seconds: 3));
        expect(f.copies(id), 3);
      }, anonymous: anonymous),
    );
  }

  for (final anonymous in [false, true]) {
    test(
      'message retry selects the relay only for non-anonymous sends ($anonymous)',
      () => _withFixture((f) {
        final peer = _id(2), device = _id(9);
        f.service.routeFor = (_) => device;
        expect(f.finish(f.service.sendText(peer, 'stand message')), isTrue);
        final first = f.transport.messagesSent.single;
        expect(first.peer, device);
        expect(f.transport.relayRetries, isEmpty);

        f.finish(f.service.flushOutbox());
        expect(f.copies(first.id!), 2);
        expect(f.transport.messagesSent.last.peer, anonymous ? device : peer);
        expect(f.transport.relayRetries, hasLength(anonymous ? 0 : 1));
      }, anonymous: anonymous),
    );
  }

  test(
    'a restored local overlay retries queued messages once',
    () => _withFixture((f) {
      final peer = _id(2), other = _id(3);
      f.reportSessions(1);
      final id = f.queue(peer), otherId = f.queue(other);
      expect(f.transport.relayRetries, [
        (peer: peer, id: id),
        (peer: other, id: otherId),
      ]);

      f.reportSessions(2);
      f.reportSessions(0);
      expect(f.copies(id), 1);
      expect(f.copies(otherId), 1);

      f.reportSessions(1);
      expect(f.copies(id), 2);
      expect(f.copies(otherId), 2);
      expect(f.transport.relayRetries, hasLength(2));
      f.hear(peer);
      f.routeUp(other);
      for (var i = 0; i < 5; i++) {
        f.reportSessions(0);
        f.reportSessions(1);
      }
      expect(f.copies(id), 2);
      expect(f.copies(otherId), 2);
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  for (final onTimer in [true, false]) {
    for (final direct in [true, false]) {
      test(
        '${direct ? 'direct route' : 'overlay'} recovery is retained during a '
        '${onTimer ? 'periodic' : 'manual'} pass',
        () => _withFixture((f) {
          final peer = _id(2), other = _id(3);
          f.reportSessions(1);
          final id = f.queue(peer);
          final otherId = f.appendPending(other);
          final hold = Completer<void>();
          f.transport.onSend = (dst, frame) =>
              dst == other && frame.id == otherId ? hold.future : null;

          Future<void>? manual;
          try {
            if (onTimer) {
              f.time.elapse(const Duration(seconds: 3));
            } else {
              manual = f.service.flushOutbox();
              f.drain();
            }
            final beforeRecovery = onTimer ? 2 : 1;
            expect(f.copies(id), beforeRecovery);
            expect(f.copies(otherId), 1);
            final elapsed = f.time.elapsed;
            for (var i = 0; i < 3; i++) {
              if (direct) {
                f.routeUp(peer);
              } else {
                f.reportSessions(0);
                f.reportSessions(1);
              }
            }
            expect(f.copies(id), beforeRecovery, reason: 'the pass is active');

            hold.complete();
            if (manual != null) f.finish(manual);
            f.drain();
            expect(f.copies(id), beforeRecovery + 1);
            expect(f.time.elapsed, elapsed, reason: 'no periodic tick fired');
          } finally {
            if (!hold.isCompleted) hold.complete();
            f.drain();
          }
        }),
      );
    }
  }

  test(
    'message recovery can run while only a control retry is still active',
    () => _withFixture((f) {
      final peer = _id(2), other = _id(3);
      final id = f.queue(peer);
      final control = f.queueControl(other);
      final hold = Completer<void>();
      f.transport.onSend = (_, frame) =>
          frame.frameId == control ? hold.future : null;
      try {
        f.clock = f.clock.add(const Duration(seconds: 30));
        f.time.elapse(const Duration(seconds: 3));
        expect(f.copies(id), 2);
        expect(f.frameCopies(control), 2, reason: 'control send is parked');

        f.routeUp(peer);
        expect(f.copies(id), 3, reason: 'the conversation lane has finished');
        expect(f.frameCopies(control), 2, reason: 'control retry stayed alone');
      } finally {
        hold.complete();
        f.drain();
      }
    }),
  );

  for (final (direct, acknowledged) in [
    (true, false),
    (false, false),
    (true, true),
  ]) {
    test(
      'route recovery survives a timed-out send to the same contact '
      '(direct=$direct, acknowledged=$acknowledged)',
      () => _withFixture((f) {
        final peer = _id(2);
        f.reportSessions(1);
        f.service.liveLegDeadline = Duration.zero;
        final id = f.appendPending(peer);
        final hold = Completer<void>();
        f.transport.onSend = (_, frame) =>
            frame.id == id && !hold.isCompleted ? hold.future : null;
        try {
          f.finish(f.service.flushOutbox());
          expect(f.copies(id), 1);
          if (direct) {
            f.routeUp(peer);
          } else {
            f.reportSessions(0);
            f.reportSessions(1);
          }
          expect(f.copies(id), 1, reason: 'transport still owns the send');
          if (acknowledged) {
            f.finish(
              f.service.deliverInbound(
                InboundMessage(
                  src: peer,
                  provenance: SenderProvenance.sessionPeer,
                  payload: WireEnvelope.ack(id).encode(),
                ),
              ),
            );
          }
          hold.complete();
          f.drain();
          expect(f.copies(id), acknowledged ? 1 : 2);
          expect(f.time.elapsed, Duration.zero);
        } finally {
          if (!hold.isCompleted) hold.complete();
          f.drain();
        }
      }),
    );
  }

  test(
    'overlay recovery survives a send still preparing its first attempt',
    () => _withFixture((f) {
      final peer = _id(2);
      f.reportSessions(1);
      final id = f.appendPending(peer);
      final ratchet = _HeldReservation();
      f.service.ratchet = ratchet;
      f.service.liveLegDeadline = Duration.zero;
      try {
        f.finish(f.service.flushOutbox());
        expect(f.copies(id), 0);
        f.reportSessions(0);
        f.reportSessions(1);
        expect(f.copies(id), 0);
        ratchet.release.complete();
        f.drain();
        expect(f.copies(id), 2);
        expect(f.time.elapsed, Duration.zero);
      } finally {
        if (!ratchet.release.isCompleted) ratchet.release.complete();
        f.drain();
      }
    }),
  );

  for (final (onTimer, acknowledged) in [
    (true, false),
    (false, false),
    (true, true),
  ]) {
    test(
      'contact acceptance recovery during a ${onTimer ? 'periodic' : 'manual'} '
      'outbox pass respects receipt=$acknowledged',
      () => _withFixture((f) {
        final peer = _id(2), other = _id(3);
        const requestId = '00000000-0000-4000-8000-000000000001';
        final control = f.queueControl(other);
        f.clock = f.clock.add(const Duration(seconds: 20));
        f.finish(
          f.storage.upsertContact(
            Contact(
              nodeId: peer,
              status: ContactStatus.pendingIncoming,
              incomingRequestId: requestId,
            ),
          ),
        );
        f.finish(f.service.acceptContact(peer));
        final acceptance = f
            .finish(f.storage.pendingOutboxFrames())
            .singleWhere((frame) => frame.peerHex == peer.hex);
        expect(
          WireEnvelope.decode(acceptance.wire).contactRequestId,
          requestId,
        );
        expect(f.frameCopies(acceptance.frameId), 1);

        f.clock = f.clock.add(const Duration(seconds: 11));
        final hold = Completer<void>();
        f.transport.onSend = (_, frame) =>
            frame.frameId == control ? hold.future : null;
        Future<void>? manual;
        try {
          if (onTimer) {
            f.time.elapse(const Duration(seconds: 3));
          } else {
            manual = f.service.flushOutbox();
            f.drain();
          }
          expect(f.frameCopies(control), 2, reason: 'control send is parked');
          final elapsed = f.time.elapsed;
          for (var i = 0; i < 3; i++) {
            f.routeUp(peer);
          }
          expect(
            f.frameCopies(acceptance.frameId),
            2,
            reason: 'acceptance uses its own queue during an ordinary pass',
          );
          expect(hold.isCompleted, isFalse);
          if (acknowledged) {
            f.finish(
              f.service.deliverInbound(
                InboundMessage(
                  src: peer,
                  provenance: SenderProvenance.sessionPeer,
                  payload: WireEnvelope.ack(acceptance.frameId).encode(),
                ),
              ),
            );
            expect(
              f.finish(f.storage.containsOutboxFrame(acceptance)),
              isFalse,
            );
          }
          hold.complete();
          if (manual != null) f.finish(manual);
          f.drain();
          expect(f.frameCopies(acceptance.frameId), 2);
          expect(
            f.frameCopies(control),
            2,
            reason: 'other peer kept its grace',
          );
          expect(f.time.elapsed, elapsed, reason: 'no periodic tick fired');
          if (acknowledged) {
            f.clock = f.clock.add(const Duration(seconds: 8));
            f.routeUp(peer);
            expect(f.frameCopies(acceptance.frameId), 2);
          }
        } finally {
          if (!hold.isCompleted) hold.complete();
          f.drain();
        }
      }),
    );
  }

  test(
    'small group updates get two early retries only from the active recipient',
    () => _withFixture((f) {
      final peer = _id(2);
      final other = _id(3);
      final start = f.clock;
      f.finish(f.service.sendGroupSnapshot(peer, _id(4).hex, '{}'));
      final id = f.finish(f.storage.pendingOutboxFrames()).single.frameId;
      expect(id, startsWith('grp:'));
      final control = f.queueControl(peer);
      void check(int seconds, NodeId source, int copies) {
        f.clock = start.add(Duration(seconds: seconds));
        f.hear(source);
        f.finish(f.service.flushOutbox());
        expect(f.frameCopies(id), copies, reason: 'at ${seconds}s');
      }

      check(3, other, 1);
      check(4, peer, 2);
      check(8, peer, 2);
      expect(f.frameCopies(control), 1);
      check(10, peer, 3);
      check(21, peer, 3);
      check(49, peer, 3);
      check(50, peer, 4);
    }),
  );

  test(
    'early room retries leave fragmented snapshots on the normal ladder',
    () => _withFixture((f) {
      final peer = _id(2);
      f.hear(peer);
      f.finish(f.service.sendGroupSnapshot(peer, _id(4).hex, 'a' * 8192));
      final frames = f.finish(f.storage.pendingOutboxFrames());
      expect(frames.length, greaterThan(1));
      f.clock = f.clock.add(const Duration(seconds: 6));
      f.hear(peer);
      f.finish(f.service.flushOutbox());
      for (final frame in frames) {
        expect(frame.frameId, startsWith('grpc:'));
        expect(f.frameCopies(frame.frameId), 1);
      }
    }),
  );

  test(
    'early reachability keeps the control retry due at the end of grace',
    () => _withFixture((f) {
      final peer = _id(2);
      f.hear(peer);
      final start = f.clock;
      final id = f.queueControl(peer);
      f.clock = start.add(const Duration(seconds: 4));
      f.hear(peer);
      expect(f.frameCopies(id), 1, reason: 'the ACK still gets its grace');
      f.clock = start.add(const Duration(seconds: 9));
      f.finish(f.service.flushOutbox());
      expect(f.frameCopies(id), 1);
      f.clock = start.add(const Duration(seconds: 10));
      f.finish(f.service.flushOutbox());
      expect(
        f.frameCopies(id),
        2,
        reason: 'the early nudge must survive until its grace expires',
      );
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  test(
    'a deferred control nudge retains the growing retry grace',
    () => _withFixture((f) {
      final peer = _id(2);
      f.hear(peer);
      final id = f.queueControl(peer);
      f.clock = f.clock.add(const Duration(seconds: 21));
      f.finish(f.service.flushOutbox());
      expect(f.frameCopies(id), 2);
      final secondAttempt = f.clock;
      f.advanceNudgeClock();
      f.hear(peer);
      f.clock = secondAttempt.add(const Duration(seconds: 19));
      f.finish(f.service.flushOutbox());
      expect(f.frameCopies(id), 2, reason: 'second-attempt grace is 20 s');
      f.clock = secondAttempt.add(const Duration(seconds: 20));
      f.finish(f.service.flushOutbox());
      expect(
        f.frameCopies(id),
        3,
        reason: 'an early reachability signal must not be forgotten',
      );
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  test(
    'steady control nudges cannot bypass exponential grace',
    () => _withFixture((f) {
      final peer = _id(2);
      f.hear(peer);
      final id = f.queueControl(peer);
      final attempts = [f.clock];
      for (var i = 0; i < 20; i++) {
        f.advanceNudgeClock();
        f.hear(peer);
        f.finish(f.service.flushOutbox());
        if (f.frameCopies(id) > attempts.length) attempts.add(f.clock);
        expect(
          f.frameCopies(id),
          attempts.length,
          reason: 'a nudge must never emit multiple copies',
        );
      }
      expect(
        attempts,
        hasLength(4),
        reason: 'the fixture must exercise several ladder steps',
      );
      for (var i = 1; i < attempts.length; i++) {
        expect(
          attempts[i].difference(attempts[i - 1]),
          greaterThanOrEqualTo(Duration(seconds: 10 * (1 << (i - 1)))),
        );
      }
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  test(
    'a deferred control nudge is peer scoped and cancelled by ACK',
    () => _withFixture((f) {
      final peer = _id(2), other = _id(3);
      f.hear(peer);
      f.hear(other);
      final start = f.clock;
      final id = f.queueControl(peer), otherId = f.queueControl(other);
      f.advanceNudgeClock();
      f.hear(peer);
      f.transport.inbound.add(
        InboundMessage(
          src: peer,
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.ack(id).encode(),
        ),
      );
      f.drain();
      expect(
        f.finish(f.storage.pendingOutboxFrames()).map((row) => row.frameId),
        [otherId],
        reason: 'the ACK must retire the actual durable row',
      );
      f.clock = start.add(const Duration(seconds: 10));
      f.finish(f.service.flushOutbox());
      expect(f.frameCopies(id), 1, reason: 'no deferred copy after ACK');
      expect(f.frameCopies(otherId), 1, reason: 'no nudge for the other peer');
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  test(
    'authenticated activity cannot consume the direct-route retry nudge',
    () => _withFixture((f) {
      final peer = _id(2);
      f.hear(peer);
      final id = f.queue(peer);
      // Reach the capped ladder without waiting for any retry timer.
      for (var i = 0; i < 3; i++) {
        f.advanceNudgeClock();
        f.routeUp(peer);
        expect(f.copies(id), i + 2);
      }
      f.advanceNudgeClock();
      f.hear(peer);
      expect(
        f.copies(id),
        4,
        reason: 'steady inbound must not rewind messages',
      );
      f.routeUp(peer);
      expect(
        f.copies(id),
        5,
        reason: 'a usable route must release the pending 24-second retry',
      );
      expect(
        f.time.elapsed,
        Duration.zero,
        reason: 'no periodic retry may substitute for the route-up event',
      );
    }),
  );

  test(
    'a silence-ending inbound and route-up share the recovery cooldown',
    () => _withFixture((f) {
      final peer = _id(2);
      f.hear(peer);
      final id = f.queue(peer);
      f.clock = f.clock.add(const Duration(seconds: 30));
      f.hear(peer);
      expect(f.copies(id), 2, reason: 'silence ending must release the retry');
      f.routeUp(peer);
      expect(
        f.copies(id),
        2,
        reason: 'the same recovery must not immediately resend twice',
      );
      expect(f.time.elapsed, Duration.zero);
    }),
  );

  test(
    'repeated route notifications stay bounded and retain peer scope',
    () => _withFixture((f) {
      final peer = _id(2), other = _id(3);
      f.hear(other);
      final otherId = f.queue(other);
      // Give the other peer a wait that stays pending across the route
      // notifications. An ordinary flush can retry messages already due.
      for (var i = 0; i < 3; i++) {
        f.advanceNudgeClock();
        f.routeUp(other);
      }
      final otherCopies = f.copies(otherId);
      expect(otherCopies, 4);
      f.hear(peer);
      final id = f.queue(peer);
      f.advanceNudgeClock();
      f.routeUp(peer);
      expect(f.copies(id), 2);
      for (var i = 0; i < 10; i++) {
        f.hear(peer);
        f.routeUp(peer);
      }
      expect(f.copies(id), 2, reason: 'route-up storms must not restart sends');
      expect(
        f.copies(otherId),
        otherCopies,
        reason: 'other peers keep their backoff',
      );
      f.advanceNudgeClock();
      f.routeUp(peer);
      expect(f.copies(id), 3, reason: 'a later route event remains eligible');
      f.transport.inbound.add(
        InboundMessage(
          src: peer,
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.ack(id).encode(),
        ),
      );
      f.drain();
      expect(
        f
            .finish(f.storage.loadMessages(peer.hex))
            .singleWhere((m) => m.id == id)
            .status,
        MessageStatus.delivered,
      );
      f.advanceNudgeClock();
      f.routeUp(peer);
      expect(f.copies(id), 3, reason: 'a receipt still retires the retry');
      expect(f.copies(otherId), otherCopies);
      expect(f.time.elapsed, Duration.zero);
    }),
  );
}
