import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_content.dart';

import 'support/clock_stand_cases.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int value) => NodeId(Uint8List.fromList(List.filled(32, value)));

class _Backing extends SyncWrappedAsyncKvLogStore {
  _Backing() : super(FakeKvLogStore());
  String? failure;

  @override
  Future<int> commit(List<KvLogOp> ops) async {
    final retiring = ops.whereType<DeleteOp>().any(
      (op) => op.namespace == Ns.outboxIndex,
    );
    final mode = retiring ? failure : null;
    if (retiring) failure = null;
    if (mode == 'before') throw StateError('injected refusal');
    final result = await super.commit(ops);
    if (mode == 'after') throw StateError('injected lost commit reply');
    return result;
  }
}

class _Storage extends HiddenVolumeStorage {
  _Storage(_Backing backing)
    : super.async(({required password, required create}) async => backing);
  bool hold = false;
  int guardedCalls = 0;
  final entered = Completer<void>(), release = Completer<void>();

  @override
  Future<bool> retireOutboxFramesIfCurrent({
    required List<OutboxFrame> obsolete,
    required OutboxFrame retained,
  }) async {
    guardedCalls++;
    if (hold) {
      hold = false;
      entered.complete();
      await release.future;
    }
    return super.retireOutboxFramesIfCurrent(
      obsolete: obsolete,
      retained: retained,
    );
  }
}

class _Transport implements VeilTransport {
  final inbound = StreamController<InboundMessage>.broadcast();
  final sent = <WireEnvelope>[];
  @override
  Future<NodeId> nodeId() async => _id(1);
  @override
  Future<void> send(
    NodeId dst,
    Uint8List wire, {
    bool anonymous = false,
  }) async => sent.add(WireEnvelope.decode(wire));
  @override
  Future<void> sendWithReply(NodeId dst, Uint8List wire) => send(dst, wire);
  @override
  Future<void> sendReply(int replyId, Uint8List wire) async {}
  @override
  Stream<InboundMessage> messages() => inbound.stream;
  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() => inbound.close();
}

void main() {
  late _Storage storage;
  late _Backing backing;
  late _Transport transport;
  late MessagingService service;
  late int now;
  final peer = _id(2), other = _id(3);

  setUp(() async {
    backing = _Backing();
    storage = _Storage(backing);
    await storage.open(password: 'fixture');
    for (final p in [peer, other]) {
      await storage.upsertContact(
        Contact(nodeId: p, status: ContactStatus.accepted),
      );
    }
    transport = _Transport();
    now = DateTime.now().millisecondsSinceEpoch;
    service = MessagingService(transport, storage);
  });
  tearDown(() async {
    if (!storage.release.isCompleted) storage.release.complete();
    await service.dispose();
    await storage.close();
    await transport.dispose();
  });

  Future<OutboxFrame> queue(
    int stamp, {
    String call = 'active',
    NodeId? destination,
    CallTransportKind route = CallTransportKind.relay,
    bool? upgrade,
    CallMedia? capture,
    int? order,
  }) async {
    final to = destination ?? peer;
    final signal = CallSignal(
      callId: call,
      type: CallSignalType.transportInfo,
      sentAtMs: stamp,
      stateOrderMs: order,
      transport: CallTransportProposal(route),
      p2pUpgradeAllowed: upgrade,
      capture: capture,
    );
    final id = 'call:$call:transportInfo:${order ?? stamp}:${route.index}:${to.hex}';
    final wire = WireEnvelope.callSignal(
      signal.encode(),
    ).withFrameId(id).encode();
    await storage.enqueueOutboxFrame(id, to.hex, wire);
    return (await storage.pendingOutboxFrames()).singleWhere(
      (frame) => frame.frameId == id,
    );
  }

  test(
    'restored call route queue retries only its newest durable state',
    () async {
      final old = await queue(now - 3000);
      final middle = await queue(now - 2000);
      final latest = await queue(now - 1000, route: CallTransportKind.p2p);
      await service.debugFlushOutboxFrames();
      expect((await storage.pendingOutboxFrames()).map((f) => f.frameId), [
        latest.frameId,
      ]);
      expect(transport.sent, isNotEmpty);
      expect(
        transport.sent.map((f) => f.frameId),
        isNot(anyOf(contains(old.frameId), contains(middle.frameId))),
      );
    },
  );

  test('route cleanup uses logical order after a wall correction', () async {
    final old = await queue(now - 1000, order: 10);
    final latest = await queue(
      now - 3000, order: 11, route: CallTransportKind.p2p,
    );
    await service.debugFlushOutboxFrames();
    expect((await storage.pendingOutboxFrames()).map((f) => f.frameId),
        [latest.frameId]);
    expect(transport.sent.map((e) => e.frameId), isNot(contains(old.frameId)));
  });

  for (final seconds in clockStandOffsets) {
    test('clock stand: transient re-drives retain elapsed TTL after correction $seconds',
        () async {
      final base = DateTime.utc(2026, 12, 9);
      var wall = base;
      var elapsed = base;
      await service.dispose();
      service = MessagingService(
        transport, storage, now: () => wall, retryNow: () => elapsed,
      );
      await service.sendCallSignal(
        peer,
        CallSignal(
          callId: 'local-clock',
          type: CallSignalType.transportInfo,
          transport: const CallTransportProposal(CallTransportKind.relay),
          sentAtMs: base.millisecondsSinceEpoch,
        ),
      );
      await service.sendGroupCallSignal(
        peer,
        GroupCallSignal(
          groupId: _id(9), callId: 'room-clock', author: _id(1),
          membershipEpoch: 1, type: GroupCallSignalType.announce,
          media: const CallMedia(audio: true),
          sentAtMs: base.millisecondsSinceEpoch,
          nonce: '00112233445566778899aabb',
          signature: Uint8List(64), authorPubKey: Uint8List(32),
        ),
        '{}',
      );
      final request = GroupContentRequest(
        groupId: _id(9), contentId: 'c0ffee', requester: _id(1),
        nonce: '00112233445566778899aabb',
        tsMs: base.millisecondsSinceEpoch, signature: Uint8List(64),
        authorPubKey: Uint8List(32),
      );
      await service.sendGroupContentRequest(peer, jsonEncode(request.toJson()));
      await pumpEventQueue();
      expect(await storage.pendingOutboxFrames(), hasLength(3));

      wall = wall.add(Duration(seconds: seconds));
      elapsed = elapsed.add(const Duration(seconds: 30));
      transport.sent.clear();
      await service.debugFlushOutboxFrames();
      await pumpEventQueue();
      expect(await storage.pendingOutboxFrames(), hasLength(3));
      expect(transport.sent.map((e) => e.kind),
          containsAll([WireKind.callSignal, WireKind.groupCallSignal]));

      wall = wall.subtract(Duration(seconds: seconds * 2));
      elapsed = base.add(const Duration(minutes: 2, seconds: 1));
      transport.sent.clear();
      await service.debugFlushOutboxFrames();
      await pumpEventQueue();
      final remaining = await storage.pendingOutboxFrames();
      expect(remaining, hasLength(1));
      expect(remaining.single.frameId, startsWith('gcr:'));
      expect(transport.sent.map((e) => e.kind),
          isNot(contains(WireKind.callSignal)));
      expect(transport.sent.map((e) => e.kind),
          isNot(contains(WireKind.groupCallSignal)));

      elapsed = base.add(kGroupContentRequestWindow + const Duration(seconds: 1));
      await service.debugFlushOutboxFrames();
      await pumpEventQueue();
      expect(await storage.pendingOutboxFrames(), isEmpty);
    });
  }

  test('a restored future wall timestamp has a bounded local retry lifetime', () async {
    final base = DateTime.utc(2026, 12, 9);
    var elapsed = base;
    await service.dispose();
    service = MessagingService(
      transport, storage, now: () => base, retryNow: () => elapsed,
    );
    await queue(base.add(const Duration(hours: 1)).millisecondsSinceEpoch);
    await service.debugFlushOutboxFrames();
    expect(await storage.pendingOutboxFrames(), hasLength(1));
    elapsed = base.add(const Duration(minutes: 2, seconds: 1));
    transport.sent.clear();
    await service.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await storage.pendingOutboxFrames(), isEmpty);
    expect(transport.sent, isEmpty);
  });

  test('an uncertain expiry retirement cannot renew the row after correction',
      () async {
    final base = DateTime.utc(2026, 12, 9);
    var wall = base;
    var elapsed = base;
    await service.dispose();
    service = MessagingService(
      transport, storage, now: () => wall, retryNow: () => elapsed,
    );
    await queue(base.millisecondsSinceEpoch);
    await service.debugFlushOutboxFrames();
    elapsed = base.add(const Duration(minutes: 2, seconds: 1));
    backing.failure = 'before';
    transport.sent.clear();
    await service.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await storage.pendingOutboxFrames(), hasLength(1));
    expect(transport.sent, isEmpty);
    wall = wall.subtract(const Duration(days: 3650));
    await service.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await storage.pendingOutboxFrames(), isEmpty);
    expect(transport.sent, isEmpty);
  });

  test('a restored cancellation withdraws only its own call offer', () async {
    Future<String> enqueue(NodeId to, String call, CallSignalType type) async {
      final id = 'call:$call:${type.name}:${to.hex}';
      final signal = CallSignal(callId: call, type: type, sentAtMs: now);
      await storage.enqueueOutboxFrame(
        id,
        to.hex,
        WireEnvelope.callSignal(signal.encode()).withFrameId(id).encode(),
      );
      return id;
    }

    final retired = await enqueue(peer, 'cancelled', CallSignalType.offer);
    final otherOffer = await enqueue(peer, 'different', CallSignalType.offer);
    final otherPeer = await enqueue(other, 'cancelled', CallSignalType.offer);
    final cancel = await enqueue(peer, 'cancelled', CallSignalType.cancel);
    await service.debugFlushOutboxFrames();
    final sent = transport.sent.map((f) => f.frameId);
    expect(sent, isNot(contains(retired)));
    expect(sent, containsAll([otherOffer, otherPeer, cancel]));
    expect(
      (await storage.pendingOutboxFrames()).map((f) => f.frameId),
      unorderedEquals([otherOffer, otherPeer, cancel]),
    );
  });

  test(
    'equal timestamps and another call or recipient remain durable',
    () async {
      final old = await queue(now - 3000);
      final relay = await queue(now - 1000);
      final direct = await queue(now - 1000, route: CallTransportKind.p2p);
      final otherCall = await queue(now - 3000, call: 'another');
      final otherPeer = await queue(now - 3000, destination: other);
      await service.debugFlushOutboxFrames();
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        unorderedEquals([
          relay.frameId,
          direct.frameId,
          otherCall.frameId,
          otherPeer.frameId,
        ]),
      );
      expect(
        transport.sent.map((f) => f.frameId),
        isNot(contains(old.frameId)),
      );
    },
  );

  for (final mode in ['before', 'after']) {
    test(
      'uncertain retirement ($mode commit) never retries captured old state',
      () async {
        final old = await queue(now - 3000);
        final latest = await queue(now - 1000);
        backing.failure = mode;
        await service.debugFlushOutboxFrames();
        expect(
          transport.sent.map((f) => f.frameId),
          isNot(contains(old.frameId)),
        );
        expect(
          (await storage.pendingOutboxFrames()).map((f) => f.frameId),
          unorderedEquals([if (mode == 'before') old.frameId, latest.frameId]),
        );
        await service.debugFlushOutboxFrames();
        expect((await storage.pendingOutboxFrames()).map((f) => f.frameId), [
          latest.frameId,
        ]);
      },
    );
  }

  test(
    'ACK of successor during cleanup cannot resurrect it or send old image',
    () async {
      final old = await queue(now - 3000);
      final latest = await queue(now - 1000);
      storage.hold = true;
      final flush = service.debugFlushOutboxFrames();
      await storage.entered.future;
      service.debugRetireOutboxFrame(peer.hex, latest.frameId);
      // The serialized read is behind the durable ACK, not just its scheduling.
      expect((await storage.pendingOutboxFrames()).map((f) => f.frameId), [
        old.frameId,
      ]);
      storage.release.complete();
      await flush;
      expect((await storage.pendingOutboxFrames()).map((f) => f.frameId), [
        old.frameId,
      ]);
      expect(transport.sent, isEmpty);
    },
  );

  test(
    'capture changes and explicit P2P withdrawal are independent obligations',
    () async {
      final capture = await queue(
        now - 4000,
        capture: const CallMedia(audio: true),
      );
      final withdrawal = await queue(now - 3000, upgrade: false);
      final latest = await queue(
        now - 1000,
        route: CallTransportKind.p2p,
        upgrade: true,
      );
      await service.debugFlushOutboxFrames();
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        unorderedEquals([capture.frameId, withdrawal.frameId, latest.frameId]),
      );
      final newerWithdrawal = await queue(now, upgrade: false);
      await service.debugFlushOutboxFrames();
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        unorderedEquals([capture.frameId, newerWithdrawal.frameId]),
      );
    },
  );

  test('cleanup is bounded to four call cohorts per flush', () async {
    for (var i = 0; i < 8; i++) {
      await queue(now - 3000, call: 'call-$i');
      await queue(now - 1000, call: 'call-$i');
    }
    await service.debugFlushOutboxFrames();
    expect(storage.guardedCalls, 4);
    expect(await storage.pendingOutboxFrames(), hasLength(12));
    await service.debugFlushOutboxFrames();
    expect(storage.guardedCalls, 8);
    expect(await storage.pendingOutboxFrames(), hasLength(8));
  });

  for (final variant in [
    'future-field',
    'ordered',
    'noncanonical',
    'foreign-kind',
  ]) {
    test('$variant is never interpreted as supersedable route state', () async {
      final old = await queue(now - 3000);
      final decoded = WireEnvelope.decode(old.wire);
      final body = jsonDecode(decoded.body) as Map<String, dynamic>;
      if (variant == 'future-field') body['futureControl'] = true;
      final id = variant == 'noncanonical'
          ? '${old.frameId}:extra'
          : old.frameId;
      await storage.ackOutboxFrame(old.frameId, fromPeerHex: peer.hex);
      final wire = WireEnvelope(
        variant == 'foreign-kind' ? WireKind.message : decoded.kind,
        jsonEncode(body),
        frameId: id,
        seq: variant == 'ordered' ? 17 : null,
      ).encode();
      await storage.enqueueOutboxFrame(id, peer.hex, wire);
      final latest = await queue(now - 1000);
      await service.debugFlushOutboxFrames();
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        unorderedEquals([id, latest.frameId]),
      );
      expect(storage.guardedCalls, 0);
    });
  }

  test('storage guard requires the exact durable peer and bytes', () async {
    final old = await queue(now - 3000);
    final latest = await queue(now - 1000);
    final changed = OutboxFrame(
      frameId: latest.frameId,
      peerHex: latest.peerHex,
      wire: Uint8List.fromList([...latest.wire, 0]),
    );
    expect(
      await storage.retireOutboxFramesIfCurrent(
        obsolete: [old],
        retained: changed,
      ),
      isFalse,
    );
    final wrongPeer = OutboxFrame(
      frameId: latest.frameId,
      peerHex: other.hex,
      wire: latest.wire,
    );
    expect(
      () => storage.retireOutboxFramesIfCurrent(
        obsolete: [old],
        retained: wrongPeer,
      ),
      throwsArgumentError,
    );
    expect(await storage.pendingOutboxFrames(), hasLength(2));
    expect(
      await storage.retireOutboxFramesIfCurrent(
        obsolete: [old],
        retained: latest,
      ),
      isTrue,
    );
    service.debugRetireOutboxFrame(peer.hex, old.frameId);
    expect((await storage.pendingOutboxFrames()).map((f) => f.frameId), [
      latest.frameId,
    ]);
  });
}
