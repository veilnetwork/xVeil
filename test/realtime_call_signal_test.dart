import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/log.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/translation_model_store.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/browser_call_signal.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/model_exchange_service.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

class _CallRoute extends Fake implements NostrChatRoute {
  _CallRoute(this.peer);

  @override
  final NodeId peer;
  @override
  bool groups = false;
  @override
  Future<bool> Function()? allowEndpoints = () async => true;

  final pending = <bool Function()>[];

  @override
  Future<void> lookupCallEndpoints(
    Future<void> Function(InboundMessage) deliver, {
    required bool Function() callPending,
  }) async {
    pending.add(callPending);
  }

  @override
  Future<int> deposit(
    Uint8List wire, {
    bool Function(String frameId)? groupCurrent,
    void Function(String frameId)? onGroupRefused,
  }) async => 0;
}

class _RealtimeProbe
    implements
        VeilTransport,
        RealtimeTransport,
        DeviceRealtimeTransport,
        RelayRealtimeTransport,
        RealtimeInboundTransport {
  _RealtimeProbe(this.me);

  final NodeId me;
  final inbound = StreamController<InboundMessage>.broadcast();
  final realtimeInbound = StreamController<InboundMessage>.broadcast();
  final realtimeGate = Completer<void>();
  bool blockRealtime = false;
  final ackEntered = Completer<void>();
  final releaseAck = Completer<void>();
  bool blockAck = false;
  int normalSends = 0;
  int realtimeSends = 0;
  int relayRealtimeSends = 0;
  bool? lastRealtimeAnonymous;
  bool? lastNormalAnonymous;
  bool failSends = false;
  bool failRealtimeSends = false;
  bool failRelayRealtimeSends = false;
  NodeId? lastNormalDestination;
  NodeId? lastRealtimeDestination;
  NodeId? lastRelayRealtimeDestination;
  Uint8List? lastRealtimePayload;
  NodeId? lastRealtimeDevice;
  void Function(NodeId dst, Uint8List payload)? onNormalSend;
  void Function(NodeId dst, Uint8List payload)? onRealtimeSend;

  @override
  Future<NodeId> nodeId() async => me;

  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    normalSends++;
    lastNormalAnonymous = anonymous;
    if (failSends) throw StateError('private-peer /private/model/path');
    lastNormalDestination = dst;
    if (blockAck && WireEnvelope.decode(payload).kind == WireKind.ack) {
      if (!ackEntered.isCompleted) ackEntered.complete();
      await releaseAck.future;
    }
    onNormalSend?.call(dst, payload);
  }

  @override
  Future<void> sendRealtime(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    realtimeSends++;
    if (failSends || failRealtimeSends) {
      throw StateError('private-peer /private/model/path');
    }
    lastRealtimeDestination = dst;
    lastRealtimeAnonymous = anonymous;
    lastRealtimePayload = Uint8List.fromList(payload);
    if (blockRealtime) await realtimeGate.future;
    onRealtimeSend?.call(dst, payload);
  }

  @override
  Future<void> sendRealtimeToDevice(
    NodeId identity,
    NodeId device,
    Uint8List payload,
  ) async {
    lastRealtimeDevice = device;
    await sendRealtime(identity, payload);
  }

  @override
  Future<void> sendRelayRealtime(NodeId dst, Uint8List payload) async {
    relayRealtimeSends++;
    if (failSends || failRealtimeSends || failRelayRealtimeSends) {
      throw StateError('private-peer /private/model/path');
    }
    lastRelayRealtimeDestination = dst;
  }

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) async {}

  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}

  @override
  Stream<InboundMessage> messages() => inbound.stream;

  @override
  Stream<InboundMessage> realtimeMessages() => realtimeInbound.stream;

  @override
  Stream<int> sessionCount() => Stream.value(0);

  @override
  Future<List<PeerInfo>> peers() async => const [];

  @override
  Future<void> dispose() async {
    await inbound.close();
    await realtimeInbound.close();
  }
}

class _BoundedFallbackProbe extends _RealtimeProbe
    implements BoundedReliableTransport {
  _BoundedFallbackProbe(super.me, {this.failures = 1});

  final int failures;

  final fallbackIds = <String?>[];
  final boundedReceipts = <String?>[];
  final receiptDestinations = <NodeId>[];
  Completer<void>? holdReceipt;
  var _receipt = Completer<void>();

  Future<void> waitForReceipts(int count) async {
    while (boundedReceipts.length < count) {
      await _receipt.future.timeout(const Duration(seconds: 2));
    }
  }

  @override
  Future<void> sendBoundedReliable(NodeId dst, Uint8List payload) async {
    final envelope = WireEnvelope.decode(payload);
    if (envelope.kind == WireKind.ack) {
      boundedReceipts.add(envelope.id);
      _receipt.complete();
      _receipt = Completer<void>();
      receiptDestinations.add(dst);
      if (holdReceipt != null) await holdReceipt!.future;
    }
    fallbackIds.add(envelope.frameId);
    if (fallbackIds.length <= failures) throw StateError('local send expired');
  }
}

class _HeldOrdinaryProbe extends _RealtimeProbe {
  _HeldOrdinaryProbe(super.me);

  final ordinaryEntered = Completer<void>();
  final releaseOrdinary = Completer<void>();

  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    if (WireEnvelope.decode(payload).frameId == 'held-ordinary') {
      ordinaryEntered.complete();
      await releaseOrdinary.future;
    }
    await super.send(dst, payload, anonymous: anonymous);
  }
}

/// The same ordinary channel without advertising optional realtime features.
class _OrdinaryProbe implements VeilTransport {
  _OrdinaryProbe(this.delegate);
  final _RealtimeProbe delegate;
  @override
  Future<NodeId> nodeId() => delegate.nodeId();
  @override
  Future<void> send(NodeId dst, Uint8List payload, {bool anonymous = false}) =>
      delegate.send(dst, payload, anonymous: anonymous);
  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      delegate.sendWithReply(dst, payload);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) =>
      delegate.sendReply(replyId, payload);
  @override
  Stream<InboundMessage> messages() => delegate.messages();
  @override
  Stream<int> sessionCount() => delegate.sessionCount();
  @override
  Future<List<PeerInfo>> peers() => delegate.peers();
  @override
  Future<void> dispose() => delegate.dispose();
}

SpaceOpener _memOpener() {
  final store = FakeKvLogStore();
  return ({required password, required bool create}) => store;
}

class _BlockingOutboxStorage extends HiddenVolumeStorage {
  _BlockingOutboxStorage({this.onlyOffer = false}) : super(_memOpener());

  final bool onlyOffer;
  final enqueueEntered = Completer<void>();
  final releaseEnqueue = Completer<void>();

  @override
  Future<void> enqueueOutboxFrame(
    String frameId,
    String peerHex,
    Uint8List wire,
  ) async {
    if (!onlyOffer || frameId.contains(':offer:')) {
      if (!enqueueEntered.isCompleted) enqueueEntered.complete();
      await releaseEnqueue.future;
    }
    await super.enqueueOutboxFrame(frameId, peerHex, wire);
  }
}

class _BlockingContactStorage extends HiddenVolumeStorage {
  _BlockingContactStorage() : super(_memOpener());

  final readEntered = Completer<void>();
  final releaseRead = Completer<void>();
  bool blockReads = false;

  @override
  Future<Contact?> getContact(NodeId nodeId) async {
    if (blockReads) {
      if (!readEntered.isCompleted) readEntered.complete();
      await releaseRead.future;
    }
    return super.getContact(nodeId);
  }
}

class _ThrowOnceContactStorage extends HiddenVolumeStorage {
  _ThrowOnceContactStorage() : super(_memOpener());

  bool throwNextRead = false;

  @override
  Future<Contact?> getContact(NodeId nodeId) {
    if (throwNextRead) {
      throwNextRead = false;
      throw StateError('injected contact read failure');
    }
    return super.getContact(nodeId);
  }
}

void main() {
  late NodeId me;
  late NodeId peer;
  late _RealtimeProbe transport;
  late HiddenVolumeStorage storage;

  setUp(() async {
    diagnosticJournal.clear();
    errorJournal.clear();
    me = _id(1);
    peer = _id(2);
    transport = _RealtimeProbe(me);
    storage = HiddenVolumeStorage(_memOpener());
    await storage.open(password: 'pw', createIfMissing: true);
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    addTearDown(transport.dispose);
    addTearDown(storage.close);
  });

  for (final response in ['check', 'wrong id', 'other peer', 'silent', 'denied']) {
    test('automatic call routing with $response', () async {
      final service = MessagingService(transport, storage, anonymous: false);
      service.start();
      addTearDown(service.dispose);
      final signals = <BrowserCallSignal>[];
      final other = _id(3);
      await storage.upsertContact(
        Contact(nodeId: other, status: ContactStatus.accepted),
      );
      transport.onNormalSend = (dst, bytes) {
        expect(dst, peer);
        final signal = BrowserCallSignal.tryDecode(bytes)!;
        signals.add(signal);
        if (signal.kind != 'ring' || response == 'silent') return;
        expect(signal.probe, isTrue);
        expect(signal.video, isTrue);
        final answer = BrowserCallSignal.tryParse(jsonEncode({
          'v': 1, 'k': 'check',
          'id': response == 'wrong id' ? 'ffbbaacc-0101-4100-8000-010203040506' : signal.id,
          'token': 'aaabbbcc-0101-4100-8000-010203040506',
        }))!;
        transport.inbound.add(InboundMessage(
          src: response == 'other peer' ? other : peer,
          payload: answer.encode(),
          provenance: SenderProvenance.signed,
        ));
      };
      final web = await service.hasLiveBrowserCallPeer(peer,
        video: true, allows: () async => response != 'denied',
        isCurrent: () => true,
        timeout: Duration(milliseconds: response == 'check' ? 2000 : 100),
      );
      expect(web, response == 'check');
      expect(signals.map((s) => s.kind), [
        if (response != 'denied') 'ring',
        if (web) 'end',
      ]);
      if (web) expect(signals.last.id, signals.first.id);
      expect(await storage.loadMessages(peer.hex), isEmpty);
      expect(await storage.pendingOutboxFrames(), isEmpty);
    });
  }

  test(
    'browser calls require live authenticated consent in both directions',
    () async {
      final service = MessagingService(transport, storage, anonymous: false);
      final events = <String>[];
      final received = Completer<void>();
      service.browserCalls.listen((event) {
        final m = event.signal;
        events.add(m.kind);
        if (m.kind == 'end') received.complete();
      });
      service.start();
      addTearDown(service.dispose);
      BrowserCallSignal frame(String kind) => BrowserCallSignal.tryParse(
        jsonEncode({
          'v': 1,
          'k': kind,
          'video': false,
          'id': 'ffbbaacc-0101-4100-8000-010203040506',
        }),
      )!;
      final ring = frame('ring');
      final replay = InboundMessage(
        src: peer,
        payload: ring.encode(),
        provenance: SenderProvenance.signed,
      );
      await service.deliverInbound(replay);
      transport.inbound.add(InboundMessage(src: peer, payload: ring.encode()));
      transport.inbound.add(
        InboundMessage(
          src: _id(3),
          payload: ring.encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      transport.inbound.add(
        InboundMessage(
          src: peer,
          payload: frame('end').encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await received.future.timeout(const Duration(seconds: 3));
      expect(events, ['end']);
      expect(await storage.loadMessages(peer.hex), isEmpty);
      final count = transport.normalSends;
      expect(
        await service.sendBrowserCallSignal(
          peer,
          ring,
          allows: () async => false,
          isCurrent: () => true,
        ),
        isFalse,
      );
      expect(
        await service.sendBrowserCallSignal(
          peer,
          ring,
          allows: () async {
            await service.blockContact(peer);
            return true;
          },
          isCurrent: () => true,
        ),
        isFalse,
      );
      expect(transport.normalSends, count);
    },
  );

  for (final mode in ['direct', 'anonymous', 'relay', 'disabled']) {
    test('Nostr endpoint lookup follows the live offer only: $mode', () async {
      final service = MessagingService(
        transport,
        storage,
        anonymous: mode == 'anonymous',
      );
      addTearDown(service.dispose);
      final route = _CallRoute(peer);
      if (mode == 'disabled') route.allowEndpoints = null;
      service.nostrRouteFor = (_) => route;
      const id = 'pending-direct-offer';
      await service.sendCallSignal(
        peer,
        CallSignal(
          callId: id,
          type: CallSignalType.offer,
          posture: CallPosture.direct,
          transport: CallTransportProposal(
            mode == 'relay' ? CallTransportKind.relay : CallTransportKind.p2p,
          ),
        ),
      );
      expect(route.pending, hasLength(mode == 'direct' ? 1 : 0));
      if (mode == 'direct') expect(route.pending.single(), isTrue);
      await service.sendCallSignal(
        peer,
        const CallSignal(callId: id, type: CallSignalType.cancel),
      );
      expect(route.pending.where((pending) => pending()), isEmpty);
    });
  }

  test('cancelling while the offer is writing retires its late row', () async {
    final blocked = _BlockingOutboxStorage(onlyOffer: true);
    await blocked.open(password: 'pw', createIfMissing: true);
    await blocked.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final messaging = MessagingService(transport, blocked);
    addTearDown(() async {
      if (!blocked.releaseEnqueue.isCompleted) blocked.releaseEnqueue.complete();
      await messaging.dispose();
      await blocked.close();
    });
    const id = 'cancel-during-offer-write';
    final offering = messaging.sendCallSignal(
      peer,
      const CallSignal(callId: id, type: CallSignalType.offer),
    );
    await blocked.enqueueEntered.future;
    await messaging.sendCallSignal(
      peer,
      const CallSignal(callId: id, type: CallSignalType.cancel),
    );
    blocked.releaseEnqueue.complete();
    await offering;
    await pumpEventQueue();
    expect(
      (await blocked.pendingOutboxFrames()).map((f) => f.frameId),
      ['call:$id:cancel:${peer.hex}'],
    );
  });

  test('cancelling while an offer reads consent prevents its first send', () async {
    final blocked = _BlockingContactStorage();
    await blocked.open(password: 'pw', createIfMissing: true);
    await blocked.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final messaging = MessagingService(transport, blocked);
    addTearDown(() async {
      if (!blocked.releaseRead.isCompleted) blocked.releaseRead.complete();
      await messaging.dispose();
      await blocked.close();
    });
    blocked.blockReads = true;
    final sent = <CallSignalType>[];
    void record(NodeId _, Uint8List bytes) {
      final signal = CallSignal.tryDecode(WireEnvelope.decode(bytes).body);
      if (signal != null) sent.add(signal.type);
    }
    transport.onNormalSend = record;
    transport.onRealtimeSend = record;
    const id = 'cancel-before-first-offer';
    final offering = messaging.sendCallSignal(
      peer,
      const CallSignal(callId: id, type: CallSignalType.offer),
    );
    await blocked.readEntered.future;
    final cancelling = messaging.sendCallSignal(
      peer,
      const CallSignal(callId: id, type: CallSignalType.cancel),
    );
    blocked.releaseRead.complete();
    await Future.wait([offering, cancelling]);
    expect(sent, contains(CallSignalType.cancel));
    expect(sent, isNot(contains(CallSignalType.offer)));
    expect(
      (await blocked.pendingOutboxFrames()).map((f) => f.frameId),
      ['call:$id:cancel:${peer.hex}'],
    );
  });

  test('call retry expiry is anchored before a held consent read', () async {
    final blocked = _BlockingContactStorage();
    await blocked.open(password: 'pw', createIfMissing: true);
    await blocked.upsertContact(Contact(nodeId: peer, status: ContactStatus.accepted));
    final base = DateTime.utc(2026, 12, 9);
    var wall = base;
    var elapsed = base;
    final messaging = MessagingService(
      transport, blocked, now: () => wall, retryNow: () => elapsed,
    );
    addTearDown(() async {
      if (!blocked.releaseRead.isCompleted) blocked.releaseRead.complete();
      await messaging.dispose();
      await blocked.close();
    });
    blocked.blockReads = true;
    final sending = messaging.sendCallSignal(
      peer, const CallSignal(callId: 'consent-clock', type: CallSignalType.offer),
    );
    await blocked.readEntered.future;
    wall = wall.add(const Duration(days: 3650));
    elapsed = elapsed.add(const Duration(seconds: 10));
    blocked.releaseRead.complete();
    await sending;
    expect(await blocked.pendingOutboxFrames(), hasLength(1));

    elapsed = elapsed.add(const Duration(seconds: 20));
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await blocked.pendingOutboxFrames(), hasLength(1));

    wall = base.subtract(const Duration(days: 3650));
    elapsed = base.add(const Duration(minutes: 2, seconds: 1));
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await blocked.pendingOutboxFrames(), isEmpty);
  });

  for (final retireDuringRead in [false, true]) {
    test('handover health checks admission after reading consent '
        '(retired=$retireDuringRead)', () async {
      final blocked = _BlockingContactStorage();
      await blocked.open(password: 'pw', createIfMissing: true);
      addTearDown(blocked.close);
      await blocked.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      final messaging = MessagingService(transport, blocked);
      addTearDown(messaging.dispose);
      blocked.blockReads = true;
      var isCurrent = true;
      final sending = messaging.sendCallHealth(
        peer,
        const CallSignal(
          callId: 'handover-consent',
          type: CallSignalType.health,
        ),
        admitTransport: () => isCurrent,
      );
      try {
        await blocked.readEntered.future;
        if (retireDuringRead) isCurrent = false;
      } finally {
        blocked.releaseRead.complete();
      }
      await sending;
      final expected = retireDuringRead ? 0 : 1;
      expect(transport.realtimeSends, expected);
      expect(transport.relayRealtimeSends, expected);
      expect(transport.normalSends, 0);
    });
  }

  for (final realtime in [false, true]) {
    test('retry reaches a late call handler lane=$realtime', () async {
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      const frame = 'late-call-handler-frame';
      final wire = WireEnvelope.callSignal(
        const CallSignal(
          callId: 'late-call-handler',
          type: CallSignalType.offer,
        ).encode(),
      ).withFrameId(frame).encode();
      var acks = 0, calls = 0, declines = 0;
      transport.onNormalSend = (_, payload) {
        final envelope = WireEnvelope.decode(payload);
        if (envelope.kind == WireKind.ack && envelope.id == frame) acks++;
      };
      void inject({bool? lane}) =>
          ((lane ?? realtime) ? transport.realtimeInbound : transport.inbound)
              .add(
                InboundMessage(
                  src: peer,
                  payload: wire,
                  provenance: SenderProvenance.sessionPeer,
                  onDeclined: (_) => declines++,
                ),
              );
      inject();
      await pumpEventQueue();
      final prematureAcks = acks;
      messaging.onCallSignal = (_, _) => calls++;
      inject();
      await pumpEventQueue();
      expect(calls, 1, reason: 'missing handler must not consume the retry ID');
      expect(
        prematureAcks,
        0,
        reason: 'no call handler accepted that first copy',
      );
      expect(
        declines,
        1,
        reason: 'the carrier must retain the undelivered copy',
      );
      expect(acks, greaterThan(0));
      inject(lane: !realtime);
      await pumpEventQueue();
      expect(calls, 1, reason: 'a delivered frame still deduplicates');
      messaging.onCallSignal = null;
      inject(lane: !realtime);
      await pumpEventQueue();
      expect(calls, 1);
      expect(
        declines,
        1,
        reason: 'an accepted duplicate is not a local refusal',
      );
    });
  }

  for (final realtime in [false, true]) {
    for (final outcome in [
      'dispatch',
      'missing',
      'consent',
      'provenance',
      'duplicate',
      'malformed',
    ]) {
      test(
        'anonymous call decision evidence lane=$realtime outcome=$outcome',
        () async {
          if (outcome == 'consent') {
            await storage.upsertContact(
              Contact(nodeId: peer, status: ContactStatus.pendingOutgoing),
            );
          }
          final messaging = MessagingService(transport, storage)..start();
          addTearDown(messaging.dispose);
          var callbacks = 0;
          if (outcome != 'missing') {
            messaging.onCallSignal = (_, _) => callbacks++;
          }
          final wire = WireEnvelope.callSignal(
            outcome == 'malformed'
                ? 'PRIVATE_MALFORMED'
                : const CallSignal(
                    callId: 'PRIVATE_DIAGNOSTIC_CALL',
                    type: CallSignalType.offer,
                  ).encode(),
          ).withFrameId('PRIVATE_FRAME').encode();
          void inject() {
            final message = InboundMessage(
              src: peer,
              payload: wire,
              provenance: outcome == 'provenance'
                  ? SenderProvenance.claimed
                  : SenderProvenance.sessionPeer,
            );
            (realtime ? transport.realtimeInbound : transport.inbound).add(
              message,
            );
          }

          inject();
          await pumpEventQueue();
          if (outcome == 'duplicate') {
            inject();
            await pumpEventQueue();
          }
          expect(
            callbacks,
            outcome == 'dispatch' || outcome == 'duplicate' ? 1 : 0,
          );
          final report = diagnosticJournal.toJson();
          final decisions = (report['events'] as List)
              .where((e) => e['event'] == 'callSignalDecision')
              .toList();
          final stage = switch (outcome) {
            'dispatch' => 8,
            'missing' => 7,
            'consent' => 4,
            'provenance' => 3,
            'duplicate' => 6,
            _ => 2,
          };
          if (kDiagnosticReportEnabled) {
            expect(
              decisions.map((e) => e['values']),
              contains(
                equals({
                  'code': outcome == 'malformed'
                      ? -1
                      : CallSignalType.offer.index,
                  'state': stage,
                  'transport': realtime ? 1 : 0,
                  'direction': 1,
                }),
              ),
            );
          } else {
            expect(decisions, isEmpty);
          }
          final encoded = jsonEncode(report);
          expect(encoded, isNot(contains('PRIVATE_')));
          expect(encoded, isNot(contains(peer.hex)));
        },
      );
    }
  }

  for (final accepted in [false, true]) {
    test('anonymous outgoing call decision accepted=$accepted', () async {
      if (!accepted) {
        await storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.pendingOutgoing),
        );
      }
      final messaging = MessagingService(transport, storage);
      addTearDown(messaging.dispose);
      await messaging.sendCallSignal(
        peer,
        const CallSignal(
          callId: 'PRIVATE_OUTGOING_CALL',
          type: CallSignalType.offer,
        ),
      );
      final report = diagnosticJournal.toJson();
      final decisions = (report['events'] as List)
          .where((e) => e['event'] == 'callSignalDecision')
          .toList();
      if (kDiagnosticReportEnabled) {
        expect(
          decisions.map((e) => e['values']),
          contains(
            equals({
              'code': CallSignalType.offer.index,
              'state': 0,
              'transport': -1,
              'direction': 0,
            }),
          ),
        );
        expect(
          decisions.any((e) => (e['values'] as Map)['state'] == 4),
          !accepted,
        );
      } else {
        expect(decisions, isEmpty);
      }
      expect(jsonEncode(report), isNot(contains('PRIVATE_')));
      expect(jsonEncode(report), isNot(contains(peer.hex)));
    });
  }

  for (final anonymous in [false, true]) {
    test('model inventory reaches ordinary receiver with realtime transport '
        '(anonymous=$anonymous)', () async {
      final otherTransport = _RealtimeProbe(peer);
      final otherStorage = HiddenVolumeStorage(_memOpener());
      await otherStorage.open(password: 'pw', createIfMissing: true);
      await otherStorage.upsertContact(
        Contact(nodeId: me, status: ContactStatus.accepted),
      );
      final left = MessagingService(transport, storage, anonymous: anonymous)
        ..start();
      final right = MessagingService(
        otherTransport,
        otherStorage,
        anonymous: anonymous,
      )..start();
      // An endpoint pinned for a call is one device, whereas model discovery
      // asks the contact identity and must not inherit that device's address.
      left.routeFor = (dst) => dst == peer ? _id(3) : null;
      right.routeFor = (dst) => dst == me ? _id(4) : null;
      addTearDown(otherStorage.close);
      addTearDown(otherTransport.dispose);
      addTearDown(right.dispose);
      addTearDown(left.dispose);
      void link(_RealtimeProbe from, _RealtimeProbe to) {
        InboundMessage message(Uint8List wire) => InboundMessage(
          src: from.me,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        );
        from.onNormalSend = (dst, wire) {
          if (dst == to.me) to.inbound.add(message(wire));
        };
        from.onRealtimeSend = (_, wire) =>
            to.realtimeInbound.add(message(wire));
      }

      link(transport, otherTransport);
      link(otherTransport, transport);
      final root = Directory.systemTemp.createTempSync('xveil-live-inventory');
      addTearDown(() => root.deleteSync(recursive: true));
      final pair = Directory('${root.path}/ru-en')..createSync();
      for (final name in kPairFiles) {
        File('${pair.path}/$name').writeAsStringSync('$name fixture');
      }
      final requester = ModelExchangeService(
        messaging: left,
        storage: storage,
        translateRoot: () async => null,
        speechRoot: () async => null,
      );
      final responder = ModelExchangeService(
        messaging: right,
        storage: otherStorage,
        translateRoot: () async => root,
        speechRoot: () async => null,
      );
      addTearDown(requester.dispose);
      addTearDown(responder.dispose);
      final response = requester.answers.first;
      await requester.ask([peer]);
      final answer = await response.timeout(const Duration(seconds: 2));
      expect(answer.peer, peer);
      expect(answer.offers.single.label, 'ru → en');
      expect(transport.normalSends, 1);
      expect(otherTransport.normalSends, 1);
      expect(transport.lastNormalDestination, peer);
      expect(otherTransport.lastNormalDestination, me);
      expect(transport.lastNormalAnonymous, anonymous);
      expect(otherTransport.lastNormalAnonymous, anonymous);
      expect(transport.realtimeSends + transport.relayRealtimeSends, 0);
      expect(
        otherTransport.realtimeSends + otherTransport.relayRealtimeSends,
        0,
      );
      expect(await storage.pendingOutboxFrames(), isEmpty);
      expect(await otherStorage.pendingOutboxFrames(), isEmpty);
      final counts = diagnosticJournal.toJson()['counts'] as Map;
      expect(counts['callSignalSent'] ?? 0, 0);
      expect(counts['callSignalReceived'] ?? 0, 0);
      expect(
        counts['modelInventorySent'] ?? 0,
        kDiagnosticReportEnabled ? 2 : 0,
      );
      expect(
        counts['modelInventoryReceived'] ?? 0,
        kDiagnosticReportEnabled ? 2 : 0,
      );
    });
  }

  for (final realtime in [false, true]) {
    for (final anonymous in [false, true]) {
      for (final fails in [false, true]) {
        test(
          'call health keeps its own evidence and error contract '
          '(realtime=$realtime, anonymous=$anonymous, fails=$fails)',
          () async {
            final messaging = MessagingService(
              realtime ? transport : _OrdinaryProbe(transport),
              storage,
              anonymous: anonymous,
            );
            addTearDown(messaging.dispose);
            transport.failSends = fails;
            final send = messaging.sendCallSignal(
              peer,
              const CallSignal(
                callId: 'private-call-id',
                type: CallSignalType.health,
              ),
            );
            if (anonymous && fails) {
              await expectLater(send, throwsStateError);
            } else {
              await send;
            }
            final counts = diagnosticJournal.toJson()['counts'] as Map;
            final attempts = realtime && !anonymous ? 2 : 1;
            expect(
              counts[fails ? 'callSignalFailed' : 'callSignalSent'] ?? 0,
              kDiagnosticReportEnabled ? attempts : 0,
            );
            expect(
              counts[fails ? 'callSignalSent' : 'callSignalFailed'] ?? 0,
              0,
            );
            expect(counts['p2pBootstrapSent'] ?? 0, 0);
            expect(counts['modelInventorySent'] ?? 0, 0);
            final report = diagnosticJournal.toJson().toString();
            expect(report, isNot(contains('private-call-id')));
          },
        );
      }
    }
  }

  for (final anonymous in [false, true]) {
    test('failed inventory is live-only best effort and not a call failure '
        '(anonymous=$anonymous)', () async {
      final messaging = MessagingService(
        transport,
        storage,
        anonymous: anonymous,
      );
      addTearDown(messaging.dispose);
      transport.failSends = true;
      await messaging.sendModelInventoryRequest(peer);
      final counts = diagnosticJournal.toJson()['counts'] as Map;
      expect(
        counts['modelInventoryFailed'] ?? 0,
        kDiagnosticReportEnabled ? 1 : 0,
      );
      expect(counts['callSignalFailed'] ?? 0, 0);
      expect(transport.normalSends, 1);
      expect(transport.realtimeSends + transport.relayRealtimeSends, 0);
      expect(await storage.pendingOutboxFrames(), isEmpty);
    });
  }

  for (final fails in [false, true]) {
    test(
      'P2P bootstrap ${fails ? 'failure' : 'success'} is not call evidence',
      () async {
        final messaging = MessagingService(transport, storage);
        addTearDown(messaging.dispose);
        transport.failSends = fails;
        await messaging.sendP2PEndpoints(
          peer,
          'private-endpoints',
          sentAtMs: 1,
        );
        await pumpEventQueue();
        final counts = diagnosticJournal.toJson()['counts'] as Map;
        expect(counts['callSignalSent'] ?? 0, 0);
        expect(counts['callSignalFailed'] ?? 0, 0);
        expect(
          counts[fails ? 'p2pBootstrapFailed' : 'p2pBootstrapSent'] ?? 0,
          kDiagnosticReportEnabled ? 3 : 0,
        );
        final report = errorJournal.toJson(
          platform: 'test',
          osVersion: 'test',
          appVersion: 'test',
          phase: 'ready',
          diagnostics: diagnosticJournal,
          includeTimestamps: false,
        );
        expect(report, isNot(contains('private-peer')));
        expect(report, isNot(contains('/private/model/path')));
        expect(report, isNot(contains('private-endpoints')));
        final errors = (jsonDecode(report) as Map)['errors'] as List;
        expect(errors.where((e) => e['kind'] == 'call-signal-send'), isEmpty);
        if (fails && kDiagnosticReportEnabled) {
          expect(errors.any((e) => e['kind'] == 'p2p-bootstrap-send'), isTrue);
        }
      },
    );
  }

  test('realtime endpoint arrivals are not call signal arrivals', () async {
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(messaging.dispose);
    var endpoints = 0;
    messaging.onP2PEndpoints = (_, _) => endpoints++;
    transport.realtimeInbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.p2pEndpoints('private-endpoints').encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    expect(endpoints, 1);
    final counts = diagnosticJournal.toJson()['counts'] as Map;
    expect(counts['callSignalReceived'] ?? 0, 0);
    expect(
      counts['p2pBootstrapReceived'] ?? 0,
      kDiagnosticReportEnabled ? 1 : 0,
    );
  });

  test(
    'unrecognized realtime payloads do not manufacture call evidence',
    () async {
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      for (final bytes in [
        Uint8List.fromList([0xff]),
        const WireEnvelope.modelInventoryRequest().encode(),
      ]) {
        transport.realtimeInbound.add(
          InboundMessage(
            src: peer,
            payload: bytes,
            provenance: SenderProvenance.sessionPeer,
          ),
        );
      }
      await pumpEventQueue();
      // Both frames enter and settle on the realtime lane before decoding
      // can rule out a call. No other event should be attributed to them.
      expect(diagnosticJournal.toJson()['counts'], {
        if (kDiagnosticReportEnabled) 'realtimeInboundAdmission': 4,
      });
    },
  );

  for (final realtime in [false, true]) {
    for (final ownDevice in [false, true]) {
      test('an unproven offer cannot ring or consume its proven copy '
          '(realtime=$realtime, ownDevice=$ownDevice)', () async {
        final messaging = MessagingService(transport, storage)..start();
        addTearDown(messaging.dispose);
        messaging.isOwnDevice = (p) async => ownDevice && p == peer;
        final received = <CallSignal>[];
        messaging.onCallSignal = (_, signal) => received.add(signal);
        final wire = WireEnvelope.callSignal(
          const CallSignal(
            callId: 'unproven-offer',
            type: CallSignalType.offer,
          ).encode(),
        ).withFrameId('unproven-offer-id').encode();
        final stream = realtime ? transport.realtimeInbound : transport.inbound;
        final before = transport.normalSends;
        stream.add(InboundMessage(src: peer, payload: wire));
        await pumpEventQueue();
        expect(received, isEmpty, reason: 'a contact name is not sender proof');
        expect(transport.normalSends, before, reason: 'a claim must not ACK');
        stream.add(
          InboundMessage(
            src: peer,
            payload: wire,
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        await pumpEventQueue();
        expect(received.map((s) => s.type), [CallSignalType.offer]);
      });
    }
    for (final type in [
      CallSignalType.cancel,
      CallSignalType.end,
      CallSignalType.answerSelected,
    ]) {
      test('unproven early ${type.name} cannot suppress its proven copy '
          '(realtime=$realtime)', () async {
        final messaging = MessagingService(transport, storage)..start();
        addTearDown(messaging.dispose);
        final received = <CallSignal>[];
        messaging.onCallSignal = (_, signal) => received.add(signal);
        final wire = WireEnvelope.callSignal(
          CallSignal(callId: 'early-ending', type: type).encode(),
        ).withFrameId('early-ending-${type.name}').encode();
        final stream = realtime ? transport.realtimeInbound : transport.inbound;
        final before = transport.normalSends;
        stream.add(InboundMessage(src: peer, payload: wire));
        await pumpEventQueue();
        expect(received, isEmpty);
        expect(transport.normalSends, before, reason: 'a claim must not ACK');
        stream.add(
          InboundMessage(
            src: peer,
            payload: wire,
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        await pumpEventQueue();
        expect(received.map((s) => s.type), [type]);
      });
    }
    for (final relayed in [false, true]) {
      test('active call bearer still admits an unproven ending '
          '(realtime=$realtime, relayed=$relayed)', () async {
        final sibling = _id(3);
        final messaging = MessagingService(transport, storage)..start();
        addTearDown(messaging.dispose);
        messaging.isOwnDevice = (p) async => p == sibling;
        messaging.acceptsCallDeviceSignal = (p, s) =>
            p == peer && s.callId == 'live-call' && s.onBehalfOf == null;
        final received = <CallSignal>[];
        messaging.onCallSignal = (_, signal) => received.add(signal);
        final signal = CallSignal(
          callId: 'live-call',
          type: CallSignalType.cancel,
          onBehalfOf: relayed ? peer.hex : null,
        );
        (realtime ? transport.realtimeInbound : transport.inbound).add(
          InboundMessage(
            src: relayed ? sibling : peer,
            payload: WireEnvelope.callSignal(signal.encode()).encode(),
          ),
        );
        await pumpEventQueue();
        expect(received.map((s) => s.callId), ['live-call']);
        expect(received.single.onBehalfOf, signal.onBehalfOf);
      });
    }
  }

  test(
    'restored answer retries realtime and retires only after recipient ACK',
    () async {
      final sender = MessagingService(transport, storage);
      await sender.sendCallSignal(
        peer,
        const CallSignal(
          callId: 'restored-answer',
          type: CallSignalType.answer,
        ),
      );
      await sender.dispose(); // Drops the in-memory fast retry callbacks.
      final saved = (await storage.pendingOutboxFrames()).single;

      final receiverStorage = HiddenVolumeStorage(_memOpener());
      await receiverStorage.open(password: 'pw', createIfMissing: true);
      await receiverStorage.upsertContact(
        Contact(nodeId: me, status: ContactStatus.accepted),
      );
      final receiverTransport = _RealtimeProbe(peer);
      final receiver = MessagingService(receiverTransport, receiverStorage)
        ..start();
      final restored = MessagingService(transport, storage)..start();
      addTearDown(() async {
        await restored.dispose();
        await receiver.dispose();
        await receiverTransport.dispose();
        await receiverStorage.close();
      });
      final received = Completer<CallSignal>();
      var deliveries = 0;
      receiver.onCallSignal = (_, signal) {
        deliveries++;
        if (!received.isCompleted) received.complete(signal);
      };
      transport.onRealtimeSend = (dst, wire) {
        expect(dst, peer);
        expect(WireEnvelope.decode(wire).frameId, saved.frameId);
        receiverTransport.realtimeInbound.add(
          InboundMessage(
            src: me,
            payload: wire,
            provenance: SenderProvenance.sessionPeer,
          ),
        );
      };
      final realtimeBefore = transport.realtimeSends;
      final relayBefore = transport.relayRealtimeSends;
      await restored.flushOutbox(); // Ordinary sends continue to be lost.
      expect(
        (await received.future.timeout(const Duration(seconds: 1))).type,
        CallSignalType.answer,
      );
      expect(transport.realtimeSends, greaterThan(realtimeBefore));
      expect(transport.relayRealtimeSends, greaterThan(relayBefore));
      expect(await storage.pendingOutboxFrames(), hasLength(1));

      // A duplicate live copy is ACKed, but enters the call FSM only once.
      final ack = Completer<void>();
      receiverTransport.onNormalSend = (dst, wire) {
        if (WireEnvelope.decode(wire).kind != WireKind.ack) return;
        expect(dst, me);
        transport.inbound.add(
          InboundMessage(
            src: peer,
            payload: wire,
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        if (!ack.isCompleted) ack.complete();
      };
      receiverTransport.realtimeInbound.add(
        InboundMessage(
          src: me,
          payload: saved.wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await ack.future.timeout(const Duration(seconds: 1));
      for (var i = 0; i < 50; i++) {
        if ((await storage.pendingOutboxFrames()).isEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await storage.pendingOutboxFrames(), isEmpty);
      expect(deliveries, 1);
    },
  );

  for (final kind in [WireKind.p2pEndpoints, WireKind.groupCallSignal]) {
    test('restored ${kind.name} retains both realtime paths', () async {
      final envelope = kind == WireKind.p2pEndpoints
          ? const WireEnvelope.p2pEndpoints('{}')
          : WireEnvelope.groupCallSignal(
              '{}',
              sentAtMs: DateTime.now().millisecondsSinceEpoch,
            );
      await storage.enqueueOutboxFrame(
        'opaque-legacy-id',
        peer.hex,
        envelope.withFrameId('opaque-legacy-id').encode(),
      );
      final restored = MessagingService(transport, storage);
      addTearDown(restored.dispose);
      await restored.flushOutbox();
      expect(transport.realtimeSends, 1);
      expect(transport.relayRealtimeSends, 1);
      expect(transport.normalSends, 1);
      expect(WireEnvelope.decode(transport.lastRealtimePayload!).kind, kind);
      expect(await storage.pendingOutboxFrames(), hasLength(1));
    });
  }

  test(
    'restored call signals do not block one another on a stalled path',
    () async {
      transport.blockRealtime = true;
      final messaging = MessagingService(transport, storage)
        ..liveLegDeadline = const Duration(milliseconds: 100);
      addTearDown(messaging.dispose);
      addTearDown(transport.realtimeGate.complete);
      final kinds = [CallSignalType.answer, CallSignalType.end];
      final received = <CallSignalType>[];
      transport.onNormalSend = (_, wire) => received.add(
        CallSignal.tryDecode(WireEnvelope.decode(wire).body)!.type,
      );
      for (final kind in kinds) {
        final id = 'call:restored-stalled-lane:${kind.name}:${peer.hex}';
        final signal = CallSignal(
          callId: 'restored-stalled-lane',
          type: kind,
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        await storage.enqueueOutboxFrame(
          id,
          peer.hex,
          WireEnvelope.callSignal(signal.encode()).withFrameId(id).encode(),
        );
      }

      await messaging.flushOutbox();

      expect(received, kinds);
      expect(transport.realtimeSends, 2);
      expect(transport.relayRealtimeSends, 2);
      expect(await storage.pendingOutboxFrames(), hasLength(2));
    },
  );

  test('regular redrive reuses the pending path of an early call send', () {
    fakeAsync((time) {
      final transport = _RealtimeProbe(me)..blockRealtime = true;
      final storage = HiddenVolumeStorage(_memOpener());
      var now = DateTime(2026);
      final messaging = MessagingService(transport, storage, now: () => now);
      try {
        var persisted = false;
        unawaited(() async {
          await storage.open(password: 'pw', createIfMissing: true);
          await storage.upsertContact(
            Contact(nodeId: peer, status: ContactStatus.accepted),
          );
          await messaging.sendCallSignal(
            peer,
            const CallSignal(
              callId: 'shared-stalled-lane',
              type: CallSignalType.answer,
            ),
          );
          persisted = true;
        }());
        time.flushMicrotasks();
        expect(persisted, isTrue);
        expect(transport.realtimeSends, 1);

        // Make the durable row eligible without running the fast retry timer.
        now = now.add(const Duration(seconds: 1));
        var flushed = false;
        unawaited(messaging.flushOutbox().then((_) => flushed = true));
        time.flushMicrotasks();

        expect(transport.realtimeSends, 1);
        expect(transport.relayRealtimeSends, 2);
        expect(flushed, isTrue);
      } finally {
        transport.realtimeGate.complete();
        unawaited(messaging.dispose());
        unawaited(transport.dispose());
        unawaited(storage.close());
        time.flushMicrotasks();
      }
    });
  });

  for (final deviceRoute in [false, true]) {
    test('direct ${deviceRoute ? 'device' : 'identity'} recovery wakes only '
        'that contact’s queued call before its retry deadline', () {
      fakeAsync((time) {
        final probe = _HeldOrdinaryProbe(me);
        final store = HiddenVolumeStorage(_memOpener());
        var now = DateTime(2026);
        final service = MessagingService(probe, store, now: () => now);
        final other = _id(7), device = _id(8);
        if (deviceRoute) {
          service.routeFor = (dst) => dst == peer ? device : null;
        }
        final callSends = <NodeId>[];
        probe.onNormalSend = (dst, wire) {
          if (WireEnvelope.decode(wire).kind == WireKind.callSignal) {
            callSends.add(dst);
          }
        };
        try {
          unawaited(() async {
            await store.open(password: 'pw', createIfMissing: true);
            for (final dst in [peer, other]) {
              await store.upsertContact(
                Contact(nodeId: dst, status: ContactStatus.accepted),
              );
              final id = 'call:resume-dial:offer:${dst.hex}';
              final offer = CallSignal(
                callId: 'resume-dial',
                type: CallSignalType.offer,
                sentAtMs: now.millisecondsSinceEpoch,
              );
              await store.enqueueOutboxFrame(
                id,
                dst.hex,
                WireEnvelope.callSignal(
                  offer.encode(),
                ).withFrameId(id).encode(),
              );
            }
            await service.debugFlushOutboxFrames();
          }());
          time.flushMicrotasks();
          expect(callSends, unorderedEquals([peer, other]));
          now = now.add(const Duration(seconds: 1));
          unawaited(service.debugFlushOutboxFrames());
          time.flushMicrotasks();
          expect(callSends, hasLength(4));
          callSends.clear();

          // A slow ordinary frame can already own the normal flush when the
          // endpoint becomes reachable, as well as that contact's send slot.
          unawaited(() async {
            const ordinary = 'held-ordinary';
            await store.enqueueOutboxFrame(
              ordinary,
              peer.hex,
              const WireEnvelope.reconnect('').withFrameId(ordinary).encode(),
            );
            await service.debugFlushOutboxFrames();
          }());
          time.flushMicrotasks();
          expect(probe.ordinaryEntered.isCompleted, isTrue);

          now = now.add(const Duration(milliseconds: 260));
          for (var i = 0; i < 10; i++) {
            service.onDirectSessionUp(deviceRoute ? device : peer);
            time.flushMicrotasks();
          }
          expect(callSends, [peer]);
          expect(probe.releaseOrdinary.isCompleted, isFalse);
          unawaited(
            service.deliverInbound(
              InboundMessage(
                src: peer,
                provenance: SenderProvenance.sessionPeer,
                payload: WireEnvelope.ack(
                  'call:resume-dial:offer:${peer.hex}',
                ).encode(),
              ),
            ),
          );
          time.flushMicrotasks();
          now = now.add(const Duration(seconds: 1));
          service.onDirectSessionUp(deviceRoute ? device : peer);
          time.flushMicrotasks();
          expect(callSends, [peer], reason: 'an ACK retires the retry');
        } finally {
          probe.releaseOrdinary.complete();
          unawaited(service.dispose());
          unawaited(probe.dispose());
          unawaited(store.close());
          time.flushMicrotasks();
        }
      });
    });
  }

  test(
    'a stalled ordinary frame for a peer does not block their call retry',
    () async {
      final probe = _HeldOrdinaryProbe(me);
      final service = MessagingService(probe, storage)
        ..liveLegDeadline = const Duration(milliseconds: 20);
      addTearDown(probe.dispose);
      addTearDown(service.dispose);
      addTearDown(probe.releaseOrdinary.complete);
      const ordinary = 'held-ordinary';
      await storage.enqueueOutboxFrame(
        ordinary,
        peer.hex,
        const WireEnvelope.reconnect('').withFrameId(ordinary).encode(),
      );
      final initialPass = service.debugFlushOutboxFrames();
      await probe.ordinaryEntered.future.timeout(const Duration(seconds: 2));
      await initialPass;
      final id = 'call:waiting-for-peer:offer:${peer.hex}';
      final offer = CallSignal(
        callId: 'waiting-for-peer',
        type: CallSignalType.offer,
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      await storage.enqueueOutboxFrame(
        id,
        peer.hex,
        WireEnvelope.callSignal(offer.encode()).withFrameId(id).encode(),
      );
      await service.debugFlushOutboxFrames();
      expect(probe.realtimeSends, 1);
      expect(probe.relayRealtimeSends, 1);
      expect(probe.releaseOrdinary.isCompleted, isFalse);
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        unorderedEquals([ordinary, id]),
      );
    },
  );

  for (final mode in [
    'announce',
    'join',
    'heartbeat',
    'leave',
    'no groups',
    'no endpoints',
    'anonymous',
    'retired',
    'replay',
    'wrong contact',
    'route unavailable',
  ]) {
    test('room endpoint lookup follows current setup and consent: $mode', () async {
      final service = MessagingService(
        transport,
        storage,
        anonymous: mode == 'anonymous',
      );
      addTearDown(service.dispose);
      final route = _CallRoute(mode == 'wrong contact' ? _id(3) : peer)
        ..groups = mode != 'no groups';
      if (mode == 'no endpoints') route.allowEndpoints = null;
      service.nostrRouteFor = (_) {
        if (mode == 'route unavailable') throw StateError('offline');
        return route;
      };
      var current = mode != 'retired';
      final signal = GroupCallSignal(
        groupId: _id(9),
        callId: 'live-room',
        author: me,
        membershipEpoch: 1,
        type: switch (mode) {
          'join' => GroupCallSignalType.join,
          'heartbeat' => GroupCallSignalType.heartbeat,
          'leave' => GroupCallSignalType.leave,
          _ => GroupCallSignalType.announce,
        },
        media: const CallMedia(audio: true),
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        nonce: '000000000000000000000001',
        signature: Uint8List(64),
        authorPubKey: Uint8List(32),
      );
      await service.sendGroupCallSignal(
        peer, signal, 'opaque epoch-encrypted signal',
        canPublish: mode == 'replay' ? null : () => current,
      );
      if (mode == 'route unavailable') {
        expect((await storage.pendingOutboxFrames()).single.frameId, startsWith('gcall:'));
      }
      if (mode == 'announce' || mode == 'join') {
        expect(route.pending.single(), isTrue);
        current = false;
        expect(route.pending.single(), isFalse);
      } else {
        expect(route.pending, isEmpty);
      }
    });
  }

  GroupCallSignal roomSignal(GroupCallSignalType type, DateTime now) =>
      GroupCallSignal(
        groupId: _id(9),
        callId: 'room-fallback',
        author: me,
        membershipEpoch: 1,
        type: type,
        media: type.isMediaRepair ? null : const CallMedia(audio: true),
        sentAtMs: now.millisecondsSinceEpoch,
        nonce: '000000000000000000000001',
        signature: Uint8List(64),
        authorPubKey: Uint8List(32),
      );

  for (final type in [
    CallSignalType.answer,
    CallSignalType.transportInfo,
    CallSignalType.renegotiate,
  ]) {
    for (final outcome in ['early', 'ack', 'claimed', 'lost', 'rejected', 'device']) {
      test('direct $type fallback respects $outcome', () {
        fakeAsync((time) {
          final probe = _BoundedFallbackProbe(me, failures: 0)
            ..failRealtimeSends = outcome == 'rejected';
          final store = HiddenVolumeStorage(_memOpener());
          final clock = time.getClock(DateTime(2026));
          final service = MessagingService(probe, store, now: clock.now)
            ..routeFor = (_) => outcome == 'device' ? _id(3) : null;
          try {
            late String id;
            final acknowledged = outcome == 'ack' || outcome == 'early';
            if (outcome == 'early') {
              probe.onRealtimeSend = (dst, wire) {
                id = WireEnvelope.decode(wire).frameId!;
                probe.realtimeInbound.add(InboundMessage(
                  src: dst,
                  payload: WireEnvelope.ack(id).encode(),
                  provenance: SenderProvenance.sessionPeer,
                ));
              };
            }
            unawaited(() async {
              await store.open(password: 'pw', createIfMissing: true);
              await store.upsertContact(
                Contact(nodeId: peer, status: ContactStatus.accepted),
              );
              service.start();
              await service.sendCallSignal(
                peer,
                CallSignal(
                  callId: 'changing-route',
                  type: type,
                  sentAtMs: clock.now().millisecondsSinceEpoch,
                  transport: const CallTransportProposal(CallTransportKind.p2p),
                ),
              );
              if (outcome != 'early') {
                id = (await store.pendingOutboxFrames()).single.frameId;
              }
            }());
            time.flushMicrotasks();
            expect(probe.realtimeSends, 1);
            expect(probe.relayRealtimeSends, 1);
            final immediate = outcome == 'rejected' || outcome == 'device';
            expect(probe.fallbackIds, immediate ? [id] : isEmpty);
            if (outcome == 'ack' || outcome == 'claimed') {
              probe.realtimeInbound.add(InboundMessage(
                src: peer,
                payload: WireEnvelope.ack(id).encode(),
                provenance: outcome == 'ack'
                    ? SenderProvenance.sessionPeer
                    : SenderProvenance.claimed,
              ));
            }
            time.elapse(const Duration(milliseconds: 150));
            expect(probe.fallbackIds, acknowledged ? isEmpty : [id]);
            late bool empty;
            unawaited(store.pendingOutboxFrames().then((rows) {
              empty = rows.isEmpty;
            }));
            time.flushMicrotasks();
            expect(empty, acknowledged);
            time.elapse(const Duration(milliseconds: 110));
            expect(probe.fallbackIds, acknowledged ? isEmpty : [id, id]);
          } finally {
            unawaited(service.dispose());
            unawaited(probe.dispose());
            unawaited(store.close());
            time.flushMicrotasks();
          }
        });
      });
    }
  }

  for (final outcome in ['cancelled setup', 'missing receipt', 'rejection']) {
    test('direct room fallback respects $outcome', () {
      fakeAsync((time) {
        final probe = _BoundedFallbackProbe(me, failures: 0)
          ..failRealtimeSends = outcome == 'rejection';
        final store = HiddenVolumeStorage(_memOpener());
        final clock = time.getClock(DateTime(2026));
        final service = MessagingService(probe, store, now: clock.now)
          ..routeFor = (_) => null;
        try {
          var current = true;
          String? id;
          unawaited(() async {
            await store.open(password: 'pw', createIfMissing: true);
            await store.upsertContact(
              Contact(nodeId: peer, status: ContactStatus.accepted),
            );
            await service.sendGroupCallSignal(
              peer,
              roomSignal(GroupCallSignalType.join, clock.now()),
              'room join',
              canPublish: () => current,
            );
            id = (await store.pendingOutboxFrames()).single.frameId;
          }());
          time.flushMicrotasks();
          expect(id, startsWith('gcall:'));
          expect(probe.realtimeSends, 1);
          if (outcome == 'rejection') {
            expect(probe.fallbackIds, [id]);
          } else {
            expect(probe.fallbackIds, isEmpty);
          }
          current = outcome != 'cancelled setup';
          time.elapse(const Duration(milliseconds: 150));
          expect(probe.fallbackIds, current ? [id] : isEmpty);
          time.elapse(const Duration(milliseconds: 100));
          List<String>? pending;
          unawaited(
            store.pendingOutboxFrames().then((rows) {
              pending = rows.map((row) => row.frameId).toList();
            }),
          );
          time.flushMicrotasks();
          expect(
            pending,
            current ? [id] : isEmpty,
            reason: 'fast retry must retire a cancelled room setup',
          );
          if (!current) expect(probe.realtimeSends, 1);
        } finally {
          unawaited(service.dispose());
          unawaited(probe.dispose());
          unawaited(store.close());
          time.flushMicrotasks();
        }
      });
    });
  }

  test('room re-drives retry expired fallback without stacking a stalled lane', () {
    fakeAsync((time) {
      final probe = _BoundedFallbackProbe(me, failures: 2)
        ..blockRealtime = true
        ..failRelayRealtimeSends = true;
      final store = HiddenVolumeStorage(_memOpener());
      final clock = time.getClock(DateTime(2026));
      final service = MessagingService(probe, store, now: clock.now);
      try {
        String? id;
        unawaited(() async {
          await store.open(password: 'pw', createIfMissing: true);
          await store.upsertContact(
            Contact(nodeId: peer, status: ContactStatus.accepted),
          );
          await service.sendGroupCallSignal(
            peer,
            roomSignal(GroupCallSignalType.join, clock.now()),
            'room join',
          );
          id = (await store.pendingOutboxFrames()).single.frameId;
        }());
        time.flushMicrotasks();
        expect(id, startsWith('gcall:'));
        expect(probe.fallbackIds, [id]);
        time.elapse(const Duration(seconds: 1));
        expect(probe.fallbackIds, [id, id, id]);
        expect(probe.normalSends, 0);
        expect(probe.realtimeSends, 1);
        expect(probe.relayRealtimeSends, 3);
      } finally {
        probe.realtimeGate.complete();
        unawaited(service.dispose());
        unawaited(probe.dispose());
        unawaited(store.close());
        time.flushMicrotasks();
      }
    });
  });

  test('restored room control retains the bounded retry and pending row', () async {
    final probe = _BoundedFallbackProbe(me)..blockRealtime = true;
    final service = MessagingService(probe, storage);
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    addTearDown(() => probe.realtimeGate.complete());
    final id = 'gcall:room:leave:${peer.hex}';
    final envelope = WireEnvelope.groupCallSignal(
      'leave',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).withFrameId(id);
    await storage.enqueueOutboxFrame(id, peer.hex, envelope.encode());
    await service.flushOutbox().timeout(const Duration(seconds: 2));
    expect(probe.fallbackIds, [id]);
    expect(probe.normalSends, 0);
    expect(probe.realtimeSends, 1);
    expect(probe.relayRealtimeSends, 1);
    expect((await storage.pendingOutboxFrames()).single.frameId, id);
  });

  test('periodic live refresh leaves no durable invitation or ACK id', () async {
    final probe = _BoundedFallbackProbe(me, failures: 0);
    final service = MessagingService(probe, storage);
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    final invite = roomSignal(GroupCallSignalType.announce, DateTime.now());
    final refresh = invite.asLiveRefresh();
    expect(refresh.encode(), invite.encode());
    expect(GroupCallSignal.tryDecode(refresh.encode())?.liveRefresh, isFalse);
    await service.sendGroupCallSignal(peer, refresh, 'presence');
    expect(probe.fallbackIds, [null]);
    expect(probe.realtimeSends, 1);
    expect(await storage.pendingOutboxFrames(), isEmpty);
    await service.sendGroupCallSignal(peer, invite, 'invitation');
    expect((await storage.pendingOutboxFrames()).single.frameId, startsWith('gcall:'));
  });

  for (final type in [
    GroupCallSignalType.repairAudio,
    GroupCallSignalType.repairVideo,
  ]) {
    test('room repair stays live-only on both paths: $type', () async {
      final probe = _BoundedFallbackProbe(me);
      final service = MessagingService(probe, storage);
      addTearDown(probe.dispose);
      addTearDown(service.dispose);
      await service.sendGroupCallSignal(
        peer, roomSignal(type, DateTime.now()), 'repair',
      );
      expect(probe.fallbackIds, [null]);
      expect(probe.realtimeSends, 1);
      expect(await storage.pendingOutboxFrames(), isEmpty);
    });
  }

  test('room fallback observes the byte limit after wire encoding', () async {
    final probe = _BoundedFallbackProbe(me);
    final service = MessagingService(probe, storage);
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    final heartbeat = roomSignal(GroupCallSignalType.heartbeat, DateTime.now());
    await service.sendGroupCallSignal(peer, heartbeat, 'presence');
    expect(probe.fallbackIds, [null]);
    expect(probe.normalSends, 0);
    await service.sendGroupCallSignal(peer, heartbeat, 'Я' * 2048);
    expect(probe.fallbackIds, [null]);
    expect(probe.normalSends, 1);
    expect(probe.lastNormalDestination, peer);
    expect(await storage.pendingOutboxFrames(), isEmpty);
  });

  test('direct call duplicates share an outstanding contact receipt', () async {
    final probe = _BoundedFallbackProbe(me, failures: 0);
    final service = MessagingService(probe, storage)..start();
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    var dispatched = 0;
    service.onCallSignal = (_, _) => dispatched++;
    final held = probe.holdReceipt = Completer<void>();
    const id = 'call:ongoing:answer';
    final signal = InboundMessage(
      src: peer,
      provenance: SenderProvenance.sessionPeer,
      payload: WireEnvelope.callSignal(
        const CallSignal(callId: 'ongoing', type: CallSignalType.answer).encode(),
      ).withFrameId(id).encode(),
    );
    probe.realtimeInbound.add(signal);
    await pumpEventQueue();
    probe.inbound.add(signal);
    await pumpEventQueue();
    final pending = List.of(probe.boundedReceipts);
    held.complete();
    await pumpEventQueue();
    expect(pending, [id]);
    expect(probe.realtimeSends, 2);
    probe.inbound.add(signal);
    await pumpEventQueue();
    await probe.waitForReceipts(2);
    expect(probe.boundedReceipts, [id, id]);
    expect(dispatched, 1);
  });

  test(
    'overlapping room copies share only the pending contact receipt',
    () async {
      final probe = _BoundedFallbackProbe(me, failures: 0);
      final service = MessagingService(probe, storage)..start();
      addTearDown(probe.dispose);
      addTearDown(service.dispose);
      service.onGroupCallSignal = (_, _) async => true;
      final held = probe.holdReceipt = Completer<void>();
      final signal = InboundMessage(
        src: peer,
        provenance: SenderProvenance.sessionPeer,
        payload: const WireEnvelope.groupCallSignal(
          'room',
        ).withFrameId('gcall:room').encode(),
      );
      probe.realtimeInbound.add(signal);
      await pumpEventQueue();
      expect(probe.boundedReceipts, ['gcall:room']);
      probe.inbound.add(signal);
      await pumpEventQueue();
      final pending = List.of(probe.boundedReceipts);
      held.complete();
      await pumpEventQueue();
      expect(pending, ['gcall:room']);
      // Once the first attempt settles, a retry may be repairing a lost ACK.
      probe.inbound.add(signal);
      await pumpEventQueue();
      await probe.waitForReceipts(2);
      expect(probe.boundedReceipts, ['gcall:room', 'gcall:room']);
    },
  );

  test('room receipts remain independent for linked devices', () async {
    final probe = _BoundedFallbackProbe(me, failures: 0);
    final service = MessagingService(probe, storage)..start();
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    service.onGroupCallSignal = (_, _) async => true;
    final held = probe.holdReceipt = Completer<void>();
    InboundMessage signal(NodeId device) => InboundMessage(
      src: peer,
      srcDevice: device,
      provenance: SenderProvenance.sessionPeer,
      payload: const WireEnvelope.groupCallSignal(
        'room',
      ).withFrameId('gcall:room').encode(),
    );
    probe.realtimeInbound.add(signal(_id(81)));
    await pumpEventQueue();
    probe.inbound.add(signal(_id(82)));
    await pumpEventQueue();
    final pending = List.of(probe.boundedReceipts);
    held.complete();
    await pumpEventQueue();
    expect(pending, ['gcall:room', 'gcall:room']);
  });

  test('revocation cancels a spaced receipt without delaying dispatch', () async {
    final probe = _BoundedFallbackProbe(me, failures: 0);
    final service = MessagingService(probe, storage, retryNow: () => DateTime.utc(2026))
      ..start();
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    final verified = <String>[];
    service.onGroupCallSignal = (_, body) async {
      verified.add(body);
      return true;
    };
    for (final body in ['first', 'second']) {
      probe.realtimeInbound.add(InboundMessage(
        src: peer,
        provenance: SenderProvenance.sessionPeer,
        payload: WireEnvelope.groupCallSignal(body)
            .withFrameId('gcall:$body')
            .encode(),
      ));
      await pumpEventQueue();
    }
    expect(verified, ['first', 'second']);
    expect(probe.boundedReceipts, ['gcall:first']);
    await service.blockContact(peer);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(probe.boundedReceipts, ['gcall:first']);
  });

  test('room receipts keep their bounded fallback across both inbound paths', () async {
    final probe = _BoundedFallbackProbe(me);
    final service = MessagingService(probe, storage)..start();
    addTearDown(probe.dispose);
    addTearDown(service.dispose);
    final verified = <String>[];
    service.onGroupCallSignal = (_, body) async {
      verified.add(body);
      return body != 'invalid';
    };
    InboundMessage signal(String body) => InboundMessage(
      src: peer,
      provenance: SenderProvenance.sessionPeer,
      payload: WireEnvelope.groupCallSignal(body)
          .withFrameId('gcall:$body')
          .encode(),
    );

    probe.inbound.add(signal('invalid'));
    await pumpEventQueue();
    probe.inbound.add(signal('room'));
    await pumpEventQueue();
    // The first bounded attempt expired. A duplicate prompts another ACK.
    probe.inbound.add(signal('room'));
    await pumpEventQueue();
    probe.realtimeInbound.add(signal('live'));
    await pumpEventQueue();
    expect(verified, ['invalid', 'room', 'live']);
    await probe.waitForReceipts(3);
    expect(probe.boundedReceipts, ['gcall:room', 'gcall:room', 'gcall:live']);

    final ordinary = <String?>[];
    probe.onNormalSend = (_, bytes) => ordinary.add(WireEnvelope.decode(bytes).id);
    await service.deliverInbound(
      InboundMessage(
        src: peer,
        provenance: SenderProvenance.sessionPeer,
        payload: const WireEnvelope.message('chat', id: 'gcall:chat').encode(),
      ),
    );
    expect(ordinary, contains('gcall:chat'));
    expect(probe.boundedReceipts, hasLength(3));
  });

  test('group announce reaches contact while realtime cannot finish', () async {
    transport.blockRealtime = true;
    final messaging = MessagingService(transport, storage);
    addTearDown(messaging.dispose);
    messaging.routeFor = (_) => _id(3); // A cached different physical device.
    final received = <WireEnvelope>[];
    transport.onNormalSend = (_, wire) =>
        received.add(WireEnvelope.decode(wire));
    final signal = GroupCallSignal(
      groupId: _id(9),
      callId: 'group-cold',
      author: me,
      membershipEpoch: 1,
      type: GroupCallSignalType.announce,
      media: const CallMedia(audio: true),
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      nonce: '000000000000000000000001',
      signature: Uint8List(0),
      authorPubKey: Uint8List(0),
    );
    await messaging
        .sendGroupCallSignal(peer, signal, 'opaque epoch-encrypted signal')
        .timeout(const Duration(milliseconds: 500));
    await pumpEventQueue();
    expect(received.single.kind, WireKind.groupCallSignal);
    expect(transport.lastNormalDestination, peer);
    expect(transport.realtimeSends, 1);
    expect(transport.relayRealtimeSends, 1);
    expect((await storage.pendingOutboxFrames()).single.peerHex, peer.hex);
    transport.realtimeGate.complete();
  });

  test('realtime group calls keep authentication and ACK gating', () async {
    final guest = _id(3);
    final blocked = _id(4);
    await storage.upsertContact(
      Contact(nodeId: blocked, status: ContactStatus.blocked),
    );
    transport.blockAck = true;
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(() async {
      transport.releaseAck.complete();
      await messaging.dispose();
    });
    final verified = <String>[];
    final receivedConfirmation = Completer<void>();
    messaging.onGroupCallSignal = (author, body) async {
      expect(author, guest);
      verified.add(body);
      if (body == 'confirmation') receivedConfirmation.complete();
      return body != 'invalid signature';
    };

    void deliver(
      NodeId author,
      String body, {
      String? id,
      SenderProvenance provenance = SenderProvenance.sessionPeer,
    }) {
      final envelope = WireEnvelope.groupCallSignal(body);
      transport.realtimeInbound.add(
        InboundMessage(
          src: author,
          payload: (id == null ? envelope : envelope.withFrameId(id)).encode(),
          provenance: provenance,
        ),
      );
    }

    deliver(guest, 'claimed source', provenance: SenderProvenance.claimed);
    deliver(blocked, 'blocked sender');
    deliver(guest, 'foreign receipt namespace', id: 'call:unrelated');
    deliver(guest, 'invalid signature', id: 'gcall:invalid');
    await pumpEventQueue();
    expect(verified, ['invalid signature']);
    expect(transport.ackEntered.isCompleted, isFalse);

    deliver(guest, 'signed hangup', id: 'gcall:hangup');
    await transport.ackEntered.future.timeout(const Duration(seconds: 1));
    deliver(guest, 'signed hangup', id: 'gcall:hangup');
    deliver(guest, 'confirmation');
    await receivedConfirmation.future.timeout(const Duration(seconds: 1));
    expect(verified, ['invalid signature', 'signed hangup', 'confirmation']);
    expect(transport.releaseAck.isCompleted, isFalse);
  });

  for (final (type, restart) in [
    for (final signal in [
      GroupCallSignalType.announce,
      GroupCallSignalType.renegotiate,
    ])
      for (final restart in [false, true]) (signal, restart),
  ]) {
    test('retired room update cannot publish ($type, restart=$restart)', () async {
      final store = _BlockingOutboxStorage();
      await store.open(password: 'pw', createIfMissing: true);
      addTearDown(store.close);
      await store.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      final service = MessagingService(transport, store);
      addTearDown(service.dispose);
      addTearDown(() {
        if (!store.releaseEnqueue.isCompleted) store.releaseEnqueue.complete();
      });
      var current = true;
      final signal = GroupCallSignal(
        groupId: _id(9),
        callId: 'group-retiring',
        author: me,
        membershipEpoch: 1,
        type: type,
        media: const CallMedia(audio: true),
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        nonce: '000000000000000000000001',
        signature: Uint8List(64),
        authorPubKey: Uint8List(32),
      );
      transport.failSends = restart;
      final sending = service.sendGroupCallSignal(
        peer,
        signal,
        'opaque epoch-encrypted signal',
        canPublish: () => current,
      );
      await store.enqueueEntered.future;
      if (!restart) current = false;
      store.releaseEnqueue.complete();
      await sending;
      await pumpEventQueue();

      if (restart) {
        expect(await store.pendingOutboxFrames(), hasLength(1));
        await service.dispose();
        final replacement = MessagingService(transport, store);
        addTearDown(replacement.dispose);
        transport.failSends = false;
        transport.normalSends = 0;
        transport.realtimeSends = 0;
        transport.relayRealtimeSends = 0;
        await replacement.debugFlushOutboxFrames();
      } else {
        await service.debugFlushOutboxFrames();
      }
      await pumpEventQueue();
      expect(await store.pendingOutboxFrames(), isEmpty);
      expect(transport.normalSends, 0);
      expect(transport.realtimeSends, 0);
      expect(transport.relayRealtimeSends, 0);
    });
  }

  test('a call frame-id cannot move chat content into realtime', () async {
    final envelope = const WireEnvelope.reconnect('ordinary');
    await storage.enqueueOutboxFrame(
      'call:misleading:answer',
      peer.hex,
      envelope.withFrameId('call:misleading:answer').encode(),
    );
    final restored = MessagingService(transport, storage);
    addTearDown(restored.dispose);
    await restored.flushOutbox();
    expect(transport.normalSends, 1);
    expect(transport.realtimeSends, 0);
    expect(transport.relayRealtimeSends, 0);
  });

  test('blocking a contact stops its pending fast call retries', () {
    fakeAsync((time) {
      final transport = _RealtimeProbe(me);
      final storage = HiddenVolumeStorage(_memOpener());
      final messaging = MessagingService(
        transport,
        storage,
        now: time.getClock(DateTime(2026)).now,
      );
      try {
        var blocked = false;
        unawaited(() async {
          await storage.open(password: 'pw', createIfMissing: true);
          await storage.upsertContact(
            Contact(nodeId: peer, status: ContactStatus.accepted),
          );
          await messaging.sendCallSignal(
            peer,
            const CallSignal(
              callId: 'block-pending-answer',
              type: CallSignalType.answer,
            ),
          );
          await messaging.blockContact(peer);
          blocked = true;
        }());
        time.flushMicrotasks();
        expect(blocked, isTrue);
        expect(transport.realtimeSends, 1);

        time.elapse(const Duration(seconds: 2));

        expect(transport.normalSends, 1);
        expect(transport.relayRealtimeSends, 1);
        expect(transport.realtimeSends, 1);
      } finally {
        unawaited(messaging.dispose());
        unawaited(transport.dispose());
        unawaited(storage.close());
        time.flushMicrotasks();
      }
    });
  });

  test('blocked contact cannot re-drive call control on realtime', () async {
    final sender = MessagingService(transport, storage);
    await sender.sendCallSignal(
      peer,
      const CallSignal(callId: 'blocked-retry', type: CallSignalType.answer),
    );
    await sender.dispose();
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.blocked),
    );
    final restarted = MessagingService(transport, storage);
    addTearDown(restarted.dispose);
    final before = (
      transport.normalSends,
      transport.realtimeSends,
      transport.relayRealtimeSends,
    );
    await restarted.flushOutbox();
    expect((
      transport.normalSends,
      transport.realtimeSends,
      transport.relayRealtimeSends,
    ), before);
  });

  test(
    'durable call control races contact and realtime without awaiting either',
    () async {
      transport.blockRealtime = true;
      final messaging = MessagingService(transport, storage);
      addTearDown(messaging.dispose);

      await messaging
          .sendCallSignal(
            peer,
            const CallSignal(
              callId: 'fast-answer',
              type: CallSignalType.answer,
            ),
          )
          .timeout(const Duration(milliseconds: 500));

      expect(transport.realtimeSends, 1);
      expect(transport.relayRealtimeSends, 1);
      expect(
        transport.normalSends,
        1,
        reason: 'a cold call has no direct session yet, so contact must race',
      );
      expect(transport.lastRealtimeAnonymous, isFalse);
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        // Destination-bound: a fan-out owes each recipient its own row.
        contains('call:fast-answer:answer:${peer.hex}'),
      );
      transport.realtimeGate.complete();
    },
  );

  test('call answer expiry keeps the durable retry on the bounded path', () {
    fakeAsync((time) {
      final probe = _BoundedFallbackProbe(me);
      final storage = HiddenVolumeStorage(_memOpener());
      final clock = time.getClock(DateTime(2026));
      final messaging = MessagingService(probe, storage, now: clock.now);
      final id = 'call:bounded-answer:answer:${peer.hex}';
      var persisted = false;
      unawaited(() async {
        await storage.open(password: 'pw', createIfMissing: true);
        await storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
        await messaging.sendCallSignal(
          peer,
          const CallSignal(
            callId: 'bounded-answer',
            type: CallSignalType.answer,
          ),
        );
        persisted = (await storage.pendingOutboxFrames()).any(
          (frame) => frame.frameId == id,
        );
      }());
      try {
        time.flushMicrotasks();
        expect(probe.fallbackIds, [id]);
        expect(persisted, isTrue);
        time.elapse(const Duration(milliseconds: 275));
        time.flushMicrotasks();
        expect(probe.fallbackIds, [id, id]);
        expect(probe.normalSends, 0);
      } finally {
        unawaited(messaging.dispose());
        unawaited(probe.dispose());
        unawaited(storage.close());
        time.flushMicrotasks();
      }
    });
  });

  for (final (rejectContact, rejectRelay) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test('a stalled realtime path cannot hold the fast answer retries '
        '(contact rejected: $rejectContact, relay rejected: $rejectRelay)', () {
      fakeAsync((time) {
        final transport = _RealtimeProbe(me);
        final storage = HiddenVolumeStorage(_memOpener());
        final clock = time.getClock(DateTime(2026));
        transport.blockRealtime = true;
        transport.failRelayRealtimeSends = rejectRelay;
        if (rejectContact) {
          transport.onNormalSend = (_, _) =>
              throw StateError('contact rejected');
        }
        final messaging = MessagingService(transport, storage, now: clock.now);
        try {
          var persisted = false;
          unawaited(() async {
            await storage.open(password: 'pw', createIfMissing: true);
            await storage.upsertContact(
              Contact(nodeId: peer, status: ContactStatus.accepted),
            );
            await messaging.sendCallSignal(
              peer,
              const CallSignal(
                callId: 'answer-stalled-alternate',
                type: CallSignalType.answer,
              ),
            );
            persisted = true;
          }());
          time.elapse(const Duration(milliseconds: 500));

          expect(persisted, isTrue);
          expect(transport.relayRealtimeSends, 2);
          if (rejectRelay) {
            expect(transport.lastRelayRealtimeDestination, isNull);
            transport.failRelayRealtimeSends = false;
          }
          time.elapse(const Duration(milliseconds: 500));

          expect(transport.normalSends, 3);
          expect(transport.relayRealtimeSends, 3);
          expect(transport.lastRelayRealtimeDestination, peer);
          expect(
            transport.realtimeSends,
            1,
            reason: 'keep one outstanding submission on the stalled path',
          );

          transport.blockRealtime = false;
          transport.realtimeGate.complete();
          time.elapse(const Duration(seconds: 1));
          expect(
            transport.realtimeSends,
            greaterThan(1),
            reason: 'retry the path after its outstanding submission settles',
          );
        } finally {
          if (!transport.realtimeGate.isCompleted) {
            transport.realtimeGate.complete();
          }
          unawaited(messaging.dispose());
          unawaited(transport.dispose());
          unawaited(storage.close());
          time.flushMicrotasks();
        }
      });
    });
  }

  for (final rejectContact in [false, true]) {
    test('durable call live result reflects lane admission '
        '(contact rejected: $rejectContact)', () async {
      transport.failSends = rejectContact;
      transport.failRealtimeSends = true;
      final messaging = MessagingService(transport, storage);
      addTearDown(messaging.dispose);
      final callId = 'answer-admission-$rejectContact';
      final frameId = 'call:$callId:answer:${peer.hex}';

      await messaging.sendCallSignal(
        peer,
        CallSignal(callId: callId, type: CallSignalType.answer),
      );

      expect(transport.normalSends, 1);
      expect(transport.realtimeSends, 1);
      expect(transport.relayRealtimeSends, 1);
      expect((await storage.pendingOutboxFrames()).single.frameId, frameId);
      final liveResults = devLogSnapshot().lines.where(
        (line) =>
            line.contains('xVeil[durable]: live leg') &&
            line.contains('fid=$frameId '),
      );
      expect(liveResults.single, contains(rejectContact ? 'FAILED' : 'ok'));
    });
  }

  test('cold call answer keeps identity for all certificate lanes', () async {
    final device = _id(3);
    final messaging = MessagingService(transport, storage);
    addTearDown(messaging.dispose);
    messaging.pinCallReplyDevice('reply-device', peer, device);

    await messaging.sendCallSignal(
      peer,
      const CallSignal(callId: 'reply-device', type: CallSignalType.answer),
    );

    expect(transport.lastNormalDestination, peer);
    expect(transport.lastRealtimeDestination, peer);
    expect(transport.lastRelayRealtimeDestination, peer);
    expect((await storage.pendingOutboxFrames()).single.peerHex, peer.hex);

    // A cached direct route to a different device cannot receive the
    // caller's answer; the identity route remains the only valid fallback.
    messaging.routeFor = (_) => _id(4);
    await messaging.sendCallSignal(
      peer,
      const CallSignal(callId: 'reply-device', type: CallSignalType.end),
    );
    expect(transport.lastNormalDestination, peer);

    messaging.routeFor = (_) => device;
    await messaging.sendCallSignal(
      peer,
      const CallSignal(callId: 'reply-device', type: CallSignalType.cancel),
    );
    expect(transport.lastNormalDestination, peer);
  });

  for (final anonymous in [false, true]) {
    test('pinned call realtime uses its verified device and identity inbox '
        '(anonymous=$anonymous)', () async {
      final device = _id(3);
      final messaging = MessagingService(
        transport,
        storage,
        anonymous: anonymous,
      );
      addTearDown(messaging.dispose);
      messaging.pinCallReplyDevice('pinned-health', peer, device);
      const health = CallSignal(
        callId: 'pinned-health',
        type: CallSignalType.health,
      );

      // A claim without an admitted route cannot redirect the frame.
      await messaging.sendCallSignal(peer, health);
      expect(transport.lastRealtimeDevice, isNull);
      messaging.routeFor = (_) => _id(4);
      await messaging.sendCallSignal(peer, health);
      expect(transport.lastRealtimeDevice, isNull);

      messaging.routeFor = (_) => device;
      await messaging.sendCallSignal(peer, health);
      expect(transport.lastRealtimeDevice, anonymous ? null : device);
      expect(transport.lastRealtimeDestination, peer);
      expect(transport.lastRealtimeAnonymous, anonymous);
      expect(transport.lastRelayRealtimeDestination, anonymous ? null : peer);
      expect(transport.normalSends, 0);
      expect(await storage.pendingOutboxFrames(), isEmpty);
      final delivered = CallSignal.tryDecode(
        WireEnvelope.decode(transport.lastRealtimePayload!).body,
      )!;
      expect(delivered.callId, 'pinned-health');
      expect(delivered.type, CallSignalType.health);
    });
  }

  test('pinned call reply keeps its elapsed lifetime across calendar corrections',
      () async {
    final device = _id(3);
    final origin = DateTime.utc(2026, 12, 10);
    var wall = origin;
    var elapsed = origin;
    final messaging = MessagingService(
      transport,
      storage,
      now: () => wall,
      retryNow: () => elapsed,
    );
    addTearDown(messaging.dispose);
    messaging.routeFor = (_) => device;
    messaging.pinCallReplyDevice('clock-pinned-health', peer, device);
    const health = CallSignal(
      callId: 'clock-pinned-health',
      type: CallSignalType.health,
    );

    for (final interval in [
      const Duration(minutes: 2),
      const Duration(hours: 1),
      const Duration(days: 1),
      const Duration(days: 365),
      const Duration(days: 3650),
    ]) {
      for (final direction in [-1, 1]) {
        wall = origin.add(interval * direction);
        transport.lastRealtimeDevice = null;
        await messaging.sendCallSignal(peer, health);
        expect(transport.lastRealtimeDevice, device);
        expect(transport.lastRealtimeDestination, peer);
      }
    }
    elapsed = origin.add(const Duration(hours: 6));
    transport.lastRealtimeDevice = null;
    await messaging.sendCallSignal(peer, health);
    expect(transport.lastRealtimeDevice, device);
    elapsed = elapsed.add(const Duration(milliseconds: 1));
    transport.lastRealtimeDevice = null;
    await messaging.sendCallSignal(peer, health);
    expect(transport.lastRealtimeDevice, isNull);
    expect(transport.lastRealtimeDestination, peer);
  });

  test('cold offer does not seal to a cached physical route', () async {
    final messaging = MessagingService(transport, storage);
    addTearDown(messaging.dispose);
    messaging.routeFor = (_) => _id(3);

    await messaging.sendCallSignal(
      peer,
      const CallSignal(callId: 'cold-offer', type: CallSignalType.offer),
    );

    expect(transport.lastNormalDestination, peer);
    expect(transport.lastRealtimeDestination, peer);
    expect(transport.lastRelayRealtimeDestination, peer);
  });

  test('realtime call leg starts before a blocked durable enqueue', () async {
    final blockedStorage = _BlockingOutboxStorage();
    await blockedStorage.open(password: 'pw', createIfMissing: true);
    await blockedStorage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    addTearDown(blockedStorage.close);
    final messaging = MessagingService(transport, blockedStorage);
    addTearDown(messaging.dispose);

    final send = messaging.sendCallSignal(
      peer,
      const CallSignal(callId: 'storage-hol', type: CallSignalType.offer),
    );
    await blockedStorage.enqueueEntered.future.timeout(
      const Duration(milliseconds: 500),
    );

    expect(transport.realtimeSends, 1);
    expect(transport.relayRealtimeSends, 1);
    expect(
      transport.normalSends,
      1,
      reason: 'the routable cold-start leg must precede durable storage',
    );
    blockedStorage.releaseEnqueue.complete();
    await send;
  });

  test(
    'lost call control is re-driven before the periodic outbox tick',
    () async {
      final messaging = MessagingService(transport, storage);
      addTearDown(messaging.dispose);

      await messaging.sendCallSignal(
        peer,
        const CallSignal(callId: 'fast-redrive', type: CallSignalType.offer),
      );
      expect(transport.normalSends, 1);
      expect(transport.realtimeSends, 1);
      expect(transport.relayRealtimeSends, 1);

      await Future<void>.delayed(const Duration(milliseconds: 350));

      expect(transport.normalSends, 2);
      expect(transport.realtimeSends, 2);
      expect(transport.relayRealtimeSends, 2);
    },
  );

  test(
    'realtime P2P endpoint leg starts before a blocked durable enqueue',
    () async {
      final blockedStorage = _BlockingOutboxStorage();
      await blockedStorage.open(password: 'pw', createIfMissing: true);
      await blockedStorage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      addTearDown(() async {
        if (!blockedStorage.releaseEnqueue.isCompleted) {
          blockedStorage.releaseEnqueue.complete();
        }
        await blockedStorage.close();
      });
      final messaging = MessagingService(transport, blockedStorage);
      addTearDown(messaging.dispose);

      final send = messaging.sendP2PEndpoints(
        peer,
        '{"v":1,"ts":123,"e":["veil:bootstrap?test"]}',
        sentAtMs: 123,
      );
      await blockedStorage.enqueueEntered.future.timeout(
        const Duration(milliseconds: 500),
      );

      expect(transport.realtimeSends, 1);
      expect(transport.relayRealtimeSends, 1);
      expect(
        transport.normalSends,
        1,
        reason: 'cold bootstrap also races the routable contact lane',
      );
      blockedStorage.releaseEnqueue.complete();
      await send;
      expect(
        (await blockedStorage.pendingOutboxFrames()).map((f) => f.frameId),
        contains('p2p:ep:123'),
      );
    },
  );

  test(
    'anonymous realtime signaling never downgrades to clear direct send',
    () async {
      final messaging = MessagingService(transport, storage, anonymous: true);
      addTearDown(messaging.dispose);

      await messaging.sendCallSignal(
        peer,
        const CallSignal(callId: 'anon-health', type: CallSignalType.health),
      );

      expect(transport.realtimeSends, 1);
      expect(
        transport.relayRealtimeSends,
        0,
        reason: 'anonymous signaling must never use the non-onion relay path',
      );
      expect(transport.lastRealtimeAnonymous, isTrue);
      expect(transport.normalSends, 0);
      expect(await storage.pendingOutboxFrames(), isEmpty);
    },
  );

  for (final anonymous in [false, true]) {
    test('audio playout health uses realtime paths without durable work '
        '(anonymous=$anonymous)', () async {
      final messaging = MessagingService(
        transport,
        storage,
        anonymous: anonymous,
      );
      addTearDown(messaging.dispose);
      await messaging.sendCallSignal(
        peer,
        const CallSignal(
          callId: 'playout-wire',
          type: CallSignalType.health,
          audioPlayout: CallAudioPlayoutFeedback(sequence: 77, delayMs: 540),
        ),
      );
      expect(transport.normalSends, 0);
      expect(await storage.pendingOutboxFrames(), isEmpty);
      expect(transport.relayRealtimeSends, anonymous ? 0 : 1);
      expect(transport.lastRealtimeAnonymous, anonymous);
      final envelope = WireEnvelope.decode(transport.lastRealtimePayload!);
      final delivered = CallSignal.tryDecode(envelope.body)!;
      expect(delivered.sentAtMs, isNotNull);
      expect(delivered.audioPlayout!.sequence, 77);
      expect(delivered.audioPlayout!.delayMs, 540);
    });
  }

  test('live offer confirmation controls use authenticated realtime delivery', () async {
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(messaging.dispose);
    final received = <CallSignalType>[];
    messaging.onCallSignal = (_, signal) => received.add(signal.type);
    for (final type in [
      CallSignalType.offerCheck,
      CallSignalType.offerConfirmed,
    ]) {
      await messaging.sendCallHealth(
        peer,
        CallSignal(
          callId: 'fresh-call',
          type: type,
          offerCheckToken: 'deadbeef-1234-4321-9876-abcdef012345',
        ),
        admitTransport: () => true,
      );
      transport.realtimeInbound.add(InboundMessage(
        src: peer,
        payload: transport.lastRealtimePayload!,
        provenance: SenderProvenance.sessionPeer,
      ));
      await pumpEventQueue();
    }
    expect(received, [CallSignalType.offerCheck, CallSignalType.offerConfirmed]);
    expect(transport.normalSends, 0);
    expect(await storage.pendingOutboxFrames(), isEmpty);
  });

  test('relay route transition is realtime and durably re-driven', () async {
    final messaging = MessagingService(transport, storage);
    addTearDown(messaging.dispose);

    await messaging.sendCallSignal(
      peer,
      const CallSignal(
        callId: 'relay-transition',
        type: CallSignalType.transportInfo,
        transport: CallTransportProposal(CallTransportKind.relay),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(transport.realtimeSends, 1);
    expect(transport.relayRealtimeSends, 1);
    expect(transport.normalSends, 1);
    expect(
      (await storage.pendingOutboxFrames()).map((f) => f.frameId),
      contains(startsWith('call:relay-transition:transportInfo:')),
    );
  });

  test(
    'relay fallback and later direct readiness have distinct durable ids',
    () async {
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      final received = <CallTransportKind?>[];
      messaging.onCallSignal = (_, signal) =>
          received.add(signal.transport?.kind);
      final wires = <Uint8List>[];
      // Even with equal millisecond timestamps, opposite transitions differ.
      for (final kind in [CallTransportKind.relay, CallTransportKind.p2p]) {
        await messaging.sendCallSignal(
          peer,
          CallSignal(
            callId: 'late-admission',
            type: CallSignalType.transportInfo,
            transport: CallTransportProposal(kind),
            sentAtMs: 1000,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        wires.add(transport.lastRealtimePayload!);
      }
      final ids = wires
          .map((wire) => WireEnvelope.decode(wire).frameId)
          .toList();
      expect(ids.toSet().length, 2);
      for (final wire in [...wires, wires.first]) {
        transport.realtimeInbound.add(
          InboundMessage(
            src: peer,
            payload: wire,
            provenance: SenderProvenance.sessionPeer,
          ),
        );
      }
      await pumpEventQueue();
      expect(
        received,
        [CallTransportKind.relay, CallTransportKind.p2p],
        reason:
            'a new readiness must pass dedup, while a replay stays suppressed',
      );
    },
  );

  test('same-tick capture and route controls keep distinct durable ids', () async {
    final messaging = MessagingService(transport, storage);
    addTearDown(messaging.dispose);
    const at = 1000;
    for (final type in [CallSignalType.renegotiate, CallSignalType.transportInfo]) {
      for (final order in [2000, 2001]) {
        await messaging.sendCallSignal(
          peer,
          CallSignal(
            callId: 'same-tick',
            type: type,
            sentAtMs: at,
            stateOrderMs: order,
            media: type == CallSignalType.renegotiate
                ? const CallMedia(audio: true, video: true) : null,
            transport: type == CallSignalType.transportInfo
                ? const CallTransportProposal(CallTransportKind.relay) : null,
          ),
        );
      }
    }
    final frames = await storage.pendingOutboxFrames();
    expect(frames, hasLength(4));
    expect(frames.map((f) => f.frameId).toSet(), hasLength(4));
    final decoded = frames.map((f) =>
        CallSignal.tryDecode(WireEnvelope.decode(f.wire).body)!).toList();
    expect(decoded.map((s) => s.sentAtMs), everyElement(at));
    expect(decoded.map((s) => s.stateOrderMs), unorderedEquals([2000, 2001, 2000, 2001]));
  });

  test(
    'durable call dispatch and dedup progress while its device ACK is held',
    () async {
      final messaging = MessagingService(transport, storage)..start();
      final device = _id(3);
      final received = <CallSignalType>[];
      final dispatches = Completer<void>();
      messaging.onCallSignal = (source, signal) {
        expect(source, peer);
        received.add(signal.type);
        if (received.length == 2 && !dispatches.isCompleted) {
          dispatches.complete();
        }
      };
      transport.blockAck = true;
      InboundMessage incoming(CallSignalType type, String frameId) =>
          InboundMessage(
            src: peer,
            srcDevice: device,
            provenance: SenderProvenance.sessionPeer,
            payload: WireEnvelope.callSignal(
              CallSignal(callId: 'held-device-ack', type: type).encode(),
            ).withFrameId(frameId).encode(),
          );
      try {
        transport.inbound.add(incoming(CallSignalType.answer, 'answer:held'));
        await transport.ackEntered.future.timeout(const Duration(seconds: 1));
        expect(transport.lastNormalDestination, device);
        transport.inbound.add(incoming(CallSignalType.answer, 'answer:held'));
        transport.inbound.add(
          incoming(CallSignalType.transportInfo, 'route:held'),
        );
        await dispatches.future.timeout(const Duration(milliseconds: 500));
        expect(received, [CallSignalType.answer, CallSignalType.transportInfo]);
        await Future.doWhile(() async {
          if (transport.normalSends >= 3) return false;
          await Future<void>.delayed(const Duration(milliseconds: 1));
          return true;
        }).timeout(const Duration(milliseconds: 500));
        expect(
          transport.normalSends,
          3,
          reason: 'both deliveries and the duplicate still owe ACKs',
        );
      } finally {
        transport.releaseAck.complete();
        await messaging.dispose();
      }
    },
  );

  test(
    'authenticated realtime offer binds its device to the contact',
    () async {
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      final device = _id(3);
      final received = Completer<void>();
      messaging.onCallSignal = (_, _) => received.complete();
      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          srcDevice: device,
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'device-proof',
              type: CallSignalType.offer,
            ).encode(),
          ).encode(),
        ),
      );
      await received.future.timeout(const Duration(milliseconds: 500));
      expect(
        messaging.identityOfDevice(device),
        peer,
        reason: 'later file streams arrive under the proved device address',
      );
    },
  );

  test('a claimed realtime answer cannot bind a device', () async {
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(messaging.dispose);
    final device = _id(3);
    final received = Completer<void>();
    messaging.onCallSignal = (_, _) => received.complete();
    transport.realtimeInbound.add(
      InboundMessage(
        src: peer,
        srcDevice: device,
        payload: WireEnvelope.callSignal(
          const CallSignal(
            callId: 'claimed-device',
            type: CallSignalType.answer,
          ).encode(),
        ).encode(),
      ),
    );
    await received.future.timeout(const Duration(milliseconds: 500));
    expect(messaging.identityOfDevice(device), isNull);
  });

  group('endpoint receipt queue', () {
    late _BoundedFallbackProbe probe;
    late MessagingService service;
    late Completer<void> held;
    late List<String> received;
    setUp(() {
      probe = _BoundedFallbackProbe(me, failures: 0);
      held = probe.holdReceipt = Completer<void>();
      received = [];
      service = MessagingService(probe, storage)..start();
      service.onP2PEndpoints = (_, body) => received.add(body);
      addTearDown(probe.dispose);
      addTearDown(service.dispose);
      addTearDown(() {
        if (!held.isCompleted) held.complete();
      });
    });

    InboundMessage offer(String body, {NodeId? device}) => InboundMessage(
      src: peer,
      srcDevice: device,
      provenance: SenderProvenance.sessionPeer,
      payload: WireEnvelope.p2pEndpoints(
        body,
      ).withFrameId('p2p:ep:456').encode(),
    );

    test(
      'a stalled ACK does not block dispatch and only overlaps merge',
      () async {
        final first = offer('first');
        probe.inbound.add(first);
        await pumpEventQueue();
        expect(received, ['first']);
        expect(probe.boundedReceipts, ['p2p:ep:456']);
        probe.realtimeInbound.add(first);
        probe.inbound.add(offer('second'));
        await pumpEventQueue();
        expect(received, ['first', 'second']);
        expect(probe.boundedReceipts, ['p2p:ep:456']);
        held.complete();
        await pumpEventQueue();
        await probe.waitForReceipts(2);
        expect(probe.boundedReceipts, List.filled(2, 'p2p:ep:456'));
        await service.deliverInbound(first);
        expect(probe.boundedReceipts, List.filled(3, 'p2p:ep:456'));
        expect(received, ['first', 'second']);
      },
    );

    test('sibling endpoint receipts use the ordinary path to the sender', () async {
      service.selfIdentityHex = () async => peer.hex;
      service.isOwnDevice = (id) async => id == peer;
      final device = _id(81);
      final first = offer('same', device: device);
      final normal = <(NodeId, String?)>[];
      probe.onNormalSend = (dst, bytes) {
        normal.add((dst, WireEnvelope.decode(bytes).id));
      };
      held.complete();
      await service.deliverInbound(first);
      expect(normal, [(device, 'p2p:ep:456')]);
      await service.deliverInbound(first);
      expect(normal, List.filled(2, (device, 'p2p:ep:456')));
      expect(probe.boundedReceipts, isEmpty);
      expect(received, ['same']);
    });

    test('two sender devices retain independent receipts', () async {
      probe.realtimeInbound.add(offer('same', device: _id(81)));
      await pumpEventQueue();
      probe.inbound.add(offer('same', device: _id(82)));
      await pumpEventQueue();
      expect(probe.receiptDestinations, [_id(81), _id(82)]);
      expect(received, ['same']);
    });

    test('explicit delivery joins the ACK after dispatch', () async {
      var done = false;
      final delivery = service.deliverInbound(offer('first')).then((_) {
        done = true;
      });
      await pumpEventQueue();
      expect(received, ['first']);
      expect(done, isFalse);
      held.complete();
      await delivery;
      expect(done, isTrue);
    });

    test('shutdown drops waiting work and joins the active receipt', () async {
      probe.realtimeInbound.add(offer('first'));
      probe.realtimeInbound.add(offer('second'));
      await pumpEventQueue();
      expect(received, ['first', 'second']);
      expect(probe.boundedReceipts, hasLength(1));
      var closed = false;
      final closing = service.dispose().then((_) {
        closed = true;
      });
      await pumpEventQueue();
      expect(closed, isFalse);
      held.complete();
      await closing;
      expect(probe.boundedReceipts, hasLength(1));
    });

    test('a claim cannot earn a receipt or consume the real offer', () async {
      final real = offer('signed');
      final claim = InboundMessage(
        src: peer,
        payload: real.payload,
        provenance: SenderProvenance.claimed,
      );
      probe.realtimeInbound.add(claim);
      await service.deliverInbound(claim);
      await pumpEventQueue();
      expect(received, isEmpty);
      expect(probe.boundedReceipts, isEmpty);
      expect(probe.normalSends, 0);
      held.complete();
      await service.deliverInbound(real);
      expect(received, ['signed']);
      expect(probe.boundedReceipts, ['p2p:ep:456']);
    });

    test('revocation cancels the queued ACK', () async {
      probe.realtimeInbound.add(offer('first'));
      await pumpEventQueue();
      final waiting = service.deliverInbound(offer('second'));
      await pumpEventQueue();
      expect(received, ['first', 'second']);
      expect(probe.boundedReceipts, hasLength(1));
      await service.blockContact(peer);
      // The cancelled job releases its caller even with the lane still busy.
      await waiting.timeout(const Duration(seconds: 1));
      held.complete();
      await pumpEventQueue();
      expect(probe.boundedReceipts, hasLength(1));
    });
  });

  test(
    'dedup keeps device proof from an authenticated endpoint copy',
    () async {
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      final device = _id(3);
      final received = Completer<void>();
      var calls = 0;
      messaging.onP2PEndpoints = (_, _) {
        calls++;
        if (!received.isCompleted) received.complete();
      };
      final wire = WireEnvelope.p2pEndpoints(
        '{"v":1,"ts":456,"e":[]}',
      ).withFrameId('p2p:ep:device-proof').encode();
      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await received.future.timeout(const Duration(milliseconds: 500));
      expect(messaging.identityOfDevice(device), isNull);
      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          srcDevice: device,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(messaging.identityOfDevice(device), peer);
      expect(
        calls,
        1,
        reason: 'proof must survive without replaying the control event',
      );
    },
  );

  for (final firstRealtime in [true, false]) {
    test(
      'different endpoint offers with one timestamp survive cross-lane dedup '
      '(realtime first=$firstRealtime)',
      () async {
        final messaging = MessagingService(transport, storage)..start();
        addTearDown(messaging.dispose);
        final received = <String>[];
        final firstReceived = Completer<void>();
        final bothReceived = Completer<void>();
        messaging.onP2PEndpoints = (_, body) {
          received.add(body);
          if (received.length == 1) firstReceived.complete();
          if (received.length == 2) bothReceived.complete();
        };
        InboundMessage offer(NodeId device, String address) => InboundMessage(
          src: peer,
          srcDevice: device,
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.p2pEndpoints(
            '{"v":1,"ts":456,"d":"${device.hex}","e":["$address"]}',
          ).withFrameId('p2p:ep:456').encode(),
        );
        final first = offer(_id(3), 'first');
        final second = offer(_id(4), 'second');
        Future<void> deliver(
          InboundMessage message, {
          required bool realtime,
        }) async {
          if (realtime) {
            transport.realtimeInbound.add(message);
          } else {
            await messaging.deliverInbound(message);
          }
        }

        await deliver(first, realtime: firstRealtime);
        await firstReceived.future.timeout(const Duration(seconds: 1));
        await deliver(second, realtime: !firstRealtime);
        await bothReceived.future.timeout(const Duration(seconds: 1));
        await deliver(first, realtime: !firstRealtime);
        await deliver(second, realtime: !firstRealtime);
        await Future<void>.delayed(Duration.zero);
        expect(received, [
          WireEnvelope.decode(first.payload).body,
          WireEnvelope.decode(second.payload).body,
        ]);
      },
    );
  }

  test('dedicated realtime inbound stream reaches call signaling', () async {
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(messaging.dispose);
    final received = Completer<CallSignal>();
    messaging.onCallSignal = (source, signal) {
      expect(source, peer);
      if (!received.isCompleted) received.complete(signal);
    };
    const answer = CallSignal(
      callId: 'direct-control-inbound',
      type: CallSignalType.answer,
    );

    transport.realtimeInbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.callSignal(answer.encode()).encode(),
      ),
    );

    final actual = await received.future.timeout(
      const Duration(milliseconds: 500),
    );
    expect(actual.callId, answer.callId);
    expect(actual.type, answer.type);
  });

  test('inbound stream errors leave both signaling lanes listening', () async {
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(messaging.dispose);
    final received = <String>[];
    messaging.onCallSignal = (_, signal) => received.add(signal.callId);
    final lanes = {
      'ordinary': transport.inbound,
      'realtime': transport.realtimeInbound,
    };
    for (final entry in lanes.entries) {
      entry.value.addError(StateError('receive failed /private/fixture'));
      final signal = CallSignal(callId: entry.key, type: CallSignalType.answer);
      entry.value.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.callSignal(signal.encode()).encode(),
        ),
      );
    }
    await pumpEventQueue();
    expect(received, unorderedEquals(lanes.keys));
    if (kDiagnosticReportEnabled) {
      final report = diagnosticJournal.toJson();
      final counts = report['counts'] as Map;
      expect(counts['inboundStreamFailed'], 2);
      expect(jsonEncode(report), isNot(contains('/private/fixture')));
    }
  });

  test(
    'dedicated realtime inbound stream reaches P2P endpoint handler once',
    () async {
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      const body = '{"v":1,"ts":456,"e":["veil:bootstrap?accepted-peer"]}';
      final received = Completer<String>();
      var calls = 0;
      messaging.onP2PEndpoints = (source, actualBody) {
        expect(source, peer);
        calls++;
        if (!received.isCompleted) received.complete(actualBody);
      };
      final wire = WireEnvelope.p2pEndpoints(
        body,
      ).withFrameId('p2p:ep:456').encode();
      // An honest delivery: the node checked the claimed sender against the
      // authenticated peer of the session that carried the frame.
      InboundMessage honest() => InboundMessage(
        src: peer,
        payload: wire,
        provenance: SenderProvenance.sessionPeer,
      );

      transport.realtimeInbound.add(honest());

      expect(
        await received.future.timeout(const Duration(milliseconds: 500)),
        body,
      );
      transport.realtimeInbound.add(honest());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, 1, reason: 'a realtime re-drive must be deduplicated');
    },
  );

  group('a name is not an identity (X/V-01)', () {
    // veil hands the app whatever sender a frame named; since 2e5471cc it also
    // hands over how much it KNOWS about that name. Before, a frame naming an
    // accepted contact WAS that contact — any node on the network could ring
    // this phone as one, or hand it bootstrap URIs to dial.

    test(
      'an unauthenticated frame wearing a contact name does not ring',
      () async {
        final messaging = MessagingService(transport, storage)..start();
        addTearDown(messaging.dispose);
        var rings = 0;
        messaging.onCallSignal = (_, _) => rings++;

        // `peer` IS an accepted contact — that is the whole point. The only
        // thing wrong with this frame is that nothing verified who sent it.
        transport.realtimeInbound.add(
          InboundMessage(
            src: peer,
            payload: WireEnvelope.callSignal(
              const CallSignal(
                callId: 'spoofed-offer',
                type: CallSignalType.offer,
              ).encode(),
            ).encode(),
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          rings,
          0,
          reason: 'a stranger rang the phone as one of the user\'s contacts',
        );
      },
    );

    test(
      'an unauthenticated frame wearing a contact name is not dialled',
      () async {
        final messaging = MessagingService(transport, storage)..start();
        addTearDown(messaging.dispose);
        var calls = 0;
        messaging.onP2PEndpoints = (_, _) => calls++;

        transport.realtimeInbound.add(
          InboundMessage(
            src: peer,
            payload: WireEnvelope.p2pEndpoints(
              '{"v":1,"ts":111,"e":["veil:bootstrap?attacker"]}',
            ).withFrameId('p2p:ep:111').encode(),
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          calls,
          0,
          reason: 'the app would have dialled an address the attacker chose',
        );
      },
    );

    test('the session cache cannot be used to answer for the claim', () async {
      // The accepted-peer cache is primed by anything that ever looked like
      // this contact, so a check placed AFTER it would let the suspect claim
      // vouch for itself. Prime it the way production does, then spoof.
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      await messaging.sendCallSignal(
        peer,
        const CallSignal(callId: 'warm', type: CallSignalType.health),
      );
      var rings = 0;
      messaging.onCallSignal = (_, _) => rings++;

      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'cached-spoof',
              type: CallSignalType.offer,
            ).encode(),
          ).encode(),
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(rings, 0, reason: 'the warm cache answered for the attacker');
    });

    test('an honest delivery from the same contact still rings', () async {
      // The control. Same contact, same frame — the only difference is that
      // this one arrived over a session whose peer the node authenticated.
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      final received = Completer<CallSignal>();
      messaging.onCallSignal = (source, signal) {
        expect(source, peer);
        if (!received.isCompleted) received.complete(signal);
      };

      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'honest-offer',
              type: CallSignalType.offer,
            ).encode(),
          ).encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );

      final actual = await received.future.timeout(
        const Duration(milliseconds: 500),
      );
      expect(actual.callId, 'honest-offer');
    });

    test('the anonymous path is not what was closed', () async {
      // Anonymous meta-E2E is `claimed` BY DESIGN — ML-KEM proves
      // confidentiality and never origin — and veil pins that with a test so a
      // future "fix" cannot quietly shut it. It must not be shut here either:
      // call follow-ups are matched by CallService against the exact live
      // (peer, callId) it is already in, so they never needed a contact check
      // and still do not have one.
      final messaging = MessagingService(transport, storage)..start();
      addTearDown(messaging.dispose);
      final received = Completer<CallSignal>();
      messaging.onCallSignal = (_, signal) {
        if (!received.isCompleted) received.complete(signal);
      };

      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'anonymous-answer',
              type: CallSignalType.answer,
            ).encode(),
          ).encode(),
        ),
      );

      final actual = await received.future.timeout(
        const Duration(milliseconds: 500),
      );
      expect(
        actual.callId,
        'anonymous-answer',
        reason: 'an unauthenticated lane was closed wholesale, not the spoof',
      );
    });

    test('the mailbox drain is verified, so it speaks for the contact', () {
      // The one attribution this app proves for itself: the drained sender is
      // the orchestrator's crypto-verified one, not the relay's wire hint.
      expect(SenderProvenance.signed.isAuthenticated, isTrue);
      expect(SenderProvenance.sessionPeer.isAuthenticated, isTrue);
      expect(SenderProvenance.localIpc.isAuthenticated, isTrue);
      expect(SenderProvenance.claimed.isAuthenticated, isFalse);
    });

    test('an unknown wire byte reads as a claim, never as proof', () {
      expect(SenderProvenance.fromWire(0), SenderProvenance.claimed);
      expect(SenderProvenance.fromWire(1), SenderProvenance.localIpc);
      expect(SenderProvenance.fromWire(2), SenderProvenance.sessionPeer);
      expect(SenderProvenance.fromWire(3), SenderProvenance.signed);
      for (final byte in [4, 9, 0x7F, 0xFF, -1]) {
        expect(
          SenderProvenance.fromWire(byte),
          SenderProvenance.claimed,
          reason: 'byte $byte must fail CLOSED, down to a claim and never up',
        );
      }
    });
  });

  test('realtime P2P endpoints stay behind accepted-contact consent', () async {
    final messaging = MessagingService(transport, storage)..start();
    addTearDown(messaging.dispose);
    var calls = 0;
    messaging.onP2PEndpoints = (_, _) => calls++;

    transport.realtimeInbound.add(
      InboundMessage(
        src: _id(3),
        payload: WireEnvelope.p2pEndpoints(
          '{"v":1,"ts":789,"e":["veil:bootstrap?stranger"]}',
        ).withFrameId('p2p:ep:789').encode(),
      ),
    );

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(calls, 0);
    expect(transport.realtimeSends, 0, reason: 'a stranger is not ACKed');
    expect(transport.normalSends, 0, reason: 'a stranger is not ACKed');
  });

  test(
    'one failed realtime contact read does not poison later frames',
    () async {
      final flakyStorage = _ThrowOnceContactStorage();
      await flakyStorage.open(password: 'pw', createIfMissing: true);
      await flakyStorage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      final messaging = MessagingService(transport, flakyStorage)..start();
      addTearDown(messaging.dispose);
      addTearDown(flakyStorage.close);
      final received = Completer<String>();
      messaging.onP2PEndpoints = (_, body) {
        if (!received.isCompleted) received.complete(body);
      };
      flakyStorage.throwNextRead = true;

      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.p2pEndpoints(
            '{"v":1,"ts":900,"e":["veil:bootstrap?first"]}',
          ).withFrameId('p2p:ep:900').encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      const secondBody = '{"v":1,"ts":901,"e":["veil:bootstrap?second"]}';
      transport.realtimeInbound.add(
        InboundMessage(
          src: peer,
          payload: WireEnvelope.p2pEndpoints(
            secondBody,
          ).withFrameId('p2p:ep:901').encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );

      expect(
        await received.future.timeout(const Duration(milliseconds: 500)),
        secondBody,
      );
    },
  );

  test('realtime call lane bypasses a blocked ordinary inbound', () async {
    final blockedStorage = _BlockingContactStorage();
    await blockedStorage.open(password: 'pw', createIfMissing: true);
    await blockedStorage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final messaging = MessagingService(transport, blockedStorage);
    addTearDown(() async {
      if (!blockedStorage.releaseRead.isCompleted) {
        blockedStorage.releaseRead.complete();
      }
      await messaging.dispose();
      await blockedStorage.close();
    });

    // The outgoing consent check warms the bounded in-session call cache.
    await messaging.sendCallSignal(
      peer,
      const CallSignal(callId: 'warm-consent', type: CallSignalType.health),
    );
    messaging.start();
    blockedStorage.blockReads = true;
    transport.inbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.callSignal(
          const CallSignal(
            callId: 'ordinary-backlog',
            type: CallSignalType.offer,
          ).encode(),
        ).encode(),
      ),
    );
    await blockedStorage.readEntered.future.timeout(
      const Duration(milliseconds: 500),
    );

    final received = Completer<CallSignal>();
    messaging.onCallSignal = (_, signal) {
      if (!received.isCompleted) received.complete(signal);
    };
    transport.realtimeInbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.callSignal(
          const CallSignal(
            callId: 'priority-answer',
            type: CallSignalType.answer,
          ).encode(),
        ).encode(),
      ),
    );

    final actual = await received.future.timeout(
      const Duration(milliseconds: 500),
    );
    expect(actual.callId, 'priority-answer');
    expect(actual.type, CallSignalType.answer);
    blockedStorage.releaseRead.complete();
  });

  test('realtime answer never waits for an unwarmed contact read', () async {
    final blockedStorage = _BlockingContactStorage();
    await blockedStorage.open(password: 'pw', createIfMissing: true);
    await blockedStorage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final messaging = MessagingService(transport, blockedStorage)..start();
    addTearDown(() async {
      if (!blockedStorage.releaseRead.isCompleted) {
        blockedStorage.releaseRead.complete();
      }
      await messaging.dispose();
      await blockedStorage.close();
    });

    blockedStorage.blockReads = true;
    final received = Completer<CallSignal>();
    messaging.onCallSignal = (_, signal) {
      if (!received.isCompleted) received.complete(signal);
    };
    transport.realtimeInbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.callSignal(
          const CallSignal(
            callId: 'cold-cache-answer',
            type: CallSignalType.answer,
          ).encode(),
        ).encode(),
      ),
    );

    final actual = await received.future.timeout(
      const Duration(milliseconds: 500),
    );
    expect(actual.callId, 'cold-cache-answer');
    expect(actual.type, CallSignalType.answer);
    expect(blockedStorage.readEntered.isCompleted, isFalse);
  });

  test('realtime offer remains behind the durable consent gate', () async {
    final blockedStorage = _BlockingContactStorage();
    await blockedStorage.open(password: 'pw', createIfMissing: true);
    await blockedStorage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final messaging = MessagingService(transport, blockedStorage)..start();
    addTearDown(() async {
      if (!blockedStorage.releaseRead.isCompleted) {
        blockedStorage.releaseRead.complete();
      }
      await messaging.dispose();
      await blockedStorage.close();
    });

    blockedStorage.blockReads = true;
    final received = Completer<CallSignal>();
    messaging.onCallSignal = (_, signal) {
      if (!received.isCompleted) received.complete(signal);
    };
    transport.realtimeInbound.add(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.callSignal(
          const CallSignal(
            callId: 'gated-offer',
            type: CallSignalType.offer,
          ).encode(),
        ).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );

    await blockedStorage.readEntered.future.timeout(
      const Duration(milliseconds: 500),
    );
    expect(received.isCompleted, isFalse);

    blockedStorage.releaseRead.complete();
    final actual = await received.future.timeout(
      const Duration(milliseconds: 500),
    );
    expect(actual.callId, 'gated-offer');
    expect(actual.type, CallSignalType.offer);
  });
}
