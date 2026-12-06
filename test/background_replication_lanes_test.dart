import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/storage/file_store.dart' show kMaxStoredFileBytes;
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';

import 'support/fake_hv_container.dart';

NodeId _id(int n) => NodeId(Uint8List.fromList(List.filled(32, n)));

class _Transport extends LoopbackTransport implements LocalSourceTransport {
  _Transport() : super(localNodeId: _id(1));
  final sent = <({WireEnvelope frame, int? lane, bool anonymous})>[];
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    sent.add((
      frame: WireEnvelope.decode(payload),
      lane: null,
      anonymous: anonymous,
    ));
  }

  @override
  Future<void> sendOnLocalLane(
    NodeId dst,
    Uint8List payload, {
    required int localLane,
    bool anonymous = false,
  }) async {
    sent.add((
      frame: WireEnvelope.decode(payload),
      lane: localLane,
      anonymous: anonymous,
    ));
  }
}

class _GatedDocumentTransport extends _Transport {
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> sendOnLocalLane(
    NodeId dst,
    Uint8List payload, {
    required int localLane,
    bool anonymous = false,
  }) async {
    await super.sendOnLocalLane(
      dst,
      payload,
      localLane: localLane,
      anonymous: anonymous,
    );
    if (!entered.isCompleted) {
      entered.complete();
      await release.future;
    }
  }
}

class _DocumentAdmissionStorage extends HiddenVolumeStorage {
  _DocumentAdmissionStorage()
    : super(({required password, required create}) => FakeKvLogStore());
  bool refuseTransfer = false;
  bool holdTransfer = false;
  int transferCalls = 0;
  final entered = Completer<void>(), release = Completer<void>();

  @override
  Future<void> enqueueOutboxTransfer(List<OutboxFrame> frames) async {
    transferCalls++;
    if (refuseTransfer) throw StateError('fixture transfer refused');
    if (holdTransfer) {
      entered.complete();
      await release.future;
    }
    await super.enqueueOutboxTransfer(frames);
  }
}

void main() {
  test(
    'document queue-only admission persists all slices without waiting for a live leg',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'test', createIfMissing: true);
      final peer = _id(2), other = _id(3);
      final transport = _GatedDocumentTransport();
      final messaging = MessagingService(transport, storage);
      addTearDown(() async {
        if (!transport.release.isCompleted) transport.release.complete();
        await messaging.dispose();
        await storage.close();
      });
      await messaging
          .sendCloudDocumentFrame(
            peer,
            'fixture',
            'd' * 10000,
            awaitInitialSend: false,
          )
          .timeout(const Duration(seconds: 1));
      await transport.entered.future.timeout(const Duration(seconds: 1));
      final pending = await storage.pendingOutboxFrames();
      expect(pending, hasLength(6));
      final chunks = pending
          .map(
            (row) => parseGroupEntryChunk(WireEnvelope.decode(row.wire).body),
          )
          .toList();
      expect(chunks.map((c) => c.index).toSet(), {0, 1, 2, 3, 4, 5});
      expect(chunks.every((c) => c.count == 6), isTrue);
      expect(transport.sent, hasLength(1), reason: 'one real attempt is held');
      await messaging
          .sendCloudDocumentFrame(
            other,
            'other',
            'new document',
            awaitInitialSend: false,
          )
          .timeout(const Duration(seconds: 1));
      expect(await storage.pendingOutboxFrames(), hasLength(7));
      await pumpEventQueue(times: 20);
      expect(
        transport.sent.any((s) => s.frame.kind == WireKind.cloudDocument),
        isTrue,
      );
    },
  );

  test(
    'refused document transfer never publishes or queues a fragment prefix',
    () async {
      final storage = _DocumentAdmissionStorage();
      await storage.open(password: 'test', createIfMissing: true);
      final transport = _Transport();
      final messaging = MessagingService(transport, storage);
      addTearDown(() async {
        await messaging.dispose();
        await storage.close();
      });
      storage.refuseTransfer = true;
      await expectLater(
        messaging.sendCloudDocumentFrame(
          _id(2),
          'fixture',
          'd' * 10000,
          awaitInitialSend: false,
        ),
        throwsStateError,
      );
      expect(storage.transferCalls, 1);
      expect(await storage.pendingOutboxFrames(), isEmpty);
      expect(transport.sent, isEmpty);
      storage.refuseTransfer = false;
      await messaging.sendCloudDocumentFrame(_id(2), 'fixture', 'd' * 10000);
      expect(storage.transferCalls, 2);
      expect(await storage.pendingOutboxFrames(), hasLength(6));
      expect(transport.sent, hasLength(6));
    },
  );

  test(
    'document backlog and receiver size refusal are not reported as admission',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'test', createIfMissing: true);
      final transport = _Transport();
      final peer = _id(2);
      final messaging = MessagingService(transport, storage);
      addTearDown(() async {
        await messaging.dispose();
        await storage.close();
      });
      await expectLater(
        messaging.sendCloudDocumentFrame(
          peer,
          'fixture',
          'd' * (kMaxStoredFileBytes + 1),
          awaitInitialSend: false,
        ),
        throwsArgumentError,
      );
      expect(await storage.pendingOutboxFrames(), isEmpty);
      await messaging.dispose();
      // Seed before the next service's first authoritative backlog count.
      await storage.enqueueOutboxTransfer([
        for (var i = 0; i < 256; i++)
          OutboxFrame(
            frameId: 'doc:older:$i',
            peerHex: peer.hex,
            wire: WireEnvelope.cloudDocument(
              'older fixture $i',
            ).withFrameId('doc:older:$i').encode(),
          ),
      ]);
      final restarted = MessagingService(transport, storage);
      addTearDown(restarted.dispose);
      await expectLater(
        restarted.sendCloudDocumentFrame(
          peer,
          'fixture',
          'new document',
          awaitInitialSend: false,
        ),
        throwsStateError,
      );
      expect(await storage.pendingOutboxFrames(), hasLength(256));
      expect(transport.sent, isEmpty);
    },
  );

  test('shutdown joins accepted document outbox persistence', () async {
    final storage = _DocumentAdmissionStorage();
    await storage.open(password: 'test', createIfMissing: true);
    final transport = _Transport();
    final messaging = MessagingService(transport, storage);
    addTearDown(() async {
      if (!storage.release.isCompleted) storage.release.complete();
      await messaging.dispose();
      await storage.close();
    });
    storage.holdTransfer = true;
    final admitting = messaging.sendCloudDocumentFrame(
      _id(2),
      'fixture',
      'd' * 10000,
      awaitInitialSend: false,
    );
    await storage.entered.future.timeout(const Duration(seconds: 1));
    var closed = false;
    final closing = messaging.dispose().then((_) => closed = true);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      await expectLater(
        messaging.sendCloudDocumentFrame(
          _id(2),
          'fixture',
          'new document',
          awaitInitialSend: false,
        ),
        throwsStateError,
      );
    } finally {
      storage.release.complete();
      await closing;
    }
    await admitting;
    expect(await storage.pendingOutboxFrames(), hasLength(6));
    expect(transport.sent, isEmpty);
  });

  for (final anonymous in [false, true]) {
    test(
      'bulk slices retain background lane after restart (anonymous: $anonymous)',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'test', createIfMissing: true);
        final peer = _id(2);
        await storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
        final transport = _Transport();
        final messaging = MessagingService(
          transport,
          storage,
          anonymous: anonymous,
        );
        await messaging.sendGroupSnapshot(peer, 'group', 'g' * 10000);
        await messaging.sendCloudDocumentFrame(peer, 'document', 'd' * 10000);
        await messaging.sendGroupSnapshot(peer, 'group', 'small group delta');
        await messaging.sendCloudDocumentFrame(
          peer,
          'document',
          'small document delta',
        );
        final initial = transport.sent.toList();
        final chunks = initial
            .where(
              (s) =>
                  s.frame.kind == WireKind.groupEntryChunk ||
                  s.frame.kind == WireKind.cloudDocumentChunk,
            )
            .toList();
        expect(chunks.length, greaterThan(2));
        expect(
          chunks.every((s) => s.lane == 3 && s.anonymous == anonymous),
          isTrue,
        );
        final small = initial
            .where(
              (s) =>
                  s.frame.kind == WireKind.groupEntry ||
                  s.frame.kind == WireKind.cloudDocument,
            )
            .toList();
        expect(small.length, 2);
        expect(
          small.every((s) => s.lane == null && s.anonymous == anonymous),
          isTrue,
        );
        final pending = await storage.pendingOutboxFrames();
        expect(pending.length, initial.length);
        await messaging.dispose();

        // A fresh service has no scheduling cache: it must recover the lane
        // from the persisted bytes, and preserve every frame id and payload.
        final restartedTransport = _Transport();
        final restarted = MessagingService(
          restartedTransport,
          storage,
          anonymous: anonymous,
        );
        addTearDown(restarted.dispose);
        await restarted.debugFlushOutboxFrames();
        expect(restartedTransport.sent.length, initial.length);
        for (final send in restartedTransport.sent) {
          final before = initial.singleWhere(
            (s) => s.frame.frameId == send.frame.frameId,
          );
          expect(send.frame.encode(), before.frame.encode());
          expect(send.lane, before.lane);
          expect(send.anonymous, anonymous);
        }
      },
    );

    test(
      'small file bodies use background lane and metadata stays normal (anonymous: $anonymous)',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'test', createIfMissing: true);
        final peer = _id(2);
        await storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
        final transport = _Transport();
        final messaging = MessagingService(
          transport,
          storage,
          anonymous: anonymous,
        );
        addTearDown(messaging.dispose);
        await messaging.sendFile(peer, Uint8List(6000), 'small.bin');
        final chunks = transport.sent
            .where((s) => s.frame.kind == WireKind.fileChunk)
            .toList();
        expect(chunks.length, greaterThan(1));
        expect(
          chunks.every((s) => s.lane == 3 && s.anonymous == anonymous),
          isTrue,
        );
        final meta = transport.sent.singleWhere(
          (s) => s.frame.kind == WireKind.fileMeta,
        );
        expect(meta.lane, isNull);
        expect(meta.anonymous, anonymous);
      },
    );
  }
}
