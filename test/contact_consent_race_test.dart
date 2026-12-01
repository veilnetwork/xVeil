import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/call_service.dart';
import 'package:xveil/state/messaging.dart';

NodeId id(int n) => NodeId(Uint8List(32)..fillRange(0, 32, n));

class _Held extends HiddenVolumeStorage {
  _Held(super.open) : super.async();
  bool holdOutbox = false, holdRead = false;
  bool holdInsideBlock = false, _holdBlockRead = false;
  bool holdRemoteAccept = false;
  bool holdBlockReply = false;
  Future<void> Function(String frameId)? beforeOutboxWrite;
  final remoteAcceptEntered = Completer<void>();
  String? writeFault;
  int reads = 0;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<List<OutboxFrame>> pendingOutboxFrames() async {
    final frames = await super.pendingOutboxFrames();
    if (holdOutbox) {
      holdOutbox = false;
      entered.complete();
      await release.future;
    }
    return frames;
  }

  @override
  Future<void> enqueueOutboxFrame(
    String frameId,
    String peerHex,
    Uint8List wire,
  ) async {
    final prepare = beforeOutboxWrite;
    if (prepare != null) await prepare(frameId);
    await super.enqueueOutboxFrame(frameId, peerHex, wire);
  }

  @override
  Future<bool> acceptOutgoingContactRequest(
    NodeId peer, {
    String? requestId,
    bool Function()? isCurrent,
  }) async {
    if (holdRemoteAccept) {
      holdRemoteAccept = false;
      entered.complete();
      await release.future;
    }
    if (holdInsideBlock && !remoteAcceptEntered.isCompleted) {
      remoteAcceptEntered.complete();
    }
    return super.acceptOutgoingContactRequest(
      peer,
      requestId: requestId,
      isCurrent: isCurrent,
    );
  }

  @override
  Future<void> setContactStatus(NodeId peer, ContactStatus status) async {
    if (status == ContactStatus.accepted &&
        holdInsideBlock &&
        !remoteAcceptEntered.isCompleted) {
      remoteAcceptEntered.complete();
    }
    if (status == ContactStatus.blocked && holdInsideBlock) {
      _holdBlockRead = true;
    }
    final mode = writeFault;
    if (mode != null && status == ContactStatus.blocked) {
      writeFault = null;
      entered.complete();
      await release.future;
      if (mode == 'before') throw StateError('injected write refusal');
      await super.setContactStatus(peer, status);
      throw StateError('injected write reply loss');
    }
    await super.setContactStatus(peer, status);
    if (status == ContactStatus.blocked && holdBlockReply) {
      holdBlockReply = false;
      entered.complete();
      await release.future;
    }
  }

  @override
  Future<Contact?> getContact(NodeId peer) async {
    reads++;
    final contact = await super.getContact(peer);
    if (_holdBlockRead && peer == id(2)) {
      _holdBlockRead = false;
      entered.complete();
      await release.future;
    }
    if (holdRead && peer == id(2)) {
      holdRead = false;
      entered.complete();
      await release.future;
    }
    return contact;
  }
}

class _Wire extends LoopbackTransport implements RealtimeInboundTransport {
  _Wire() : super(localNodeId: id(1));
  final realtime = StreamController<InboundMessage>.broadcast();
  final sent = <WireEnvelope>[];
  @override
  Stream<InboundMessage> realtimeMessages() => realtime.stream;
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    sent.add(WireEnvelope.decode(payload));
  }

  @override
  Future<void> dispose() async {
    await realtime.close();
    await super.dispose();
  }

  void offer(String call) => realtime.add(
    InboundMessage(
      src: id(2),
      payload: WireEnvelope.callSignal(
        CallSignal(callId: call, type: CallSignalType.offer).encode(),
      ).encode(),
      provenance: SenderProvenance.sessionPeer,
    ),
  );
  void barrier(String call) => realtime.add(
    InboundMessage(
      src: id(2),
      payload: WireEnvelope.callSignal(
        CallSignal(callId: call, type: CallSignalType.answer).encode(),
      ).encode(),
      provenance: SenderProvenance.sessionPeer,
    ),
  );
}

class _Fixture {
  _Fixture(this.storage, this.wire, this.service, this.dir);
  final _Held storage;
  final _Wire wire;
  final MessagingService service;
  final Directory? dir;
  Future<void> close() async {
    if (!storage.release.isCompleted) storage.release.complete();
    await service.dispose();
    await wire.dispose();
    await storage.close();
    await dir?.delete(recursive: true);
  }
}

Future<_Fixture> _fixture(bool native) async {
  Directory? dir;
  late AsyncSpaceOpener open;
  if (native) {
    expect(ensureHiddenVolumeLoaded(), true);
    dir = await Directory.systemTemp.createTemp('xveil-consent-race-');
    final path = '${dir.path}/store.hv';
    HvKvLogStore(
      hv.HvSpace.create(
        path: path,
        password: Uint8List.fromList(utf8.encode('fixture')),
        argon: hv.ArgonPreset.min,
      ),
    ).close();
    open = workerSpaceOpener(path);
  } else {
    final kv = FakeKvLogStore();
    open = ({required password, required bool create}) async =>
        SyncWrappedAsyncKvLogStore(kv);
  }
  final storage = _Held(open), wire = _Wire();
  expect(await storage.open(password: 'fixture', createIfMissing: true), true);
  final result = _Fixture(storage, wire, MessagingService(wire, storage), dir);
  addTearDown(result.close);
  return result;
}

Future<void> _verifyOffer(_Fixture f, {required bool allowed}) async {
  final callService = CallService(f.service)..start();
  final dispatch = f.service.onCallSignal!;
  final received = <String>[];
  final done = Completer<void>();
  f.service.onCallSignal = (peer, signal) {
    received.add(signal.callId);
    dispatch(peer, signal);
    if (signal.callId == 'barrier') done.complete();
  };
  try {
    f.service.start();
    f.wire.offer('offer-after-race');
    f.wire.barrier('barrier');
    await done.future;
    expect(
      received.contains('offer-after-race'),
      allowed,
      reason: 'realtime consent must agree with the latest durable contact',
    );
    expect(
      callService.current?.status == CallStatus.ringing,
      allowed,
      reason: 'the actual call FSM must not ring a blocked contact',
    );
  } finally {
    callService.dispose();
  }
}

void main() {
  for (final native in [false, true]) {
    for (final pending in [
      ContactStatus.pendingIncoming,
      ContactStatus.pendingOutgoing,
    ]) {
      for (final decision in [ContactStatus.accepted, ContactStatus.blocked]) {
        test(
          'mirrored pending preserves concurrent $decision native=$native pending=$pending',
          () async {
            final f = await _fixture(native), peer = id(2);
            await f.storage.upsertContact(
              Contact(
                nodeId: peer,
                status: ContactStatus.pendingIncoming,
                name: 'Local contact label',
                pinned: true,
              ),
            );
            f.storage.holdRead = true;
            final applying = f.service.applyMirroredContactStatus(
              peer,
              pending,
              atMs: DateTime.now().millisecondsSinceEpoch + 60000,
            );
            await f.storage.entered.future;
            if (decision == ContactStatus.accepted) {
              await f.service.acceptContact(peer);
            } else {
              await f.service.blockContact(peer);
            }
            final decisions = (await f.storage.pendingContactDecisions())
                .map((d) => (d.peer, d.status, d.atMs, d.token))
                .toList();
            f.storage.release.complete();
            final changed = await applying;
            final current = await f.storage.getContact(peer);
            expect(
              current?.status,
              decision,
              reason:
                  'a mirrored doorbell cannot replace a saved consent decision',
            );
            expect(current?.name, 'Local contact label');
            expect(current?.pinned, isTrue);
            expect(changed, isFalse);
            expect(
              (await f.storage.pendingContactDecisions())
                  .map((d) => (d.peer, d.status, d.atMs, d.token))
                  .toList(),
              decisions,
            );
            await _verifyOffer(f, allowed: decision == ContactStatus.accepted);
            await f.service.dispose();
            await f.storage.close();
            expect(await f.storage.open(password: 'fixture'), isTrue);
            expect((await f.storage.getContact(peer))?.status, decision);
          },
          skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
        );
      }
    }

    for (final mode in ['before', 'after']) {
      test(
        'a read during an uncertain block cannot survive its completion native=$native mode=$mode',
        () async {
          final f = await _fixture(native);
          final p = id(2);
          await f.storage.upsertContact(
            Contact(nodeId: p, status: ContactStatus.accepted),
          );
          f.storage.writeFault = mode;
          Object? failure;
          final block = f.service.blockContact(p).catchError((Object e) {
            failure = e;
          });
          await f.storage.entered.future;
          await _verifyOffer(f, allowed: true);
          f.storage.release.complete();
          await block;
          expect(failure, isA<StateError>());
          expect(
            (await f.storage.getContact(p))?.status,
            mode == 'before' ? ContactStatus.accepted : ContactStatus.blocked,
          );
          await _verifyOffer(f, allowed: mode == 'before');
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }
    test(
      'outgoing endpoint cleanup revalidates consent after its wait native=$native',
      () async {
        final f = await _fixture(native);
        final p = id(2);
        await f.storage.upsertContact(
          Contact(nodeId: p, status: ContactStatus.accepted),
        );
        f.storage.holdOutbox = true;
        final send = f.service.sendP2PEndpoints(p, '{}', sentAtMs: 3);
        await f.storage.entered.future;
        await f.service.blockContact(p);
        f.storage.release.complete();
        await send;
        expect(
          f.wire.sent.where((e) => e.kind == WireKind.p2pEndpoints),
          isEmpty,
        );
        await _verifyOffer(f, allowed: false);
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );
    for (final blockedWrite in [false, true]) {
      test('a newer endpoint share survives a delayed old share '
          '(blocked write=$blockedWrite, native=$native)', () async {
        final f = await _fixture(native);
        final p = id(2);
        await f.storage.upsertContact(
          Contact(nodeId: p, status: ContactStatus.accepted),
        );
        if (blockedWrite) {
          f.storage.beforeOutboxWrite = (frameId) async {
            if (frameId != 'p2p:ep:1000') return;
            f.storage.entered.complete();
            await f.storage.release.future;
          };
        } else {
          f.storage.holdOutbox = true;
        }
        final old = f.service.sendP2PEndpoints(
          p,
          '{"v":1,"ts":1000,"e":["old"]}',
          sentAtMs: 1000,
        );
        await f.storage.entered.future;
        expect(
          await f.service.sendP2PEndpoints(
            p,
            '{"v":1,"ts":2000,"e":["new"]}',
            sentAtMs: 2000,
          ),
          isTrue,
        );
        f.storage.release.complete();
        expect(await old, isFalse);
        expect((await f.storage.pendingOutboxFrames()).map((f) => f.frameId), [
          'p2p:ep:2000',
        ]);
        expect(
          f.wire.sent
              .where((e) => e.kind == WireKind.p2pEndpoints)
              .map((e) => e.frameId),
          [if (blockedWrite) 'p2p:ep:1000', 'p2p:ep:2000'],
        );
        final reopened = MessagingService(f.wire, f.storage);
        addTearDown(reopened.dispose);
        expect(
          await reopened.sendP2PEndpoints(p, '{}', sentAtMs: 1500),
          isFalse,
        );
        expect((await f.storage.pendingOutboxFrames()).map((f) => f.frameId), [
          'p2p:ep:2000',
        ]);
      }, skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null);
    }

    test(
      'a failed endpoint write keeps the last queued share native=$native',
      () async {
        final f = await _fixture(native);
        final p = id(2);
        await f.storage.upsertContact(
          Contact(nodeId: p, status: ContactStatus.accepted),
        );
        expect(
          await f.service.sendP2PEndpoints(p, '{}', sentAtMs: 1000),
          isTrue,
        );
        f.storage.beforeOutboxWrite = (frameId) async {
          if (frameId == 'p2p:ep:2000') {
            throw StateError('injected enqueue failure');
          }
        };
        await expectLater(
          f.service.sendP2PEndpoints(p, '{}', sentAtMs: 2000),
          throwsStateError,
        );
        expect((await f.storage.pendingOutboxFrames()).map((f) => f.frameId), [
          'p2p:ep:1000',
        ]);
        f.storage.beforeOutboxWrite = null;
        expect(
          await f.service.sendP2PEndpoints(p, '{}', sentAtMs: 2000),
          isTrue,
        );
        expect((await f.storage.pendingOutboxFrames()).map((f) => f.frameId), [
          'p2p:ep:2000',
        ]);
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );
    test('an older endpoint write remains queued while a replacement fails '
        'native=$native', () async {
      final f = await _fixture(native);
      final p = id(2);
      await f.storage.upsertContact(
        Contact(nodeId: p, status: ContactStatus.accepted),
      );
      final oldEntered = Completer<void>(), releaseOld = Completer<void>();
      final newEntered = Completer<void>(), releaseNew = Completer<void>();
      addTearDown(() {
        if (!releaseOld.isCompleted) releaseOld.complete();
        if (!releaseNew.isCompleted) releaseNew.complete();
      });
      f.storage.beforeOutboxWrite = (frameId) async {
        if (frameId == 'p2p:ep:1000') {
          oldEntered.complete();
          await releaseOld.future;
        } else if (frameId == 'p2p:ep:2000') {
          newEntered.complete();
          await releaseNew.future;
          throw StateError('injected enqueue failure');
        }
      };
      final old = f.service.sendP2PEndpoints(p, '{}', sentAtMs: 1000);
      await oldEntered.future;
      final newer = f.service.sendP2PEndpoints(p, '{}', sentAtMs: 2000);
      final failed = expectLater(newer, throwsStateError);
      await newEntered.future;
      releaseOld.complete();
      await old;
      releaseNew.complete();
      await failed;
      expect((await f.storage.pendingOutboxFrames()).map((f) => f.frameId), [
        'p2p:ep:1000',
      ]);
    }, skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null);
    test(
      'an unrelated block does not invalidate an accepted read native=$native',
      () async {
        final f = await _fixture(native);
        final p = id(2);
        await f.storage.upsertContact(
          Contact(nodeId: p, status: ContactStatus.accepted),
        );
        f.storage.holdRead = true;
        f.service.start();
        final got = Completer<void>();
        f.service.onCallSignal = (_, s) {
          if (s.callId == 'held-offer') got.complete();
        };
        f.wire.offer('held-offer');
        await f.storage.entered.future;
        await f.service.blockContact(id(3));
        f.storage.release.complete();
        await got.future;
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );
    for (final pending in [
      ContactStatus.pendingIncoming,
      ContactStatus.pendingOutgoing,
    ]) {
      for (final initial in <ContactStatus?>[
        null,
        ContactStatus.pendingIncoming,
        ContactStatus.pendingOutgoing,
      ]) {
        test(
          'mirrored pending still applies native=$native pending=$pending initial=$initial',
          () async {
            final f = await _fixture(native), peer = id(2);
            if (initial != null) {
              await f.storage.upsertContact(
                Contact(
                  nodeId: peer,
                  status: initial,
                  name: 'Current label',
                  pinned: true,
                ),
              );
            }
            expect(
              await f.service.applyMirroredContactStatus(
                peer,
                pending,
                atMs: 17,
              ),
              isTrue,
            );
            final current = await f.storage.getContact(peer);
            expect(current?.status, pending);
            expect(
              current?.hasOutgoingRequest,
              pending == ContactStatus.pendingOutgoing ||
                  initial == ContactStatus.pendingOutgoing,
            );
            if (initial != null) {
              expect(current?.name, 'Current label');
              expect(current?.pinned, isTrue);
            }
            expect(await f.storage.pendingContactDecisions(), isEmpty);
            await f.service.dispose();
            await f.storage.close();
            expect(await f.storage.open(password: 'fixture'), isTrue);
            expect((await f.storage.getContact(peer))?.status, pending);
          },
          skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
        );
      }
      test(
        'mirrored pending keeps newer preferences native=$native pending=$pending',
        () async {
          final f = await _fixture(native), peer = id(2);
          await f.storage.upsertContact(
            Contact(
              nodeId: peer,
              status: ContactStatus.pendingIncoming,
              name: 'Old label',
            ),
          );
          f.storage.holdRead = true;
          final applying = f.service.applyMirroredContactStatus(
            peer,
            pending,
            atMs: 19,
          );
          await f.storage.entered.future;
          await f.storage.updateContactPrefs(
            peer,
            (current) => current.copyWith(name: 'New label', pinned: true),
          );
          f.storage.release.complete();
          expect(await applying, isTrue);
          final current = await f.storage.getContact(peer);
          expect(current?.status, pending);
          expect(current?.name, 'New label');
          expect(current?.pinned, isTrue);
          expect(await f.storage.pendingContactDecisions(), isEmpty);
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }

    for (final mode in ['incoming', 'outgoing', 'mirror']) {
      test(
        'closing the owner prevents late contact authorization native=$native mode=$mode',
        () async {
          final f = await _fixture(native);
          final p = id(2);
          await f.storage.upsertContact(
            Contact(
              nodeId: p,
              status: mode == 'mirror'
                  ? ContactStatus.pendingIncoming
                  : ContactStatus.accepted,
            ),
          );
          f.storage.holdRead = true;
          var received = 0;
          f.service.onCallSignal = (_, _) => received++;
          Future<dynamic>? work;
          if (mode == 'incoming') {
            f.service.start();
            f.wire.offer('held-offer');
          } else if (mode == 'mirror') {
            work = f.service.applyMirroredContactStatus(
              p,
              ContactStatus.accepted,
              atMs: DateTime.now().millisecondsSinceEpoch,
            );
          } else {
            work = f.service.sendCallSignal(
              p,
              const CallSignal(
                callId: 'held-offer',
                type: CallSignalType.offer,
              ),
            );
          }
          await f.storage.entered.future;
          final closing = f.service.dispose();
          await pumpEventQueue();
          f.storage.release.complete();
          await work;
          await closing;
          expect(received, 0);
          expect(
            f.wire.sent.where((e) => e.kind == WireKind.callSignal),
            isEmpty,
          );
          if (mode == 'mirror') {
            expect(
              (await f.storage.getContact(p))?.status,
              ContactStatus.pendingIncoming,
            );
          }
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }
    test(
      'closed contact APIs do not read or mutate the active store native=$native',
      () async {
        final f = await _fixture(native);
        final p = id(2);
        await f.storage.upsertContact(
          Contact(nodeId: p, status: ContactStatus.pendingIncoming),
        );
        await f.service.dispose();
        final reads = f.storage.reads;
        await expectLater(f.service.blockContact(p), throwsStateError);
        await expectLater(f.service.acceptContact(p), throwsStateError);
        expect(
          await f.service.applyMirroredContactStatus(p, ContactStatus.accepted),
          false,
        );
        await f.service.sendCallSignal(
          p,
          const CallSignal(callId: 'closed-offer', type: CallSignalType.offer),
        );
        await f.service.sendP2PEndpoints(p, '{}', sentAtMs: 1);
        expect(f.storage.reads, reads);
        expect(f.wire.sent, isEmpty);
        expect(
          (await f.storage.getContact(p))?.status,
          ContactStatus.pendingIncoming,
        );
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );
    test(
      'incoming accept cannot undo a completed block native=$native',
      () async {
        final f = await _fixture(native);
        final s = f.storage, peer = id(2);
        await s.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.pendingOutgoing),
        );
        final statuses = <ContactStatus>[];
        f.service.onContactStatusChanged = (who, status) {
          if (who == peer) statuses.add(status);
        };
        s.holdRead = true;
        final accepting = f.service.deliverInbound(
          InboundMessage(
            src: peer,
            payload: const WireEnvelope.accept()
                .withFrameId('late-accept')
                .encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        await s.entered.future;
        await f.service.blockContact(peer);
        expect((await s.getContact(peer))?.status, ContactStatus.blocked);
        statuses.clear();
        s.release.complete();
        await accepting;
        expect(
          (await s.getContact(peer))?.status,
          ContactStatus.blocked,
          reason: 'an old peer acceptance must not reverse the local block',
        );
        expect(statuses, isNot(contains(ContactStatus.accepted)));
        await _verifyOffer(f, allowed: false);
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );

    for (final crossed in [false, true]) {
      test(
        'incoming accept queued behind block cannot reverse it native=$native crossed=$crossed',
        () async {
          final f = await _fixture(native);
          final s = f.storage, peer = id(2);
          await s.upsertContact(
            Contact(
              nodeId: peer,
              status: crossed
                  ? ContactStatus.pendingIncoming
                  : ContactStatus.pendingOutgoing,
              hasOutgoingRequest: true,
            ),
          );
          s.holdInsideBlock = true;
          final blocking = f.service.blockContact(peer);
          await s
              .entered
              .future; // real contact write lock held before block commit
          var declined = 0;
          final accepting = f.service.deliverInbound(
            InboundMessage(
              onDeclined: (_) => declined++,
              src: peer,
              payload: const WireEnvelope.accept()
                  .withFrameId('queued-accept')
                  .encode(),
              provenance: SenderProvenance.sessionPeer,
            ),
          );
          await s
              .remoteAcceptEntered
              .future; // read completed during blocked write
          s.release.complete();
          await Future.wait([blocking, accepting]);
          expect(
            (await s.getContact(peer))?.status,
            ContactStatus.blocked,
            reason:
                'a peer response must recheck pendingOutgoing inside its write turn',
          );
          expect(
            (await s.contactDecisionFloor(peer))?.status,
            ContactStatus.blocked,
          );
          expect(
            f.wire.sent.where(
              (e) => e.kind == WireKind.ack && e.id == 'queued-accept',
            ),
            isEmpty,
          );
          expect(
            declined,
            1,
            reason: 'an unused carrier copy must remain available',
          );
          await _verifyOffer(f, allowed: false);
          await s.close();
          expect(await s.open(password: 'fixture'), isTrue);
          expect((await s.getContact(peer))?.status, ContactStatus.blocked);
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }
    test(
      'an in-flight accept cannot complete a replacement request native=$native',
      () async {
        final f = await _fixture(native);
        final s = f.storage, peer = id(2);
        expect(
          (await f.service.submitContactRequest(peer, 'original')).admitted,
          isTrue,
        );
        s.holdRemoteAccept = true;
        var declined = 0;
        Future<void> deliverAccept(String frameId, String? requestId) =>
            f.service.deliverInbound(
              InboundMessage(
                src: peer,
                payload: WireEnvelope.accept(
                  contactRequestId: requestId,
                ).withFrameId(frameId).encode(),
                provenance: SenderProvenance.signed,
                onDeclined: (_) => declined++,
              ),
            );
        final accepting = deliverAccept(
          'original-accept',
          (await s.getContact(peer))!.outgoingRequestId,
        );
        await s.entered.future;
        expect(await f.service.cancelRequest(peer), isTrue);
        expect(
          (await f.service.submitContactRequest(peer, 'replacement')).admitted,
          isTrue,
        );
        final replacement = (await s.pendingOutboxFrames()).single.frameId;

        s.release.complete();
        await accepting;
        expect(
          (await s.getContact(peer))?.status,
          ContactStatus.pendingOutgoing,
        );
        expect((await s.pendingOutboxFrames()).single.frameId, replacement);
        expect((await s.loadMessages(peer.hex)).single.body, 'replacement');
        expect(declined, 1);
        expect(f.wire.sent.where((e) => e.kind == WireKind.ack), isEmpty);

        await deliverAccept(
          'replacement-accept',
          (await s.getContact(peer))!.outgoingRequestId,
        );
        expect((await s.getContact(peer))?.status, ContactStatus.accepted);
        expect(declined, 1);
        expect(
          f.wire.sent.where((e) => e.kind == WireKind.ack).single.id,
          'replacement-accept',
        );
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );
    test(
      'outgoing accept rechecks ownership after a read in the storage lane native=$native',
      () async {
        final f = await _fixture(native);
        final s = f.storage, peer = id(2);
        await s.prepareContactRequest(peer, incoming: false);
        var current = true;
        s.holdRead = true;
        final write = s.acceptOutgoingContactRequest(
          peer,
          isCurrent: () => current,
        );
        await s.entered.future;
        current = false;
        s.release.complete();
        expect(await write, isFalse);
        expect(
          (await s.getContact(peer))?.status,
          ContactStatus.pendingOutgoing,
        );
        expect(await s.contactDecisionFloor(peer), isNull);

        expect(await s.acceptOutgoingContactRequest(peer), isTrue);
        expect(
          (await s.contactDecisionFloor(peer))?.status,
          ContactStatus.accepted,
        );
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );
    test(
      'incoming accept still ACKs a concurrently accepted request native=$native',
      () async {
        final f = await _fixture(native);
        final s = f.storage, peer = id(2);
        await s.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.pendingOutgoing),
        );
        s.holdRemoteAccept = true;
        var declined = 0;
        final accepting = f.service.deliverInbound(
          InboundMessage(
            onDeclined: (_) => declined++,
            src: peer,
            payload: const WireEnvelope.accept()
                .withFrameId('mutual-accept')
                .encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        await s.entered.future;
        await f.service.acceptContact(peer);
        final floor = await s.contactDecisionFloor(peer);
        s.release.complete();
        await accepting;
        expect((await s.getContact(peer))?.status, ContactStatus.accepted);
        expect((await s.contactDecisionFloor(peer))?.token, floor?.token);
        expect(declined, 0);
        expect(
          f.wire.sent.where(
            (e) => e.kind == WireKind.ack && e.id == 'mutual-accept',
          ),
          hasLength(1),
        );
        await _verifyOffer(f, allowed: true);
      },
      skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
    );

    for (final samePeer in [true, false]) {
      test(
        'late block reply publishes current status native=$native samePeer=$samePeer',
        () async {
          final f = await _fixture(native), p = id(2);
          await f.storage.upsertContact(
            Contact(nodeId: p, status: ContactStatus.pendingIncoming),
          );
          final notifications = <ContactStatus>[];
          final localPublications = <ContactStatus>[];
          final subscription = f.service.contactStatusChanges.listen((change) {
            if (change.peer == p) notifications.add(change.status);
          });
          addTearDown(subscription.cancel);
          f.service.onContactStatusChanged = (peer, status) {
            if (peer == p) localPublications.add(status);
          };
          f.storage.holdBlockReply = true;
          final blocking = f.service.blockContact(p);
          await f.storage.entered.future;
          expect(
            (await f.storage.getContact(p))?.status,
            ContactStatus.blocked,
          );
          await f.service.unblockContact(samePeer ? p : id(3));
          await pumpEventQueue();
          notifications.clear();
          localPublications.clear();
          f.storage.release.complete();
          await blocking;
          await pumpEventQueue();
          final expected = samePeer
              ? ContactStatus.accepted
              : ContactStatus.blocked;
          expect((await f.storage.getContact(p))?.status, expected);
          expect(
            {'notifications': notifications, 'local': localPublications},
            {
              'notifications': samePeer ? <ContactStatus>[] : [expected],
              'local': samePeer ? <ContactStatus>[] : [expected],
            },
            reason: 'a completed unblock supersedes the earlier block reply',
          );
          await _verifyOffer(f, allowed: samePeer);
          await f.service.dispose();
          await f.storage.close();
          expect(await f.storage.open(password: 'fixture'), isTrue);
          expect((await f.storage.getContact(p))?.status, expected);
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }

    for (final mode in ['primary', 'mirror', 'unblock', 'other-peer']) {
      test(
        'late acceptance cannot undo a completed block native=$native mode=$mode',
        () async {
          final f = await _fixture(native);
          final s = f.storage, p = id(2);
          await s.upsertContact(
            Contact(
              nodeId: p,
              status: mode == 'unblock'
                  ? ContactStatus.blocked
                  : ContactStatus.pendingIncoming,
            ),
          );
          final notifications = <ContactStatus>[];
          final localPublications = <ContactStatus>[];
          final subscription = f.service.contactStatusChanges.listen((change) {
            if (change.peer == p) notifications.add(change.status);
          });
          addTearDown(subscription.cancel);
          f.service.onContactStatusChanged = (peer, status) {
            if (peer == p) localPublications.add(status);
          };
          s.holdOutbox = true;
          final accepting = switch (mode) {
            'mirror' => f.service.applyMirroredContactStatus(
              p,
              ContactStatus.accepted,
              atMs: DateTime.now().millisecondsSinceEpoch,
            ),
            'unblock' => f.service.unblockContact(p),
            _ => f.service.acceptContact(p),
          };
          await s.entered.future;
          await f.service.blockContact(mode == 'other-peer' ? id(3) : p);
          expect(
            (await s.getContact(p))?.status,
            mode == 'other-peer'
                ? ContactStatus.accepted
                : ContactStatus.blocked,
          );
          await pumpEventQueue();
          notifications.clear();
          localPublications.clear();
          s.release.complete();
          await accepting;
          await pumpEventQueue();
          expect(
            {'notifications': notifications, 'local': localPublications},
            {
              'notifications': mode == 'other-peer'
                  ? [ContactStatus.accepted]
                  : <ContactStatus>[],
              'local': mode == 'other-peer'
                  ? [ContactStatus.accepted]
                  : <ContactStatus>[],
            },
            reason: 'late cleanup must not publish obsolete accepted consent',
          );
          await _verifyOffer(f, allowed: mode == 'other-peer');
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }
    for (final mode in [
      'incoming-offer',
      'incoming-endpoints',
      'ordinary-endpoints',
      'outgoing-offer',
      'outgoing-endpoints',
    ]) {
      test(
        'a stale accepted read cannot authorize control native=$native mode=$mode',
        () async {
          final f = await _fixture(native);
          final s = f.storage, p = id(2);
          await s.upsertContact(
            Contact(nodeId: p, status: ContactStatus.accepted),
          );
          s.holdRead = true;
          final seen = <String>[];
          final done = Completer<void>();
          f.service.onCallSignal = (_, signal) {
            seen.add(signal.callId);
            if (signal.callId == 'barrier') done.complete();
          };
          var endpointCount = 0;
          f.service.onP2PEndpoints = (_, _) => endpointCount++;
          Future<void>? sending;
          if (mode.startsWith('incoming')) {
            f.service.start();
            if (mode == 'incoming-offer') {
              f.wire.offer('held-offer');
            } else {
              f.wire.realtime.add(
                InboundMessage(
                  src: p,
                  payload: WireEnvelope.p2pEndpoints('{}').encode(),
                  provenance: SenderProvenance.sessionPeer,
                ),
              );
            }
          } else if (mode == 'ordinary-endpoints') {
            sending = f.service.deliverInbound(
              InboundMessage(
                src: p,
                payload: const WireEnvelope.p2pEndpoints('{}').encode(),
                provenance: SenderProvenance.sessionPeer,
              ),
            );
          } else if (mode == 'outgoing-offer') {
            sending = f.service.sendCallSignal(
              p,
              const CallSignal(
                callId: 'held-offer',
                type: CallSignalType.offer,
              ),
            );
          } else {
            sending = f.service.sendP2PEndpoints(p, '{}', sentAtMs: 1);
          }
          await s.entered.future;
          await f.service.blockContact(p);
          s.release.complete();
          await sending;
          f.service.start();
          f.wire.barrier('barrier');
          await done.future;
          expect(seen.contains('held-offer'), false);
          expect(endpointCount, 0);
          expect(
            f.wire.sent.where(
              (e) =>
                  e.kind == WireKind.callSignal ||
                  e.kind == WireKind.p2pEndpoints,
            ),
            isEmpty,
          );
          await _verifyOffer(f, allowed: false);
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }
  }
}
