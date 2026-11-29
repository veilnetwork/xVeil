import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart'
    show Contact, ContactStatus, Message, MessageStatus, MessageDirection;
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/state/mailbox_service.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

/// A transport whose live send goes NOWHERE — models two NAT'd nodes that
/// cannot reach each other directly, so the ONLY delivery path is the mailbox.
class _BlackholeTransport implements VeilTransport {
  _BlackholeTransport(this._me);
  final NodeId _me;
  final _inbound = StreamController<InboundMessage>.broadcast();
  bool throwOnSend = false;

  /// Live sends that never complete — the shape of a peer on a STALE DIRECT
  /// ADDRESS. A sibling that changed networks leaves behind an endpoint that
  /// will never answer, the node keeps working its dial ladder against it, and
  /// the blocking FFI send under it comes back when it comes back. A throw is
  /// the easy failure to survive; this is the one that has cost this project
  /// outages, because nothing downstream is written to notice it.
  bool hangOnSend = false;
  final _hung = <Completer<void>>[];

  /// Let every hung send finish, so a test does not leave the machine parked
  /// mid-send for the next one.
  void releaseHungSends() {
    for (final completer in _hung) {
      if (!completer.isCompleted) completer.complete();
    }
    _hung.clear();
  }

  /// Push an inbound frame as if it arrived over the wire (the live path goes
  /// nowhere, so this is how a test simulates receiving from a NAT'd peer).
  void inject(InboundMessage m) => _inbound.add(m);

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _inbound.stream;

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload, anonymous: true);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    if (throwOnSend) throw StateError('live route unavailable');
    if (hangOnSend) {
      final completer = Completer<void>();
      _hung.add(completer);
      await completer.future;
    }
  }

  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async => _inbound.close();
}

/// A sink whose deposits never complete while [hang] is set — the shape of a
/// relay that silently drops a PUT and answers nothing.
class _HangingSink implements MailboxSink {
  @override
  bool get isRegistered => true;

  int calls = 0;
  bool hang = true;

  @override
  bool backgroundDrainPaused = false;
  @override
  Future<void> stash({
    required NodeId recipient,
    required Uint8List payload,
    required Uint8List contentId,
  }) {
    calls++;
    if (hang) return Completer<void>().future;
    return Future.value();
  }

  @override
  void nudgeDrain() {}
  @override
  void noteActivity() {}
}

/// A sink whose every deposit fails, so the per-frame failure bookkeeping is
/// actually written.
class _FailingSink implements MailboxSink {
  @override
  bool get isRegistered => true;

  int calls = 0;

  @override
  bool backgroundDrainPaused = false;

  @override
  Future<void> stash({
    required NodeId recipient,
    required Uint8List payload,
    required Uint8List contentId,
  }) {
    calls++;
    return Future<void>.error(StateError('relay refused'));
  }

  @override
  void nudgeDrain() {}

  @override
  void noteActivity() {}
}

/// Records every stash so we can assert the offline-deposit path fired.
class _RecordingSink implements MailboxSink {
  @override
  bool get isRegistered => true;

  final stashed = <(NodeId, Uint8List)>[];
  final contentIds = <Uint8List>[];
  int nudges = 0;

  @override
  bool backgroundDrainPaused = false;
  @override
  Future<void> stash({
    required NodeId recipient,
    required Uint8List payload,
    required Uint8List contentId,
  }) async {
    stashed.add((recipient, payload));
    contentIds.add(Uint8List.fromList(contentId));
  }

  @override
  void nudgeDrain() => nudges++;

  int activityNotes = 0;
  @override
  void noteActivity() => activityNotes++;
}

SpaceOpener _memOpener() {
  final store = FakeKvLogStore();
  return ({required password, required bool create}) => store;
}

void main() {
  late NodeId a, b;
  late HiddenVolumeStorage sA;
  late MessagingService mA;
  late _BlackholeTransport tA;
  late _RecordingSink sink;
  DateTime? testClock;
  DateTime? retryClock;

  setUp(() async {
    testClock = null;
    retryClock = null;
    a = _id(1);
    b = _id(2);
    sA = HiddenVolumeStorage(_memOpener());
    await sA.open(password: 'a', createIfMissing: true);
    tA = _BlackholeTransport(a);
    mA = MessagingService(
      tA,
      sA,
      now: () => testClock ?? DateTime.now(),
      retryNow: () => retryClock ?? testClock ?? DateTime.now(),
    )..start();
    sink = _RecordingSink();
    mA.attachMailbox(sink);
  });

  // THE WEDGE REGRESSION (2026-08-16, live): the background deposit slot is
  // global and singular, so ONE stash that never completes froze every
  // mailbox deposit to every peer until restart — 70+ frames per sibling
  // durable and unmoving, the log an endless "another deposit is in flight".
  /// THE DEADLINE BOUNDS A HUNG DEPOSIT.
  ///
  /// Named for the slot until 2026-09-21, which it never touched:
  /// `sendRequest` deposits DIRECTLY, past the capacity gate, so what this has
  /// always proved is the per-deposit timeout — the first send returns because
  /// the deadline fires, not because a slot came free. The capacity gate has
  /// its own guard below.
  test('a hung deposit is abandoned at the deadline', () async {
    final hung = _HangingSink();
    mA.attachMailbox(hung);
    mA.mailboxStashDeadline = const Duration(milliseconds: 50);

    await mA.sendRequest(b, 'first — this one hangs');
    expect(hung.calls, 1);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    hung.hang = false;
    await mA.sendRequest(_id(3), 'second — must be admitted');
    // The retry backoff applies per-frame, not to the deposit path: the SECOND
    // frame has never failed and must go straight through.
    expect(hung.calls, 2, reason: 'the hung deposit was never abandoned');
  });

  /// THE CAPACITY GATE, whatever the capacity is.
  ///
  /// The background deposit path admits a bounded number at once, and the
  /// bound moved from one to three on a measurement: the single slot was busy
  /// 84% of an eighty-second window on the stand, median hold 4.3 s, with 132
  /// deferred attempts behind it. A guard written against ONE would have gone
  /// quietly vacuous at three, so this one saturates whatever ships and then
  /// asks for one more.
  test('the background deposit path admits a bounded number at once', () async {
    final hung = _HangingSink();
    mA.attachMailbox(hung);
    // Long enough that nothing is abandoned while the capacity is measured —
    // this is about the gate, not the deadline above.
    mA.mailboxStashDeadline = const Duration(seconds: 30);

    var admitted = 0;
    for (var i = 0; i < 24; i++) {
      final peer = _id(20 + i);
      await mA.acceptContact(peer);
      await mA.sendText(peer, 'filling $i');
      await pumpEventQueue();
      if (hung.calls == admitted) break; // refused: every slot is held
      admitted = hung.calls;
    }

    expect(admitted, greaterThan(0), reason: 'nothing was admitted at all');
    expect(
      admitted,
      lessThan(24),
      reason:
          'every send was admitted, so nothing bounds how many seals run at '
          'once — one slow recipient would be joined by every other',
    );
  });

  /// The failure row was dropped only on a stash SUCCESS, so a frame that
  /// failed once and was then retired — delivered live, or ACKed by the peer —
  /// kept its row for the life of the process. It stops affecting any decision
  /// after the retry window; what it goes on doing is holding memory, one
  /// entry per frame id that ever failed.
  /// A request whose deposit failed must SAY so, not look sent.
  ///
  /// Both legs of `sendRequest` had their outcome thrown away, so a request
  /// that reached neither the relay nor the peer still left the contact marked
  /// `pendingOutgoing` — which the app shows as "sent". Measured on the
  /// production network: the seal could not be made because the recipient's
  /// instance registry did not resolve, nothing was deposited, and nothing
  /// anywhere said so. This is also the one send with no retry behind it
  /// (`flushOutbox` re-stashes ACCEPTED contacts only), so the silence was
  /// permanent until somebody asked again by hand.
  test('a request whose deposit failed does not report itself sent', () async {
    mA.attachMailbox(_FailingSink());

    final deposited = await mA.sendRequest(b, 'this one goes nowhere');

    expect(
      deposited,
      isFalse,
      reason: 'the deposit threw and the caller was told it went out',
    );
  });

  /// A failed deposit does not prove the live leg failed: it can be delivered
  /// after route discovery finishes. The greeting must remain pending.
  test('the greeting remains pending when only its deposit failed', () async {
    mA.attachMailbox(_FailingSink());

    await mA.sendRequest(b, 'nothing carried this');

    final stored = await sA.loadMessages(b.hex);
    expect(stored, hasLength(1), reason: 'the greeting is kept, not dropped');
    expect(
      stored.single.status,
      MessageStatus.sending,
      reason: 'a failed relay deposit is not proof that live delivery failed',
    );
    expect(stored.single.body, 'nothing carried this');
  });

  test('acceptance releases a greeting whose deposit failed', () async {
    mA.attachMailbox(_FailingSink());
    await mA.sendRequest(b, 'arrived by the live route');
    expect((await sA.loadMessages(b.hex)).single.status, MessageStatus.sending);
    final request = (await sA.pendingOutboxFrames()).single;

    await mA.deliverInbound(
      InboundMessage(
        src: b,
        payload: WireEnvelope.accept(
          contactRequestId: WireEnvelope.decode(request.wire).contactRequestId,
        ).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );

    expect((await sA.getContact(b))?.status, ContactStatus.accepted);
    final greeting = (await sA.loadMessages(b.hex)).single;
    expect(greeting.status, MessageStatus.sent);

    await mA.deliverInbound(
      InboundMessage(
        src: b,
        payload: WireEnvelope.ack(greeting.id).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    expect((await sA.loadMessages(b.hex)).single.status, MessageStatus.delivered);
  });

  /// A retry says what happened, and a retry that lands clears the pending mark.
  ///
  /// `resendRequest` returned nothing at all, so the screen showed "Request
  /// sent" every time — on the one button a person presses BECAUSE the
  /// request did not get through (report19 XV19-M1).
  test('a resend reports its own verdict and clears the mark', () async {
    final failing = _FailingSink();
    mA.attachMailbox(failing);
    await mA.sendRequest(b, 'try one');
    expect(
      (await sA.loadMessages(b.hex)).single.status,
      MessageStatus.sending,
      reason: 'premise: the first deposit failed',
    );

    // Still failing: the retry must not claim otherwise.
    expect(
      await mA.resendRequest(b),
      isFalse,
      reason: 'a resend that deposited nothing answered "sent"',
    );

    // Now the relay works: the same greeting goes out under its own id and
    // the message stops being marked failed.
    mA.attachMailbox(sink);
    expect(
      await mA.resendRequest(b),
      isTrue,
      reason: 'a resend over a working relay must report the deposit',
    );
    final stored = await sA.loadMessages(b.hex);
    expect(stored, hasLength(1), reason: 'the retry re-uses the greeting');
    expect(
      stored.single.status,
      MessageStatus.sent,
      reason: 'a retry that landed left the error mark on the message',
    );
  });

  test('request retries use fresh relay keys but keep one wire id', () async {
    await mA.sendRequest(b, 'hello');
    await mA.resendRequest(b);
    await mA.resendRequest(b);

    expect(sink.stashed, hasLength(3));
    final wireIds = sink.stashed
        .map((entry) => WireEnvelope.decode(entry.$2).id)
        .toList();
    expect(wireIds.toSet(), hasLength(1), reason: 'one logical request');
    expect(
      sink.contentIds.map((cid) => NodeId(cid).hex).toSet(),
      hasLength(3),
      reason: 'a relay ignores a second blob stored under the same content id',
    );
    expect(mA.mailboxTrackedFrames, 1, reason: 'only the pending durable request remains');
    await mA.cancelRequest(b);
    expect(mA.mailboxTrackedFrames, 0);
  });

  /// CONTROL: the same call over a working relay reports the deposit.
  ///
  /// Without this the assertion above is satisfied by a `sendRequest` that
  /// always answers false — which would make every request look failed and
  /// tell the user nothing.
  test('CONTROL: a request that IS deposited reports it', () async {
    final deposited = await mA.sendRequest(b, 'this one lands');

    expect(deposited, isTrue, reason: 'the recording relay stored it');
    expect(sink.stashed, isNotEmpty);
  });

  test('a successful manual request retry settles its durable deposit', () async {
    await mA.sendRequest(b, 'hello');
    await mA.resendRequest(b);
    final deposits = sink.stashed.length;
    expect(deposits, 2);
    await mA.flushOutbox();
    await pumpEventQueue(times: 20);
    expect(sink.stashed, hasLength(deposits));
    await mA.cancelRequest(b);
    expect(await sA.pendingOutboxFrames(), isEmpty);
  });

  test('mailbox contact retry survives a wall clock rollback', () async {
    final start = DateTime.now();
    testClock = start;
    retryClock = start;
    expect(await mA.sendRequest(b, 'hello'), isTrue);
    expect(sink.stashed, hasLength(1));

    testClock = start.subtract(const Duration(minutes: 11));
    retryClock = start.add(const Duration(seconds: 29));
    await mA.flushOutbox();
    await pumpEventQueue();
    expect(sink.stashed, hasLength(1));

    retryClock = start.add(const Duration(seconds: 30));
    await mA.flushOutbox();
    await pumpEventQueue();
    expect(sink.stashed, hasLength(2));
    expect(sink.contentIds.last, sink.contentIds.first);
  });

  for (final kind in [WireKind.request, WireKind.accept]) {
    test('retries an unconfirmed mailbox ${kind.name} with backoff', () async {
      testClock = DateTime.now();
      addTearDown(mA.dispose);
      if (kind == WireKind.request) {
        await mA.sendRequest(b, 'the relay did not keep this request');
      } else {
        await mA.acceptContact(b);
      }
      expect(sink.stashed, hasLength(1));
      final original = (await sA.pendingOutboxFrames()).single;
      expect(WireEnvelope.decode(original.wire).kind, kind);

      Future<void> advance(Duration delay) async {
        testClock = testClock!.add(delay);
        await mA.flushOutbox();
        await pumpEventQueue();
      }

      await advance(const Duration(seconds: 29));
      expect(sink.stashed, hasLength(1));
      await advance(const Duration(seconds: 1));
      expect(sink.stashed, hasLength(2));
      expect(sink.stashed.last.$2, original.wire);
      expect(sink.contentIds.last, sink.contentIds.first);

      await advance(const Duration(seconds: 59));
      expect(sink.stashed, hasLength(2));
      await advance(const Duration(seconds: 1));
      expect(sink.stashed, hasLength(3));
      expect(sink.contentIds.last, sink.contentIds.first);

      final reply = kind == WireKind.request
          ? WireEnvelope.accept(
              contactRequestId: WireEnvelope.decode(
                original.wire,
              ).contactRequestId,
            )
          : WireEnvelope.ack(original.frameId);
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: reply.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(await sA.pendingOutboxFrames(), isEmpty);
      expect(mA.mailboxTrackedFrames, 0);
      await advance(const Duration(hours: 7));
      expect(sink.stashed, hasLength(3));
    });
  }

  test('a retired frame leaves no bookkeeping behind', () async {
    final failing = _FailingSink();
    mA.attachMailbox(failing);

    final before = mA.mailboxTrackedFrames;
    await mA.sendRequest(b, 'this deposit fails');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      failing.calls,
      greaterThan(0),
      reason: 'the deposit has to be attempted for a failure row to exist',
    );
    expect(
      mA.mailboxTrackedFrames,
      greaterThan(before),
      reason: 'the failure is remembered, which is the point of the row',
    );

    // Use the durable frame id: the greeting id deduplicates visible text,
    // while its request frame is what the peer acknowledges.
    final frame = (await sA.pendingOutboxFrames()).single;
    mA.debugRetireOutboxFrame(b.hex, frame.frameId);
    expect(
      mA.mailboxTrackedFrames,
      before,
      reason: 'a retired frame must take its bookkeeping with it',
    );
  });

  test('a connection request is deposited at the recipient mailbox', () async {
    await mA.sendRequest(b, 'hi, it is me');
    expect(sink.stashed.length, 1);
    final (recipient, payload) = sink.stashed.single;
    expect(recipient, b);
    final env = WireEnvelope.decode(payload);
    expect(env.kind, WireKind.request);
    expect(env.body, 'hi, it is me');
  });

  test('an accept is deposited at the requester mailbox', () async {
    // Simulate an inbound request from b so a has a pendingIncoming contact.
    await mA.acceptContact(b);
    expect(
      sink.stashed.any((s) {
        final env = WireEnvelope.decode(s.$2);
        return s.$1 == b && env.kind == WireKind.accept;
      }),
      isTrue,
    );
  });

  test(
    'a cloud file offer stays local when the live send throws',
    () async {
      await sA.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      final bytes = Uint8List.fromList(List.generate(300000, (i) => i % 251));
      final manifest = ContentManifest.fromBytes('cloud.bin', bytes);
      await sA.storeFile(manifest.contentId, bytes, name: manifest.name);
      await sA.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        name: 'manifest',
      );
      tA.throwOnSend = true;

      expect(await mA.shareStoredContent(b, manifest.contentId), isTrue);

      expect(sink.stashed, isEmpty);
      final sent = await sA.loadMessages(b.hex);
      expect(sent.single.fileId, manifest.contentId);
    },
  );

  test(
    'a free message to an accepted contact bypasses mailbox',
    () async {
      await mA.acceptContact(b); // marks b accepted on a's side
      sink.stashed.clear();
      await mA.sendText(b, 'first real message');
      expect(
        sink.stashed.any((s) {
          final env = WireEnvelope.decode(s.$2);
          return s.$1 == b &&
              env.kind == WireKind.message &&
              env.body == 'first real message';
        }),
        isFalse,
      );
    },
  );

  test('a durable ACK bypasses mailbox', () async {
    await mA.acceptContact(b); // b accepted on a's side
    sink.stashed.clear();
    // With no reply circuit, the ACK is queued for live retry.
    final wire = WireEnvelope.message(
      'ping',
      id: 'm1',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).encode();
    tA.inject(
      InboundMessage(
        src: b,
        payload: wire,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    expect(
      sink.stashed.any((s) {
        final env = WireEnvelope.decode(s.$2);
        return s.$1 == b && env.kind == WireKind.ack && env.id == 'm1';
      }),
      isFalse,
    );
  });

  test('a file offer uses live delivery without mailbox storage', () async {
    await mA.acceptContact(b);
    sink.stashed.clear();
    // The content manifest is kept locally for retry, not stored at a relay.
    await mA.sendFile(
      b,
      Uint8List.fromList(List.generate(200000, (i) => i & 0xff)),
      'photo.bin',
    );
    await pumpEventQueue();
    expect(
      sink.stashed.any((s) {
        final env = WireEnvelope.decode(s.$2);
        return s.$1 == b && env.kind == WireKind.contentManifest;
      }),
      isFalse,
    );
  });

  test(
    'a fast-path (reply-circuit) ACK is NOT deposited — no needless traffic',
    () async {
      await mA.acceptContact(b);
      sink.stashed.clear();
      // A first receipt that carries a live reply path (replyId != 0) acks over
      // that circuit; depositing would be wasted relay traffic. Only the durable
      // path (re-receipt / no reply path) deposits.
      final wire = WireEnvelope.message(
        'ping',
        id: 'm2',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      ).encode();
      tA.inject(
        InboundMessage(
          src: b,
          payload: wire,
          replyId: 42,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(
        sink.stashed.any((s) => WireEnvelope.decode(s.$2).kind == WireKind.ack),
        isFalse,
        reason:
            'an ack sent over a live reply circuit must not also be stashed',
      );
    },
  );

  test(
    'a new incoming message emits on the incoming stream (notifications)',
    () async {
      await mA.acceptContact(b);
      final got = <IncomingNotice>[];
      final sub = mA.incoming.listen(got.add);
      final wire = WireEnvelope.message(
        'hey there',
        id: 'n1',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      ).encode();
      tA.inject(
        InboundMessage(
          src: b,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      await sub.cancel();
      expect(got.length, 1);
      expect(got.single.from, b);
      expect(got.single.preview, 'hey there');
      expect(got.single.isFile, isFalse);
    },
  );

  test('a re-delivered (deduped) message does NOT re-emit', () async {
    await mA.acceptContact(b);
    final wire = WireEnvelope.message(
      'once',
      id: 'n2',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).encode();
    tA.inject(
      InboundMessage(
        src: b,
        payload: wire,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    // Now subscribe and re-inject the SAME id — dedup must suppress the emit.
    final got = <IncomingNotice>[];
    final sub = mA.incoming.listen(got.add);
    tA.inject(
      InboundMessage(
        src: b,
        payload: wire,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    await sub.cancel();
    expect(got, isEmpty, reason: 'a re-delivery must not re-notify');
  });

  test(
    'an ACK from a non-accepted peer cannot flip our message status',
    () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'hello');
      await pumpEventQueue();
      final sent = (await sA.loadMessages(
        b.hex,
      )).firstWhere((m) => m.body == 'hello');
      expect(sent.status, isNot(MessageStatus.delivered));

      // A stranger c (no contact, not accepted) acks our message id. The consent
      // gate must drop it — otherwise any peer could forge a delivered mark.
      final c = _id(9);
      final ack = WireEnvelope.ack(sent.id).encode();
      tA.inject(
        InboundMessage(
          src: c,
          payload: ack,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(
          b.hex,
        )).firstWhere((m) => m.id == sent.id).status,
        isNot(MessageStatus.delivered),
        reason: 'an unaccepted peer must not flip our delivery state',
      );

      // The real (accepted) peer b CAN ack it.
      tA.inject(
        InboundMessage(
          src: b,
          payload: ack,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(
          b.hex,
        )).firstWhere((m) => m.id == sent.id).status,
        MessageStatus.delivered,
      );
    },
  );

  test('an edit that drains BEFORE its message still applies (out-of-order)', () async {
    await mA.acceptContact(b);
    // The peer sent a message then edited it while we were offline. On reconnect
    // the mailbox blobs drain in arbitrary order — here the EDIT arrives first.
    // Without buffering, the edit would be dropped (its target isn't stored yet)
    // and the offline edit would silently never land.
    final edit = WireEnvelope.edit('x1', 'corrected text').encode();
    tA.inject(
      InboundMessage(
        src: b,
        payload: edit,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    // Nothing to edit yet — the op is buffered, not applied, and no ghost shows.
    expect((await sA.loadMessages(b.hex)).where((m) => m.id == 'x1'), isEmpty);

    // Now the original message arrives — the buffered edit must apply.
    final msg = WireEnvelope.message(
      'original text',
      id: 'x1',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).encode();
    tA.inject(
      InboundMessage(
        src: b,
        payload: msg,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    final stored = (await sA.loadMessages(
      b.hex,
    )).firstWhere((m) => m.id == 'x1');
    expect(
      stored.body,
      'corrected text',
      reason: 'the buffered edit must apply once its target message arrives',
    );
  });

  test(
    'a delete that drains BEFORE its message tombstones it (no resurrect)',
    () async {
      await mA.acceptContact(b);
      // The peer unsent a message while we were offline; its DEL blob drains
      // first. The message must end up unsent — order-independent deniable erase.
      final del = WireEnvelope.del('x2').encode();
      tA.inject(
        InboundMessage(
          src: b,
          payload: del,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();

      // The original arrives after the unsend — it must NOT surface.
      final msg = WireEnvelope.message(
        'secret',
        id: 'x2',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      ).encode();
      tA.inject(
        InboundMessage(
          src: b,
          payload: msg,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(
        await sA.isMessageDeleted(b.hex, 'x2'),
        isTrue,
        reason: 'a pre-message delete must leave a durable tombstone',
      );
      expect(
        (await sA.loadMessages(b.hex)).where((m) => m.body == 'secret'),
        isEmpty,
        reason: 'the unsent message must not surface even arriving after del',
      );

      // A re-delivery must stay refused (deleted stays deleted).
      tA.inject(
        InboundMessage(
          src: b,
          payload: msg,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).where((m) => m.body == 'secret'),
        isEmpty,
        reason: 're-delivery must not resurrect an unsent message',
      );
    },
  );

  test('a delete buffered before an edit wins (unsend is terminal)', () async {
    await mA.acceptContact(b);
    // Both a delete and a later edit drain before the message. The delete is
    // terminal: the message must stay unsent, not reappear with the edited text.
    tA.inject(
      InboundMessage(
        src: b,
        payload: WireEnvelope.del('x3').encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    tA.inject(
      InboundMessage(
        src: b,
        payload: WireEnvelope.edit('x3', 'revived?').encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    final msg = WireEnvelope.message(
      'original',
      id: 'x3',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).encode();
    tA.inject(
      InboundMessage(
        src: b,
        payload: msg,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    await pumpEventQueue();
    expect(await sA.isMessageDeleted(b.hex, 'x3'), isTrue);
    expect(
      (await sA.loadMessages(
        b.hex,
      )).where((m) => m.id == 'x3' && m.body.isNotEmpty),
      isEmpty,
      reason: 'a buffered delete must win over a later buffered edit',
    );
  });

  /// AN ERASE IS FORENSIC, OR IT IS NOTHING.
  ///
  /// `doc/MESSAGE-EDIT-DELETE-DESIGN.md` builds delete for a container opened
  /// under coercion: the plaintext must be gone, not hidden. A sibling that
  /// never hears about the erase keeps it readable — so the strongest act in
  /// the app left a copy exactly where the person would not look for one.
  ///
  /// Measured on the two-device stand (2026-09-21). Both variants erased on C:
  ///
  /// | | C (erased here) | D (my other device) | the peer |
  /// |---|---|---|---|
  /// | delete for me | gone | STILL THERE (4 min) | there, correctly |
  /// | delete for everyone | gone | STILL THERE (4 min) | gone in 30 s |
  group('an erased message is erased on my other devices too', () {
    test('deleting locally raises the event that tells them', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'regret this');
      final sent = (await sA.loadMessages(b.hex)).last;

      final erased = <({String peer, String id})>[];
      mA.onMessageDeleted = (peer, id) =>
          erased.add((peer: peer.hex, id: id));
      addTearDown(() => mA.onMessageDeleted = null);

      await mA.deleteMessageLocally(sent.id);
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains(sent.id)),
        reason: 'the premise: it is gone from THIS device',
      );
      expect(
        erased,
        contains((peer: b.hex, id: sent.id)),
        reason:
            'this device erased the message and told nobody, so the copy on '
            'my other device stays readable',
      );
    });

    /// The stronger act: the peer loses it, and the person's own second device
    /// was the one place it survived.
    test('deleting for everyone tells them as well', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'unsend this');
      final sent = (await sA.loadMessages(b.hex)).last;

      final erased = <String>[];
      mA.onMessageDeleted = (peer, id) => erased.add(id);
      addTearDown(() => mA.onMessageDeleted = null);

      await mA.deleteForEveryone(sent.id);
      await pumpEventQueue();

      expect(erased, contains(sent.id));
    });

    /// The peer took their own message back. Only the device they reached
    /// heard it; the others hold a copy of what the sender unsent.
    test('a peer unsend is passed on to my other devices', () async {
      await mA.acceptContact(b);
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.message(
            'theirs',
            id: 'theirs-1',
            sentAtMs: DateTime.now().millisecondsSinceEpoch,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      final erased = <String>[];
      mA.onMessageDeleted = (peer, id) => erased.add(id);
      addTearDown(() => mA.onMessageDeleted = null);

      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.del('theirs-1').encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('theirs-1')),
        reason: 'the premise: the unsend WAS honoured here',
      );
      expect(erased, contains('theirs-1'));
    });

    test('a sibling\'s erase removes the message here', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'erase-me',
        direction: MessageDirection.incoming,
        body: 'mirrored, then taken back',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('erase-me'),
        reason: 'the premise: the mirror landed',
      );

      await mA.applyMirroredDelete(peer: b, msgId: 'erase-me');
      await pumpEventQueue();

      expect((await sA.loadMessages(b.hex)).map((m) => m.id), isNot(contains('erase-me')));
    });

    /// CONTROL. An erase applied FROM a sibling must not be announced back, or
    /// two devices trade the same tombstone forever — the same rule the
    /// mirrored write and the mirrored status already follow.
    test('an erase applied from a sibling is not announced back', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'no-echo',
        direction: MessageDirection.incoming,
        body: 'quiet please',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      final erased = <String>[];
      mA.onMessageDeleted = (peer, id) => erased.add(id);
      addTearDown(() => mA.onMessageDeleted = null);

      await mA.applyMirroredDelete(peer: b, msgId: 'no-echo');
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('no-echo')),
        reason: 'the premise: the sibling\'s erase WAS applied',
      );
      expect(erased, isEmpty);
    });

    /// A tombstone can outrun the mirror that carries its message: both ride
    /// the same log, but an oversized mirror waits for a later fetch window
    /// while a tiny tombstone does not. `Storage.deleteMessage` writes nothing
    /// for a message it cannot find, so without parking the erase the message
    /// would arrive afterwards and stay for good.
    test('an erase that arrives before its message still lands', () async {
      await mA.acceptContact(b);

      await mA.applyMirroredDelete(peer: b, msgId: 'out-of-order');
      await pumpEventQueue();

      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'out-of-order',
        direction: MessageDirection.incoming,
        body: 'arrived after its own tombstone',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('out-of-order')),
        reason: 'a tombstone that outran its message was spent on nothing',
      );
    });

    /// The fold replays every tombstone the group has ever carried on every
    /// app start, so "erase something already erased" is the COMMON case. It
    /// must not park a pending operation each time — the buffer holds 512 and
    /// real pending edits and unsends share it.
    test('replaying erases of already-erased messages parks nothing', () async {
      await mA.acceptContact(b);

      // A REAL pending operation, parked first: the peer unsent a message
      // that has not reached us yet. It is the oldest entry, so it is the
      // first thing an overflowing buffer throws away.
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.del('slow-arrival').encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      // Now the startup replay of a person who has erased a lot of messages.
      for (var i = 0; i < kMaxPendingOps; i++) {
        await sA.appendMessage(
          Message(
            id: 'old-$i',
            conversationId: b.hex,
            direction: MessageDirection.incoming,
            body: 'erased long ago',
            timestamp: DateTime.now(),
            status: MessageStatus.delivered,
          ),
        );
        await sA.deleteMessage(b.hex, 'old-$i');
        await mA.applyMirroredDelete(peer: b, msgId: 'old-$i');
      }
      await pumpEventQueue();

      // The message the unsend was waiting for finally arrives.
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.message(
            'taken back',
            id: 'slow-arrival',
            sentAtMs: DateTime.now().millisecondsSinceEpoch,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('slow-arrival')),
        reason:
            'the replay parked an erase per already-erased message and pushed '
            'the peer\'s real unsend out of the buffer',
      );
    });

    /// CONTROL for the out-of-order test: an ordinary mirror with no erase
    /// waiting still lands. Without it, "pending consumed" and "message
    /// dropped" would look the same.
    test('a mirror with no erase waiting still lands', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'ordinary',
        direction: MessageDirection.incoming,
        body: 'nothing pending',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('ordinary'),
      );
    });
  });

  /// AN EDIT IS THE SAME SHAPE AS AN ERASE, ONE STEP SHORT OF IT.
  ///
  /// The `edit:` frame goes to the PEER. Only the device that sent or received
  /// it hears about the change, so a sibling went on showing the superseded
  /// text for good — including after the PEER edited their own message, where
  /// the one device the sender reached was the only one that learned.
  group('an edited message is edited on my other devices too', () {
    test('editing my own message raises the event', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'origianl typo');
      final sent = (await sA.loadMessages(b.hex)).last;

      final edits = <({String id, String body})>[];
      mA.onMessageEdited = (peer, id, body, ce) =>
          edits.add((id: id, body: body));
      addTearDown(() => mA.onMessageEdited = null);

      await mA.editOwnMessage(sent.id, 'original, fixed');
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).last.body,
        'original, fixed',
        reason: 'the premise: it changed on THIS device',
      );
      expect(
        edits.map((e) => e.id),
        contains(sent.id),
        reason:
            'this device replaced the text and told nobody, so my other '
            'device shows the old words for good',
      );
      expect(edits.last.body, 'original, fixed');
    });

    test('the peer\'s edit is passed on to my other devices', () async {
      await mA.acceptContact(b);
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.message(
            'first try',
            id: 'theirs-e1',
            sentAtMs: DateTime.now().millisecondsSinceEpoch,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      final edits = <String>[];
      mA.onMessageEdited = (peer, id, body, ce) => edits.add(body);
      addTearDown(() => mA.onMessageEdited = null);

      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.edit('theirs-e1', 'second try').encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).last.body,
        'second try',
        reason: 'the premise: the edit WAS applied here',
      );
      expect(edits, contains('second try'));
    });

    test('a sibling\'s edit replaces the text here', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'edit-me',
        direction: MessageDirection.incoming,
        body: 'before',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      await mA.applyMirroredEdit(peer: b, msgId: 'edit-me', body: 'after');
      await pumpEventQueue();

      expect((await sA.loadMessages(b.hex)).last.body, 'after');
    });

    /// CONTROL. An edit applied FROM a sibling must not be announced back, or
    /// two devices trade the same words forever.
    test('an edit applied from a sibling is not announced back', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'no-echo-edit',
        direction: MessageDirection.incoming,
        body: 'before',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      final edits = <String>[];
      mA.onMessageEdited = (peer, id, body, ce) => edits.add(id);
      addTearDown(() => mA.onMessageEdited = null);

      await mA.applyMirroredEdit(
        peer: b,
        msgId: 'no-echo-edit',
        body: 'after',
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).last.body,
        'after',
        reason: 'the premise: the sibling\'s edit WAS applied',
      );
      expect(edits, isEmpty);
    });

    /// The fold is replayed into the appliers on every app start, and a LOCAL
    /// edit allocates a fresh seq every time it is called — so re-applying a
    /// sibling's edit would append an edit row per launch, for the life of the
    /// message. The text it already shows is the idempotence.
    test('replaying the same edit appends no new version', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'replayed-edit',
        direction: MessageDirection.incoming,
        body: 'before',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await mA.applyMirroredEdit(
        peer: b,
        msgId: 'replayed-edit',
        body: 'after',
      );
      await pumpEventQueue();
      final afterFirst =
          (await sA.loadMessageHistory(b.hex, 'replayed-edit')).length;

      await mA.applyMirroredEdit(
        peer: b,
        msgId: 'replayed-edit',
        body: 'after',
      );
      await mA.applyMirroredEdit(
        peer: b,
        msgId: 'replayed-edit',
        body: 'after',
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessageHistory(b.hex, 'replayed-edit')).length,
        afterFirst,
        reason:
            'every app start added a version of a message nobody had touched',
      );
    });

    /// An edit can outrun the mirror that carries its message, for the same
    /// reason an erase can: both ride one log, and an oversized mirror waits
    /// for a later fetch window.
    test('an edit that arrives before its message still lands', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredEdit(
        peer: b,
        msgId: 'early-edit',
        body: 'the corrected text',
      );
      await pumpEventQueue();

      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'early-edit',
        direction: MessageDirection.incoming,
        body: 'the superseded text',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).last.body,
        'the corrected text',
        reason: 'the edit that outran its message was spent on nothing',
      );
    });

    /// The fold replays every edit the group ever carried on each app start,
    /// and an edit of an ERASED message finds nothing to edit. Parking one each
    /// time churns a buffer of 512 that real pending operations share — the
    /// same harm the erase path had, and the reason both ask storage whether
    /// the id is tombstoned before parking anything.
    test('replaying edits of erased messages parks nothing', () async {
      await mA.acceptContact(b);

      // A real pending operation, parked first and therefore evicted first.
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.del('slow-arrival-2').encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      for (var i = 0; i < kMaxPendingOps; i++) {
        await sA.appendMessage(
          Message(
            id: 'gone-$i',
            conversationId: b.hex,
            direction: MessageDirection.incoming,
            body: 'erased long ago',
            timestamp: DateTime.now(),
            status: MessageStatus.delivered,
          ),
        );
        await sA.deleteMessage(b.hex, 'gone-$i');
        await mA.applyMirroredEdit(
          peer: b,
          msgId: 'gone-$i',
          body: 'an edit with nothing to edit',
        );
      }
      await pumpEventQueue();

      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.message(
            'taken back',
            id: 'slow-arrival-2',
            sentAtMs: DateTime.now().millisecondsSinceEpoch,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('slow-arrival-2')),
        reason:
            'the replay parked an edit per erased message and pushed the '
            'peer\'s real unsend out of the buffer',
      );
    });

    /// CONTROL. An erased message is not brought back by an edit of it — the
    /// erase is the stronger statement, exactly as it is for a mirror.
    test('an edit does not resurrect an erased message', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'erased-then-edited',
        direction: MessageDirection.incoming,
        body: 'before',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await mA.applyMirroredDelete(peer: b, msgId: 'erased-then-edited');
      await pumpEventQueue();

      await mA.applyMirroredEdit(
        peer: b,
        msgId: 'erased-then-edited',
        body: 'after',
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('erased-then-edited')),
      );
    });
  });

  /// CLEARING A CONVERSATION IS THE SAME DECISION, ONE SCALE UP.
  ///
  /// Measured on the two-device stand (2026-09-21): cleared on one device,
  /// 50 messages there went to 0, and the other device still showed all 50.
  ///
  /// Two sentences in the codebase had already said where this belonged —
  /// `emitClearConversation` ("the peer, or, once multi-device lands, the
  /// author's own") and the wire handler for a peer's clear. The epic landed
  /// and neither was finished.
  /// DELETING THE CHAT IS THE SAME DECISION ONE SCALE UP AGAIN — and it was
  /// the one left unfinished.
  ///
  /// Clearing travels; deleting did not. So the strongest thing a person can do
  /// to a conversation emptied it here and at the peer, and left it whole on a
  /// device they also own — the threat this app is written against being a
  /// container unlocked under coercion.
  ///
  /// What travels is the EMPTYING, not the contact. Removing a contact
  /// everywhere from one tap cannot be undone; leaving it is a difference from
  /// this device that a person can act on, and it is deliberate.
  group('deleting a chat empties it on my other devices', () {
    test('deleting raises the clear event, with a real watermark', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');

      final cleared =
          <({String peer, String author, int seq, Map<String, int> wm})>[];
      mA.onConversationCleared = (peer, author, seq, wm, atMs) =>
          cleared.add((peer: peer.hex, author: author, seq: seq, wm: wm));
      addTearDown(() => mA.onConversationCleared = null);

      await mA.deleteConversation(b);
      await pumpEventQueue();

      expect(
        await sA.loadMessages(b.hex),
        isEmpty,
        reason: 'the premise: the chat is gone on THIS device',
      );
      expect(
        cleared.map((c) => c.peer),
        contains(b.hex),
        reason:
            'the chat was deleted here and nobody was told, so it stays whole '
            'and readable on the other device the same person owns',
      );
      expect(
        cleared.single.author,
        isNotEmpty,
        reason: 'the watermark is worthless without the author it belongs to',
      );
      // NOT ASSERTED, deliberately: that the emit happens BEFORE the removal.
      // Moving the call after it left every assertion here green — the
      // watermark comes from the conversation's sync high-water, which the
      // removal does not touch — so the ordering is a tidiness rule about where
      // the clear row lands, and pinning it with a green-either-way expectation
      // would be a guard that proves nothing.
    });

    test('the contact goes here and is not swept from my other devices', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'one');

      final cleared = <String>[];
      mA.onConversationCleared = (peer, author, seq, wm, atMs) =>
          cleared.add(peer.hex);
      addTearDown(() => mA.onConversationCleared = null);

      await mA.deleteConversation(b);
      await pumpEventQueue();

      expect(
        await sA.getContact(b),
        isNull,
        reason: 'the premise: deleting a chat removes the contact HERE',
      );
      expect(
        cleared,
        hasLength(1),
        reason:
            'exactly one thing is handed to my other devices, and it is the '
            'emptying — a contact removed everywhere from one tap is not undoable',
      );
    });

    test('deleting an empty chat still tells my devices', () async {
      // CONTROL on the ordering guard above: with nothing sent there is no
      // watermark to speak of, and the event must still go — a sibling may hold
      // messages this device never did.
      await mA.acceptContact(b);

      final cleared = <String>[];
      mA.onConversationCleared = (peer, author, seq, wm, atMs) =>
          cleared.add(peer.hex);
      addTearDown(() => mA.onConversationCleared = null);

      await mA.deleteConversation(b);
      await pumpEventQueue();

      expect(cleared, contains(b.hex));
    });
  });

  group('clearing a conversation clears it on my other devices', () {
    test('clearing raises the event that carries the watermark', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');

      final cleared =
          <({String peer, String author, int seq, Map<String, int> wm})>[];
      mA.onConversationCleared = (peer, author, seq, wm, atMs) =>
          cleared.add((peer: peer.hex, author: author, seq: seq, wm: wm));
      addTearDown(() => mA.onConversationCleared = null);

      await mA.clearConversation(b);
      await pumpEventQueue();

      expect(
        await sA.loadMessages(b.hex),
        isEmpty,
        reason: 'the premise: it is empty on THIS device',
      );
      expect(
        cleared.map((c) => c.peer),
        contains(b.hex),
        reason:
            'this device emptied the conversation and told nobody, so my '
            'other device still shows every message',
      );
      expect(
        cleared.single.author,
        isNotEmpty,
        reason: 'the watermark is worthless without the author it belongs to',
      );
    });

    /// THE CRUX, and not the reason it first looked like. A clear travels as a
    /// per-author seq watermark, and the applier DROPS every key that is
    /// neither the author nor ourselves — a rule written for a peer's clear,
    /// where the dropped key is a stranger. When the author is our own
    /// identity, the dropped key is THE PEER, which is half the conversation,
    /// so a sibling applied a clear that reached only its own outgoing rows.
    test('a sibling\'s clear empties the peer\'s half too', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'mirrored-1',
        direction: MessageDirection.incoming,
        body: 'from before the clear',
        tsMs: DateTime.now().millisecondsSinceEpoch - 5000,
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('mirrored-1'),
        reason: 'the premise: the mirror landed',
      );

      await mA.applyMirroredClear(
        peer: b,
        author: a.hex,
        seq: 1,
        watermark: {a.hex: 99},
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('mirrored-1')),
        reason:
            'the watermark named the peer and the applier threw that key away, '
            'so the clear reached only our own half of the conversation',
      );
      // HIDDEN IS NOT ERASED, and this whole design exists for the difference:
      // a clear that only stops `loadMessages` listing a row leaves its
      // plaintext in a container that opens under coercion. A tombstone is what
      // the scrub writes, and it is the only thing that tells the two apart
      // from outside. Without this line the guard passed with the scrub's own
      // bound removed.
      expect(
        await sA.isMessageDeleted(b.hex, 'mirrored-1'),
        isTrue,
        reason:
            'the row was hidden by the watermark and its plaintext was left '
            'in the container',
      );
    });

    /// CONTROL. A clear erases what was there, not what comes next — otherwise
    /// the conversation goes mute and nothing says why.
    test('a message newer than the clear survives it', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredClear(
        peer: b,
        author: a.hex,
        seq: 1,
        watermark: {a.hex: 99},
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'after-the-clear',
        direction: MessageDirection.incoming,
        body: 'sent afterwards',
        tsMs: DateTime.now().millisecondsSinceEpoch + 5000,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('after-the-clear'),
        reason: 'the clear swallowed a message that came after it',
      );
    });

    /// A mirror travels the device group, which on a loaded stand runs minutes
    /// behind. So the ordinary case is the message arriving AFTER the clear
    /// that covers it — and a per-message tombstone cannot catch a row nobody
    /// has seen yet. That is what the watermark is for.
    test('a mirror from before the clear does not come back', () async {
      await mA.acceptContact(b);
      final before = DateTime.now().millisecondsSinceEpoch - 5000;

      await mA.applyMirroredClear(
        peer: b,
        author: a.hex,
        seq: 1,
        watermark: {a.hex: 99},
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'late-mirror',
        direction: MessageDirection.incoming,
        body: 'written before the clear, delivered after it',
        tsMs: before,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('late-mirror')),
        reason:
            'a message from before the clear reappeared on a screen the '
            'person had just emptied',
      );
    });

    /// THE SILENT LOSS THIS NEARLY SHIPPED WITH.
    ///
    /// The bound is the moment the clear HAPPENED, and it travels with it. Bind
    /// by the applying device's own clock instead — the first version of this
    /// fix did — and everything that arrived while the clear was in flight goes
    /// too. On the stand that window is minutes, and what is in it is messages
    /// sent AFTER the clear, which it has no business touching.
    test('a message that arrived while the clear travelled survives', () async {
      await mA.acceptContact(b);
      final clearedAt = DateTime.now().millisecondsSinceEpoch - 600000;

      // Sent after that clear, and here before the clear itself caught up.
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'in-the-window',
        direction: MessageDirection.incoming,
        body: 'sent after the clear, arrived before it',
        tsMs: clearedAt + 1000,
      );
      await pumpEventQueue();

      await mA.applyMirroredClear(
        peer: b,
        author: a.hex,
        seq: 1,
        watermark: {a.hex: 99},
        atMs: clearedAt,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('in-the-window'),
        reason:
            'the clear was bounded by THIS device\'s clock, so it swallowed '
            'ten minutes of messages it never covered',
      );
    });

    /// CONTROL. A clear applied FROM a sibling must not be announced back, or
    /// two devices trade the same clear forever.
    test('a clear applied from a sibling is not announced back', () async {
      await mA.acceptContact(b);
      final announced = <String>[];
      mA.onConversationCleared = (peer, author, seq, wm, atMs) =>
          announced.add(peer.hex);
      addTearDown(() => mA.onConversationCleared = null);

      await mA.applyMirroredClear(
        peer: b,
        author: a.hex,
        seq: 1,
        watermark: {a.hex: 99},
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      expect(announced, isEmpty);
    });
  });

  /// A BLOCK IS A DECISION, AND A SIBLING DOES NOT OVERRULE IT.
  ///
  /// Measured on the two-device stand (2026-09-21): the contact was blocked on
  /// one device at the same moment they sent. That device refused the message
  /// off the wire; the sibling had not learned the block yet and stored it; and
  /// three minutes later the mirror carried it BACK, so the blocking device
  /// stored it after all. The person blocked someone and their message arrived
  /// anyway, on the very device where they blocked it.
  group('a mirrored message does not walk around a block', () {
    test('an incoming message from a blocked contact is refused', () async {
      await mA.blockContact(b);
      expect(
        (await sA.getContact(b))?.status,
        ContactStatus.blocked,
        reason: 'the premise: this device blocked them',
      );

      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'mirrored-from-blocked',
        direction: MessageDirection.incoming,
        body: 'let me back in',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('mirrored-from-blocked')),
        reason:
            'the block was bypassed by this identity\'s own other device',
      );
    });

    /// CONTROL. An accepted contact's mirror must still land, or the fix
    /// silently turns off multi-device mirroring for everyone.
    test('an accepted contact is mirrored as before', () async {
      await mA.acceptContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'mirrored-from-accepted',
        direction: MessageDirection.incoming,
        body: 'ordinary',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('mirrored-from-accepted'),
      );
    });

    /// CONTROL. What WE sent them before the block is our own history, and a
    /// sibling mirroring it back is not the blocked party reaching us.
    test('our own outgoing message still mirrors after a block', () async {
      await mA.blockContact(b);
      await mA.applyMirroredMessage(
        peer: b,
        msgId: 'mine-to-them',
        direction: MessageDirection.outgoing,
        body: 'said before the block',
        tsMs: DateTime.now().millisecondsSinceEpoch,
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('mine-to-them'),
        reason: 'a block must not erase this device\'s own side of the chat',
      );
    });
  });

  /// ONLY THE SENDING DEVICE HEARS THE ACKNOWLEDGEMENT.
  ///
  /// The peer sends it to whoever it was talking to, and that is one device.
  /// A sibling holds the mirrored copy at the status it was stored with, so
  /// without an event of its own it sits on one tick forever while the sender
  /// shows two. Reported by the owner: a message sent from one device stayed
  /// unread-looking on the other.
  group('a message moving on tells my other devices', () {
    test('an ack that marks delivered raises the event', () async {
      await mA.acceptContact(b);
      final moved = <({String id, MessageStatus status})>[];
      mA.onMessageStatusChanged = (peer, id, status) =>
          moved.add((id: id, status: status));
      addTearDown(() => mA.onMessageStatusChanged = null);

      await mA.sendText(b, 'did it land?');
      final sent = (await sA.loadMessages(b.hex)).last;
      expect(
        sent.status,
        isNot(MessageStatus.delivered),
        reason: 'the premise: it is not delivered until the peer says so',
      );

      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.ack(sent.id).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).last.status,
        MessageStatus.delivered,
        reason: 'the premise: this device did learn it',
      );
      expect(
        moved.map((m) => m.id),
        contains(sent.id),
        reason:
            'this device learned the message had landed and told nobody, so '
            'the copy on my other device stays on one tick for good',
      );
      expect(moved.last.status, MessageStatus.delivered);
    });

    /// AN ACK NAMES A FRAME, NOT A MESSAGE.
    ///
    /// Most durable frames are not messages at all — an unsend (`del:<id>`),
    /// an edit, a clear, a content request — and the peer acknowledges every
    /// one of them. Storage already refuses to write a status for an id that
    /// names no message here; announcing it anyway put a row in the device
    /// group per control frame ever acknowledged, keyed by something no device
    /// can apply it to, and the fold is replayed on every app start. Seen on
    /// the stand as `msgStatus|del:<id>` after a delete-for-everyone.
    test('an ack for a frame that is not a message raises nothing', () async {
      await mA.acceptContact(b);
      final moved = <String>[];
      mA.onMessageStatusChanged = (peer, id, status) => moved.add(id);
      addTearDown(() => mA.onMessageStatusChanged = null);

      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: WireEnvelope.ack('del:not-a-message').encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();

      expect(moved, isEmpty);
    });

    /// CONTROL. A status applied FROM a sibling must not be announced back, or
    /// two devices trade the same tick forever. Same rule the mirrored WRITE
    /// already follows.
    test('a status applied from a sibling is not announced back', () async {
      await mA.acceptContact(b);
      await mA.sendText(b, 'echo check');
      final sent = (await sA.loadMessages(b.hex)).last;

      final moved = <String>[];
      mA.onMessageStatusChanged = (peer, id, status) => moved.add(id);
      addTearDown(() => mA.onMessageStatusChanged = null);

      await mA.applyMirroredMessageStatus(
        peer: b,
        msgId: sent.id,
        status: MessageStatus.delivered,
      );
      await pumpEventQueue();

      expect(
        (await sA.loadMessages(b.hex)).last.status,
        MessageStatus.delivered,
        reason: 'the premise: the sibling\'s report WAS applied',
      );
      expect(
        moved,
        isEmpty,
        reason: 'the applied status was announced back into the device group',
      );
    });
  });

  /// WHAT THE CONSENT GATE OWES ITS CARRIER.
  ///
  /// Dropping a message because the sender is not accepted HERE is right. Not
  /// SAYING SO is what cost the message: the mailbox drain acked the blob, and
  /// an ack names a content id, so the relay deleted every replica under it —
  /// including the copies the sender deposited for this identity's other
  /// devices. Measured live (F54): a device linked minutes earlier did not yet
  /// know the contact, fetched the message, dropped it here, acked it away, and
  /// the device that HAD accepted the contact then found an empty mailbox.
  group('a message refused for lack of consent says so', () {
    Uint8List wireFor(String id) => WireEnvelope.message(
      'hello',
      id: id,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).encode();

    test('not accepted here → the carrier is told to keep the copy', () async {
      final declined = <String>[];
      expect(
        (await sA.getContact(b))?.status,
        isNot(ContactStatus.accepted),
        reason: 'the premise: this device has not accepted the sender',
      );
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: wireFor('f54-declined'),
          provenance: SenderProvenance.signed,
          onDeclined: declined.add,
        ),
      );
      await pumpEventQueue();
      expect(
        await sA.loadMessages(b.hex),
        isEmpty,
        reason: 'the premise: the message is still dropped',
      );
      expect(
        declined,
        isNotEmpty,
        reason:
            'the gate dropped the message and told nobody, so whoever carried '
            'it will ack the blob away from our other devices',
      );
    });

    /// CONTROL. An ACCEPTED sender's message is stored and nothing is declined
    /// — otherwise the guard above would pass on a build that declines
    /// everything, and every message would be re-served until its relay TTL.
    test('accepted here → nothing is declined', () async {
      await mA.acceptContact(b);
      final declined = <String>[];
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: wireFor('f54-taken'),
          provenance: SenderProvenance.signed,
          onDeclined: declined.add,
        ),
      );
      await pumpEventQueue();
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        contains('f54-taken'),
        reason: 'the premise: an accepted sender\'s message is stored',
      );
      expect(declined, isEmpty);
    });

    /// CONTROL. A BLOCKED sender is a decision of the whole identity — every
    /// device would drop it, so its blob SHOULD be acked away. Declining here
    /// would leave junk at the relay until its TTL for the one case the ack was
    /// built for.
    test('blocked here → NOT declined, because every device agrees', () async {
      await mA.blockContact(b);
      final declined = <String>[];
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: wireFor('f54-blocked'),
          provenance: SenderProvenance.signed,
          onDeclined: declined.add,
        ),
      );
      await pumpEventQueue();
      expect(await sA.loadMessages(b.hex), isEmpty);
      expect(
        declined,
        isEmpty,
        reason:
            'a block travels between devices; holding the ack would only keep '
            'a blocked sender\'s blob alive at the relay',
      );
    });
  });

  test('concurrent pre-consent intros cannot race past the cap', () async {
    // A hostile peer mints a FRESH id per request and fires many AT ONCE. The
    // inbound handler is async and the stream does not await it, so without
    // serialization the per-request capPreConsentIntros (read count -> evict ->
    // store) interleaves: every concurrent frame reads the count below the cap
    // and stores, busting kMaxPreConsentIntros. Fire 40 without awaiting between
    // them, then drain — the stored intros from this unaccepted peer must never
    // exceed the cap.
    const burst = 40;
    final futures = <Future<void>>[];
    for (var i = 0; i < burst; i++) {
      final wire = WireEnvelope.request('greeting #$i', id: 'req-$i').encode();
      futures.add(
        mA.deliverInbound(
          InboundMessage(
            src: b,
            payload: wire,
            provenance: SenderProvenance.signed,
          ),
        ),
      );
    }
    await Future.wait(futures);
    await pumpEventQueue();

    final stored = await sA.loadMessages(b.hex);
    expect(
      stored.length,
      lessThanOrEqualTo(kMaxPreConsentIntros),
      reason:
          'serialized handling must hold the pre-consent cap under a '
          'concurrent burst (got ${stored.length})',
    );
  });

  test(
    'a live chat message nudges the mailbox to drain older peer deposits',
    () async {
      final wire = WireEnvelope.message(
        'hello',
        id: 'live1',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      ).encode();
      tA.inject(
        InboundMessage(
          src: b,
          payload: wire,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue();
      expect(
        sink.nudges,
        greaterThanOrEqualTo(1),
        reason: 'an authenticated live message nudges the drain',
      );

      final before = sink.nudges;
      await mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: wire,
          provenance: SenderProvenance.signed,
        ),
      );
      await pumpEventQueue();
      expect(
        sink.nudges,
        before,
        reason: 'a mailbox-drained frame must NOT nudge (it is not live)',
      );
    },
  );

  test('contact handshakes still prompt an immediate mailbox poll', () async {
    for (final frame in [
      const WireEnvelope.request('hello', id: 'live-request'),
      const WireEnvelope.accept(contactRequestId: 'live-request'),
    ]) {
      tA.inject(
        InboundMessage(
          src: b,
          payload: frame.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
    }
    await pumpEventQueue();
    expect(sink.nudges, 2);
  });

  test('live maintenance frames leave the mailbox idle', () async {
    await mA.acceptContact(b);
    for (final frame in [
      const WireEnvelope.ack('receipt'),
      const WireEnvelope.sync('{}'),
      const WireEnvelope.p2pEndpoints('{}'),
      const WireEnvelope.callSignal('{}'),
    ]) {
      tA.inject(
        InboundMessage(
          src: b,
          payload: frame.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
    }
    tA.inject(
      InboundMessage(
        src: b,
        payload: const WireEnvelope.message('unverified').encode(),
        provenance: SenderProvenance.claimed,
      ),
    );
    await pumpEventQueue();
    expect(sink.nudges, 0);
  });

  test('a call offer never enters mailbox', () async {
    await mA.acceptContact(b);
    sink.stashed.clear();
    tA.throwOnSend = true; // the live leg goes nowhere, as after a node reboot
    mA.backgroundStashPaused = true; // what placing a call does

    await mA.sendDurable(
      b,
      'call:test-call-id:offer',
      WireEnvelope.callSignal(
        jsonEncode({'type': 'offer', 'callId': 'test-call-id'}),
      ),
    );
    await pumpEventQueue();

    expect(
      sink.stashed,
      isEmpty,
      reason: 'an offline call cannot connect and must not ring later',
    );
  });

  test('an old mailbox call offer cannot ring after this policy change', () async {
    await mA.acceptContact(b);
    final signals = <CallSignal>[];
    mA.onCallSignal = (_, signal) => signals.add(signal);
    await mA.deliverInbound(
      InboundMessage(
        src: b,
        payload: WireEnvelope.callSignal(
          const CallSignal(
            callId: 'old-mailbox-offer',
            type: CallSignalType.offer,
          ).encode(),
        ).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    expect(signals, isEmpty);
  });

  // THE DEPOSIT MUST NOT QUEUE BEHIND A PEER THAT IS GONE (2026-08-18).
  //
  // A stale direct address is the ordinary way a peer disappears: a sibling
  // changes networks and the endpoint in its invite stops answering, while the
  // node keeps a dial ladder running against it. Reproduced on the e2e stand
  // by handing out a dial hint for a device that is then stopped — the log
  // repeats `peer.connect.failure … connection timed out after 10s`.
  //
  // Two properties, and the second is the one that turns a delay into an
  // outage: the deposit does not wait on the live leg AT ALL, and a live leg
  // that never returns does not end the pass that carries every other peer's
  // deposit.
  group('a live leg that never returns', () {
    tearDown(() => tA.releaseHungSends());

    test('does not hold up the durable copy of a durable send', () async {
      tA.hangOnSend = true;
      // Deliberately far longer than this test could ever run. It asserts the
      // ORDER, not the deadline: a deposit that arrives only when the deadline
      // fires is still a deposit that waited out a peer that is gone.
      mA.liveLegDeadline = const Duration(hours: 1);

      // Not awaited, because it cannot return — the live leg is the black
      // hole. That is the whole point: the caller is stuck and the mailbox
      // copy must be safe anyway.
      unawaited(mA.sendRequest(b, 'the live leg is a black hole'));
      await pumpEventQueue(times: 50);

      expect(
        sink.stashed.length,
        1,
        reason:
            'the relay copy is the one that survives the peer being gone, so '
            'it cannot be sequenced behind an attempt to reach it — and the '
            'sequencing bought nothing, since the deposit happens whether the '
            'live leg succeeds or fails',
      );
      expect(sink.stashed.single.$1, b);
    });

    /// An un-acked message to a peer that has stopped answering, which is what
    /// a retry pass is for and the exact state case 10 leaves A in.
    Future<void> unackedMessageToB() async {
      await mA.acceptContact(b);
      tA.hangOnSend = true;
      unawaited(mA.sendText(b, 'sent while the peer was already gone'));
      await pumpEventQueue(times: 50);
      sink.stashed.clear();
    }

    test('does not stop the retry pass', () async {
      await unackedMessageToB();
      mA.liveLegDeadline = const Duration(milliseconds: 50);

      // THE PASS MUST END. `_retryFlush` runs one at a time behind a
      // `_flushing` flag, so a pass that never returns is not a slow pass —
      // it is the last one this process runs, and every mailbox deposit to
      // every peer stops with it. Same shape as the deposit slot that one
      // stuck PUT froze for 10+ minutes in 2026-08-16; that half got a
      // deadline and this half did not.
      await mA.flushOutbox().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail(
          'the retry pass never ended — one unreachable peer has taken '
          'the flush that carries every peer\'s deposit with it',
        ),
      );
    });

    test('keeps a message in the local outbox without depositing it', () async {
      await unackedMessageToB();
      // Long on purpose, so the deadline above cannot be what rescues this:
      // a deposit that only lands when the live leg is abandoned is still a
      // deposit that waited out a peer that is gone.
      mA.liveLegDeadline = const Duration(seconds: 30);

      unawaited(mA.flushOutbox());
      await pumpEventQueue(times: 50);

      expect(sink.stashed, isEmpty);
      expect(await sA.loadMessages(b.hex), isNotEmpty);
    });

    test('does not put a durable ACK in mailbox', () async {
      await mA.acceptContact(b);
      sink.stashed.clear();
      tA.hangOnSend = true;
      mA.liveLegDeadline = const Duration(hours: 1);

      // No reply circuit (replyId 0), so this is the durable ack path — the
      // one that exists because the sender cannot be reached live. A sender
      // left un-acked re-sends forever, which is the storm the deposit ends.
      tA.inject(
        InboundMessage(
          src: b,
          payload: WireEnvelope.message(
            'ping',
            id: 'ack-order',
            sentAtMs: DateTime.now().millisecondsSinceEpoch,
          ).encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await pumpEventQueue(times: 50);

      expect(sink.stashed, isEmpty);
    });

    test('does not deposit either peer\'s queued message', () async {
      final c = _id(3);
      await mA.acceptContact(b);
      await mA.acceptContact(c);
      sink.stashed.clear();
      // Straight into the store, which is how a restart finds them: no live
      // backoff has been recorded yet, so this pass dials both. One flat list
      // used to interleave the two halves — b's dial stood in front of c's
      // DEPOSIT, and b is the peer that cannot be reached.
      await sA.enqueueOutboxFrame(
        'frame-for-b',
        b.hex,
        WireEnvelope.message('to b', id: 'frame-for-b', sentAtMs: 0).encode(),
      );
      await sA.enqueueOutboxFrame(
        'frame-for-c',
        c.hex,
        WireEnvelope.message('to c', id: 'frame-for-c', sentAtMs: 0).encode(),
      );
      tA.hangOnSend = true;
      // Long enough that a deposit which waited for the dial cannot sneak in
      // under the pump below and pass by accident.
      mA.liveLegDeadline = const Duration(seconds: 30);

      unawaited(mA.debugFlushOutboxFrames());
      await pumpEventQueue(times: 50);

      expect(sink.stashed, isEmpty);
    });
  });

  test('ordinary traffic still yields to a call', () async {
    // The exemption above is for call control only. A plain message sent while
    // a call is up must still wait for the outbox flush rather than seal and
    // fan out against the media path — that is what the pause is for.
    await mA.acceptContact(b);
    sink.stashed.clear();
    mA.backgroundStashPaused = true;

    await mA.sendText(b, 'not urgent');
    await pumpEventQueue();

    expect(
      sink.stashed,
      isEmpty,
      reason:
          'a chat message must not deposit while a call has paused deposits',
    );
  });
}
