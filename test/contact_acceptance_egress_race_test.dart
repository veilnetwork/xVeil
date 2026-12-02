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
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/ratchet_persistence.dart';

NodeId _id(int value) => NodeId(Uint8List(32)..fillRange(0, 32, value));

class _Held extends HiddenVolumeStorage {
  _Held(super.open) : super.async();
  bool holdRead = false;
  bool holdMembership = false;
  final entered = Completer<void>(), release = Completer<void>();

  @override
  Future<bool> containsOutboxFrame(OutboxFrame frame) async {
    final found = await super.containsOutboxFrame(frame);
    if (holdMembership && frame.frameId.startsWith('accept:')) {
      holdMembership = false;
      entered.complete();
      await release.future;
    }
    return found;
  }

  @override
  Future<Contact?> getContact(NodeId peer) async {
    final contact = await super.getContact(peer);
    if (holdRead && peer == _id(2)) {
      holdRead = false;
      entered.complete();
      await release.future;
    }
    return contact;
  }
}

class _Wire extends LoopbackTransport {
  _Wire() : super(localNodeId: _id(1));
  final sent = <WireEnvelope>[];

  @override
  Future<void> send(
    NodeId peer,
    Uint8List wire, {
    bool anonymous = false,
  }) async => sent.add(WireEnvelope.decode(wire));
}

class _HeldRatchet extends Fake implements RatchetPersistence {
  _HeldRatchet(this.peer);

  final NodeId peer;
  final entered = Completer<void>(), release = Completer<void>();

  @override
  bool get degraded => false;

  @override
  Future<void> reserveBeforePublish(NodeId dst) async {
    if (dst != peer || entered.isCompleted) return;
    entered.complete();
    await release.future;
  }

  @override
  Future<int> flush({String why = 'unknown', bool now = false}) async => 0;

  @override
  Future<int> close() async => 0;

  @override
  Future<int> forgetPeer(NodeId peer) async => 0;
}

void main() {
  for (final native in [false, true]) {
    test('a late request cannot replace a different pending acceptance '
        'native=$native', () async {
      final peer = _id(2), wire = _Wire();
      late final HiddenVolumeStorage storage;
      if (native) {
        expect(ensureHiddenVolumeLoaded(), isTrue);
        final dir = await Directory.systemTemp.createTemp(
          'xveil-accept-replay-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}/store.hv';
        HvKvLogStore(
          hv.HvSpace.create(
            path: path,
            password: Uint8List.fromList(utf8.encode('fixture')),
            argon: hv.ArgonPreset.min,
          ),
        ).close();
        storage = HiddenVolumeStorage.async(workerSpaceOpener(path));
      } else {
        final kv = FakeKvLogStore();
        storage = HiddenVolumeStorage(
          ({required password, required create}) => kv,
        );
      }
      var service = MessagingService(wire, storage);
      addTearDown(() async {
        await service.dispose();
        await wire.dispose();
        await storage.close();
      });
      expect(
        await storage.open(password: 'fixture', createIfMissing: true),
        isTrue,
      );
      const currentId = '00000000-0000-4000-8000-000000000002';
      const olderId = '00000000-0000-4000-8000-000000000001';
      await storage.prepareContactRequest(
        peer,
        incoming: true,
        requestId: currentId,
      );
      await service.acceptContact(peer);
      final current = (await storage.pendingOutboxFrames()).single;
      expect(WireEnvelope.decode(current.wire).contactRequestId, currentId);

      Future<void> deliver(WireEnvelope frame) => service.deliverInbound(
        InboundMessage(
          src: peer,
          provenance: SenderProvenance.sessionPeer,
          payload: frame.encode(),
        ),
      );
      Future<OutboxFrame> olderReply() async =>
          (await storage.pendingOutboxFrames()).singleWhere(
            (row) => WireEnvelope.decode(row.wire).contactRequestId == olderId,
          );
      const replay = WireEnvelope.request('', contactRequestId: olderId);
      await deliver(replay.withFrameId('delayed-replay'));
      final older = await olderReply();
      await deliver(replay.withFrameId('another-delayed-replay'));
      expect((await olderReply()).frameId, older.frameId);
      await deliver(WireEnvelope.ack(older.frameId));

      await service.dispose();
      await storage.close();
      expect(await storage.open(password: 'fixture'), isTrue);
      expect((await storage.pendingOutboxFrames()).map((row) => row.frameId), [
        current.frameId,
      ]);
      wire.sent.clear();
      service = MessagingService(wire, storage);
      await service.flushOutbox();
      expect(
        wire.sent
            .where((frame) => frame.kind == WireKind.accept)
            .map((frame) => frame.contactRequestId),
        [currentId],
      );

      String requestId(int generation) =>
          '00000000-0000-4000-8000-${generation.toString().padLeft(12, '0')}';
      for (var generation = 3; generation <= 11; generation++) {
        await deliver(
          WireEnvelope.request('', contactRequestId: requestId(generation)),
        );
      }
      expect(
        (await storage.pendingOutboxFrames()).map(
          (row) => WireEnvelope.decode(row.wire).contactRequestId,
        ),
        unorderedEquals([
          currentId,
          for (var generation = 5; generation <= 11; generation++)
            requestId(generation),
        ]),
      );
    }, skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null);
  }

  for (final change in ['route', 'ack', 'block']) {
    test(
      'a recovered acceptance revalidates $change at transport admission',
      () async {
        final peer = _id(2), device = _id(8);
        final ratchet = _HeldRatchet(device);
        final kv = FakeKvLogStore();
        final storage = HiddenVolumeStorage(
          ({required password, required create}) => kv,
        );
        final wire = _Wire();
        var clock = DateTime.now();
        final service = MessagingService(wire, storage, now: () => clock);
        addTearDown(() async {
          if (!ratchet.release.isCompleted) ratchet.release.complete();
          await service.dispose();
          await wire.dispose();
          await storage.close();
        });
        expect(
          await storage.open(password: 'fixture', createIfMissing: true),
          isTrue,
        );
        await storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
        );
        await service.acceptContact(peer);
        final frame = (await storage.pendingOutboxFrames()).single;
        expect(wire.sent.single.kind, WireKind.accept);
        service.routeFor = (id) => id == peer ? device : null;
        service.ratchet = ratchet;
        clock = clock.add(const Duration(seconds: 8));
        service.onDirectSessionUp(peer);
        await ratchet.entered.future.timeout(const Duration(seconds: 2));
        if (change == 'route') {
          service.routeFor = (_) => null;
        } else if (change == 'ack') {
          await service.deliverInbound(
            InboundMessage(
              src: peer,
              payload: WireEnvelope.ack(frame.frameId).encode(),
            ),
          );
        } else {
          await service.blockContact(peer);
        }
        ratchet.release.complete();
        await pumpEventQueue();
        expect(wire.sent.where((e) => e.kind == WireKind.accept), hasLength(1));
        if (change == 'route') {
          expect(await storage.containsOutboxFrame(frame), isTrue);
          service.onDirectSessionUp(peer);
          await pumpEventQueue();
          expect(
            wire.sent.where((e) => e.kind == WireKind.accept),
            hasLength(2),
          );
        }
      },
    );
  }

  for (final native in [false, true]) {
    for (final decision in [
      'block',
      'unblock',
      'replacement request',
      'fresh receipt',
    ]) {
      test(
        'queued contact receipt follows current decision '
        'native=$native decision=$decision',
        () async {
          final peer = _id(2);
          final ratchet = _HeldRatchet(peer);
          final wire = _Wire();
          late final HiddenVolumeStorage storage;
          if (native) {
            expect(ensureHiddenVolumeLoaded(), isTrue);
            final dir = await Directory.systemTemp.createTemp(
              'xveil-accept-receipt-',
            );
            addTearDown(() => dir.delete(recursive: true));
            final path = '${dir.path}/store.hv';
            HvKvLogStore(
              hv.HvSpace.create(
                path: path,
                password: Uint8List.fromList(utf8.encode('fixture')),
                argon: hv.ArgonPreset.min,
              ),
            ).close();
            storage = HiddenVolumeStorage.async(workerSpaceOpener(path));
          } else {
            final kv = FakeKvLogStore();
            storage = HiddenVolumeStorage(
              ({required password, required create}) => kv,
            );
          }
          final service = MessagingService(wire, storage)..ratchet = ratchet;
          addTearDown(() async {
            if (!ratchet.release.isCompleted) ratchet.release.complete();
            await service.dispose();
            await wire.dispose();
            await storage.close();
          });
          expect(
            await storage.open(password: 'fixture', createIfMissing: true),
            isTrue,
          );
          await storage.upsertContact(
            Contact(nodeId: peer, status: ContactStatus.pendingOutgoing),
          );
          const fid = 'accept-receipt-waits';
          InboundMessage acceptance() => InboundMessage(
            src: peer,
            provenance: SenderProvenance.sessionPeer,
            payload: const WireEnvelope.accept().withFrameId(fid).encode(),
          );
          final pending = service.deliverInbound(acceptance());
          await ratchet.entered.future;
          expect(
            (await storage.getContact(peer))?.status,
            ContactStatus.accepted,
          );
          if (decision == 'replacement request') {
            await service.deleteConversation(peer);
            final request = await service.submitContactRequest(peer, '');
            expect(request.admitted, isTrue);
            expect(
              (await storage.getContact(peer))?.status,
              ContactStatus.pendingOutgoing,
            );
          } else {
            await service.blockContact(peer);
            if (decision != 'block') await service.unblockContact(peer);
          }
          if (decision == 'fresh receipt') {
            await service.deliverInbound(acceptance(), waitForReceipts: false);
          }
          Iterable<WireEnvelope> receipts() =>
              wire.sent.where((e) => e.kind == WireKind.ack && e.id == fid);
          expect(receipts(), isEmpty);
          ratchet.release.complete();
          await pending;
          await pumpEventQueue();
          expect(
            receipts(),
            hasLength(decision == 'fresh receipt' ? 1 : 0),
          );
        },
        skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
      );
    }

    for (final stage in ['contact', 'membership', 'ratchet']) {
      for (final change in [
        'block',
        'ack',
        'foreign-ack',
        'other-peer',
        'none',
      ]) {
        test(
          'queued acceptance revalidates $change native=$native stage=$stage',
          () async {
            Directory? dir;
            late AsyncSpaceOpener open;
            if (native) {
              expect(ensureHiddenVolumeLoaded(), isTrue);
              dir = await Directory.systemTemp.createTemp(
                'xveil-accept-egress-',
              );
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
            final storage = _Held(open), wire = _Wire(), peer = _id(2);
            final ratchet = stage == 'ratchet' ? _HeldRatchet(peer) : null;
            final service = MessagingService(wire, storage)
              ..ratchet = ratchet
              ..liveLegDeadline = const Duration(days: 1);
            final entered = ratchet?.entered ?? storage.entered;
            final release = ratchet?.release ?? storage.release;
            Future<void>? accepting;
            try {
              expect(
                await storage.open(password: 'fixture', createIfMissing: true),
                isTrue,
              );
              await storage.upsertContact(
                Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
              );
              service.onContactStatusChanged = (who, status) {
                if (who == peer && status == ContactStatus.accepted) {
                  // Local publication precedes response-queue submission. Hold
                  // the worker's contact read, never the decision transaction.
                  if (stage == 'contact') {
                    storage.holdRead = true;
                  } else if (stage == 'membership') {
                    storage.holdMembership = true;
                  }
                }
              };
              accepting = service.acceptContact(peer);
              await entered.future;
              final accepted = (await storage.pendingOutboxFrames()).single;
              expect(accepted.frameId, startsWith('accept:${peer.hex}:'));
              expect(
                (await storage.getContact(peer))?.status,
                ContactStatus.accepted,
              );
              expect(wire.sent, isEmpty);
              if (change == 'block' || change == 'other-peer') {
                await service.blockContact(change == 'block' ? peer : _id(3));
              } else if (change == 'ack' || change == 'foreign-ack') {
                if (change == 'foreign-ack') {
                  await storage.upsertContact(
                    Contact(nodeId: _id(3), status: ContactStatus.accepted),
                  );
                }
                await service.deliverInbound(
                  InboundMessage(
                    src: change == 'ack' ? peer : _id(3),
                    payload: WireEnvelope.ack(accepted.frameId).encode(),
                    provenance: SenderProvenance.sessionPeer,
                  ),
                );
                expect(
                  await storage.containsOutboxFrame(accepted),
                  change != 'ack',
                );
              }
              release.complete();
              await accepting;
              expect(
                wire.sent.where((envelope) => envelope.kind == WireKind.accept),
                change == 'block' || change == 'ack' ? isEmpty : hasLength(1),
                reason:
                    'queue admission must use current consent and membership',
              );
              final expected = change == 'block'
                  ? ContactStatus.blocked
                  : ContactStatus.accepted;
              expect((await storage.getContact(peer))?.status, expected);
              expect(
                await storage.containsOutboxFrame(accepted),
                change != 'ack',
              );
              await service.dispose();
              await storage.close();
              expect(await storage.open(password: 'fixture'), isTrue);
              expect((await storage.getContact(peer))?.status, expected);
              expect(
                await storage.containsOutboxFrame(accepted),
                change != 'ack',
              );
            } finally {
              if (!release.isCompleted) release.complete();
              await accepting;
              await service.dispose();
              await wire.dispose();
              await storage.close();
              await dir?.delete(recursive: true);
            }
          },
          skip: native && Platform.environment['XVEIL_HV_DYLIB'] == null,
        );
      }
    }
  }
}
