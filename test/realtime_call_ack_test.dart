import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int n) => NodeId(Uint8List.fromList(List.filled(32, n)));

class _HeldStore extends HiddenVolumeStorage {
  _HeldStore()
    : super(({required password, required create}) => FakeKvLogStore());
  final entered = Completer<void>(), released = Completer<void>();
  @override
  Future<void> enqueueOutboxFrame(
    String id,
    String peer,
    Uint8List wire,
  ) async {
    if (!entered.isCompleted) entered.complete();
    await released.future;
    await super.enqueueOutboxFrame(id, peer, wire);
  }
}

class _Transport
    implements
        VeilTransport,
        RealtimeTransport,
        RelayRealtimeTransport,
        DeviceRealtimeTransport,
        RealtimeInboundTransport {
  _Transport(this.me);
  final NodeId me;
  final inbound = StreamController<InboundMessage>.broadcast();
  final rt = StreamController<InboundMessage>.broadcast();
  final receipts = <WireEnvelope>[];
  final firstSnapshot = Completer<Uint8List>();
  _Transport? other;
  bool blockOrdinaryAck = false;
  bool rejectRealtime = false;
  int heldDirect = 0;
  int relayAttempts = 0;
  Completer<void>? holdDirect;
  int ordinaryRoomSignals = 0;
  final liveRoomSignals = <WireEnvelope>[];
  final ordinaryRoomFrames = <WireEnvelope>[];
  final firstRoomFallback = Completer<WireEnvelope>();
  final ordinaryReceipts = <String?>[];
  final ackEntered = Completer<void>(), ackReleased = Completer<void>();
  NodeId? receiptDevice;
  @override
  Future<NodeId> nodeId() async => me;
  @override
  Future<void> send(
    NodeId dst,
    Uint8List wire, {
    bool anonymous = false,
  }) async {
    final envelope = WireEnvelope.decode(wire);
    if (envelope.kind == WireKind.groupEntry && !firstSnapshot.isCompleted) {
      firstSnapshot.complete(wire);
    }
    if (envelope.kind == WireKind.groupCallSignal) {
      ordinaryRoomSignals++;
      ordinaryRoomFrames.add(envelope);
      if (!firstRoomFallback.isCompleted) firstRoomFallback.complete(envelope);
    }
    if (envelope.kind == WireKind.ack) ordinaryReceipts.add(envelope.id);
    if (envelope.kind == WireKind.ack && blockOrdinaryAck) {
      if (!ackEntered.isCompleted) ackEntered.complete();
      await ackReleased.future;
    }
    // Ordinary delivery is deliberately unavailable.
  }

  @override
  Future<void> sendRealtime(
    NodeId dst,
    Uint8List wire, {
    bool anonymous = false,
  }) async {
    if (holdDirect != null) {
      heldDirect++;
      return holdDirect!.future;
    }
    return _submitRealtime(wire);
  }

  Future<void> _submitRealtime(Uint8List wire) async {
    if (rejectRealtime) throw StateError('no active realtime session');
    final env = WireEnvelope.decode(wire);
    if (env.kind == WireKind.ack) receipts.add(env);
    if (env.kind == WireKind.groupCallSignal) liveRoomSignals.add(env);
    other?.rt.add(
      InboundMessage(
        src: me,
        payload: wire,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
  }

  @override
  Future<void> sendRealtimeToDevice(
    NodeId identity,
    NodeId device,
    Uint8List wire,
  ) async {
    receiptDevice = device;
    await sendRealtime(identity, wire);
  }

  @override
  Future<void> sendRelayRealtime(NodeId dst, Uint8List wire) {
    relayAttempts++;
    return _submitRealtime(wire);
  }

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List wire) async {}
  @override
  Future<void> sendReply(int replyId, Uint8List wire) async {}
  @override
  Stream<InboundMessage> messages() => inbound.stream;
  @override
  Stream<InboundMessage> realtimeMessages() => rt.stream;
  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => [];
  @override
  Future<void> dispose() async {
    if (!ackReleased.isCompleted) ackReleased.complete();
    await inbound.close();
    await rt.close();
  }
}

void main() {
  late HiddenVolumeStorage aStore, bStore;
  late _Transport a, b;
  late MessagingService sender, receiver;
  final me = _id(1), peer = _id(2);
  setUp(() async {
    HiddenVolumeStorage make() => HiddenVolumeStorage(
      ({required password, required create}) => FakeKvLogStore(),
    );
    aStore = make();
    bStore = make();
    await aStore.open(password: 'fixture');
    await bStore.open(password: 'fixture');
    await aStore.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    await bStore.upsertContact(
      Contact(nodeId: me, status: ContactStatus.accepted),
    );
    a = _Transport(me);
    b = _Transport(peer);
    sender = MessagingService(a, aStore)..start();
    receiver = MessagingService(b, bStore)..start();
    receiver.onCallSignal = (_, _) {};
  });
  tearDown(() async {
    for (final t in [a, b]) {
      if (!t.ackReleased.isCompleted) t.ackReleased.complete();
    }
    await sender.dispose();
    await receiver.dispose();
    await a.dispose();
    await b.dispose();
    await aStore.close();
    await bStore.close();
  });
  for (final confirm in [true, false]) {
    test(
      'only confirmed direct snapshot ACK skips ordinary send ($confirm)',
      () async {
        b.other = a;
        if (confirm) a.other = b;
        var applied = 0;
        receiver.onGroupEntry = (_, _) async {
          applied++;
          return true;
        };
        await sender.sendGroupSnapshot(peer, 'ab' * 32, '{"entry":42}');
        final wire = await a.firstSnapshot.future.timeout(
          const Duration(seconds: 3),
        );
        final row = WireEnvelope.decode(wire).frameId!;
        final message = InboundMessage(
          src: me,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        );
        await receiver.deliverInbound(message);
        await pumpEventQueue();
        expect(await aStore.pendingOutboxFrames(), isEmpty);
        expect(b.receipts.single.id, startsWith('gs1:'));
        expect(a.receipts.single.id, startsWith('gs2:'));
        expect(b.ordinaryReceipts, confirm ? isEmpty : equals([row]));
        expect(a.relayAttempts + b.relayAttempts, 0);
        await receiver.deliverInbound(message);
        expect(applied, 1);
        expect(b.ordinaryReceipts, confirm ? [row] : [row, row]);
        expect(b.receipts, hasLength(1));
        expect(a.receipts, hasLength(1));
      },
    );
  }

  test(
    'untrusted or mismatched confirmations cannot suppress fallback',
    () async {
      receiver.onGroupEntry = (_, _) async => true;
      await sender.sendGroupSnapshot(peer, 'ab' * 32, '{"entry":12}');
      final wire = await a.firstSnapshot.future.timeout(
        const Duration(seconds: 3),
      );
      final delivery = receiver.deliverInbound(
        InboundMessage(
          src: me,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      final response = 'gs2:${b.receipts.single.id!.substring(4)}';
      for (final invalid in [
        'claimed',
        'sender',
        'device',
        'reply',
        'shape',
        'token',
      ]) {
        b.rt.add(
          InboundMessage(
            src: invalid == 'sender' ? _id(3) : me,
            srcDevice: invalid == 'device' ? _id(4) : null,
            replyId: invalid == 'reply' ? 8 : 0,
            payload: switch (invalid) {
              'shape' => WireEnvelope(
                WireKind.ack,
                'extra',
                id: response,
              ).encode(),
              'token' => WireEnvelope.ack('gs2:${'0' * 64}').encode(),
              _ => WireEnvelope.ack(response).encode(),
            },
            provenance: invalid == 'claimed'
                ? SenderProvenance.claimed
                : SenderProvenance.sessionPeer,
          ),
        );
      }
      await delivery;
      expect(b.ordinaryReceipts, [WireEnvelope.decode(wire).frameId]);
      expect(await aStore.pendingOutboxFrames(), hasLength(1));
    },
  );

  test(
    'blocking during the direct wait cancels the delayed ordinary ACK',
    () async {
      receiver.onGroupEntry = (_, _) async => true;
      await sender.sendGroupSnapshot(peer, 'ab' * 32, '{"entry":4}');
      final wire = await a.firstSnapshot.future.timeout(
        const Duration(seconds: 3),
      );
      final delivery = receiver.deliverInbound(
        InboundMessage(
          src: me,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(b.receipts.single.id, startsWith('gs1:'));
      await receiver.blockContact(me);
      await delivery;
      expect(b.ordinaryReceipts, isEmpty);
      expect(await aStore.pendingOutboxFrames(), hasLength(1));
    },
  );

  test(
    'direct snapshot ACK retires only the pending authenticated row',
    () async {
      receiver.onGroupEntry = (_, _) async => true;
      await sender.sendGroupSnapshot(peer, 'ab' * 32, '{"entry":1}');
      final row = (await aStore.pendingOutboxFrames()).single;
      expect(
        await a.firstSnapshot.future.timeout(const Duration(seconds: 3)),
        row.wire,
      );
      await receiver.deliverInbound(
        InboundMessage(
          src: me,
          payload: row.wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      final receipt = b.receipts.single;
      expect(receipt.id, startsWith('gs1:'));
      expect(receipt.id, isNot(contains('ab' * 32)));
      expect(b.ordinaryReceipts, [row.frameId]);
      expect(b.relayAttempts, 0);
      for (final invalid in [
        'claimed',
        'sender',
        'device',
        'reply',
        'shape',
        'unknown',
      ]) {
        a.rt.add(
          InboundMessage(
            src: invalid == 'sender' ? _id(3) : peer,
            srcDevice: invalid == 'device' ? _id(4) : null,
            replyId: invalid == 'reply' ? 8 : 0,
            payload: switch (invalid) {
              'shape' => WireEnvelope(
                WireKind.ack,
                'extra',
                id: receipt.id,
              ).encode(),
              'unknown' => WireEnvelope.ack('gs1:${'0' * 64}').encode(),
              _ => receipt.encode(),
            },
            provenance: invalid == 'claimed'
                ? SenderProvenance.claimed
                : SenderProvenance.sessionPeer,
          ),
        );
        await pumpEventQueue();
        expect(
          await aStore.pendingOutboxFrames(),
          hasLength(1),
          reason: invalid,
        );
      }
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: receipt.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(await aStore.pendingOutboxFrames(), isEmpty);
    },
  );

  for (final change in ['blocked', 'binding', 'device']) {
    test('direct snapshot ACK cannot cross a change in $change', () async {
      receiver.onGroupEntry = (_, _) async => true;
      await sender.sendGroupSnapshot(peer, 'ab' * 32, '{"entry":3}');
      final wire = await a.firstSnapshot.future.timeout(
        const Duration(seconds: 3),
      );
      await receiver.deliverInbound(
        InboundMessage(
          src: me,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      if (change == 'blocked') {
        await aStore.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.blocked),
        );
      } else if (change == 'binding') {
        sender.onGroupEntry = (_, _) async => true;
      } else {
        sender.routeFor = (_) => _id(3);
      }
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: b.receipts.single.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(await aStore.pendingOutboxFrames(), hasLength(1));
    });
  }

  test(
    'stalled direct receipts stay bounded and never hold ordinary ACKs',
    () async {
      receiver.onGroupEntry = (_, _) async => true;
      final hold = b.holdDirect = Completer<void>();
      try {
        for (var i = 0; i < 18; i++) {
          final body = '{"entry":$i}';
          await sender.sendGroupSnapshot(peer, 'ab' * 32, body);
          final row = (await aStore.pendingOutboxFrames()).singleWhere(
            (entry) => WireEnvelope.decode(entry.wire).body == body,
          );
          await receiver.deliverInbound(
            InboundMessage(
              src: me,
              payload: row.wire,
              provenance: SenderProvenance.sessionPeer,
            ),
          );
        }
        expect(b.ordinaryReceipts, hasLength(18));
        expect(b.heldDirect, 16);
      } finally {
        hold.complete();
        b.holdDirect = null;
      }
    },
  );

  test('direct snapshot ACK failure preserves ordinary recovery', () async {
    receiver.onGroupEntry = (_, _) async => true;
    await sender.sendGroupSnapshot(peer, 'ab' * 32, '{"entry":2}');
    final row = (await aStore.pendingOutboxFrames()).single;
    b.rejectRealtime = true;
    await receiver.deliverInbound(
      InboundMessage(
        src: me,
        payload: row.wire,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    expect(b.ordinaryReceipts, [row.frameId]);
    expect(b.receipts, isEmpty);
    expect(await aStore.pendingOutboxFrames(), hasLength(1));
  });

  test(
    'received call is ACKed and retired while ordinary ACK is blocked',
    () async {
      a.other = b;
      b.other = a;
      b.blockOrdinaryAck = true;
      var calls = 0;
      receiver.onCallSignal = (_, _) => calls++;
      await sender.sendCallSignal(
        peer,
        const CallSignal(callId: 'receipt', type: CallSignalType.answer),
      );
      await b.ackEntered.future;
      await pumpEventQueue();
      expect(calls, 1);
      expect(b.receipts, isNotEmpty);
      expect(await aStore.pendingOutboxFrames(), isEmpty);
      expect(b.ackReleased.isCompleted, isFalse);
    },
  );
  InboundMessage ordinaryRoom(String body, {bool durable = true}) {
    final frame = WireEnvelope.groupCallSignal(body);
    return InboundMessage(
      src: me,
      provenance: SenderProvenance.sessionPeer,
      payload: (durable ? frame.withFrameId('gcall:$body') : frame).encode(),
    );
  }

  test(
    'simultaneous room copies share receipts until the next retry',
    () async {
      var verified = 0;
      receiver.onGroupCallSignal = (_, _) async {
        verified++;
        return true;
      };
      final frame = ordinaryRoom('leave');
      b.rt.add(frame);
      b.rt.add(frame);
      await pumpEventQueue();
      expect(verified, 1);
      // One direct and one relay ACK, plus one ordinary fallback.
      expect(b.receipts, hasLength(2));
      expect(b.ordinaryReceipts, ['gcall:leave']);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      b.rt.add(frame);
      await pumpEventQueue();
      expect(verified, 1);
      expect(b.receipts, hasLength(4));
      expect(b.ordinaryReceipts, ['gcall:leave', 'gcall:leave']);
    },
  );

  test(
    'a fast room copy cannot suppress an unmarked retry or sibling ACK',
    () async {
      receiver.onGroupCallSignal = (_, _) async => true;
      final frame = ordinaryRoom('leave');
      final marked = WireEnvelope.groupCallSignal(
        'leave',
      ).withFrameId('gcall:leave', realtimeRoomAckOnly: true).encode();
      void deliverMarked(NodeId? device) {
        b.rt.add(
          InboundMessage(
            src: me,
            srcDevice: device,
            provenance: SenderProvenance.sessionPeer,
            payload: marked,
          ),
        );
      }

      deliverMarked(null);
      deliverMarked(null);
      b.rt.add(frame);
      await pumpEventQueue();
      expect(b.receipts, hasLength(4));
      expect(b.ordinaryReceipts, ['gcall:leave']);
      deliverMarked(_id(7));
      await pumpEventQueue();
      expect(b.receiptDevice, _id(7));
      expect(b.receipts, hasLength(6));
      expect(b.ordinaryReceipts, ['gcall:leave', 'gcall:leave']);
    },
  );

  test(
    'a parked ordinary room ACK leaves dispatch free and merges retries',
    () async {
      b.blockOrdinaryAck = true;
      final seen = <String>[];
      receiver.onGroupCallSignal = (_, body) async {
        seen.add(body);
        return true;
      };
      final invite = ordinaryRoom('invite');
      // Mailbox ingress intentionally refuses call frames.
      await receiver.deliverInbound(invite);
      expect(seen, isEmpty);
      b.inbound.add(invite);
      await b.ackEntered.future.timeout(const Duration(seconds: 2));
      b.inbound.add(invite);
      b.inbound.add(ordinaryRoom('presence', durable: false));
      await pumpEventQueue();
      expect(seen, ['invite', 'presence']);
      expect(b.ordinaryReceipts, ['gcall:invite']);
      b.blockOrdinaryAck = false;
      await receiver
          .deliverInbound(
            InboundMessage(
              src: me,
              provenance: SenderProvenance.sessionPeer,
              payload: const WireEnvelope.message('next', id: 'post').encode(),
            ),
          )
          .timeout(const Duration(seconds: 2));
      expect(b.ordinaryReceipts, ['gcall:invite', 'post']);
      b.ackReleased.complete();
      await pumpEventQueue();
      expect(b.ordinaryReceipts, ['gcall:invite', 'post']);
      b.inbound.add(invite);
      await pumpEventQueue();
      expect(b.ordinaryReceipts, ['gcall:invite', 'post', 'gcall:invite']);
      expect(seen, ['invite', 'presence']);
    },
  );

  test(
    'blocking a sender during room verification cancels the receipt',
    () async {
      final entered = Completer<void>();
      final accepted = Completer<bool>();
      receiver.onGroupCallSignal = (_, _) {
        entered.complete();
        return accepted.future;
      };
      b.inbound.add(ordinaryRoom('invite'));
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        await receiver.blockContact(me);
      } finally {
        accepted.complete(true);
      }
      await pumpEventQueue();
      expect(b.ordinaryReceipts, isEmpty);
      expect(b.receipts, isEmpty);
    },
  );

  test(
    'blocking a sender cancels a room receipt queued behind another',
    () async {
      b.blockOrdinaryAck = true;
      final seen = <String>[];
      receiver.onGroupCallSignal = (_, body) async {
        seen.add(body);
        return true;
      };
      b.inbound.add(ordinaryRoom('first'));
      await b.ackEntered.future.timeout(const Duration(seconds: 2));
      b.inbound.add(ordinaryRoom('second'));
      await pumpEventQueue();
      expect(seen, ['first', 'second']);
      expect(b.ordinaryReceipts, ['gcall:first']);
      await receiver.blockContact(me);
      b.ackReleased.complete();
      await pumpEventQueue();
      expect(b.ordinaryReceipts, ['gcall:first']);
    },
  );

  Future<void> presence({bool Function()? current}) =>
      sender.sendGroupCallSignal(
        peer,
        GroupCallSignal(
          groupId: _id(9),
          callId: 'live-room',
          author: me,
          membershipEpoch: 1,
          type: GroupCallSignalType.heartbeat,
          media: const CallMedia(audio: true),
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
          nonce: '000000000000000000000001',
          signature: Uint8List(64),
          authorPubKey: Uint8List(32),
        ),
        'room presence',
        canPublish: current,
      );

  test(
    'verified live room presence needs no ordinary copy or stored ACK',
    () async {
      a.other = b;
      b.other = a;
      receiver.onGroupCallSignal = (author, body) async =>
          author == me && body == 'room presence';
      await presence();
      expect(a.ordinaryRoomSignals, 0);
      expect(b.receipts, isNotEmpty);
      expect(b.ordinaryReceipts, isEmpty);
      expect(await aStore.pendingOutboxFrames(), isEmpty);
      expect(await bStore.pendingOutboxFrames(), isEmpty);
    },
  );

  test(
    'an authenticated direct presence receipt cancels relay fanout',
    () async {
      a.other = b;
      b.other = a;
      receiver.onGroupCallSignal = (_, _) async => true;
      await presence();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(a.relayAttempts, 0);
      expect(a.ordinaryRoomSignals, 0);
    },
  );

  test(
    'a direct rejection starts the relay without the receipt delay',
    () async {
      final direct = a.holdDirect = Completer<void>();
      a.other = b;
      b.other = a;
      receiver.onGroupCallSignal = (_, _) async => true;
      final sending = presence();
      await pumpEventQueue();
      expect(a.relayAttempts, 0);
      direct.completeError(StateError('direct route disappeared'));
      await pumpEventQueue();
      expect(a.relayAttempts, 1);
      await sending;
      expect(a.ordinaryRoomSignals, 0);
    },
  );

  test('a stalled direct send cannot park the relay or the receipt', () async {
    final gate = a.holdDirect = Completer<void>();
    addTearDown(gate.complete);
    a.other = b;
    b.other = a;
    receiver.onGroupCallSignal = (_, _) async => true;
    final sending = presence();
    await pumpEventQueue();
    expect(a.relayAttempts, 0);
    await sending.timeout(const Duration(seconds: 1));
    expect(a.relayAttempts, 1);
    expect(a.ordinaryRoomSignals, 0);
  });

  test('rejected presence still uses the ordinary route', () async {
    a.other = b;
    b.other = a;
    receiver.onGroupCallSignal = (_, _) async => false;
    await presence();
    expect(b.receipts, isEmpty);
    expect(a.ordinaryRoomSignals, 1);
  });

  test('retiring presence during the receipt wait cancels fallback', () async {
    var current = true;
    final sending = presence(current: () => current);
    await pumpEventQueue();
    current = false;
    await sending;
    expect(a.relayAttempts, 0);
    expect(a.ordinaryRoomSignals, 0);
  });

  test(
    'untrusted or mismatched presence replies leave legacy fallback intact',
    () async {
      final sending = presence();
      await pumpEventQueue();
      final token = a.liveRoomSignals.first.roomReceipt!;
      final ack = WireEnvelope.ack('room-live:$token').encode();
      for (final message in [
        InboundMessage(src: peer, payload: ack),
        InboundMessage(
          src: _id(3),
          payload: ack,
          provenance: SenderProvenance.sessionPeer,
        ),
        InboundMessage(
          src: peer,
          srcDevice: _id(4),
          payload: ack,
          provenance: SenderProvenance.sessionPeer,
        ),
        InboundMessage(
          src: peer,
          payload: WireEnvelope.ack(
            'room-live:$token',
          ).withFrameId('unrelated').encode(),
          provenance: SenderProvenance.signed,
        ),
      ]) {
        a.rt.add(message);
      }
      await sending;
      expect(a.relayAttempts, 1);
      final fallback = a.ordinaryRoomFrames.single;
      expect(fallback.roomReceipt, isNull);
      expect(fallback.frameId, isNull);
      expect(fallback.body, 'room presence');
      expect(await aStore.pendingOutboxFrames(), isEmpty);
    },
  );

  test(
    'a previous presence receipt cannot cancel the next heartbeat',
    () async {
      a.other = b;
      b.other = a;
      receiver.onGroupCallSignal = (_, _) async => true;
      await presence();
      final old = b.receipts.first.encode();
      a.other = null;
      final next = presence();
      await pumpEventQueue();
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: old,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await next;
      expect(a.ordinaryRoomSignals, 1);
      expect(
        a.liveRoomSignals.first.roomReceipt,
        isNot(a.liveRoomSignals.last.roomReceipt),
      );
    },
  );

  test(
    'presence falls back immediately when both realtime sends reject',
    () async {
      a.rejectRealtime = true;
      final sending = presence();
      await pumpEventQueue();
      expect(a.ordinaryRoomSignals, 1);
      await sending;
    },
  );

  test(
    'a route change to a sibling keeps the ordinary presence copy',
    () async {
      sender.routeFor = (_) => peer;
      final sending = presence();
      await pumpEventQueue();
      final token = a.liveRoomSignals.first.roomReceipt!;
      sender.routeFor = (_) => _id(3);
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.ack('room-live:$token').encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await sending;
      expect(a.ordinaryRoomSignals, 1);
    },
  );

  test('a sibling route keeps both presence paths immediate', () async {
    sender.routeFor = (_) => _id(3);
    await presence();
    expect(a.ordinaryRoomSignals, 1);
    expect(a.liveRoomSignals.first.roomReceipt, isNull);
  });

  test('live receipt request belongs only to unframed room signals', () {
    const token = '10000000-0000-4000-8000-000000000001';
    const signal = WireEnvelope.groupCallSignal('body', roomReceipt: token);
    expect(WireEnvelope.decode(signal.encode()).roomReceipt, token);
    expect(
      WireEnvelope.decode(signal.withFrameId('gcall:1').encode()).roomReceipt,
      isNull,
    );
    final raw = jsonDecode(utf8.decode(signal.encode())) as Map;
    for (final extra in [
      {'rr': 'malformed'},
      {'t': WireKind.message.index},
      {'fid': 'gcall:1'},
    ]) {
      final bytes = Uint8List.fromList(
        utf8.encode(jsonEncode({...raw, ...extra})),
      );
      expect(WireEnvelope.decode(bytes).roomReceipt, isNull);
    }
  });

  Future<void> sendRoomUpdate({bool leaving = false}) =>
      sender.sendGroupCallSignal(
        peer,
        GroupCallSignal(
          groupId: _id(9),
          callId: 'live-room',
          author: me,
          membershipEpoch: 1,
          type: leaving
              ? GroupCallSignalType.leave
              : GroupCallSignalType.renegotiate,
          media: const CallMedia(audio: true),
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
          nonce: '000000000000000000000001',
          signature: Uint8List(64),
          authorPubKey: Uint8List(32),
        ),
        leaving ? 'verified leave' : 'verified track update',
        canPublish: leaving ? null : () => true,
      );

  for (final leaving in [false, true]) {
    final event = leaving ? 'leave' : 'track update';
    test('a fast room $event avoids both ordinary copies', () async {
      a.other = b;
      b.other = a;
      receiver.onGroupCallSignal = (_, body) async => body == 'verified $event';
      await sendRoomUpdate(leaving: leaving);
      await pumpEventQueue();
      expect(b.receipts, isNotEmpty);
      expect(await aStore.pendingOutboxFrames(), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 260));
      expect(a.ordinaryRoomSignals, 0);
      expect(a.relayAttempts, 0);
      expect(b.ordinaryReceipts, isEmpty);
    });

    test(
      'lost fast $event receipts restore ordinary delivery on retry',
      () async {
        a.other = b;
        receiver.onGroupCallSignal = (_, _) async => true;
        await sendRoomUpdate(leaving: leaving);
        await pumpEventQueue();
        final pending = (await aStore.pendingOutboxFrames()).single;
        expect(b.ordinaryReceipts, isEmpty);
        final fallback = await a.firstRoomFallback.future.timeout(
          const Duration(seconds: 2),
        );
        expect(a.liveRoomSignals.first.realtimeRoomAckOnly, isTrue);
        expect(WireEnvelope.decode(pending.wire).realtimeRoomAckOnly, isFalse);
        expect(fallback.frameId, pending.frameId);
        expect(fallback.realtimeRoomAckOnly, isFalse);
        b.other = a;
        await Future<void>.delayed(Duration(milliseconds: leaving ? 750 : 230));
        expect(a.liveRoomSignals.last.realtimeRoomAckOnly, isFalse);
        expect(b.ordinaryReceipts, contains(pending.frameId));
        expect(await aStore.pendingOutboxFrames(), isEmpty);
      },
    );

    test('ordinary $event delivery survives a silent realtime lane', () async {
      final received = <String>[];
      receiver.onGroupCallSignal = (_, body) async {
        received.add(body);
        return true;
      };
      await sendRoomUpdate(leaving: leaving);
      final fallback = await a.firstRoomFallback.future.timeout(
        const Duration(seconds: 2),
      );
      expect(fallback.realtimeRoomAckOnly, isFalse);
      b.inbound.add(
        InboundMessage(
          src: me,
          payload: fallback.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(received, ['verified $event']);
      expect(b.ordinaryReceipts, [fallback.frameId]);
      a.inbound.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.ack(b.ordinaryReceipts.single!).encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(await aStore.pendingOutboxFrames(), isEmpty);
    });
  }

  test('a delayed leave ACK prevents a second round of submissions', () async {
    await sendRoomUpdate(leaving: true);
    final fallback = await a.firstRoomFallback.future.timeout(
      const Duration(seconds: 2),
    );
    // The fixture exposes both direct and relay realtime lanes.
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await sender.flushOutbox();
    await pumpEventQueue();
    expect(a.liveRoomSignals, hasLength(2));
    expect(a.ordinaryRoomSignals, 1);
    a.inbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.ack(fallback.frameId!).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    expect(await aStore.pendingOutboxFrames(), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(a.liveRoomSignals, hasLength(2));
    expect(a.ordinaryRoomSignals, 1);
  });

  test('sibling delivery does not suppress ordinary track receipts', () async {
    sender.routeFor = (_) => _id(3);
    a.other = b;
    b.other = a;
    receiver.onGroupCallSignal = (_, _) async => true;
    await sendRoomUpdate();
    await pumpEventQueue();
    expect(a.liveRoomSignals.first.realtimeRoomAckOnly, isFalse);
    expect(a.ordinaryRoomSignals, 1);
    expect(b.ordinaryReceipts, isNotEmpty);
  });

  test('unverified track update cannot trigger a fast receipt', () async {
    a.other = b;
    b.other = a;
    receiver.onGroupCallSignal = (_, _) async => false;
    await sendRoomUpdate();
    await pumpEventQueue();
    expect(a.liveRoomSignals.first.realtimeRoomAckOnly, isTrue);
    expect(b.receipts, isEmpty);
    expect(b.ordinaryReceipts, isEmpty);
    expect(await aStore.pendingOutboxFrames(), hasLength(1));
  });

  test('verified room signal retires while ordinary ACK is blocked', () async {
    sender.routeFor = (id) => id == peer ? peer : null;
    a.other = b;
    b.other = a;
    b.blockOrdinaryAck = true;
    receiver.onGroupCallSignal = (author, body) async =>
        author == me && body == 'verified room invitation';
    await sender.sendGroupCallSignal(
      peer,
      GroupCallSignal(
        groupId: _id(9),
        callId: 'live-room',
        author: me,
        membershipEpoch: 1,
        type: GroupCallSignalType.announce,
        media: const CallMedia(audio: true),
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        nonce: '000000000000000000000001',
        signature: Uint8List(64),
        authorPubKey: Uint8List(32),
      ),
      'verified room invitation',
    );
    await b.ackEntered.future.timeout(const Duration(seconds: 2));
    await pumpEventQueue();
    expect(b.receipts, isNotEmpty);
    expect(b.receipts.map((r) => r.id), everyElement(startsWith('gcall:')));
    expect(await aStore.pendingOutboxFrames(), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(a.ordinaryRoomSignals, 0);
    expect(b.ackReleased.isCompleted, isFalse);
  });

  test(
    'only the authenticated room recipient can retire its restored row',
    () async {
      final guest = _id(3);
      const id = 'gcall:room:guest';
      const unrelated = 'gcall:room:unrelated';
      sender.allowStrangerGroupSync = (src, gid) async =>
          src == guest && gid == 'room';
      for (final (fid, envelope) in [
        (id, const WireEnvelope.groupCallSignal('invitation')),
        (unrelated, const WireEnvelope.message('ordinary')),
      ]) {
        await aStore.enqueueOutboxFrame(
          fid,
          guest.hex,
          envelope.withFrameId(fid).encode(),
        );
      }
      await sender.debugFlushOutboxFrames();
      expect(await aStore.pendingOutboxFrames(), hasLength(2));
      Future<void> receipt(
        NodeId src,
        String fid,
        SenderProvenance proof,
      ) async {
        a.rt.add(
          InboundMessage(
            src: src,
            payload: WireEnvelope.ack(fid).encode(),
            provenance: proof,
          ),
        );
        await pumpEventQueue();
      }

      await receipt(peer, id, SenderProvenance.sessionPeer);
      await receipt(guest, id, SenderProvenance.claimed);
      await receipt(guest, unrelated, SenderProvenance.signed);
      expect(await aStore.pendingOutboxFrames(), hasLength(2));
      await receipt(guest, id, SenderProvenance.sessionPeer);
      expect((await aStore.pendingOutboxFrames()).single.frameId, unrelated);
      expect(await aStore.getContact(guest), isNull);
    },
  );

  test(
    'blocked participants and rejected events get no fast room ACK',
    () async {
      final blocked = _id(4);
      await bStore.upsertContact(
        Contact(nodeId: blocked, status: ContactStatus.blocked),
      );
      receiver.onGroupCallSignal = (_, body) async => body == 'valid';
      for (final (src, body) in [(blocked, 'valid'), (me, 'invalid')]) {
        b.rt.add(
          InboundMessage(
            src: src,
            payload: WireEnvelope.groupCallSignal(
              body,
            ).withFrameId('gcall:room').encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
      }
      await pumpEventQueue();
      expect(b.receipts, isEmpty);
    },
  );

  test('blocking a recipient invalidates fast room receipts', () async {
    const id = 'gcall:room:blocked';
    await sender.sendDurable(
      peer,
      id,
      const WireEnvelope.groupCallSignal('invitation'),
    );
    expect((await aStore.pendingOutboxFrames()).single.frameId, id);
    await aStore.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.blocked),
    );
    a.rt.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.ack(id).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await pumpEventQueue();
    expect((await aStore.pendingOutboxFrames()).single.frameId, id);
  });

  test('authenticated realtime ACK retires a restored call row', () async {
    const fid = 'call:restored:answer:recipient';
    final wire = WireEnvelope.callSignal(
      const CallSignal(
        callId: 'restored',
        type: CallSignalType.answer,
      ).encode(),
    ).withFrameId(fid).encode();
    await aStore.enqueueOutboxFrame(fid, peer.hex, wire);
    await sender.debugFlushOutboxFrames();
    a.rt.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.ack(fid).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await pumpEventQueue();
    expect(await aStore.pendingOutboxFrames(), isEmpty);
  });

  test('an authenticated cancellation receipt retires the restored offer '
      'before any outbox flush', () async {
    const callId = 'canceled-before-first-flush';
    Future<String> enqueue(CallSignalType type) async {
      final id = 'call:$callId:${type.name}:${peer.hex}';
      final signal = CallSignal(callId: callId, type: type);
      await aStore.enqueueOutboxFrame(
        id,
        peer.hex,
        WireEnvelope.callSignal(signal.encode()).withFrameId(id).encode(),
      );
      return id;
    }

    await enqueue(CallSignalType.offer);
    final cancellation = await enqueue(CallSignalType.cancel);
    await sender.deliverInbound(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.ack(cancellation).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await pumpEventQueue();
    expect(await aStore.pendingOutboxFrames(), isEmpty);
  });

  test(
    'receipt refusal reasons export only bounded source-owned codes',
    () async {
      const privateCall = 'private-call-token-for-redaction';
      await sender.sendCallSignal(
        peer,
        const CallSignal(callId: privateCall, type: CallSignalType.answer),
      );
      final held = (await aStore.pendingOutboxFrames()).single;
      diagnosticJournal.clear();
      void inject(String id, SenderProvenance proof) => a.rt.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.ack(id).encode(),
          provenance: proof,
        ),
      );
      inject(held.frameId, SenderProvenance.claimed);
      await pumpEventQueue();
      inject(
        'call:unknown-private-token:answer:recipient',
        SenderProvenance.signed,
      );
      await pumpEventQueue();
      inject(held.frameId, SenderProvenance.signed);
      await pumpEventQueue();
      final report = diagnosticJournal.toJson();
      final rows = (report['events'] as List)
          .cast<Map>()
          .where((r) => r['event'] == 'callSignalDecision')
          .toList();
      if (kDiagnosticReportEnabled) {
        expect(rows.map((r) => (r['values'] as Map)['state']), [12, 14, 16]);
      } else {
        expect(rows, isEmpty);
      }
      for (final row in rows) {
        expect((row['values'] as Map).values, everyElement(isA<num>()));
      }
      final exported = jsonEncode(report);
      for (final secret in [
        privateCall,
        held.frameId,
        peer.hex,
        'unknown-private-token',
      ]) {
        expect(exported, isNot(contains(secret)));
      }
    },
  );

  for (final invalid in [
    'claimed',
    'stranger',
    'another-contact',
    'body',
    'seq',
    'frame-id',
  ]) {
    test('$invalid receipt cannot retire an authored call frame', () async {
      await sender.sendCallSignal(
        peer,
        const CallSignal(callId: 'guarded', type: CallSignalType.answer),
      );
      final held = (await aStore.pendingOutboxFrames()).single;
      final outsider = _id(3);
      if (invalid == 'another-contact') {
        await aStore.upsertContact(
          Contact(nodeId: outsider, status: ContactStatus.accepted),
        );
      }
      a.rt.add(
        InboundMessage(
          src: const {'stranger', 'another-contact'}.contains(invalid)
              ? outsider
              : peer,
          payload: WireEnvelope(
            WireKind.ack,
            invalid == 'body' ? 'unexpected' : '',
            id: held.frameId,
            seq: invalid == 'seq' ? 4 : null,
            frameId: invalid == 'frame-id' ? 'nested' : null,
          ).encode(),
          provenance: invalid == 'claimed'
              ? SenderProvenance.claimed
              : SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();
      expect((await aStore.pendingOutboxFrames()).map((f) => f.frameId), [
        held.frameId,
      ]);
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.ack(held.frameId).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();
      expect(await aStore.pendingOutboxFrames(), isEmpty);
    });
  }

  test(
    'call prefix cannot authorize realtime ACK of another wire kind',
    () async {
      const fid = 'call:looks-like-a-call:answer:recipient';
      await sender.sendDurable(
        peer,
        fid,
        const WireEnvelope.message('must stay durable'),
      );
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.ack(fid).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();
      expect((await aStore.pendingOutboxFrames()).map((f) => f.frameId), [fid]);
    },
  );

  test(
    'fast receipt before enqueue is not resurrected by the later write',
    () async {
      await sender.dispose();
      await aStore.close();
      final held = _HeldStore();
      aStore = held;
      await held.open(password: 'fixture');
      await held.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      sender = MessagingService(a, held)..start();
      a.other = b;
      b.other = a;
      addTearDown(() {
        if (!held.released.isCompleted) held.released.complete();
      });
      final send = sender.sendCallSignal(
        peer,
        const CallSignal(callId: 'early', type: CallSignalType.answer),
      );
      await held.entered.future;
      await pumpEventQueue();
      expect(b.receipts, isNotEmpty);
      expect(await held.pendingOutboxFrames(), isEmpty);
      held.released.complete();
      await send;
      await pumpEventQueue();
      expect(await held.pendingOutboxFrames(), isEmpty);
    },
  );

  for (final skip in ['anonymous', 'claimed', 'reply-block']) {
    test('$skip delivery retains its ordinary receipt posture', () async {
      if (skip == 'anonymous') {
        await sender.dispose();
        sender = MessagingService(a, aStore, anonymous: true)..start();
      }
      sender.onCallSignal = (_, _) {};
      a.blockOrdinaryAck = true;
      final fid = 'call:posture:answer:${me.hex}';
      a.rt.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'posture',
              type: CallSignalType.answer,
            ).encode(),
          ).withFrameId(fid).encode(),
          provenance: skip == 'claimed'
              ? SenderProvenance.claimed
              : SenderProvenance.signed,
          replyId: skip == 'reply-block' ? 11 : 0,
        ),
      );
      await pumpEventQueue();
      expect(a.receipts, isEmpty);
    });
  }

  test(
    'fast receipt targets the proven sending device at its identity endpoint',
    () async {
      sender.onCallSignal = (_, _) {};
      final device = _id(4), fid = 'call:device:answer:${me.hex}';
      a.rt.add(
        InboundMessage(
          src: peer,
          srcDevice: device,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'device',
              type: CallSignalType.answer,
            ).encode(),
          ).withFrameId(fid).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();
      expect(a.receiptDevice, device);
      expect(a.receipts.map((r) => r.id), everyElement(fid));
    },
  );
}
