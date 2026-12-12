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
import 'package:xveil/domain/clear_policy.dart';
import 'package:xveil/domain/clear_request.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

/// 1:1 link that also captures the clear frames it carries, so a test can assert
/// a clear event leaks NO message id/text on the wire (only the watermark).
class _Link implements VeilTransport {
  _Link(this._me);
  final NodeId _me;
  final _in = StreamController<InboundMessage>.broadcast();
  _Link? peer;
  final List<WireEnvelope> clears = [];

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _in.stream;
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
    final env = WireEnvelope.decode(payload);
    if (env.kind == WireKind.clear) clears.add(env);
    peer?._in.add(
      InboundMessage(
        src: _me,
        payload: payload,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
  }

  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async => _in.close();
}

SpaceOpener _mem() {
  final s = FakeKvLogStore();
  return ({required password, required bool create}) => s;
}

class _ClearRecoveryStore extends FakeKvLogStore {
  bool refuseTombstone = false;
  bool refuseScrub = false;

  @override
  int commit(List<KvLogOp> ops) {
    if (refuseTombstone &&
        ops.whereType<AppendLogOp>().any((op) {
          final row = jsonDecode(utf8.decode(op.payload));
          return row is Map && row['op'] == 'del';
        })) {
      refuseTombstone = false;
      throw StateError('fixture tombstone write interrupted');
    }
    return super.commit(ops);
  }

  @override
  void scrub() {
    if (refuseScrub) throw StateError('fixture scrub interrupted');
    super.scrub();
  }

  Iterable<Map<String, dynamic>> get rows sync* {
    for (var ns = Ns.messageLogShardFirst; ns <= Ns.messageLogShardLast; ns++) {
      for (final row in iterLogRange(namespace: ns, limit: 512)) {
        yield jsonDecode(utf8.decode(row.payload)) as Map<String, dynamic>;
      }
    }
  }
}

class _ClearRequestStorage extends HiddenVolumeStorage {
  _ClearRequestStorage() : super(_mem());
  final entered = Completer<void>(), release = Completer<void>();
  bool holdNextRequestWrite = false;

  @override
  Future<void> putSetting(String key, String value) async {
    if (key == kPendingClearRequestsKey && holdNextRequestWrite) {
      holdNextRequestWrite = false;
      entered.complete();
      await release.future;
    }
    await super.putSetting(key, value);
  }
}

Future<void> _until(
  Future<bool> Function() cond, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  group('pending clear request decisions', () {
    late _ClearRequestStorage storage;
    late MessagingService service;
    late _Link link;
    final peer = _id(2);

    PendingClearRequest request({int through = 1, bool group = true}) =>
        PendingClearRequest(
          chatHex: (group ? _id(3) : peer).hex,
          requesterHex: peer.hex,
          atMs: 1000,
          seq: group ? 0 : 3,
          watermark: {peer.hex: through},
          groupKind: group ? kGroupClearOwn : null,
        );

    setUp(() async {
      storage = _ClearRequestStorage();
      await storage.open(password: 'fixture', createIfMissing: true);
      link = _Link(_id(1));
      service = MessagingService(link, storage);
    });
    tearDown(() async {
      if (!storage.release.isCompleted) storage.release.complete();
      await service.dispose();
      await storage.close();
      await link.dispose();
    });

    for (final accept in [false, true]) {
      test(
        'a stale answer preserves the replacement request (accept=$accept)',
        () async {
          final applied = <Map<String, int>>[];
          service.onGroupClearAccepted = (request) async =>
              applied.add(request.watermark);
          await service.rememberClearRequest(request());
          final shown = (await service.pendingClearRequests()).single;
          final updated = request(through: 2);
          await service.rememberClearRequest(updated);

          expect(
            await service.answerClearRequest(shown, accept: accept),
            isFalse,
          );
          expect(applied, isEmpty);
          final current = (await service.pendingClearRequests()).single;
          expect(current.watermark, updated.watermark);
          expect(
            await service.answerClearRequest(current, accept: true),
            isTrue,
          );
          expect(
            await service.answerClearRequest(current, accept: true),
            isFalse,
          );
          expect(applied, [updated.watermark]);
          expect(await service.pendingClearRequests(), isEmpty);
        },
      );
    }

    test('parallel direct and group arrivals both stay pending', () async {
      final direct = request(group: false), group = request(group: true);
      storage.holdNextRequestWrite = true;
      final first = service.rememberClearRequest(direct);
      await storage.entered.future;
      final second = service.rememberClearRequest(group);
      await pumpEventQueue();
      storage.release.complete();
      await Future.wait([first, second]);

      expect(
        (await service.pendingClearRequests()).map((r) => r.key),
        unorderedEquals([direct.key, group.key]),
      );
    });

    test(
      'failed group clear leaves its exact request pending for retry',
      () async {
        await service.rememberClearRequest(request());
        final shown = (await service.pendingClearRequests()).single;
        expect(await service.answerClearRequest(shown, accept: true), isFalse);
        expect(await service.pendingClearRequests(), hasLength(1));
        service.onGroupClearAccepted = (_) async =>
            throw StateError('fixture apply failed');
        await expectLater(
          service.answerClearRequest(shown, accept: true),
          throwsStateError,
        );
        expect(
          (await service.pendingClearRequests()).single.watermark,
          shown.watermark,
        );
        service.onGroupClearAccepted = (_) async {};
        expect(await service.answerClearRequest(shown, accept: true), isTrue);
        expect(await service.pendingClearRequests(), isEmpty);
      },
    );

    test('disposing the service waits for an admitted request write', () async {
      storage.holdNextRequestWrite = true;
      final saving = service.rememberClearRequest(request());
      await storage.entered.future;
      var disposed = false;
      final closing = service.dispose().then((_) => disposed = true);
      await pumpEventQueue();
      final disposedBeforeWrite = disposed;
      storage.release.complete();

      await saving;
      await closing;
      expect(disposedBeforeWrite, isFalse);
      expect(await service.pendingClearRequests(), hasLength(1));
      await expectLater(
        service.rememberClearRequest(request()),
        throwsStateError,
      );
    });

    test(
      'a replacement service joins pending writes on the same storage',
      () async {
        final firstRequest = request(group: false);
        final nextRequest = request();
        final nextService = MessagingService(link, storage);
        addTearDown(nextService.dispose);
        storage.holdNextRequestWrite = true;
        final first = service.rememberClearRequest(firstRequest);
        await storage.entered.future;
        final closing = service.dispose();
        final next = nextService.rememberClearRequest(nextRequest);
        await pumpEventQueue();
        storage.release.complete();
        await Future.wait([first, next, closing]);

        expect(
          (await nextService.pendingClearRequests()).map((r) => r.key),
          unorderedEquals([firstRequest.key, nextRequest.key]),
        );
      },
    );
  });

  group('clear propagates as an event (messaging)', () {
    late NodeId a, b;
    late _Link tA, tB;
    late HiddenVolumeStorage sA, sB;
    late MessagingService mA, mB;

    setUp(() async {
      a = _id(1);
      b = _id(2);
      tA = _Link(a);
      tB = _Link(b);
      tA.peer = tB;
      tB.peer = tA;
      sA = HiddenVolumeStorage(_mem());
      sB = HiddenVolumeStorage(_mem());
      await sA.open(password: 'a', createIfMissing: true);
      await sB.open(password: 'b', createIfMissing: true);
      mA = MessagingService(tA, sA)..start();
      mB = MessagingService(tB, sB)..start();
      await sA.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
    });

    tearDown(() async {
      await mA.dispose();
      await mB.dispose();
    });

    /// WHOSE REQUEST COUNTS IS THE READER'S TO DECIDE.
    ///
    /// Clearing is the one destructive act here that ARRIVES from somebody
    /// else, and until now one bit decided it — shared with the single-message
    /// unsend, so it could only say always or never, and it said always.
    group('the chat decides whose clear it honours', () {
      late NodeId theirs;

      setUp(() async {
        theirs = _id(9);
        await sB.upsertContact(
          Contact(nodeId: theirs, status: ContactStatus.accepted),
        );
        mB.selfIdentityHex = () async => _id(8).hex;
        await mB.deliverInbound(
          InboundMessage(
            src: theirs,
            payload: WireEnvelope.message(
              'theirs',
              id: 'm1',
              sentAtMs: DateTime.now().millisecondsSinceEpoch,
              seq: 1,
            ).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        await _until(() async => (await sB.loadMessages(theirs.hex)).length == 1);
      });

      tearDown(() => mB.selfIdentityHex = null);

      Future<void> askToClear() async {
        await mB.deliverInbound(
          InboundMessage(
            src: theirs,
            payload: WireEnvelope.clear(
              jsonEncode({_id(8).hex: 0, _id(10).hex: 9}),
              seq: 3,
            ).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }

      Future<void> setPolicy(ClearRequestPolicy policy) async {
        final held = await sB.getContact(theirs);
        await sB.upsertContact(held!.copyWith(clearPolicy: policy));
      }

      test('never: the request is refused and the messages stay', () async {
        await setPolicy(ClearRequestPolicy.never);
        await askToClear();
        expect((await sB.loadMessages(theirs.hex)).length, 1);
      });

      /// A 1:1 chat has no administrators, so this declines — honestly,
      /// rather than by crediting the sender with a rank it cannot hold.
      test('admins only: a 1:1 has none, so it refuses', () async {
        await setPolicy(ClearRequestPolicy.admins);
        await askToClear();
        expect((await sB.loadMessages(theirs.hex)).length, 1);
      });

      /// Asking is not acting: the messages stay exactly where they are.
      test('ask: nothing is erased before the person has answered', () async {
        await setPolicy(ClearRequestPolicy.ask);
        await askToClear();
        expect((await sB.loadMessages(theirs.hex)).length, 1);
      });

      /// …and the question is KEPT, or "ask me" is "never" wearing another
      /// name. This is the half that makes the setting honest.
      test('ask: the request is remembered so it can be answered', () async {
        await setPolicy(ClearRequestPolicy.ask);
        await askToClear();
        final held = await mB.pendingClearRequests();
        expect(held, hasLength(1));
        expect(held.single.chatHex, theirs.hex);
        expect(held.single.requesterHex, theirs.hex);
        expect(
          held.single.watermark.keys,
          isNotEmpty,
          reason:
              'a clear travels as a watermark and nothing else — without it a '
              'later yes would have nothing to carry out',
        );
      });

      test('answering yes carries out exactly what was asked', () async {
        await setPolicy(ClearRequestPolicy.ask);
        await askToClear();
        final held = (await mB.pendingClearRequests()).single;

        await mB.answerClearRequest(held, accept: true);
        await _until(() async => (await sB.loadMessages(theirs.hex)).isEmpty);

        expect(await sB.loadMessages(theirs.hex), isEmpty);
        expect(
          await mB.pendingClearRequests(),
          isEmpty,
          reason: 'an answered question must not be asked again',
        );
      });

      test('repeated request cannot erase later backdated messages', () async {
        await setPolicy(ClearRequestPolicy.ask);
        await askToClear();
        final shown = (await mB.pendingClearRequests()).single;
        expect(shown.beforeLogId, isNotNull);
        Future<void> post(String id) async {
          await sB.appendMessage(
            Message(
              id: id,
              conversationId: theirs.hex,
              direction: MessageDirection.incoming,
              body: id,
              timestamp: DateTime.now().subtract(const Duration(days: 3650)),
              status: MessageStatus.delivered,
              author: theirs.hex,
              seq: 2,
            ),
          );
        }

        await post('while pending');
        await askToClear();
        expect(
          (await mB.pendingClearRequests()).single.beforeLogId,
          shown.beforeLogId,
        );
        expect(await mB.answerClearRequest(shown, accept: true), isTrue);
        await post('after consent');
        expect(await sB.isMessageDeleted(theirs.hex, 'm1'), isTrue);
        expect(
          (await sB.loadMessages(theirs.hex)).map((row) => row.id),
          unorderedEquals(['while pending', 'after consent']),
        );
      });

      test('answering no keeps the messages and forgets the question',
          () async {
        await setPolicy(ClearRequestPolicy.ask);
        await askToClear();
        final held = (await mB.pendingClearRequests()).single;

        await mB.answerClearRequest(held, accept: false);

        expect((await sB.loadMessages(theirs.hex)).length, 1);
        expect(await mB.pendingClearRequests(), isEmpty);
      });

      /// THE SHIPPED DEFAULT, which is the whole reason the rest of this
      /// group exists. A fresh chat asks before it lets anybody else empty
      /// it; the previous default let a peer do it with nothing on screen to
      /// say so, measured at thirty-seven messages in nine seconds.
      test('a fresh chat asks before it lets anybody clear it', () async {
        final fresh = _id(12);
        await sB.upsertContact(
          Contact(nodeId: fresh, status: ContactStatus.accepted),
        );
        expect(
          (await sB.getContact(fresh))!.clearPolicy,
          ClearRequestPolicy.ask,
          reason:
              'the default decides for everyone who never opens the setting',
        );
      });

      /// CONTROL. A policy that does not ask must leave NOTHING behind —
      /// a declined request is not a question, and a list that filled up with
      /// requests nobody will ever be shown is a leak of who asked what.
      test('never: refusing leaves no question behind', () async {
        await setPolicy(ClearRequestPolicy.never);
        await askToClear();
        expect(await mB.pendingClearRequests(), isEmpty);
      });

      /// Asking twice is still one question, and the later ask is the one to
      /// answer — otherwise a peer in a loop fills the container.
      test('asking twice leaves one question', () async {
        await setPolicy(ClearRequestPolicy.ask);
        await askToClear();
        await mB.deliverInbound(
          InboundMessage(
            src: theirs,
            payload: WireEnvelope.clear(
              jsonEncode({_id(8).hex: 0, _id(10).hex: 11}),
              seq: 4,
            ).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));

        final held = await mB.pendingClearRequests();
        expect(held, hasLength(1));
        expect(held.single.seq, 4, reason: 'the later ask is the live one');
      });

      /// CONTROL, and the premise of the three above: with the policy that
      /// says yes, the clear still works. Without this they would all pass on
      /// a conversation nothing could ever clear.
      test('anyone: the request is honoured', () async {
        await setPolicy(ClearRequestPolicy.anyone);
        await askToClear();
        await _until(() async => (await sB.loadMessages(theirs.hex)).isEmpty);
        expect(await sB.loadMessages(theirs.hex), isEmpty);
      });
    });

    test(
      'a direct clear distinguishes missing mail from a new installation',
      () async {
        await sB.upsertContact(
          (await sB.getContact(
            a,
          ))!.copyWith(clearPolicy: ClearRequestPolicy.anyone),
        );
        // Generate a genuine durable clear while the first post is in flight.
        tA.peer = null;
        await mA.sendText(b, 'old');
        final old = (await sA.loadMessages(b.hex)).single;
        final stream = directPostStream(old.id);
        expect(stream, isNotNull);
        expect(await sA.directMessageStream(b, a.hex), stream);
        expect(await sA.directMessageStream(_id(7), a.hex), isNot(stream));
        expect(await sA.directMessageStream(b, _id(7).hex), isNot(stream));
        await mA.clearConversation(b);
        await _until(() async => tA.clears.isNotEmpty);
        final clear = tA.clears.first;
        expect(clear.frameId, endsWith(':$stream'));
        expect(utf8.decode(clear.encode()), isNot(contains(old.id)));

        final replacement = HiddenVolumeStorage(_mem());
        await replacement.open(password: 'a', createIfMissing: true);
        addTearDown(replacement.close);
        final next = await replacement.directMessageStream(b, a.hex);
        expect(next, isNot(stream));
        Message post(String id, int days) => Message(
          id: id,
          conversationId: a.hex,
          direction: MessageDirection.incoming,
          body: 'post',
          timestamp: DateTime.now().add(Duration(days: days)),
          status: MessageStatus.delivered,
          author: a.hex,
          seq: old.seq,
        );
        final fresh = post('${'1' * 32}-$next', -3650);
        await sB.appendMessage(fresh);
        await mB.deliverInbound(
          InboundMessage(
            src: a,
            payload: clear.encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        await sB.appendMessage(post(old.id, 3650));
        expect((await sB.loadMessages(a.hex)).map((row) => row.id), [fresh.id]);
        expect(await sB.isMessageDeleted(a.hex, fresh.id), isFalse);
      },
    );

    /// THE SAME SCENARIO WHERE THE TWO SIDES DO NOT AGREE ON NAMES.
    ///
    /// The test below passes because both ends of this harness are ordinary
    /// identities, for which the device a node runs on and the address a peer
    /// knows it by are one string. Production is not always like that: a
    /// sovereign identity with more than one device labels its own rows with
    /// its DEVICE and is known to its peer by its IDENTITY, so every key in an
    /// arriving clear watermark is a name the receiver has never used.
    ///
    /// Measured on the stand (2026-09-21): the frame arrives, is acked on
    /// first receipt, and 29 messages stay put. Reproduced here from the
    /// receiver's side, which is the whole of what can be wrong.
    test('a clear from a multi-device peer still empties the conversation',
        () async {
      final theirIdentity = _id(9); // how WE know them
      final theirDevice = _id(10); // how THEY label their own rows
      final ourIdentity = _id(8); // how THEY know us
      await sB.upsertContact(
        Contact(nodeId: theirIdentity, status: ContactStatus.accepted),
      );
      mB.selfIdentityHex = () async => ourIdentity.hex;
      addTearDown(() => mB.selfIdentityHex = null);
      // About the NAMES, not about the policy — see the note above.
      await sB.upsertContact(
        (await sB.getContact(theirIdentity))!.copyWith(
          clearPolicy: ClearRequestPolicy.anyone,
        ),
      );

      for (var seq = 1; seq <= 2; seq++) {
        await mB.deliverInbound(
          InboundMessage(
            src: theirIdentity,
            payload: WireEnvelope.message(
              'theirs-$seq',
              id: 'm$seq',
              sentAtMs: DateTime.now().millisecondsSinceEpoch,
              seq: seq,
            ).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
      }
      await _until(
        () async => (await sB.loadMessages(theirIdentity.hex)).length == 2,
      );
      expect(
        (await sB.loadMessages(theirIdentity.hex)).length,
        2,
        reason: 'the premise: the conversation has something to clear',
      );

      // The watermark a multi-device peer actually builds: OUR stream under
      // the name it knows us by, THEIR stream under the device they run on.
      await mB.deliverInbound(
        InboundMessage(
          src: theirIdentity,
          payload: WireEnvelope.clear(
            jsonEncode({ourIdentity.hex: 0, theirDevice.hex: 2}),
            seq: 3,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await _until(
        () async => (await sB.loadMessages(theirIdentity.hex)).isEmpty,
      );

      expect(
        await sB.loadMessages(theirIdentity.hex),
        isEmpty,
        reason:
            'every name in the watermark was one this device has never used, '
            'so the bounding dropped them all and the clear erased nothing',
      );
    });

    /// CONTROL. A watermark that names more than one stream we cannot account
    /// for does not describe a pair, and a clear is not reversible — so their
    /// half is dropped rather than guessed at.
    test('an ambiguous watermark does not erase their half', () async {
      final theirIdentity = _id(9);
      final ourIdentity = _id(8);
      await sB.upsertContact(
        Contact(nodeId: theirIdentity, status: ContactStatus.accepted),
      );
      mB.selfIdentityHex = () async => ourIdentity.hex;
      addTearDown(() => mB.selfIdentityHex = null);

      await mB.deliverInbound(
        InboundMessage(
          src: theirIdentity,
          payload: WireEnvelope.message(
            'theirs',
            id: 'm1',
            sentAtMs: DateTime.now().millisecondsSinceEpoch,
            seq: 1,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await _until(
        () async => (await sB.loadMessages(theirIdentity.hex)).length == 1,
      );

      await mB.deliverInbound(
        InboundMessage(
          src: theirIdentity,
          payload: WireEnvelope.clear(
            jsonEncode({_id(10).hex: 5, _id(11).hex: 5}),
            seq: 3,
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(
        (await sB.loadMessages(theirIdentity.hex)).length,
        1,
        reason: 'two unaccountable names is not a pair, so nothing is assumed',
      );
    });

    test('A clears -> B converges to the same emptied state, and the clear '
        'frame carries ONLY a watermark (no message id/text)', () async {
      // This one is about the clear MACHINERY, not about whose request counts,
      // so it says which policy it runs under rather than riding the default.
      // The default is now "ask", and a test that rode it would have started
      // asserting the policy instead of the thing it was written for.
      await sB.upsertContact(
        (await sB.getContact(a))!.copyWith(
          clearPolicy: ClearRequestPolicy.anyone,
        ),
      );
      await mA.sendText(b, 'from A one');
      await mA.sendText(b, 'from A two');
      await mB.sendText(a, 'from B one');
      // Both sides hold all three exchanged messages before the clear. Waiting
      // for only A's two local rows made this assertion scheduling-dependent:
      // B's in-flight row could legitimately arrive after the clear watermark.
      await _until(
        () async =>
            (await sB.loadMessages(a.hex)).length >= 3 &&
            (await sA.loadMessages(b.hex)).length >= 3,
      );
      expect(await sB.loadMessages(a.hex), isNotEmpty);

      await mA.clearConversation(b);

      // A cleared locally.
      expect(
        await sA.loadMessages(b.hex),
        isEmpty,
        reason: 'A cleared its view',
      );
      // B received the clear EVENT and converged.
      await _until(() async => (await sB.loadMessages(a.hex)).isEmpty);
      expect(
        await sB.loadMessages(a.hex),
        isEmpty,
        reason: 'B converged on the propagated clear',
      );

      // Deniability: the wire clear frame carries only the watermark map — no
      // cleared message id, no message text.
      expect(tA.clears, isNotEmpty, reason: 'a clear frame was sent');
      final env = tA.clears.last;
      expect(env.id, isNull, reason: 'no message id on a clear frame');
      final body = jsonDecode(env.body);
      expect(body, isA<Map>(), reason: 'body is the {author: hw} watermark');
      (body as Map).forEach((k, v) {
        expect(k, isA<String>());
        expect(v, isA<int>(), reason: 'only per-author seq numbers travel');
      });
      expect(
        env.body.contains('from A'),
        isFalse,
        reason: 'no message text leaks in the clear frame',
      );
    });
  });

  group('clear watermark fold (storage)', () {
    late NodeId conv;
    late SpaceOpener opener;
    late HiddenVolumeStorage s;
    late _ClearRecoveryStore raw;
    // Our own author id — the one stream a peer's clear may not reach past
    // what we actually hold.
    final selfHex = _id(1).hex;

    setUp(() async {
      conv = _id(9);
      raw = _ClearRecoveryStore();
      opener = ({required password, required create}) => raw;
      s = HiddenVolumeStorage(opener);
      await s.open(password: 'p', createIfMissing: true);
      await s.upsertContact(
        Contact(nodeId: conv, status: ContactStatus.accepted),
      );
    });

    Future<void> incoming(int seq, String body) => s.appendMessage(
      Message(
        id: 'm$seq',
        conversationId: conv.hex,
        direction: MessageDirection.incoming,
        body: body,
        timestamp: DateTime.fromMillisecondsSinceEpoch(1000 * seq),
        status: MessageStatus.delivered,
        author: conv.hex,
        seq: seq,
      ),
    );

    test('a negative timestamp is not evidence of a clear', () async {
      Message post(int seq) => Message(
        id: 'm$seq',
        conversationId: conv.hex,
        direction: MessageDirection.incoming,
        body: 'before the epoch',
        timestamp: DateTime.fromMillisecondsSinceEpoch(-seq),
        status: MessageStatus.delivered,
        author: conv.hex,
        seq: seq,
      );

      await s.appendMessage(post(1));
      expect((await s.loadMessages(conv.hex)).single.id, 'm1');
      final writes = await s.appendMissingMessageBatch([
        post(2),
      ], beforeCommit: () async {});
      expect(writes, isNotNull);
      await s.close();
      expect(await s.open(password: 'p'), isTrue);
      expect(
        (await s.loadMessages(conv.hex)).map((row) => row.id),
        unorderedEquals(['m1', 'm2']),
      );
    });

    test(
      'an interrupted local clear resumes at its original storage cut',
      () async {
        await incoming(1, 'visible at clear');
        raw.refuseTombstone = true;
        await expectLater(
          s.emitClearConversation(conv, selfHex, observedHeldIds: {'held-id'}),
          throwsStateError,
        );
        await incoming(2, 'came after clear');
        await s.close();
        expect(await s.open(password: 'p'), isTrue);
        expect((await s.loadMessages(conv.hex)).map((row) => row.id), ['m2']);
        expect(await s.deletedMessageIds(conv.hex), {'m1', 'held-id'});
        expect(
          raw.rows.map((row) => row['b']),
          isNot(contains('visible at clear')),
        );
        expect(
          (await s.pendingMessageDeletions()).map((row) => row.observedClear),
          everyElement(isTrue),
        );
      },
    );

    test(
      'recovery respects the approved cut despite a reused sequence',
      () async {
        await incoming(1, 'observed');
        final cut = await s.captureClearBoundary();
        await incoming(2, 'after receipt');
        raw.refuseTombstone = true;
        await expectLater(
          s.applyRemoteClear(
            conv,
            conv.hex,
            8,
            {conv.hex: 7},
            selfHex: selfHex,
            beforeLogId: cut,
          ),
          throwsStateError,
        );
        await incoming(3, 'after interruption');
        await s.close();
        expect(await s.open(password: 'p'), isTrue);
        expect(await s.deletedMessageIds(conv.hex), {'m1'});
        expect(
          (await s.loadMessages(conv.hex)).map((row) => row.id),
          unorderedEquals(['m2', 'm3']),
        );
        expect(raw.rows.map((row) => row['b']), isNot(contains('observed')));
      },
    );

    for (final reopen in [false, true]) {
      test(
        'interrupted peer clear finishes deleting the stored body (reopen=$reopen)',
        () async {
          await incoming(1, 'erased body fixture');
          await incoming(2, 'keep body fixture');
          await s.putSetting('msg.translation.v1:en:m1', 'first translation');
          await s.putSetting('msg.translation.v1:en:m2', 'second translation');
          Future<void> clear() => s.applyRemoteClear(conv, conv.hex, 9, {
            conv.hex: 1,
          }, selfHex: selfHex);

          raw.refuseTombstone = true;
          await expectLater(clear(), throwsStateError);
          await s.appendMessage(
            Message(
              id: 'later-m1',
              conversationId: conv.hex,
              direction: MessageDirection.incoming,
              body: 'later body fixture',
              timestamp: DateTime.now().add(const Duration(minutes: 1)),
              status: MessageStatus.delivered,
              author: conv.hex,
              seq: 1,
            ),
          );
          if (reopen) {
            await s.close();
            expect(await s.open(password: 'p'), isTrue);
          } else {
            await clear();
          }

          expect(
            raw.rows.map((r) => r['b']),
            isNot(contains('erased body fixture')),
          );
          expect(raw.rows.where((r) => r['op'] == 'del').map((r) => r['id']), [
            'm1',
          ]);
          expect(await s.getSetting('msg.translation.v1:en:m1'), isNull);
          expect(
            await s.getSetting('msg.translation.v1:en:m2'),
            'second translation',
          );
          expect(
            (await s.loadMessages(conv.hex)).map((m) => m.id),
            unorderedEquals(['m2', 'later-m1']),
          );
        },
      );
    }

    test('peer clear retry still reports a failed physical scrub', () async {
      await incoming(1, 'erased body fixture');
      Future<void> clear() => s.applyRemoteClear(conv, conv.hex, 9, {
        conv.hex: 1,
      }, selfHex: selfHex);
      raw.refuseScrub = true;
      await expectLater(clear(), throwsStateError);
      await expectLater(clear(), throwsStateError);
      raw.refuseScrub = false;
      await clear();
      expect(await s.loadMessages(conv.hex), isEmpty);
    });

    /// One of OUR messages, by the honest local route: no seq is supplied, so
    /// storage allocates the next slot in our own stream.
    Future<Message> mine(HiddenVolumeStorage into, String body) =>
        into.appendMessage(
          Message(
            id: 'out-$body',
            conversationId: conv.hex,
            direction: MessageDirection.outgoing,
            body: body,
            timestamp: DateTime.fromMillisecondsSinceEpoch(500),
            status: MessageStatus.sent,
            author: selfHex,
          ),
        );

    test("a clear from my other device empties the counterpart's messages too",
        () async {
      // The sibling authors under its own device id, so judged by the author
      // alone its clear was taken for a PEER's: every key but the sibling's
      // own stream was dropped, with no time bound. On the stand a clear made
      // on one device left 7 of 12 messages on the other — every one of them
      // the counterpart's.
      final sibling = _id(4).hex;
      await incoming(1, 'one');
      await incoming(2, 'two');
      await incoming(3, 'after the clear');
      final clearedAt = 2500; // between seq 2 (2000 ms) and seq 3 (3000 ms)

      await s.applyRemoteClear(
        conv,
        sibling,
        5,
        {sibling: 1, conv.hex: 3},
        selfHex: selfHex,
        ownClearAtMs: clearedAt,
        fromOwnDevice: true,
      );

      expect((await s.loadMessages(conv.hex)).map((m) => m.id), ['m3'],
          reason: 'what the sibling emptied must be empty here too, and '
              'nothing after the moment it did');
    });

    test(
      'applyRemoteClear erases <= watermark but KEEPS newer messages',
      () async {
        await incoming(1, 'one');
        await incoming(2, 'two');
        await incoming(3, 'three'); // newer than the clear
        expect((await s.loadMessages(conv.hex)).length, 3);

        // Peer cleared up to seq 2 on its stream.
        await s.applyRemoteClear(conv, conv.hex, 7, {
          conv.hex: 2,
        }, selfHex: selfHex);

        final after = await s.loadMessages(conv.hex);
        expect(
          after.map((m) => m.id),
          ['m3'],
          reason: 'seq 1,2 cleared; seq 3 (> watermark) survives',
        );
      },
    );

    test('a clear whose seq another message of the author holds still '
        'applies', () async {
      // Another device of the peer's identity numbered its clear from its own
      // stream; the number is taken here by a message from the first device.
      await incoming(1, 'one');
      await incoming(2, 'two');
      await incoming(3, 'three');
      await s.applyRemoteClear(conv, conv.hex, 3, {
        conv.hex: 2,
      }, selfHex: selfHex);
      expect(
        (await s.loadMessages(conv.hex)).map((m) => m.id),
        ['m3'],
        reason: 'the clear applied although slot 3 holds a message',
      );
      // Re-driven: this very clear is in its slot now, so nothing changes.
      await s.applyRemoteClear(conv, conv.hex, 3, {
        conv.hex: 2,
      }, selfHex: selfHex);
      expect((await s.loadMessages(conv.hex)).map((m) => m.id), ['m3']);
    });

    test('a bounded clear takes the derived text of what it erased, and only '
        'that', () async {
      // A transcript and a translation are the message's content in another
      // form. A clear that scrubs bodies while leaving them behind has not
      // cleared anything a person would recognise as cleared — and a clear
      // that takes MORE than it erased destroys the translation of a message
      // still on screen, which is the direction that hurts.
      await incoming(1, 'one');
      await incoming(2, 'two');
      await incoming(3, 'three'); // newer than the clear

      await s.putSetting('msg.translation.v1:en:m1', 'cleared one');
      await s.putSetting('msg.translation.v1:ru:m1', 'очищенное');
      await s.putSetting('msg.translation.v1:en:m2', 'cleared two');
      await s.putSetting('msg.translation.v1:en:m3', 'survives');

      await s.applyRemoteClear(conv, conv.hex, 7, {
        conv.hex: 2,
      }, selfHex: selfHex);

      final keys = await s.settingsKeys();
      expect(keys, isNot(contains('set:msg.translation.v1:en:m1')));
      expect(keys, isNot(contains('set:msg.translation.v1:ru:m1')));
      expect(keys, isNot(contains('set:msg.translation.v1:en:m2')));
      expect(
        keys,
        contains('set:msg.translation.v1:en:m3'),
        reason: 'm3 is past the watermark and still shown',
      );
      expect(await s.getSetting('msg.translation.v1:en:m3'), 'survives');
    });

    test('stream clears survive reopening and protect batch writes', () async {
      final tag = await s.directMessageStream(conv, selfHex);
      await s.applyRemoteClear(
        conv,
        conv.hex,
        4,
        {conv.hex: 3},
        selfHex: selfHex,
        peerStream: tag,
      );
      await s.close();
      expect(await s.open(password: 'p'), isTrue);
      expect(await s.directMessageStream(conv, selfHex), tag);
      Message post(String stream, int days) => Message(
        id: '${'1' * 32}-$stream',
        conversationId: conv.hex,
        direction: MessageDirection.incoming,
        body: 'post',
        timestamp: DateTime.now().add(Duration(days: days)),
        status: MessageStatus.delivered,
        author: conv.hex,
        seq: 2,
      );
      final fresh = post('f' * 24, -3650);
      final result = await s.appendMissingMessageBatch([
        post(tag, 3650),
        fresh,
      ], beforeCommit: () async {});
      expect(result?.map((e) => e.name), ['suppressed', 'appended']);
      expect((await s.loadMessages(conv.hex)).single.id, fresh.id);
      await s.applyRemoteClear(
        conv,
        conv.hex,
        4,
        {conv.hex: 3},
        selfHex: selfHex,
        peerStream: 'f' * 24,
      );
      expect(await s.isMessageDeleted(conv.hex, fresh.id), isTrue);
    });

    test('duplicate positions cannot hide a missing sender slot', () async {
      await incoming(1, 'old');
      await s.appendMessage(
        Message(
          id: 'another-id',
          conversationId: conv.hex,
          direction: MessageDirection.incoming,
          body: 'duplicate slot',
          timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
          status: MessageStatus.delivered,
          author: conv.hex,
          seq: 1,
        ),
      );
      await s.applyRemoteClear(conv, conv.hex, 3, {
        conv.hex: 2,
      }, selfHex: selfHex);
      await s.close();
      expect(await s.open(password: 'p'), isTrue);
      await incoming(2, 'delayed');
      expect(await s.loadMessages(conv.hex), isEmpty);
    });

    test(
      'a fully received stream can restart behind the clearing clock',
      () async {
        await incoming(1, 'old');
        await s.applyRemoteClear(conv, conv.hex, 2, {
          conv.hex: 1,
        }, selfHex: selfHex);
        expect(await s.isMessageDeleted(conv.hex, 'm1'), isTrue);
        await s.appendMessage(
          Message(
            id: 'new-id',
            conversationId: conv.hex,
            direction: MessageDirection.incoming,
            body: 'new',
            timestamp: DateTime.now().subtract(const Duration(days: 3650)),
            status: MessageStatus.delivered,
            author: conv.hex,
            seq: 1,
          ),
        );
        await s.close();
        expect(await s.open(password: 'p'), isTrue);
        expect((await s.loadMessages(conv.hex)).map((row) => row.id), [
          'new-id',
        ]);
        expect(await s.isMessageDeleted(conv.hex, 'm1'), isTrue);
      },
    );

    test('born-clear: a message that arrives AFTER the clear but <= the '
        'watermark never surfaces (convergence on reordering)', () async {
      // The clear lands first (seq 2 watermark), with no messages present yet.
      await s.applyRemoteClear(conv, conv.hex, 7, {
        conv.hex: 2,
      }, selfHex: selfHex);
      // Now the "late" pre-clear messages arrive out of order.
      await incoming(1, 'late one');
      await incoming(2, 'late two');
      await incoming(3, 'after the clear');

      final after = await s.loadMessages(conv.hex);
      expect(
        after.map((m) => m.id),
        ['m3'],
        reason: 'seq 1,2 are born-cleared on arrival; seq 3 surfaces',
      );
    });

    test('a peer whose counter RESTARTED below the watermark is still heard — '
        'a clear covers what was sent before it, not a range forever', () async {
      // What a user hit: cleared the history, and from then on nothing the
      // phone sent ever appeared, while their own messages did. The peer's
      // counter had come back lower than the ceiling the clear recorded (a
      // reinstall, a restored container), so every message it sent afterwards
      // sat at/below that ceiling — and a ceiling with no end date swallows
      // them all. Measured on the stand: 67 writes, seq 277 through 307, every
      // one accepted by storage and invisible in the chat.
      await s.applyRemoteClear(conv, conv.hex, 7, {
        conv.hex: 500,
      }, selfHex: selfHex);

      // A clear claims everything up to its own instant, so a message from the
      // same millisecond is deliberately still covered. Step past it — that is
      // what "sent afterwards" means.
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // The peer speaks again NOW, from a counter that restarted well below it.
      await s.appendMessage(
        Message(
          id: 'after-reset',
          conversationId: conv.hex,
          direction: MessageDirection.incoming,
          body: 'still here?',
          timestamp: DateTime.now(),
          status: MessageStatus.delivered,
          author: conv.hex,
          seq: 7,
        ),
      );

      expect(
        (await s.loadMessages(conv.hex)).map((m) => m.id),
        contains('after-reset'),
        reason:
            'sent AFTER the clear, so no clear covers it — its seq being '
            'below an old ceiling must not silence the conversation forever',
      );
    });

    test('two clears are two facts, not one merged one: a message neither '
        'covers survives', () async {
      // An older clear with a HIGHER ceiling and a newer one with a LOWER
      // ceiling (the peer's counter reset between them). Keeping the highest
      // ceiling beside the latest time would invent a clear that never
      // happened and swallow a message that belongs to neither.
      await s.applyRemoteClear(conv, conv.hex, 7, {
        conv.hex: 500,
      }, selfHex: selfHex);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final betweenClears = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await s.applyRemoteClear(conv, conv.hex, 8, {
        conv.hex: 300,
      }, selfHex: selfHex);

      // Sent after the first clear (so it survives that one) and numbered above
      // the second's ceiling (so it survives that one too).
      await s.appendMessage(
        Message(
          id: 'between',
          conversationId: conv.hex,
          direction: MessageDirection.incoming,
          body: 'neither clear reaches me',
          timestamp: betweenClears,
          status: MessageStatus.delivered,
          author: conv.hex,
          seq: 400,
        ),
      );

      expect(
        (await s.loadMessages(conv.hex)).map((m) => m.id),
        contains('between'),
        reason:
            'the highest ceiling and the latest time came from DIFFERENT '
            'clears; neither of them covers this message',
      );
    });

    // "Clear for everyone" names BOTH authors on purpose — clearing only the
    // sender's half would leave the conversation half-standing, and the button
    // says what it does. What the sender may NOT do is reach past what our own
    // stream has actually produced.
    test('an honest clear still erases both sides: their messages AND the ones '
        'we already sent', () async {
      await incoming(1, 'theirs one');
      await incoming(2, 'theirs two');
      final first = await mine(s, 'ours one');
      final second = await mine(s, 'ours two');
      expect([first.seq, second.seq], [1, 2], reason: 'sanity: our slots 1,2');
      expect((await s.loadMessages(conv.hex)).length, 4);

      // Exactly the map emitClearConversation builds: the conversation
      // high-water, which in a 1:1 chat covers both authors.
      await s.applyRemoteClear(conv, conv.hex, 7, {
        conv.hex: 2,
        selfHex: 2,
      }, selfHex: selfHex);

      expect(
        await s.loadMessages(conv.hex),
        isEmpty,
        reason: 'everyone means everyone — our own sent messages go too',
      );
    });

    test('a clear reaching past what our stream ever produced is held to what '
        'we hold, so the chat is not muted for good', () async {
      final first = await mine(s, 'ours one');
      expect(first.seq, 1, reason: 'sanity: one slot of ours exists');

      // No honest sender can know a slot of ours we never emitted. Above that
      // line this stops being "erase what exists" and becomes "suppress what
      // has not happened yet" — which used to leave the person writing into a
      // chat that showed nothing back, with no notice and no trace.
      await s.applyRemoteClear(conv, conv.hex, 7, {
        selfHex: 3000,
      }, selfHex: selfHex);
      expect(
        await s.loadMessages(conv.hex),
        isEmpty,
        reason: 'what DID exist is still cleared',
      );

      final later = await mine(s, 'ours two');
      expect(later.seq, 2);
      expect(
        (await s.loadMessages(conv.hex)).map((m) => m.id),
        ['out-ours two'],
        reason: 'the next message we write surfaces normally',
      );
    });

    test(
      'the bound is what persists, so a restart does not restore the reach',
      () async {
        await mine(s, 'ours one');
        await s.applyRemoteClear(conv, conv.hex, 7, {
          selfHex: 3000,
        }, selfHex: selfHex);
        await s.close();

        // Same container, fresh storage object — the fold is rebuilt from the
        // stored rows, which is how the original reach survived every restart.
        final reopened = HiddenVolumeStorage(opener);
        await reopened.open(password: 'p', createIfMissing: true);
        await mine(reopened, 'after restart');
        expect(
          (await reopened.loadMessages(conv.hex)).map((m) => m.id),
          ['out-after restart'],
          reason: 'the refold reads the bounded watermark, not the sent one',
        );
        await reopened.close();
      },
    );

    test("the sender's OWN entry is left exactly as sent — it may clear its "
        'stream above anything that ever reached us', () async {
      await incoming(1, 'theirs one');

      // Above every sequence of theirs we hold: legitimate, because they know
      // their own stream and we may simply not have received the rest yet.
      await s.applyRemoteClear(conv, conv.hex, 7, {
        conv.hex: 9,
      }, selfHex: selfHex);
      expect(await s.loadMessages(conv.hex), isEmpty);

      // A straggler from below their watermark, arriving late: born-cleared,
      // which is the whole reason the watermark travels.
      await incoming(5, 'straggler');
      expect(
        await s.loadMessages(conv.hex),
        isEmpty,
        reason: 'born-clear on the sender own stream must keep working',
      );

      await incoming(10, 'after the clear');
      expect((await s.loadMessages(conv.hex)).map((m) => m.id), ['m10']);
    });

    test('a watermark entry for a third author is dropped — a sender speaks '
        'only for its own stream and ours', () async {
      final third = _id(5).hex;
      await s.appendMessage(
        Message(
          id: 'x1',
          conversationId: conv.hex,
          direction: MessageDirection.incoming,
          body: 'from a third author',
          timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
          status: MessageStatus.delivered,
          author: third,
          seq: 1,
        ),
      );

      await s.applyRemoteClear(conv, conv.hex, 7, {
        third: 500,
      }, selfHex: selfHex);

      expect(
        (await s.loadMessages(conv.hex)).map((m) => m.id),
        ['x1'],
        reason: 'the entry names neither the sender nor us',
      );
    });
  });
}
