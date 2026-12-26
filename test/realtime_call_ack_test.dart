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
  _Transport? other;
  bool blockOrdinaryAck = false;
  int ordinaryRoomSignals = 0;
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
    if (envelope.kind == WireKind.groupCallSignal) ordinaryRoomSignals++;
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
    final env = WireEnvelope.decode(wire);
    if (env.kind == WireKind.ack) receipts.add(env);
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
  Future<void> sendRelayRealtime(NodeId dst, Uint8List wire) =>
      sendRealtime(dst, wire);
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
