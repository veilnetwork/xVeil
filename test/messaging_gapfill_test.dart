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
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/inline_custom_emoji.dart';
import 'package:xveil/domain/message_edit.dart';
import 'package:xveil/state/messaging.dart';

import 'support/clock_stand_cases.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

/// A 1:1 fake link whose live send can be DROPPED ([drop] = true) to model a
/// lost live datagram — there is no mailbox here, so a dropped send is fully
/// lost and the ONLY way the peer recovers it is the event-log gap-fill beacon.
class _LossyTransport implements VeilTransport {
  _LossyTransport(this._me);
  final NodeId _me;
  final _inbound = StreamController<InboundMessage>.broadcast();
  _LossyTransport? peer;
  bool drop = false;
  // Drop fileChunk frames whose index is in this set (simulate selective chunk
  // loss). Count fileChunk frames actually delivered (resumable-resend assert).
  Set<int> dropChunks = {};
  int chunkSends = 0;

  /// Envelopes whose body contains any of these are eaten FOREVER — a message
  /// the sender keeps re-shipping and the receiver can never get.
  Set<String> dropIfBodyContains = {};

  /// Every envelope kind this side has put on the wire, so a test can ask
  /// whether a re-ship happened rather than infer it from what arrived.
  final sentKinds = <WireKind>[];

  /// The body of every sync beacon this side put on the wire, so a test can
  /// read what it DECLARED rather than infer it from the peer's behaviour.
  final sentSyncBodies = <String>[];

  /// Where each envelope went, by kind.
  final sentTo = <(NodeId, WireKind)>[];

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
    if (drop) return; // live datagram lost
    final env = WireEnvelope.decode(payload);
    sentKinds.add(env.kind);
    sentTo.add((dst, env.kind));
    if (env.kind == WireKind.sync) sentSyncBodies.add(env.body);
    if (dropIfBodyContains.any(env.body.contains)) return;
    if (env.kind == WireKind.fileChunk) {
      final frame = parseFileChunk(env.body);
      if (dropChunks.contains(frame.index)) return; // selective chunk loss
      chunkSends++;
    }
    peer?._inbound.add(
      InboundMessage(
        src: _me,
        payload: payload,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
  }

  /// Inject an inbound frame as if it arrived over the wire from [from] (used to
  /// craft a hand-built envelope the normal send path can't produce).
  void inject(NodeId from, Uint8List payload) => _inbound.add(
    InboundMessage(
      src: from,
      payload: payload,
      provenance: SenderProvenance.sessionPeer,
    ),
  );

  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async => _inbound.close();
}

SpaceOpener _memOpener() {
  final store = FakeKvLogStore();
  return ({required password, required bool create}) => store;
}

Future<void> _settle() async {
  // Several event-loop turns: a gap-fill round is beacon -> re-ship -> apply,
  // each crossing the serialized inbound chain, so let the microtasks drain.
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late NodeId a, b;
  late _LossyTransport tA, tB;
  late HiddenVolumeStorage sA, sB;
  late MessagingService mA, mB;

  setUp(() async {
    a = _id(1);
    b = _id(2);
    tA = _LossyTransport(a);
    tB = _LossyTransport(b);
    tA.peer = tB;
    tB.peer = tA;
    sA = HiddenVolumeStorage(_memOpener());
    sB = HiddenVolumeStorage(_memOpener());
    await sA.open(password: 'a', createIfMissing: true);
    await sB.open(password: 'b', createIfMissing: true);
    mA = MessagingService(tA, sA)..start();
    mB = MessagingService(tB, sB)..start();
    // Mutual accept (no greeting, so no pre-consent intro to reason about).
    await mA.sendRequest(b, '');
    await _settle();
    await mB.acceptContact(a);
    await _settle();
  });

  tearDown(() async {
    await mA.dispose();
    await mB.dispose();
  });

  test(
    'anonymous edit asks fit the onion envelope and visit every held row',
    () async {
      await mA.dispose();
      var clock = DateTime.now();
      tA.peer = null;
      mA = MessagingService(tA, sA, anonymous: true, now: () => clock)..start();
      mA.myOtherDevices = () async => [_id(3)];
      final expected = <String>{};
      for (var i = 0; i < 200; i++) {
        final id = 'anonymous-window-$i';
        expected.add(ownEchoKey(id));
        await sA.appendMessage(
          Message(
            id: id,
            conversationId: b.hex,
            direction: MessageDirection.outgoing,
            body: 'original',
            timestamp: DateTime.utc(2020).add(Duration(seconds: i)),
            author: a.hex,
            seq: i + 1,
            status: MessageStatus.delivered,
          ),
        );
        await sA.editMessage(b.hex, id, 'edited', seq: kMaxWireSeq);
      }
      await _settle();
      tA.sentSyncBodies.clear();
      for (var round = 0; round < 16; round++) {
        clock = clock.add(const Duration(seconds: 6));
        // Keep this an answering contact; unanswered reconnects deliberately
        // back off, independently of the edit-page rotation under test.
        tA.inject(
          b,
          WireEnvelope.sync(
            jsonEncode({
              'hw': {a.hex: 200},
            }),
          ).encode(),
        );
        await _settle();
        await mA.reconcileOnConnect();
        await _settle();
      }
      final asks = tA.sentSyncBodies
          .map((body) => jsonDecode(body) as Map)
          .where((body) => body['oh'] != null)
          .toList();
      expect(asks, isNotEmpty);
      final newest = {
        for (var i = 100; i < 200; i++) ownEchoKey('anonymous-window-$i'),
      };
      final firstPass = asks
          .take(8)
          .expand((ask) => (ask['ow'] as List).cast<String>())
          .toSet();
      expect(firstPass, newest,
          reason: 'newest edits must be retried before walking old history');
      final visited = <String>{};
      for (final ask in asks) {
        // Reserve room below the SDK's 6144-byte authenticated wire cap for
        // its signature/header and the app's transport framing.
        expect(
          WireEnvelope.sync(jsonEncode(ask)).encode().length,
          lessThanOrEqualTo(4096),
        );
        visited.addAll((ask['ow'] as List).cast<String>());
        expect((ask['oe'] as Map).length, (ask['ow'] as List).length);
        expect((ask['oh'] as Map).length, (ask['ow'] as List).length);
      }
      expect(
        visited,
        expected,
        reason: 'smaller onion pages must not strand older hashes',
      );
    },
  );

  List<Message> bodies0(List<Message> m) => m;

  /// WHAT THE PEER CALLS US.
  ///
  /// A device labels its own rows with `transport.nodeId()`; the peer labels
  /// the same rows with the address it knows us by, which is the IDENTITY. For
  /// an ordinary identity those are one string. For a sovereign identity with
  /// more than one device they are not — and the lookup that reads "how much of
  /// MY stream has the peer acknowledged" used the device name, found nothing,
  /// and re-shipped the whole conversation on every round.
  ///
  /// Measured on the stand (2026-09-21), once a minute, in both directions:
  ///   xVeil[sync]: <- 636e6538 peerHw(me)=0 reship=13
  group('a peer\'s acknowledgement is read under the name IT uses', () {
    /// One sync beacon from the peer, as the peer would build it: our stream
    /// keyed by the address the peer knows us by.
    Uint8List vector(Map<String, int> hw) =>
        WireEnvelope.sync(jsonEncode({'hw': hw})).encode();

    test('an identity-keyed acknowledgement stops the re-ship', () async {
      final identity = _id(9).hex; // this device runs on `a`, peers know `9`
      mA.selfIdentityHex = () async => identity;
      addTearDown(() => mA.selfIdentityHex = null);

      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');
      await _settle();

      tA.sentKinds.clear();
      tA.inject(b, vector({identity: 2}));
      await _settle();

      expect(
        tA.sentKinds,
        isNot(contains(WireKind.message)),
        reason:
            'the peer acknowledged both messages under the only name it has '
            'for us, and we re-shipped them anyway — every round, forever',
      );
    });

    /// CONTROL. An ordinary identity keys our stream by the device, because
    /// for it the two names are one string. That path must be untouched.
    test('a device-keyed acknowledgement still stops the re-ship', () async {
      mA.selfIdentityHex = () async => a.hex;
      addTearDown(() => mA.selfIdentityHex = null);

      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');
      await _settle();

      tA.sentKinds.clear();
      tA.inject(b, vector({a.hex: 2}));
      await _settle();

      expect(tA.sentKinds, isNot(contains(WireKind.message)));
    });

    test('a claimed device cannot request history or consume the retry', () async {
      await mA.sendText(b, 'one');
      await _settle();
      final device = _id(7);
      final request = vector({a.hex: 0});
      tA.sentTo.clear();
      void requestFrom(SenderProvenance provenance) {
        tA._inbound.add(InboundMessage(
          src: b,
          srcDevice: device,
          payload: request,
          provenance: provenance,
        ));
      }

      requestFrom(SenderProvenance.claimed);
      await _settle();
      expect(tA.sentTo, isNot(contains((device, WireKind.message))));
      requestFrom(SenderProvenance.signed);
      await _settle();
      expect(tA.sentTo, contains((device, WireKind.message)));
    });

    /// CONTROL, and the premise of the whole group: a beacon that names
    /// NEITHER of our names acknowledges nothing, so the re-ship is right.
    test('an acknowledgement in a name that is not ours re-ships', () async {
      mA.selfIdentityHex = () async => _id(9).hex;
      addTearDown(() => mA.selfIdentityHex = null);

      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');
      await _settle();

      tA.sentKinds.clear();
      tA.inject(b, vector({_id(7).hex: 2}));
      await _settle();

      expect(
        tA.sentKinds,
        contains(WireKind.message),
        reason:
            'the premise: nothing was acknowledged, so the events must go '
            'again — otherwise the test above proves nothing',
      );
    });

    test('a peer whose mark does not move after two re-ships is not re-shipped '
        'to again until it moves or a pause passes', () async {
      // A device whose rows came from a mirror under locally allocated
      // numbers already holds the messages, drops every re-shipped copy as a
      // duplicate, and its mark never moves: 99-100 re-shipped messages on
      // every beacon on the stand.
      await mA.dispose();
      var clock = DateTime.utc(2026, 9, 27, 2);
      mA = MessagingService(tA, sA, now: () => clock)..start();
      mA.selfIdentityHex = () async => a.hex;
      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');
      await _settle();

      Future<bool> round(int mark) async {
        clock = clock.add(const Duration(seconds: 6));
        tA.sentKinds.clear();
        tA.inject(b, vector({a.hex: mark}));
        await _settle();
        return tA.sentKinds.contains(WireKind.message);
      }

      expect(await round(0), isTrue, reason: 'first answer');
      expect(await round(0), isTrue, reason: 'one more, in case it was lost');
      expect(await round(0), isFalse, reason: 'the mark did not move');
      expect(await round(0), isFalse);
      // It moves: the peer absorbed something, so answering helps again.
      expect(await round(1), isTrue);
      // And a mark stuck again is retried once the pause has passed.
      expect(await round(1), isTrue);
      expect(await round(1), isFalse);
      clock = clock.add(const Duration(minutes: 11));
      expect(await round(1), isTrue, reason: 'the pause is not forever');
    });

    for (final offset in clockStandOffsets) {
      test('gap-fill reship follows elapsed time at ${offset}s', () async {
        await mA.dispose();
        final base = DateTime.now();
        var wall = base;
        var elapsed = base;
        mA = MessagingService(tA, sA, now: () => wall, retryNow: () => elapsed)
          ..start();
        mA.selfIdentityHex = () async => a.hex;
        await mA.sendText(b, 'first');
        await mA.sendText(b, 'second');
        await _settle();
        expect(
          (await sA.loadMessages(
            b.hex,
          )).every((message) => message.status == MessageStatus.delivered),
          isTrue,
        );
        tA.peer = null;
        tB.peer = null;

        Future<bool> round(int seconds, int skew) async {
          elapsed = base.add(Duration(seconds: seconds));
          wall = elapsed.add(Duration(seconds: skew));
          tA.sentKinds.clear();
          await mA.deliverInbound(
            InboundMessage(
              src: b,
              payload: vector({a.hex: 0}),
              provenance: SenderProvenance.sessionPeer,
            ),
          );
          await Future<void>.delayed(Duration.zero);
          return tA.sentKinds.contains(WireKind.message);
        }

        expect(await round(6, 0), isTrue);
        expect(await round(12, offset), isTrue);
        expect(
          await round(13, -offset),
          isFalse,
          reason: 'five-second act gate',
        );
        expect(await round(20, offset), isFalse, reason: 'two-round cap');
        expect(
          await round(611, -offset),
          isFalse,
          reason: 'still in the pause',
        );
        expect(await round(617, -offset), isTrue, reason: 'pause has elapsed');
      });
    }

    test('a stuck mark is recognised while an up-to-date sibling interleaves '
        'its own beacons under the same identity', () async {
      await mA.dispose();
      var clock = DateTime.utc(2026, 9, 27, 3);
      mA = MessagingService(tA, sA, now: () => clock)..start();
      mA.selfIdentityHex = () async => a.hex;
      await mA.sendText(b, 'one');
      await mA.sendText(b, 'two');
      await _settle();

      Future<bool> beacon(int mark) async {
        clock = clock.add(const Duration(seconds: 6));
        tA.sentKinds.clear();
        tA.inject(b, vector({a.hex: mark}));
        await _settle();
        return tA.sentKinds.contains(WireKind.message);
      }

      final stuck = <bool>[];
      for (var i = 0; i < 4; i++) {
        expect(await beacon(2), isFalse, reason: 'the sibling holds it all');
        stuck.add(await beacon(0));
      }
      expect(stuck, [true, true, false, false]);
    });

    /// THE SAME MISMATCH, THE OTHER HALF — and this one IS fixable at the
    /// sender, because the key names US and we know both of our own names.
    ///
    /// The floor declares the prefix of our own stream that no longer exists
    /// here, so the peer stops asking for it. We labelled it with the device
    /// we run on; the peer looks it up under the only address it has for us.
    /// A sovereign identity's floor was therefore never found, and the peer
    /// kept re-requesting what we had told it was gone until the give-up path
    /// floored it locally rounds later.
    ///
    /// Tested on the pure shape, not through a conversation: a floor exists
    /// only after real data loss at the source, and a clear does NOT make one
    /// (tombstones keep their seq slot — measured while writing this).
    test('the floor we declare carries both of our names', () {
      expect(
        floorDeclaration(selfHex: 'device', identityHex: 'identity', ownFloor: 7),
        {'device': 7, 'identity': 7},
        reason:
            'the floor went out under the device we run on, which is not a '
            'name the peer has ever heard of',
      );
    });

    /// CONTROL. An ordinary identity has ONE name and must not grow a
    /// duplicate key for it.
    test('one name declares the floor once', () {
      expect(
        floorDeclaration(selfHex: 'same', identityHex: 'same', ownFloor: 7),
        {'same': 7},
      );
      expect(
        floorDeclaration(selfHex: 'same', identityHex: null, ownFloor: 7),
        {'same': 7},
      );
    });

    /// CONTROL. No floor, no key: an empty declaration keeps `fl` off the
    /// wire entirely, which is what the beacon's quiet-streak comparison
    /// counts on.
    test('nothing to declare declares nothing', () {
      expect(
        floorDeclaration(selfHex: 'd', identityHex: 'i', ownFloor: 0),
        isEmpty,
      );
    });

    /// CONTROL. The anti-forgery clamp still holds: a peer cannot acknowledge
    /// a sequence we never emitted, whichever of our names it uses.
    test('an identity-keyed claim past what we sent is clamped', () async {
      final identity = _id(9).hex;
      mA.selfIdentityHex = () async => identity;
      addTearDown(() => mA.selfIdentityHex = null);

      await mA.sendText(b, 'one');
      await _settle();

      tA.sentKinds.clear();
      tA.inject(b, vector({identity: 9999}));
      await _settle();
      // Nothing to assert beyond "it did not throw and did not re-ship past
      // our own ceiling"; the clamp is what keeps the walk bounded.
      expect(tA.sentKinds, isNot(contains(WireKind.message)));
    });
  });

  test(
    'a message lost on the live path self-heals via the gap-fill beacon',
    () async {
      await mA.sendText(b, 'one');
      await _settle();
      expect(
        (await sB.loadMessages(a.hex)).map((m) => m.body),
        contains('one'),
      );

      // 'two' is lost on the wire (live drop, no mailbox) — B never sees it live.
      tA.drop = true;
      await mA.sendText(b, 'two');
      await _settle();
      expect(
        (await sB.loadMessages(a.hex)).map((m) => m.body),
        isNot(contains('two')),
        reason: 'the live datagram was dropped — B must not have it yet',
      );

      // Reconnect: B beacons its high-water (it holds A up to seq 1); A re-ships
      // every event above that — 'two' (seq 2) — over the now-live path.
      tA.drop = false;
      await mB.reconcileOnConnect();
      await _settle();

      final got = await sB.loadMessages(a.hex);
      expect(
        got.map((m) => m.body),
        contains('two'),
        reason: 'gap-fill re-shipped the missing message',
      );
      // It landed under the SENDER's (author, seq) — convergent log, no phantom gap.
      final two = got.firstWhere((m) => m.body == 'two');
      expect(two.author, a.hex);
      expect(two.seq, 2);
      final sync = await sB.conversationSync(a.hex);
      expect(sync.highWater[a.hex], 2);
      expect(sync.holes[a.hex], isNull);
    },
  );

  test(
    'an edit lost on the live path self-heals (folds under the editor seq)',
    () async {
      await mA.sendText(b, 'hello');
      await _settle();
      final id = (await sB.loadMessages(
        a.hex,
      )).firstWhere((m) => m.body == 'hello').id;

      // A edits while B cannot hear it — the edit event (seq 2) is lost.
      tA.drop = true;
      await mA.editOwnMessage(id, 'hello (edited)');
      await _settle();
      expect(
        (await sB.loadMessages(a.hex)).firstWhere((m) => m.id == id).body,
        'hello',
        reason: 'B has not heard the edit yet',
      );

      // Heal: B beacons hw=1, A re-ships the edit event at seq 2.
      tA.drop = false;
      await mB.reconcileOnConnect();
      await _settle();

      final healed = (await sB.loadMessages(
        a.hex,
      )).firstWhere((m) => m.id == id);
      expect(healed.body, 'hello (edited)');
      expect(healed.edited, isTrue);
      // The edit folded under the editor's seq (2), not a fabricated local one, so
      // both devices agree the stream is gap-free up to 2 (the phantom-hole fix).
      final sync = await sB.conversationSync(a.hex);
      expect(sync.highWater[a.hex], 2);
      expect(sync.holes[a.hex], isNull);
    },
  );

  test('a delete of a NEVER-DELIVERED message heals via a void — high-water '
      'advances, the message never resurrects', () async {
    await mA.sendText(b, 'keep'); // seq 1 — B gets it
    await _settle();

    // 'gone' (seq 2) is lost on the wire, then A unsends it before B ever saw it.
    tA.drop = true;
    await mA.sendText(b, 'gone');
    await _settle();
    final goneId = (await sA.loadMessages(
      b.hex,
    )).firstWhere((m) => m.body == 'gone').id;
    await mA.deleteForEveryone(
      goneId,
    ); // tombstones seq 2 on A (del wire dropped)
    await _settle();

    // Reconnect: B beacons hw=1; A re-ships the deleted slot as an inert void(2).
    tA.drop = false;
    await mB.reconcileOnConnect();
    await _settle();

    // B advanced its high-water past the deleted slot (no permanent stall)...
    final sync = await sB.conversationSync(a.hex);
    expect(sync.highWater[a.hex], 2);
    expect(sync.holes[a.hex], isNull);
    // ...and the deleted message never materialised on B (no resurrection).
    final bodies = (await sB.loadMessages(a.hex)).map((m) => m.body);
    expect(bodies, contains('keep'));
    expect(bodies, isNot(contains('gone')));
  });

  test(
    'a hole nobody can fill is given up on, so the tail stops re-shipping',
    () async {
      // A high-water is a claim of CONTIGUITY, so one sequence that never
      // arrives pins it forever — and the sender, reading that pinned mark,
      // re-ships the whole tail above it on every round. Measured on a live
      // pair: 316 frames and 1.4 MB per round, between two idle devices,
      // indefinitely.
      //
      // The give-up is taken by the WAITING side. The sender cannot tell "I lost
      // it" from "I deleted it for myself only", so a sender-side rule would
      // turn the second into a delete for everyone.
      await mA.sendText(b, 'keep'); // seq 1
      await _settle();

      tA.dropIfBodyContains = {'stuck'}; // eaten on every attempt, forever
      await mA.sendText(b, 'stuck'); // seq 2 — B never gets it
      await _settle();
      await mA.sendText(b, 'after'); // seq 3 — B gets it, so 2 is a HOLE
      await _settle();

      var sync = await sB.conversationSync(a.hex);
      expect(sync.highWater[a.hex], 1, reason: 'pinned below the hole');
      expect(sync.holes[a.hex], isNotEmpty);

      // Five rounds of asking: still waiting, because a hole that MIGHT still
      // arrive must not be abandoned on the first disappointment.
      for (var round = 0; round < 4; round++) {
        await mB.reconcileOnConnect();
        await _settle();
      }
      sync = await sB.conversationSync(a.hex);
      expect(
        sync.highWater[a.hex],
        1,
        reason: 'four rounds is not yet evidence that nobody can supply it',
      );

      // Keep asking until the give-up threshold.
      for (var round = 0; round < 4; round++) {
        await mB.reconcileOnConnect();
        await _settle();
      }

      sync = await sB.conversationSync(a.hex);
      expect(
        sync.highWater[a.hex],
        3,
        reason: 'stopped waiting and moved past what nobody can supply',
      );
      expect(sync.holes[a.hex], isNull);
      final bodies = (await sB.loadMessages(a.hex)).map((m) => m.body);
      expect(bodies, containsAll(['keep', 'after']));
      expect(
        bodies,
        isNot(contains('stuck')),
        reason: 'giving up must not invent the message it gave up on',
      );
    },
  );

  test('a beacon is answered at the device that sent it', () async {
    // A counterpart routing every frame for a two-device identity through one
    // device re-shipped the other's holes to the device that already held
    // them; the mark never moved, the re-ship was withheld, and the asking
    // device gave up — 20 messages missing on it after a load run.
    tA.drop = true; // B never gets these live
    await mA.sendText(b, 'one');
    await mA.sendText(b, 'two');
    await _settle();
    tA.drop = false;
    tA.sentTo.clear();
    final device = _id(0x5A);
    await mA.deliverInbound(
      InboundMessage(
        src: b,
        srcDevice: device,
        payload: WireEnvelope.sync(
          jsonEncode({
            'hw': {a.hex: 0},
            'ep': DateTime.now().millisecondsSinceEpoch,
          }),
        ).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await _settle();
    final reshipped = [
      for (final (to, kind) in tA.sentTo)
        if (kind == WireKind.message) to,
    ];
    expect(reshipped, hasLength(2), reason: 'premise: the beacon was answered');
    expect(reshipped.toSet(), {device},
        reason: 'the re-ship went where routing pointed, not to the asker');
  });

  test('a hole given up on is asked for again later, and filled', () async {
    // Giving up floors past the hole, and then nothing ever asked for it: the
    // peer re-ships from our high-water, which sits above it. Measured on the
    // stand: five of the counterpart's messages missing on one device for
    // good, held by the counterpart and by the other device.
    await mA.dispose();
    await mB.dispose();
    var clock = DateTime.now();
    mA = MessagingService(tA, sA, now: () => clock)..start();
    mB = MessagingService(tB, sB, now: () => clock)..start();
    await mA.sendText(b, 'keep'); // seq 1
    await _settle();
    tA.dropIfBodyContains = {'stuck'};
    await mA.sendText(b, 'stuck'); // seq 2 — lost for now
    await _settle();
    await mA.sendText(b, 'after'); // seq 3
    await _settle();
    for (var round = 0; round < 8; round++) {
      await mB.reconcileOnConnect();
      await _settle();
    }
    expect((await sB.conversationSync(a.hex)).highWater[a.hex], 3,
        reason: 'premise: B gave up on the hole');
    expect((await sB.loadMessages(a.hex)).map((m) => m.body),
        isNot(contains('stuck')));

    // Whatever ate it is gone; an hour later it is asked for, and arrives.
    tA.dropIfBodyContains = {};
    clock = clock.add(const Duration(minutes: 61));
    await mA.sendText(b, 'an hour on'); // the peer is plainly answering
    await _settle();
    await mB.reconcileOnConnect();
    await _settle();
    expect((await sB.loadMessages(a.hex)).map((m) => m.body),
        contains('stuck'),
        reason: 'a hole given up on was never asked for again');

    // Filled: the next due ask forgets it instead of asking once more.
    clock = clock.add(const Duration(minutes: 61));
    await mB.reconcileOnConnect();
    await _settle();
    expect(await sB.getSetting('syncgaveup:${a.hex}'), anyOf(isNull, ''));
  });

  test('a file lost on the live path self-heals via gap-fill (filePost)', () async {
    await mA.sendText(b, 'hi'); // seq 1 — so the file is seq 2 in the stream
    await _settle();

    tA.drop = true;
    final bytes = Uint8List.fromList(List.generate(5000, (i) => i % 256));
    await mA.sendFile(b, bytes, 'photo.bin');
    await _settle();
    expect(
      (await sB.loadMessages(a.hex)).where((m) => m.isFile),
      isEmpty,
      reason: 'the file frames were dropped — B has no file yet',
    );

    // Reconnect: B beacons hw=1; A re-ships the file (meta seq 2 + chunks).
    tA.drop = false;
    await mB.reconcileOnConnect();
    await _settle();

    final files = (await sB.loadMessages(
      a.hex,
    )).where((m) => m.isFile).toList();
    expect(files, hasLength(1), reason: 'gap-fill re-shipped the file');
    expect(files.single.seq, 2, reason: 'folded under the sender filePost seq');
    expect(
      await sB.loadFile(files.single.fileId!),
      bytes,
      reason: 'the blob bytes round-tripped',
    );
    // The file folded under the SENDER's send-time, not B's receive time — so the
    // convergent (effective_ts, author, seq) order is identical on both devices.
    final aFile = (await sA.loadMessages(b.hex)).firstWhere((m) => m.isFile);
    expect(
      files.single.timestamp,
      aFile.timestamp,
      reason: 'file display time converges to the sender send-time',
    );
    final sync = await sB.conversationSync(a.hex);
    expect(sync.highWater[a.hex], 2);
    expect(sync.holes[a.hex], isNull);
  });

  test(
    'a PARTIALLY-received file resumes — only the MISSING chunks re-send',
    () async {
      await mA.sendText(b, 'hi'); // seq 1
      await _settle();
      // ~3 chunks at 6000 B/chunk. Drop ONLY chunk index 1 on the first push, so
      // B holds chunks 0 and 2 but the transfer is incomplete.
      final bytes = Uint8List.fromList(
        List.generate(13000, (i) => (i * 7) % 256),
      );
      tA.dropChunks = {1};
      await mA.sendFile(b, bytes, 'big.bin');
      await _settle();
      expect(
        (await sB.loadMessages(a.hex)).where((m) => m.isFile),
        isEmpty,
        reason: 'one chunk dropped — transfer incomplete, no file message yet',
      );

      // Reconnect: B beacons → A probes (fileQuery) → B NACKs [1] → A re-sends ONLY
      // chunk 1 (resumable), NOT the whole blob.
      tA.dropChunks = {};
      tA.chunkSends = 0;
      await mB.reconcileOnConnect();
      await _settle();

      final files = (await sB.loadMessages(
        a.hex,
      )).where((m) => m.isFile).toList();
      expect(files, hasLength(1), reason: 'the file completed');
      expect(
        await sB.loadFile(files.single.fileId!),
        bytes,
        reason: 'blob bytes round-trip',
      );
      expect(
        tA.chunkSends,
        1,
        reason: 'resumable: only the missing chunk re-sent, not all 3',
      );
    },
  );

  test('the receive-time bound on a message stamp is ONE-SIDED and tolerates '
      'honest drift', () {
    const now = 1700000000000;
    const week = Duration(days: 7);

    // The past is never touched. A device a week offline receives a mirror of
    // last Tuesday's message and must keep last Tuesday; and a stamp in the
    // past cannot float ABOVE anything anyway — the author-monotone effective
    // ts floor in loadMessages puts it back into its author's causal place.
    expect(
      messageTsOnReceipt(now - week.inMilliseconds, now),
      now - week.inMilliseconds,
    );
    expect(messageTsOnReceipt(0, now), 0);
    expect(messageTsOnReceipt(now, now), now);

    // Honest drift is believed to the millisecond, all the way to the bound.
    // This is the whole reason the bound is a TOLERANCE and not "anything ahead
    // of my clock": ordinary traffic is stored byte-identically on every device
    // the owner has, so the convergent display order is untouched by this rule.
    expect(
      messageTsOnReceipt(now + kMessageClockSkew.inMilliseconds, now),
      now + kMessageClockSkew.inMilliseconds,
      reason: 'a sender exactly at the tolerated skew is still believed',
    );

    // One millisecond past it is not a clock reading any more, and the only
    // time the receiver actually knows is when the thing arrived.
    expect(
      messageTsOnReceipt(now + kMessageClockSkew.inMilliseconds + 1, now),
      now,
    );
    expect(
      messageTsOnReceipt(now + const Duration(days: 365).inMilliseconds, now),
      now,
    );
  });

  test('a wire message stamped past the tolerated skew is stored at the moment '
      'it ARRIVED — once, and a re-delivery never restamps it', () async {
    // A private receiver with a held clock: this asserts an exact stored value,
    // so it must not race DateTime.now.
    var wall = DateTime.utc(2026, 8, 3, 12);
    final arrivedAt = wall.millisecondsSinceEpoch;
    final tC = _LossyTransport(b);
    final sC = HiddenVolumeStorage(_memOpener());
    await sC.open(password: 'c', createIfMissing: true);
    final mC = MessagingService(tC, sC, now: () => wall)..start();
    addTearDown(mC.dispose);
    await sC.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
    Future<int> tsOf(String id) async => (await sC.loadMessages(
      a.hex,
    )).firstWhere((m) => m.id == id).timestamp.millisecondsSinceEpoch;

    // A sender whose clock is honestly a few minutes fast is stored VERBATIM:
    // the (effective_ts, author, seq) order stays identical across devices for
    // every message a real clock can produce.
    final honest = arrivedAt + kMessageClockSkew.inMilliseconds - 1000;
    tC.inject(
      a,
      WireEnvelope.message(
        'nearly now',
        id: 'skew-1',
        sentAtMs: honest,
        seq: 1,
      ).encode(),
    );
    await _settle();
    expect(
      await tsOf('skew-1'),
      honest,
      reason: 'inside the tolerance the sender is believed exactly',
    );

    final ordinary = (await sC.loadMessages(a.hex)).firstWhere(
      (m) => m.id == 'skew-1',
    );
    expect(ordinary.receivedAt?.millisecondsSinceEpoch, arrivedAt);
    expect(ordinary.claimedSentAt?.millisecondsSinceEpoch, honest);
    expect(ordinary.readSequencePortable, isTrue);

    // A stamp no clock produces is replaced by the receive time. Left alone it
    // would own the bottom of this chat, the conversation-list preview and the
    // top of the chat list until 2100.
    const year2100 = 4102444800000;
    tC.inject(
      a,
      WireEnvelope.message(
        'from the future',
        id: 'fut-1',
        sentAtMs: year2100,
        seq: 2,
      ).encode(),
    );
    await _settle();
    expect(
      await tsOf('fut-1'),
      arrivedAt,
      reason: 'not a time — stored as the moment of receipt',
    );

    // The second-order harm is gone with it: markRead takes the conversation's
    // NEWEST timestamp as the read watermark and setReadMarker only ever moves
    // forward, so one 2100-stamped row used to retire this conversation's
    // unread badge permanently.
    await sC.markRead(a.hex);
    expect(
      await sC.readMarker(a.hex),
      lessThanOrEqualTo(arrivedAt + kMessageClockSkew.inMilliseconds),
    );

    // ONCE, at receipt. The sender's outbox re-sends un-acked frames and the
    // gap-fill beacon re-ships whole ranges, so this exact frame comes back —
    // hours later, against a clock that has moved. The stored stamp must not
    // follow it, or the row climbs back to the top every time it is re-offered.
    wall = wall.add(const Duration(hours: 3));
    tC.inject(
      a,
      WireEnvelope.message(
        'from the future',
        id: 'fut-1',
        sentAtMs: year2100,
        seq: 2,
      ).encode(),
    );
    await _settle();
    expect(
      await tsOf('fut-1'),
      arrivedAt,
      reason: 'stamped once on arrival; a re-delivery must not restamp it',
    );
    // ...and re-reading the log is a pure re-fold, never a re-stamp.
    expect(await tsOf('fut-1'), arrivedAt);
    final retained = (await sC.loadMessages(a.hex)).firstWhere(
      (m) => m.id == 'fut-1',
    );
    expect(retained.receivedAt?.millisecondsSinceEpoch, arrivedAt);
    expect(retained.claimedSentAt?.millisecondsSinceEpoch, year2100);
    expect(retained.readSequencePortable, isTrue);
    // The author has sent one more message after correcting its clock.
    wall = wall.subtract(const Duration(days: 3650));
    tC.inject(
      a,
      WireEnvelope.message(
        'after correction', id: 'skew-3',
        sentAtMs: wall.millisecondsSinceEpoch, seq: 3,
      ).encode(),
    );
    await _settle();
    expect(
      (await sC.loadUnreadMessages(a.hex)).map((m) => m.id),
      ['skew-3'],
    );
    await mC.dispose();
    await sC.close();
    await sC.open(password: 'c', createIfMissing: false);
    final reopened = (await sC.loadMessages(a.hex)).firstWhere(
      (m) => m.id == 'fut-1',
    );
    expect(reopened.receivedAt?.millisecondsSinceEpoch, arrivedAt);
    expect(reopened.claimedSentAt?.millisecondsSinceEpoch, year2100);
  });

  test('a peer that LOST its message data re-syncs from zero on reconnect '
      '(Case-A wipe recovery via the beacon)', () async {
    await mA.sendText(b, 'm1');
    await mA.sendText(b, 'm2');
    await mA.sendText(b, 'm3');
    await _settle();
    expect((await sB.loadMessages(a.hex)).length, greaterThanOrEqualTo(3));

    // B reinstalls: a fresh, EMPTY space that re-adds A as an accepted contact
    // (the relationship survives a wipe; only the message log is gone). A still
    // holds B accepted with the full log.
    await mB.dispose();
    final tB2 = _LossyTransport(b);
    tA.peer = tB2;
    tB2.peer = tA;
    final sB2 = HiddenVolumeStorage(_memOpener());
    await sB2.open(password: 'b2', createIfMissing: true);
    await sB2.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
    final mB2 = MessagingService(tB2, sB2)..start();
    addTearDown(mB2.dispose);

    // Reconnect: B2 beacons hw[A]={} (it holds nothing) → A re-ships everything.
    await mB2.reconcileOnConnect();
    await _settle();

    final recovered = (await sB2.loadMessages(
      a.hex,
    )).map((m) => m.body).toSet();
    expect(
      recovered,
      containsAll(['m1', 'm2', 'm3']),
      reason: 'the wiped peer recovered the whole conversation from the log',
    );
  });

  test(
    'gap-fill is bidirectional from a single reconnect (beacon-back)',
    () async {
      // Both sides send while the OTHER direction is dropped, so each is missing
      // one of the other's messages; a single reconnect must heal both ways.
      await mA.sendText(b, 'a-live');
      await mB.sendText(a, 'b-live');
      await _settle();

      tA.drop = true;
      tB.drop = true;
      await mA.sendText(b, 'a-lost');
      await mB.sendText(a, 'b-lost');
      await _settle();
      expect(
        (await sB.loadMessages(a.hex)).map((m) => m.body),
        isNot(contains('a-lost')),
      );
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.body),
        isNot(contains('b-lost')),
      );

      // One side reconnecting beacons; the handler beacons back, so BOTH heal.
      tA.drop = false;
      tB.drop = false;
      await mB.reconcileOnConnect();
      await _settle();

      expect(
        bodies0(await sB.loadMessages(a.hex)).map((m) => m.body),
        contains('a-lost'),
        reason: "B recovered A's lost message",
      );
      expect(
        bodies0(await sA.loadMessages(b.hex)).map((m) => m.body),
        contains('b-lost'),
        reason: "A recovered B's lost message via the beacon-back",
      );
    },
  );

  test('peers whose early history was erased at the source CONVERGE via the '
      'beacon floor instead of an endless holes/reship ping-pong', () async {
    await mA.sendText(b, 'old-1');
    await mA.sendText(b, 'old-2');
    await mB.sendText(a, 'old-b1');
    await _settle();

    // Wholesale log erase on BOTH ends while the per-author seq counters keep
    // advancing (the bench /purge_files state — the same shape as any lost
    // early history). The erased prefix no longer exists at its AUTHOR, so no
    // re-request can ever fill it.
    await sA.purgeMessageLog();
    await sB.purgeMessageLog();

    await mA.sendText(b, 'new-a'); // A's stream: rows {3} everywhere
    await _settle();

    // Without the floor, B saw A:{3} as hw=0 + hole [1..2] and every beacon
    // round re-triggered the same futile reship of 'new-a', forever.
    await mB.reconcileOnConnect();
    await _settle();

    final syncB = await sB.conversationSync(a.hex);
    expect(
      syncB.highWater[a.hex],
      3,
      reason:
          "A's beacon floor closes the erased prefix — hw reaches the "
          'live message',
    );
    expect(
      syncB.holes,
      isEmpty,
      reason: 'nothing left to re-request: the ping-pong driver is gone',
    );

    final syncA = await sA.conversationSync(b.hex);
    expect(
      syncA.holes,
      isEmpty,
      reason: "the beacon-back carries B's floor so A converges too",
    );

    // The live message itself is intact.
    expect(
      (await sB.loadMessages(a.hex)).map((m) => m.body),
      contains('new-a'),
    );
  });

  test('a declared floor only silences the SENDER-OWN stream — a forged floor '
      'for another author is ignored', () async {
    await mA.sendText(b, 'a-1');
    await _settle();

    // Inject into A a beacon from B declaring a floor for A's OWN stream. The
    // handler only accepts fl[src.hex] (an author may void only its own
    // history), so A's stream state must not move.
    tA.inject(
      b,
      WireEnvelope.sync('{"hw":{},"fl":{"${a.hex}":99},"ep":1}').encode(),
    );
    await _settle();

    final syncA = await sA.conversationSync(b.hex);
    // Had the forged floor been applied, A's own hw would have jumped to 99.
    expect(
      syncA.highWater[a.hex] ?? 0,
      lessThan(99),
      reason: "a peer must not be able to void another author's stream",
    );
  });

  // A sequence number is a SLOT — which position in whose stream — and every
  // door that admits one from the wire takes the same bound, in one place. Out
  // of range the frame goes; the value is never pulled into range, because two
  // different events folded onto one slot lose one of them and make the
  // already-applied checks answer yes for something never seen.
  group('a sequence number off the wire is bounded, and out of range the frame '
      'is dropped rather than clamped', () {
    test('a void slot naming a seq past the maximum records nothing', () async {
      await mA.sendText(b, 'one');
      await _settle();
      expect(
        (await sB.conversationSync(a.hex)).highWater[a.hex],
        1,
        reason: 'sanity: the honest slot 1 is held',
      );

      // ~60 bytes from the ACCEPTED contact, and no visible message at all.
      tB.inject(a, const WireEnvelope.voidSeq(kMaxWireSeq + 1).encode());
      await _settle();

      final sync = await sB.conversationSync(a.hex);
      expect(sync.highWater[a.hex], 1, reason: 'the slot was never recorded');
      expect(
        sync.holes[a.hex],
        isNull,
        reason: 'and no span was opened up to the number it named',
      );

      // The bound is on the value, not on the sender: A is still a contact in
      // good standing and its next honest message lands as usual.
      await mA.sendText(b, 'two');
      await _settle();
      expect(
        (await sB.loadMessages(a.hex)).map((m) => m.body),
        contains('two'),
      );
    });

    // The pair with the test above: that one names one PAST the maximum and
    // must record nothing, this one names the maximum ITSELF and must record
    // it. Deliberately separate fixtures — asserting both in one conversation
    // proves nothing, because a slot at the maximum and a slot just above it
    // are adjacent, so the hole shape is identical whether the second lands or
    // not.
    test(
      'the bound is inclusive: the maximum itself is a usable slot',
      () async {
        await mA.sendText(b, 'one');
        await _settle();

        tB.inject(a, const WireEnvelope.voidSeq(kMaxWireSeq).encode());
        await _settle();
        expect(
          (await sB.conversationSync(a.hex)).holes[a.hex],
          [(2, kMaxWireSeq - 1)],
          reason: 'the maximum is a real slot, not one past the end',
        );
      },
    );

    test('a message carrying an out-of-range seq does not arrive at some other '
        'slot instead — it does not arrive at all', () async {
      await mA.sendText(b, 'one');
      await _settle();

      tB.inject(
        a,
        const WireEnvelope.message(
          'poison',
          id: 'p1',
          seq: kMaxWireSeq + 1,
        ).encode(),
      );
      await _settle();

      // Clamping would have stored this at the largest accepted slot, where it
      // would sit in the chat and occupy a slot its author never used.
      expect(
        (await sB.loadMessages(a.hex)).map((m) => m.body),
        isNot(contains('poison')),
      );
      expect(
        (await sB.conversationSync(a.hex)).highWater[a.hex],
        1,
        reason: 'no slot of the peer stream moved',
      );
    });

    test('a clear whose watermark names a seq past the maximum is dropped, and '
        'the history it aimed at stays', () async {
      await mA.sendText(b, 'keep me');
      await _settle();
      expect((await sB.loadMessages(a.hex)).length, 1);

      tB.inject(
        a,
        WireEnvelope.clear(
          jsonEncode({a.hex: kMaxWireSeq + 1}),
          seq: 5,
        ).encode(),
      );
      await _settle();

      expect(
        (await sB.loadMessages(a.hex)).map((m) => m.body),
        contains('keep me'),
      );
    });

    // The paired floor tests: the first proves an injected beacon really is
    // acted on here (the handler throttles, so without it the second could
    // pass while doing nothing at all).
    test('an in-range beacon floor is applied', () async {
      await mA.sendText(b, 'a-1');
      await _settle();

      tB.inject(
        a,
        WireEnvelope.sync('{"hw":{},"fl":{"${a.hex}":3},"ep":1}').encode(),
      );
      await _settle();

      expect(
        (await sB.conversationSync(a.hex)).highWater[a.hex],
        3,
        reason: "the peer's declared prefix closed over its own stream",
      );
    });

    test('a beacon floor past the maximum is ignored, so gap-fill for that '
        'peer survives', () async {
      await mA.sendText(b, 'a-1');
      await _settle();

      tB.inject(
        a,
        WireEnvelope.sync(
          '{"hw":{},"fl":{"${a.hex}":${kMaxWireSeq + 1}},"ep":1}',
        ).encode(),
      );
      await _settle();

      // A floor is monotonic and permanent: applied once, every later message
      // from this peer sits below a mark claiming it no longer exists at the
      // source, and nothing can ever be re-requested in this chat again.
      expect(
        (await sB.conversationSync(a.hex)).highWater[a.hex],
        1,
        reason:
            'a prefix nobody could have reached must not retire the '
            'stream',
      );
    });
  });

  /// OWNER'S DECISION 2(b): a device pulls what it missed from the COUNTERPART.
  ///
  /// The seq gap-fill cannot do it for messages MY OTHER DEVICE wrote: each
  /// device numbers its own stream and the counterpart files them all under
  /// one author, so nothing says which of them this device lacks. Measured on
  /// the stand: nine messages a device sent before it died, held by the
  /// counterpart and by nobody else, never seen by its sibling.
  group('my own messages come back from the counterpart', () {
    final sibling = _id(7);
    late DateTime at;

    Future<void> theSiblingWrote(String id, String body) {
      at = at.add(const Duration(seconds: 1));
      return sB.appendMessage(
        Message(
          id: id,
          conversationId: a.hex,
          direction: MessageDirection.incoming,
          body: body,
          timestamp: at,
          status: MessageStatus.delivered,
          author: a.hex,
          seq: 40 + at.second,
        ),
      );
    }

    setUp(() async {
      await mA.sendText(b, 'shared');
      await _settle();
      at = DateTime.now();
    });

    Future<Future<int> Function()> editRounds() async {
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      return () async {
        clock = clock.add(const Duration(seconds: 6));
        tB.sentSyncBodies.clear();
        await mA.reconcileOnConnect();
        await _settle();
        return tB.sentSyncBodies.where((body) => body.contains('"e":')).length;
      };
    }

    test(
      'a higher-revision peer echo is not replayed as an authored edit',
      () async {
        final round = await editRounds();
        final shared = (await sA.loadMessages(
          b.hex,
        )).singleWhere((m) => m.body == 'shared');
        await sB.editMessage(a.hex, shared.id, 'handed-back edit', seq: 99);
        expect(await round(), 1);
        expect(
          (await sA.loadMessageById(b.hex, shared.id))!.body,
          'handed-back edit',
        );
        expect(
          (await sA.loadEventsSince(b.hex, shared.author!, 0))
              .where((event) => event.kind.name == 'edit')
              .map((event) => event.body),
          isNot(contains('handed-back edit')),
        );
      },
    );

    test(
      'an old outgoing row keeps its reflected revision outside the peer stream',
      () async {
        final round = await editRounds();
        for (final entry in [
          (sA, b, MessageDirection.outgoing, b),
          (sB, a, MessageDirection.incoming, a),
        ]) {
          await entry.$1.appendMessage(
            Message(
              id: 'old-own-row',
              conversationId: entry.$2.hex,
              direction: entry.$3,
              body: 'old text',
              timestamp: DateTime.now(),
              author: entry.$4.hex,
              seq: 7,
              status: MessageStatus.delivered,
            ),
          );
        }
        final before = (await sA.conversationSync(b.hex)).highWater[b.hex];
        await sB.editMessage(
          a.hex,
          'old-own-row',
          'recovered old row edit',
          seq: 99,
        );
        expect(await round(), 1);
        expect(
          (await sA.loadMessageById(b.hex, 'old-own-row'))!.body,
          'recovered old row edit',
        );
        expect((await sA.editSeqs(b.hex))['old-own-row'], 99);
        expect((await sA.conversationSync(b.hex)).highWater[b.hex], before);
        expect(await round(), 0);
      },
    );

    test('an own echo cannot edit a received message', () async {
      final round = await editRounds();
      await sA.appendMessage(
        Message(
          id: 'received-row',
          conversationId: b.hex,
          direction: MessageDirection.incoming,
          body: 'received text',
          timestamp: DateTime.now(),
          author: b.hex,
          seq: 5,
        ),
      );
      await round();
      tA.inject(
        b,
        WireEnvelope.sync(
          jsonEncode({
            'echo': {
              'id': 'received-row',
              'b': 'forged replacement',
              'ts': 1,
              'e': 99,
            },
          }),
        ).encode(),
      );
      await _settle();
      expect(
        (await sA.loadMessageById(b.hex, 'received-row'))!.body,
        'received text',
      );
      expect((await sA.editSeqs(b.hex))['received-row'], isNull);
    });

    test(
      'a reflected pending row is never automatically sent as an authored post',
      () async {
        await sA.appendMessage(
          Message(
            id: 'reflected-pending',
            conversationId: b.hex,
            direction: MessageDirection.outgoing,
            body: 'reflected only',
            timestamp: DateTime.now(),
            author: a.hex,
            seq: 8,
            positionVerified: true,
            edited: true,
            reflectedEdit: true,
          ),
        );
        await mA.flushOutbox();
        await _settle();
        expect(await sB.loadMessageById(a.hex, 'reflected-pending'), isNull);
      },
    );

    test(
      'a full 100-edit beacon carries hashes and recovers every equal revision',
      () async {
        final round = await editRounds();
        final original = (await sA.loadMessages(
          b.hex,
        )).singleWhere((m) => m.body == 'shared');
        await sA.deleteMessage(b.hex, original.id);
        await sB.deleteMessage(a.hex, original.id);
        final winners = <String, String>{};
        for (var i = 0; i < 100; i++) {
          final id = 'window-$i';
          final values = ['left-$i', 'right-$i']
            ..sort(
              (x, y) => messageEditContentHash(
                x,
                const [],
              ).compareTo(messageEditContentHash(y, const [])),
            );
          winners[id] = values.last;
          for (final entry in [
            (sA, b, MessageDirection.outgoing),
            (sB, a, MessageDirection.incoming),
          ]) {
            await entry.$1.appendMessage(
              Message(
                id: id,
                conversationId: entry.$2.hex,
                direction: entry.$3,
                body: 'original-$i',
                timestamp: DateTime.utc(2020).add(Duration(seconds: i)),
                author: a.hex,
                seq: 100 + i,
                status: MessageStatus.delivered,
              ),
            );
            await entry.$1.editMessage(
              entry.$2.hex,
              id,
              entry.$1 == sA ? values.first : values.last,
              seq: kMaxWireSeq,
            );
          }
        }
        tA.sentSyncBodies.clear();
        expect(await round(), kOwnEchoCap);
        final request = tA.sentSyncBodies
            .map((body) => jsonDecode(body) as Map)
            .firstWhere((body) => body['oh'] != null);
        expect(request['ow'], hasLength(100));
        expect(request['oe'], hasLength(100));
        expect(request['oh'], hasLength(100));
        expect(utf8.encode(jsonEncode(request)).length, lessThan(12 * 1024));
        expect(await round(), kOwnEchoCap);
        expect(await round(), 0);
        for (final message in await sA.loadMessages(b.hex)) {
          expect(message.body, winners[message.id]);
          expect(message.reflectedEdit, isTrue);
        }
      },
    );

    test('equal-revision own edit converges through the counterpart', () async {
      final round = await editRounds();
      final shared = (await sA.loadMessages(
        b.hex,
      )).singleWhere((m) => m.body == 'shared');
      final values = ['concurrent-left', 'concurrent-right']
        ..sort(
          (x, y) => messageEditContentHash(
            x,
            const [],
          ).compareTo(messageEditContentHash(y, const [])),
        );
      await sA.editMessage(b.hex, shared.id, values.first, seq: 99);
      await sB.editMessage(a.hex, shared.id, values.last, seq: 99);
      tA.sentKinds.clear();

      expect(await round(), 1);
      expect((await sA.loadMessageById(b.hex, shared.id))!.body, values.last);
      expect((await sA.editSeqs(b.hex))[shared.id], 99);
      expect(
        (await sA.loadEventsSince(b.hex, shared.author!, 0))
            .where((event) => event.kind.name == 'edit')
            .map((event) => event.body),
        isNot(contains(values.last)),
        reason: 'a reflected value must not become a new authored edit',
      );
      expect(
        await round(),
        0,
        reason: 'the same edit must not be handed back forever',
      );
    });

    test(
      'equal-revision same-text emoji converges through the counterpart',
      () async {
        final round = await editRounds();
        final shared = (await sA.loadMessages(
          b.hex,
        )).singleWhere((m) => m.body == 'shared');
        final emoji =
            [
              [InlineCustomEmoji(offset: 0, dataB64: 'AQ==')],
              [InlineCustomEmoji(offset: 0, dataB64: 'Ag==')],
            ]..sort(
              (x, y) => messageEditContentHash(kInlineCustomEmojiFallback, x)
                  .compareTo(
                    messageEditContentHash(kInlineCustomEmojiFallback, y),
                  ),
            );
        await sA.editMessage(
          b.hex,
          shared.id,
          kInlineCustomEmojiFallback,
          seq: 99,
          customEmoji: emoji.first,
        );
        await sB.editMessage(
          a.hex,
          shared.id,
          kInlineCustomEmojiFallback,
          seq: 99,
          customEmoji: emoji.last,
        );

        expect(await round(), 1);
        expect(
          encodeInlineCustomEmoji(
            (await sA.loadMessageById(b.hex, shared.id))!.customEmoji,
          ),
          encodeInlineCustomEmoji(emoji.last),
        );
        expect(await round(), 0);
      },
    );

    test(
      'same-text own echo persists the later edit revision across reopen',
      () async {
        final round = await editRounds();
        final shared = (await sA.loadMessages(
          b.hex,
        )).singleWhere((m) => m.body == 'shared');
        await sA.editMessage(b.hex, shared.id, 'same text', seq: 7);
        await sB.editMessage(a.hex, shared.id, 'same text', seq: 99);

        expect(await round(), 1);
        expect(
          (await sA.editSeqs(b.hex))[shared.id],
          99,
          reason:
              'the revision must reach storage, not just a volatile suppression map',
        );
        await mA.dispose();
        await sA.close();
        expect(await sA.open(password: 'a'), isTrue);
        mA = MessagingService(tA, sA)..start();
        expect((await sA.editSeqs(b.hex))[shared.id], 99);
        expect((await sA.loadMessageById(b.hex, shared.id))!.body, 'same text');
      },
    );

    test('higher-revision same-text own echo updates inline emoji', () async {
      final round = await editRounds();
      final shared = (await sA.loadMessages(
        b.hex,
      )).singleWhere((m) => m.body == 'shared');
      await sA.editMessage(
        b.hex,
        shared.id,
        kInlineCustomEmojiFallback,
        seq: 7,
        customEmoji: [InlineCustomEmoji(offset: 0, dataB64: 'AQ==')],
      );
      final edited = [InlineCustomEmoji(offset: 0, dataB64: 'Ag==')];
      await sB.editMessage(
        a.hex,
        shared.id,
        kInlineCustomEmojiFallback,
        seq: 99,
        customEmoji: edited,
      );

      expect(await round(), 1);
      expect(
        encodeInlineCustomEmoji(
          (await sA.loadMessageById(b.hex, shared.id))!.customEmoji,
        ),
        encodeInlineCustomEmoji(edited),
      );
      expect((await sA.editSeqs(b.hex))[shared.id], 99);
    });

    test(
      'invalid own echo revision cannot suppress a later real edit',
      () async {
        final round = await editRounds();
        final shared = (await sA.loadMessages(
          b.hex,
        )).singleWhere((m) => m.body == 'shared');
        await sA.editMessage(b.hex, shared.id, 'shared', seq: 7);
        await sB.editMessage(a.hex, shared.id, 'shared', seq: 7);
        expect(await round(), 0);
        tA.inject(
          b,
          WireEnvelope.sync(
            jsonEncode({
              'echo': {
                'id': shared.id,
                'b': 'shared',
                'ts': 1,
                'e': kMaxWireSeq + 1,
              },
            }),
          ).encode(),
        );
        await _settle();
        await sB.editMessage(a.hex, shared.id, 'real later text', seq: 99);

        expect(await round(), 1);
        expect(
          (await sA.loadMessageById(b.hex, shared.id))!.body,
          'real later text',
        );
      },
    );

    test('what my sibling sent while this device was away is handed back',
        () async {
      mA.myOtherDevices = () async => [sibling];
      await theSiblingWrote('sib-1', 'from the sibling, one');
      await theSiblingWrote('sib-2', 'from the sibling, two');
      // A line the counterpart wrote into the chat itself is not mine.
      at = at.add(const Duration(seconds: 1));
      await sB.appendMessage(
        Message(
          id: 'marker',
          conversationId: a.hex,
          direction: MessageDirection.incoming,
          body: kChatDeletedMarkerBody,
          timestamp: at,
        ),
      );

      await mA.reconcileOnConnect();
      await _settle();

      final mine = {
        for (final m in await sA.loadMessages(b.hex)) m.id: m,
      };
      expect(mine.keys, containsAll(['sib-1', 'sib-2']),
          reason: 'the counterpart held my messages and did not hand them back');
      expect(mine['sib-1']!.direction, MessageDirection.outgoing,
          reason: 'my own message came back as if the peer had written it');
      expect(mine['sib-1']!.status, MessageStatus.delivered,
          reason: 'a sent row would be re-sent by the outbox to the peer');
      expect(mine.keys, isNot(contains('marker')),
          reason: "the peer's own marker came back as a line I wrote");
    });

    test("a message handed back is filed as mine, not in the peer's stream",
        () async {
      // Stored without an author, the row was taken for the PEER's and
      // numbered in the peer's stream from a local counter; an edit of it then
      // landed there at a number from mine, where it can sit on a slot the
      // peer's real message is still owed.
      final identity = _id(9).hex;
      mA.selfIdentityHex = () async => identity;
      addTearDown(() => mA.selfIdentityHex = null);
      mA.myOtherDevices = () async => [sibling];
      final before = (await sA.conversationSync(b.hex)).highWater[b.hex];
      await theSiblingWrote('sib-1', 'from the sibling, one');

      await mA.reconcileOnConnect();
      await _settle();

      final row = await sA.loadMessageById(b.hex, 'sib-1');
      expect(row, isNotNull, reason: 'premise: the message came back');
      expect(row!.author, identity);
      expect((await sA.conversationSync(b.hex)).highWater[b.hex], before,
          reason: "my own message moved the peer's stream");
    });

    test('a late own-device mirror repairs the position of a real peer echo',
        () async {
      final identity = _id(9).hex;
      mA.selfIdentityHex = () async => identity;
      mA.myOtherDevices = () async => [sibling];
      mA.isOwnDevice = (id) async => id == sibling;
      await theSiblingWrote('late-origin', 'from my other device');
      await mA.reconcileOnConnect();
      await _settle();
      final recovered = (await sA.loadMessageById(b.hex, 'late-origin'))!;
      expect(recovered.positionVerified, isFalse);
      final source = (await sA.loadMessages(b.hex))
          .singleWhere((m) => m.body == 'shared');
      expect(source.positionVerified, isTrue);
      expect(recovered.author, identity);
      expect(recovered.seq, isNot(73));
      expect(recovered.ordering, isNull);
      expect(await mA.applyMirroredMessage(
        author: sibling.hex, seq: 73, peer: b, msgId: recovered.id,
        direction: MessageDirection.outgoing, body: recovered.body,
        tsMs: recovered.timestamp.millisecondsSinceEpoch,
      ), isTrue);
      final repaired = (await sA.loadMessageById(b.hex, recovered.id))!;
      expect(repaired.ordering, (author: sibling.hex, seq: 73));
      expect(repaired.body, recovered.body);
      expect(repaired.seq, recovered.seq,
          reason: 'the echoed row must remain off my authentic send stream');
      expect(await sA.loadEventsSince(b.hex, sibling.hex, 0), isEmpty);
    });

    test('an edit my sibling made while this device was away is handed back',
        () async {
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      final shared = (await sA.loadMessages(b.hex))
          .singleWhere((m) => m.body == 'shared');
      // The sibling's edit reached the counterpart, not this device.
      await sB.editMessage(a.hex, shared.id, 'shared, edited', seq: 99);

      Future<int> round() async {
        clock = clock.add(const Duration(seconds: 6));
        tB.sentSyncBodies.clear();
        await mA.reconcileOnConnect();
        await _settle();
        return tB.sentSyncBodies.where((b) => b.contains('"e":')).length;
      }

      expect(await round(), 1, reason: 'the later text was not handed back');
      final now = await sA.loadMessageById(b.hex, shared.id);
      expect(now!.body, 'shared, edited',
          reason: 'the counterpart held a later text and kept it to itself');
      expect(now.edited, isTrue);
      // This device now holds that edit, and says so: nothing comes back.
      expect(await round(), 0,
          reason: 'an edit already applied was handed back again');
    });

    test('the same text at another number is handed back once, not forever',
        () async {
      // An edit mirrored before edits carried their seq was numbered on this
      // device: the text matches the counterpart's, the number does not, and
      // every ask handed the same text back.
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      final shared = (await sA.loadMessages(b.hex))
          .singleWhere((m) => m.body == 'shared');
      await sA.editMessage(b.hex, shared.id, 'same text');
      await sB.editMessage(a.hex, shared.id, 'same text', seq: 99);

      Future<int> round() async {
        clock = clock.add(const Duration(seconds: 6));
        tB.sentSyncBodies.clear();
        await mA.reconcileOnConnect();
        await _settle();
        return tB.sentSyncBodies.where((b) => b.contains('"e":')).length;
      }

      expect(await round(), 1, reason: 'premise: a higher number is news');
      expect(await round(), 0,
          reason: 'the same text came back on every ask');
    });

    test('the same ask is answered twice, not on every beacon', () async {
      // A line I deleted on this device stays out of my list, so the peer
      // would hand it back on every round — the storm the re-ship had. Twice,
      // because the answer is live and an asker that lost it asks again with
      // the same list (measured: eleven minutes for three messages).
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      await theSiblingWrote('sib-1', 'from the sibling, one');

      Future<int> round() async {
        clock = clock.add(const Duration(seconds: 6));
        tB.sentSyncBodies.clear();
        await mA.reconcileOnConnect();
        await _settle();
        return tB.sentSyncBodies.where((b) => b.contains('"echo"')).length;
      }

      expect(await round(), 1, reason: 'premise: the first ask is answered');
      await sA.deleteMessage(b.hex, 'sib-1');
      expect(await round(), 1, reason: 'a lost answer must get a second go');
      expect(await round(), 0, reason: 'the same ask was answered a third time');
      clock = clock.add(const Duration(minutes: 11));
      expect(await round(), 1, reason: 'the pause is not forever');
    });

    test('an answer of "nothing yet" does not hold back the real one',
        () async {
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];

      Future<int> round() async {
        clock = clock.add(const Duration(seconds: 6));
        tB.sentSyncBodies.clear();
        await mA.reconcileOnConnect();
        await _settle();
        return tB.sentSyncBodies.where((b) => b.contains('"echo"')).length;
      }

      expect(await round(), 0, reason: 'premise: nothing missing yet');
      expect(await round(), 0);
      expect(await round(), 0);
      // The same list from the asker, but now there IS something for it.
      await theSiblingWrote('sib-1', 'from the sibling, one');
      expect(await round(), 1,
          reason: 'an empty answer to the same ask withheld the real one');
    });

    test('a message older than my newest hundred comes back on an older page',
        () async {
      // Nine messages a device wrote before it died were four days older than
      // its sibling's newest hundred, and never came back.
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      final base = DateTime.now().subtract(const Duration(days: 10));
      // 150 of my messages, held on both sides; the sibling's one sits among
      // the OLDEST fifty.
      for (var i = 0; i < 150; i++) {
        final ts = base.add(Duration(minutes: i));
        final id = 'own-$i';
        await sA.appendMessage(Message(
          id: id, conversationId: b.hex, direction: MessageDirection.outgoing,
          body: id, timestamp: ts, status: MessageStatus.delivered,
        ));
        await sB.appendMessage(Message(
          id: id, conversationId: a.hex, direction: MessageDirection.incoming,
          body: id, timestamp: ts, status: MessageStatus.delivered,
          author: a.hex, seq: 1000 + i,
        ));
      }
      await sB.appendMessage(Message(
        id: 'sib-old', conversationId: a.hex,
        direction: MessageDirection.incoming, body: 'from the dead sibling',
        timestamp: base.add(const Duration(minutes: 20, seconds: 30)),
        status: MessageStatus.delivered, author: a.hex, seq: 2000,
      ));

      Future<bool> round() async {
        clock = clock.add(const Duration(seconds: 6));
        await mA.reconcileOnConnect();
        await _settle();
        return (await sA.loadMessages(b.hex)).any((m) => m.id == 'sib-old');
      }

      expect(await round(), isFalse, reason: 'premise: the newest page misses it');
      var back = false;
      for (var i = 0; i < 4 && !back; i++) {
        back = await round();
      }
      expect(back, isTrue, reason: 'no older page ever asked for it');
    });

    test('history from before my first message comes back on the oldest page',
        () async {
      // A device linked later: its sibling wrote these before it existed,
      // then died, and only the counterpart still holds them.
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      final base = DateTime.now().subtract(const Duration(days: 10));
      await sB.appendMessage(Message(
        id: 'before-me', conversationId: a.hex,
        direction: MessageDirection.incoming, body: 'before this device',
        timestamp: base.subtract(const Duration(days: 4)),
        status: MessageStatus.delivered, author: a.hex, seq: 3000,
      ));
      for (var i = 0; i < 150; i++) {
        final ts = base.add(Duration(minutes: i));
        await sA.appendMessage(Message(
          id: 'm-$i', conversationId: b.hex,
          direction: MessageDirection.outgoing, body: 'm-$i', timestamp: ts,
          status: MessageStatus.delivered,
        ));
        await sB.appendMessage(Message(
          id: 'm-$i', conversationId: a.hex,
          direction: MessageDirection.incoming, body: 'm-$i', timestamp: ts,
          status: MessageStatus.delivered, author: a.hex, seq: 1000 + i,
        ));
      }
      var back = false;
      for (var i = 0; i < 5 && !back; i++) {
        clock = clock.add(const Duration(seconds: 6));
        await mA.reconcileOnConnect();
        await _settle();
        back = (await sA.loadMessages(b.hex)).any((m) => m.id == 'before-me');
      }
      expect(back, isTrue, reason: 'history older than my first message never came');
    });

    test('a conversation I cleared does not get its history back', () async {
      await mB.dispose();
      var clock = DateTime.now();
      mB = MessagingService(tB, sB, now: () => clock)..start();
      mA.myOtherDevices = () async => [sibling];
      await sB.appendMessage(Message(
        id: 'before-clear', conversationId: a.hex,
        direction: MessageDirection.incoming, body: 'said before the clear',
        timestamp: DateTime.now().subtract(const Duration(days: 3)),
        status: MessageStatus.delivered, author: a.hex, seq: 3000,
      ));
      await mA.clearConversation(b);
      // Something of mine after the clear, so there is anything to ask with.
      await mA.sendText(b, 'after the clear');
      await _settle();
      for (var i = 0; i < 5; i++) {
        clock = clock.add(const Duration(seconds: 6));
        await mA.reconcileOnConnect();
        await _settle();
      }
      expect(
        (await sA.loadMessages(b.hex)).map((m) => m.id),
        isNot(contains('before-clear')),
        reason: 'the echo put a cleared conversation\'s history back',
      );
    });

    test('a device with no other device of mine does not ask', () async {
      mA.myOtherDevices = () async => const [];
      await theSiblingWrote('sib-1', 'from the sibling, one');

      await mA.reconcileOnConnect();
      await _settle();

      expect(tA.sentSyncBodies.where((b) => b.contains('"ow"')), isEmpty);
      expect((await sA.loadMessages(b.hex)).map((m) => m.id),
          isNot(contains('sib-1')));
    });

    test('an echo nobody asked for is not stored', () async {
      tA.inject(
        b,
        WireEnvelope.sync(
          jsonEncode({
            'echo': {'id': 'forged', 'b': 'I never said this', 'ts': 1},
          }),
        ).encode(),
      );
      await _settle();

      expect((await sA.loadMessages(b.hex)).map((m) => m.id),
          isNot(contains('forged')),
          reason: 'a counterpart wrote a line into my history unprompted');
    });
  });

  group('which of my messages the counterpart hands back', () {
    // (key, time) pairs; the log order is deliberately NOT time order.
    List<String> pick(
      List<(String, int)> theirs,
      Set<String> held,
      int since, {
      int cap = 50,
    }) => [
      for (final m in ownEchoesMissing(
        theirs: theirs,
        keyOf: (m) => m.$1,
        tsOf: (m) => m.$2,
        held: held,
        sinceMs: since,
        cap: cap,
      ))
        m.$1,
    ];

    test('only what is newer than the oldest message the asker listed', () {
      // `old` sits AFTER `shared` in the log (it was gap-filled late) but is
      // older than the asker's window: measured on the stand, a positional
      // anchor handed back 50 such messages the asker already held.
      expect(
        pick([('shared', 10), ('old', 5), ('y', 12), ('z', 13)], {'shared', 'z'}, 10),
        ['y'],
      );
    });

    test('an asker that lists nothing is answered with nothing', () {
      expect(pick([('x', 5)], {}, 0), isEmpty);
    });

    test('an older page is closed from above, exclusively', () {
      expect(
        ownEchoesMissing(
          theirs: [('a', 5), ('b', 9), ('c', 10), ('d', 12)],
          keyOf: (m) => m.$1,
          tsOf: (m) => m.$2,
          held: {'x'},
          sinceMs: 4,
          untilMs: 10,
        ).map((m) => m.$1),
        ['a', 'b'],
      );
    });

    group('an edit this device missed comes back too', () {
      // (key, ts, editSeq or null)
      List<String> pick(
        List<(String, int, int?)> theirs,
        Set<String> held,
        Map<String, int> heldEdits,
      ) => [
        for (final m in ownEchoesEdited(
          theirs: theirs,
          keyOf: (m) => m.$1,
          tsOf: (m) => m.$2,
          editSeqOf: (m) => m.$3,
          held: held,
          heldEdits: heldEdits,
          sinceMs: 0,
        ))
          m.$1,
      ];

      test('held as the original, edited at the counterpart: handed back', () {
        // Measured on the stand: six messages edited on one device showed the
        // original on the other device of mine for good ("already held").
        expect(pick([('a', 5, 126), ('b', 6, null)], {'a', 'b'}, {}), ['a']);
      });

      test('held at the same edit, or a later one: not handed back', () {
        expect(pick([('a', 5, 126)], {'a'}, {'a': 126}), isEmpty);
        expect(pick([('a', 5, 126)], {'a'}, {'a': 130}), isEmpty,
            reason: 'an edit made here and not yet at the counterpart');
        expect(pick([('a', 5, 126)], {'a'}, {'a': 120}), ['a']);
      });

      test('not held: that is the missing-message echo, not this one', () {
        expect(pick([('a', 5, 126)], {'x'}, {}), isEmpty);
      });

      test('held edits at newest-page lower bound remain repairable', () {
        final edited = ownEchoesEdited(
          theirs: [('anchor', 10, 126), ('inside', 11, 126)],
          keyOf: (m) => m.$1,
          tsOf: (m) => m.$2,
          editSeqOf: (m) => m.$3,
          held: {'anchor', 'inside'},
          heldEdits: const {},
          sinceMs: 10,
        );
        expect(edited.map((m) => m.$1).toSet(), {'anchor', 'inside'});
      });

      for (final bounds in [(10, 20), (20, 20)]) {
        test('held edits at timestamp bounds $bounds remain repairable', () {
          // A page of 100 known rows uses its first row as the lower anchor.
          // Other pages can share the same millisecond at either boundary.
          final rows = [
            ('first', bounds.$1, 126),
            ('last', bounds.$2, 126),
            ('neighbor', bounds.$2, 126),
            ('before', bounds.$1 - 1, 126),
            ('after', bounds.$2 + 1, 126),
          ];
          final edited = ownEchoesEdited(
            theirs: rows,
            keyOf: (m) => m.$1,
            tsOf: (m) => m.$2,
            editSeqOf: (m) => m.$3,
            held: {'first', 'last', 'before', 'after'},
            heldEdits: const {},
            sinceMs: bounds.$1,
            untilMs: bounds.$2,
          );
          expect(edited.map((m) => m.$1).toSet(), {'first', 'last'});
        });
      }
    });

    test('most asks name the newest page; every 4th walks the older ones', () {
      final pages = [for (var r = 1; r <= 16; r++) ownEchoPage(round: r, pages: 3)];
      expect(pages, [0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 2]);
      expect(ownEchoPage(round: 4, pages: 1), 0, reason: 'one page, no walk');
    });

    test('bounded to the NEWEST, in time order', () {
      expect(
        pick([('c', 4), ('a', 2), ('b', 3), ('s', 1)], {'s'}, 1, cap: 2),
        ['b', 'c'],
      );
    });
  });
}
