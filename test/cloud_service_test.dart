import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'support/expect_before.dart';
import 'package:xveil/api/attachment_downloads.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/file_store.dart' show kMaxStoredFileBytes;
import 'package:xveil/data/storage/materialized_view.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart'
    show tryPurgeSharedContent, sharedContentWriteEpoch;
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/cloud_capability.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/features/storage/cloud_item_actions.dart';
import 'package:xveil/state/cloud_service.dart';

import 'support/clock_stand_cases.dart';
import 'support/fake_hv_container.dart';

NodeId _id(int value) =>
    NodeId.fromHex(value.toRadixString(16).padLeft(64, '0'));

class _FakeSync implements CloudSyncPort {
  _FakeSync(this.selfId, {List<DeviceSyncRecord>? seed}) : rows = [...?seed];

  @override
  final NodeId selfId;
  final List<DeviceSyncRecord> rows;
  final StreamController<void> controller = StreamController.broadcast();
  final List<(String, NodeId)> fetches = [];
  final Set<String> attachments = {};
  Future<Set<String>> Function()? vouched;
  Future<bool> Function(String contentId)? onFetch;
  List<NodeId> memberList = [];
  bool connected = true;
  bool throwPosts = false;
  @override
  bool fetchesFromRoster = false;

  /// Off by default so tests about WHOM we ask stay about that. Turn it on to
  /// assert the holder would actually answer.
  bool enforceContentScope = false;
  Completer<bool>? postGate;
  final folderAttempts = <String>[];

  @override
  Stream<void> get changes => controller.stream;

  @override
  Future<List<DeviceSyncRecord>> records() async {
    if (recordsGate case final gate?) {
      if (!(recordsEntered?.isCompleted ?? true)) recordsEntered!.complete();
      await gate.future;
    }
    return [...rows];
  }
  Completer<void>? recordsGate;
  Completer<void>? recordsEntered;

  @override
  Future<bool> postItem(CloudItem item) async {
    if (throwPosts) throw StateError('transport unavailable');
    if (!connected) return false;
    final gate = postGate;
    if (gate != null) return gate.future;
    // Mirrors GroupCloudSyncPort.postItem: the row carries the item's content
    // as its attachment, and that reference is what authorizes the pull.
    if (!item.deleted && item.contentId != null) {
      attachments.add(item.contentId!);
    }
    rows.add((event: item.toEvent(), author: selfId));
    controller.add(null);
    return true;
  }

  @override
  Future<bool> postFolder(CloudFolder folder) async {
    folderAttempts.add(folder.id);
    if (throwPosts) throw StateError('transport unavailable');
    if (!connected) return false;
    final gate = postGate;
    if (gate != null) return gate.future;
    rows.add((event: folder.toEvent(), author: selfId));
    controller.add(null);
    return true;
  }

  @override
  Future<bool> postClaim(CloudReplicaClaim claim) async {
    if (throwPosts) throw StateError('transport unavailable');
    if (!connected) return false;
    final gate = postGate;
    if (gate != null) return gate.future;
    rows.add((event: claim.toEvent(), author: selfId));
    controller.add(null);
    return true;
  }

  @override
  Future<List<NodeId>> members() async {
    memberReads++;
    return await memberGate?.future ?? [...memberList];
  }
  int memberReads=0;
  Completer<List<NodeId>>? memberGate;

  @override
  void vouchForContent(Future<Set<String>> Function() ids) => vouched = ids;

  /// The set of ids the holding device would agree to serve. Modelling this
  /// is the whole point: the old fake said yes to everything, so a preview
  /// that no row referenced looked fetchable here and was refused on a real
  /// pair of devices.
  Future<Set<String>> authorizedContent() async => {
    ...attachments,
    ...?await vouched?.call(),
  };

  @override
  Future<bool> fetch(String contentId, NodeId holder) async {
    fetches.add((contentId, holder));
    final fetch = onFetch;
    if (fetch != null) return fetch(contentId);
    if (!enforceContentScope) return true;
    return (await authorizedContent()).contains(contentId);
  }

  @override
  Future<void> close() => controller.close();
}

class _ClockDeferredFakeSync extends _FakeSync
    implements ClockDeferredCloudSyncPort {
  _ClockDeferredFakeSync(super.selfId, this.nowMs, {super.seed});

  final int Function() nowMs;
  int reads = 0;

  @override
  Future<List<DeviceSyncRecord>> recordsWithDeferred(
    void Function(DeviceSyncKind kind, int timestamp) onDeferred,
  ) async {
    reads++;
    final effective = <DeviceSyncRecord>[];
    for (final record in await super.records()) {
      if (deviceSyncEffectiveAt(record.event, nowMs())) {
        effective.add(record);
      } else {
        onDeferred(record.event.kind, record.event.tsMs);
      }
    }
    return effective;
  }
}

Uint8List _bytes(int length) =>
    Uint8List.fromList(List.generate(length, (index) => (index * 31) & 0xff));

Future<Uint8List> Function(int, int) _reader(Uint8List bytes) =>
    (offset, length) async =>
        Uint8List.sublistView(bytes, offset, offset + length);

class _CloudIndexWriteGate extends HiddenVolumeStorage {
  _CloudIndexWriteGate()
    : super(({required password, required create}) => FakeKvLogStore());

  Future<void> Function()? beforePublish;
  Future<void> Function()? beforeClaimPublish;
  Future<void> Function()? beforeSeenPublish;
  Future<void> Function()? beforeProfileWrite;

  @override
  Future<void> putSetting(String key, String value) async {
    final beforeClaim = beforeClaimPublish;
    if (key == 'cloud.claims.v1.active' && beforeClaim != null) {
      await beforeClaim();
    }
    final before = beforePublish;
    if (key == 'cloud.index.v1.active' && before != null) {
      beforePublish = null;
      await before();
    }
    if (beforeSeenPublish case final seen? when key == 'cloud.seen.v1.active') {
      beforeSeenPublish = null;
      await seen();
    }
    if (beforeProfileWrite case final profile? when key == 'cloud.profile.v1') {
      beforeProfileWrite = null;
      await profile();
    }
    await super.putSetting(key, value);
  }
}

class _CloudVerificationStorage extends HiddenVolumeStorage {
  _CloudVerificationStorage()
    : super(({required password, required create}) => FakeKvLogStore());

  static const refusal = FileSystemException(
    'Cannot read the blob',
    '/storage/blob/p0',
    OSError('Permission denied', 13),
  );

  String? unreadableContent;
  Future<void> Function(String fileId)? afterRead;
  void Function()? afterCheckpoint;

  @override
  Future<void> putSetting(String key, String value) async {
    await super.putSetting(key, value);
    if (key == 'cloud.last_verify.v1') afterCheckpoint?.call();
  }

  @override
  Future<Uint8List?> readFileRange(
    String fileId,
    int offset,
    int length,
  ) async {
    if (fileId == unreadableContent) throw refusal;
    final bytes = await super.readFileRange(fileId, offset, length);
    await afterRead?.call(fileId);
    return bytes;
  }
}

class _MemoryExport implements ExportDocument {
  final bytes = BytesBuilder();
  bool finished = false;
  bool aborted = false;
  int bytesWritten = 0;
  Completer<void>? finishEntered, finishGate;
  int aborts = 0;

  @override
  Future<void> write(List<int> part) async {
    bytesWritten += part.length;
    bytes.add(part);
  }

  @override
  Future<void> finish() async {
    finishEntered?.complete();
    await finishGate?.future;
    finished = true;
  }

  @override
  Future<void> abort() async {
    aborts++;
    aborted = true;
    bytes.clear();
  }
}

class _ExportProbeStorage extends HiddenVolumeStorage {
  _ExportProbeStorage()
    : super(({required password, required create}) => FakeKvLogStore());
  Future<void> Function(String)? beforeLoad;
  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    await beforeLoad?.call(fileId);
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

class _CloudHasGateStorage extends HiddenVolumeStorage {
  _CloudHasGateStorage() : super(FakeHvContainer().passwordOpener);
  String? held;
  final gate = Completer<void>();
  final seen = <String>[];
  @override
  Future<bool> hasFile(String fileId) async {
    if (fileId.length == 64) seen.add(fileId);
    if (fileId == held) await gate.future;
    return super.hasFile(fileId);
  }
}

class _CloudIncompleteStore extends HiddenVolumeStorage {
  _CloudIncompleteStore() : super(FakeHvContainer().passwordOpener);

  @override
  Future<void> storeFilePiece(
    String fileId,
    int pieceIndex,
    int pieceCount,
    int pieceSize,
    int totalSize,
    Uint8List bytes, {
    String? name,
  }) async {
    if (pieceIndex == 1) return;
    return super.storeFilePiece(
      fileId,
      pieceIndex,
      pieceCount,
      pieceSize,
      totalSize,
      bytes,
      name: name,
    );
  }
}

void main() {
  CloudItem auditItem(int n) => CloudItem(
    id: 'item-$n',
    kind: CloudItemKind.file,
    name: 'file-$n',
    contentId: n.toRadixString(16).padLeft(64, '0'),
    size: 12,
    createdAtMs: n,
    modifiedAtMs: n,
    revision: 1,
    deleted: false,
  );

  test('cloud inventory reloads deferred metadata without a change event',
      () async {
    final correct = DateTime.utc(2026, 12, 9);
    var wall = correct.subtract(const Duration(days: 3650));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'fixture', createIfMissing: true);
    final remote = CloudItem(
      id: 'clock-deferred-normal-item',
      kind: CloudItemKind.file,
      name: 'clock-deferred.bin',
      contentId: 'a' * 64,
      size: 12,
      createdAtMs: correct.millisecondsSinceEpoch,
      modifiedAtMs: correct.millisecondsSinceEpoch,
      revision: 1,
      deleted: false,
    );
    final sync = _ClockDeferredFakeSync(
      _id(1),
      () => wall.millisecondsSinceEpoch,
      seed: [(event: remote.toEvent(), author: _id(2))],
    )..memberList = [_id(1), _id(2)];
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => wall,
      integrityChecks: false,
      deferredReplayPollInterval: const Duration(milliseconds: 10),
    );
    try {
      await service.start();
      expect(sync.reads, 1);
      expect(await service.listItems(), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(sync.reads, 1, reason: 'no scans while the row remains deferred');

      // No group-change event is emitted; only the reading clock changes.
      wall = correct;
      final deadline = Stopwatch()..start();
      while ((await service.listItems()).isEmpty &&
          deadline.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect((await service.listItems()).map((item) => item.id), [remote.id]);
      expect(sync.reads, 2);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(sync.reads, 2, reason: 'no idle journal scans');
    } finally {
      await service.close();
      await storage.close();
    }
  });

  test(
    'round13: repeated reconciliation preserves fair replication queue',
    () async {
      final source = _id(2), target = _id(1);
      final items = [for (var i = 1; i <= 9; i++) auditItem(i)];
      final records = <DeviceSyncRecord>[
        for (final item in items) (event: item.toEvent(), author: source),
      ];
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(target, seed: records)
        ..memberList = [source, target];
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(storage.close);
      addTearDown(service.close);
      final pending = <Completer<bool>>[];
      sync.onFetch = (_) {
        final gate = Completer<bool>();
        pending.add(gate);
        return gate.future;
      };
      Future<void> waitCalls(int count) async {
        for (var i = 0; i < 200 && sync.fetches.length < count; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(sync.fetches, hasLength(count));
      }

      void finishWave(int from) {
        for (final gate in pending.skip(from).take(3)) {
          gate.complete(false);
        }
      }

      try {
        await service.start();
        await service.setProfile(
          const CloudReplicationProfile(mode: CloudReplicationMode.all),
        );
        await waitCalls(3);
        finishWave(0);
        await waitCalls(6);
        final firstSix = sync.fetches.map((v) => v.$1).toSet();
        expect(firstSix, hasLength(6));
        for (var wave = 2; wave <= 4; wave++) {
          sync.controller.add(null);
          await Future<void>.delayed(const Duration(milliseconds: 350));
          finishWave((wave - 1) * 3);
          await waitCalls((wave + 1) * 3);
          expect(sync.fetches.map((v) => v.$1).toSet(), hasLength(9));
        }
      } finally {
        sync.onFetch = (_) async => false;
        for (final gate in pending) {
          if (!gate.isCompleted) gate.complete(false);
        }
        await service.close();
      }
    },
  );

  test('round13: folder edits coalesce to latest durable version', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(service.close);
    await service.start();
    final gate = sync.postGate = Completer<bool>();
    try {
      final folder = await service.createFolder('first');
      for (final name in ['second', 'third', 'fourth']) {
        await service.renameFolder(folder.id, name);
      }
      expect(sync.folderAttempts, [folder.id]);
      expect(gate.isCompleted, false);
    } finally {
      sync.postGate = null;
      gate.complete(false);
      await pumpEventQueue();
    }
    expect(sync.folderAttempts, hasLength(2));
    expect(
      sync.rows
          .where((r) => r.event.kind == DeviceSyncKind.cloudFolder)
          .last
          .event
          .payload['name'],
      'fourth',
    );
  });

  test('round13: range export wait cancels on close', () async {
    final storage = _CloudVerificationStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(service.close);
    await service.start();
    final bytes = _bytes(12),
        manifest = ContentManifest.fromBytes('file', _bytes(12));
    final item = CloudItem(
      id: 'file',
      kind: CloudItemKind.file,
      name: 'file',
      contentId: manifest.contentId,
      size: 12,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    await storage.storeFile(manifest.contentId, bytes);
    final gate = Completer<void>(), entered = Completer<void>();
    storage.afterRead = (id) async {
      if (id == manifest.contentId) {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      }
    };
    final reading = service.readContentRange(item, 0, 12);
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      await service.close().timeout(const Duration(seconds: 1));
      expect(await reading.timeout(const Duration(seconds: 1)), isNull);
      expect(gate.isCompleted, false);
    } finally {
      gate.complete();
      expect(await reading, isNull);
    }
  });

  test(
    'round13: repeated integrity checks share pending existence read',
    () async {
      final storage = _CloudHasGateStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(storage.close);
      addTearDown(service.close);
      await service.start();
      final item = auditItem(1);
      storage.held = item.contentId;
      try {
        await runZoned(
          () async {
            for (var i = 0; i < 3; i++) {
              await expectLater(
                service.verifyItem(item),
                throwsA(isA<TimeoutException>()),
              );
            }
            expect(
              storage.seen.where((v) => v == item.contentId),
              hasLength(1),
            );
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, p, z, d, c) => p.createTimer(
              z,
              d == const Duration(seconds: 20)
                  ? const Duration(milliseconds: 35)
                  : d,
              c,
            ),
          ),
        );
      } finally {
        storage.gate.complete();
        await pumpEventQueue();
      }
    },
  );

  test('round13: cloud retries retain actual existence read', () async {
    final storage = _CloudHasGateStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(service.close);
    await service.start();
    final item = auditItem(1);
    storage.held = item.contentId;
    try {
      await runZoned(
        () async {
          for (var i = 0; i < 3; i++) {
            await expectLater(
              service.ensureLocal(item),
              throwsA(isA<TimeoutException>()),
            );
          }
          expect(storage.seen.where((v) => v == item.contentId), hasLength(1));
          expect(storage.gate.isCompleted, false);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 20)
                ? const Duration(milliseconds: 30)
                : d,
            c,
          ),
        ),
      );
    } finally {
      storage.gate.complete();
      await pumpEventQueue();
    }
  });

  test('round13: cloud retries retain member inventory read', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(service.close);
    await service.start();
    final gate = sync.memberGate = Completer<List<NodeId>>();
    final initial = sync.memberReads;
    try {
      await runZoned(
        () async {
          for (var i = 0; i < 3; i++) {
            await expectLater(
              service.ensureLocal(auditItem(1)),
              throwsA(isA<TimeoutException>()),
            );
          }
          expect(sync.memberReads - initial, 1);
          expect(gate.isCompleted, false);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 20)
                ? const Duration(milliseconds: 30)
                : d,
            c,
          ),
        ),
      );
    } finally {
      gate.complete([_id(1), _id(2)]);
      await pumpEventQueue();
    }
  });

  test('round13: integrity scan continues past stalled file', () async {
    final storage = _CloudHasGateStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    final first = auditItem(1), second = auditItem(2);
    final sync = _FakeSync(
      _id(1),
      seed: [
        (event: first.toEvent(), author: _id(2)),
        (event: second.toEvent(), author: _id(2)),
      ],
    );
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(service.close);
    await service.start();
    final order = await service.listItems();
    storage.seen.clear();
    storage.held = order.first.contentId;
    try {
      await runZoned(
        () async {
          await expectLater(
            service.verifyAll(),
            throwsA(isA<TimeoutException>()),
          );
          expect(storage.seen, contains(order.last.contentId));
          expect(storage.gate.isCompleted, false);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 20)
                ? const Duration(milliseconds: 35)
                : d,
            c,
          ),
        ),
      );
    } finally {
      storage.gate.complete();
      await pumpEventQueue();
    }
  });

  test('round13: inactivity retains raw fetch ownership', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1))..memberList = [_id(1), _id(2)];
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(service.close);
    await service.start();
    final gate = Completer<bool>();
    sync.onFetch = (_) => gate.future;
    try {
      await runZoned(
        () async {
          for (var i = 0; i < 3; i++) {
            expect(await service.ensureLocal(auditItem(1)), false);
          }
          expect(sync.fetches, hasLength(1));
          expect(gate.isCompleted, false);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 30)
                ? const Duration(milliseconds: 35)
                : d,
            c,
          ),
        ),
      );
    } finally {
      gate.complete(false);
      await pumpEventQueue();
    }
  });

  test(
    'reconciliation does not duplicate outstanding folder publication',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final received = StreamController<String>.broadcast();
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        integrityChecks: false,
      );
      addTearDown(storage.close);
      addTearDown(received.close);
      addTearDown(service.close);
      await service.start();
      final gate = sync.postGate = Completer<bool>();
      try {
        final folder = await service.createFolder('local');
        expect(sync.folderAttempts, [folder.id]);
        for (var i = 0; i < 3; i++) {
          sync.controller.add(null);
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        expect(sync.folderAttempts, [folder.id]);
        expect(gate.isCompleted, false);
      } finally {
        sync.postGate = null;
        gate.complete(true);
      }
    },
  );

  test(
    'local cloud opens even when initial remote inventory misses its deadline',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final received = StreamController<String>.broadcast();
      final sync = _FakeSync(_id(1));
      final gate = sync.recordsGate = Completer<void>();
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        integrityChecks: false,
      );
      addTearDown(storage.close);
      addTearDown(received.close);
      addTearDown(service.close);
      await runZoned(
        () async {
          try {
            await service.start().timeout(const Duration(seconds: 1));
            final folder = await service.createFolder('local');
            expect(folder.name, 'local');
          } finally {
            sync.recordsGate = null;
            gate.complete();
          }
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 20)
                ? const Duration(milliseconds: 50)
                : d,
            c,
          ),
        ),
      );
    },
  );

  test('archive reads local cloud index while startup inventory is stalled', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final first = CloudService(
      storage,
      _FakeSync(_id(1))..connected = false,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final folder = await first.createFolder('local backup');
    await first.close();
    final sync = _FakeSync(_id(1));
    final gate = sync.recordsGate = Completer<void>();
    final entered = sync.recordsEntered = Completer<void>();
    final second = CloudService(
      storage, sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(second.close);
    final starting = second.start();
    try {
      await entered.future.timeout(const Duration(seconds: 1));
      final local = await second.archivableCloudEvents().timeout(const Duration(seconds: 1));
      expect(local.map((row) => row.key), [folder.id]);
      final detached = await CloudService.readLocalArchiveEvents(storage);
      expect(detached.map((row) => row.toBody()), local.map((row) => row.toBody()));
      expect(gate.isCompleted, isFalse);
    } finally {
      gate.complete();
      await starting;
    }
  });

  test('cloud index read does not hold the local mutation lane', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final received = StreamController<String>.broadcast();
    final sync = _FakeSync(_id(1));
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(received.close);
    addTearDown(service.close);
    await service.start();
    final gate = sync.recordsGate = Completer<void>();
    final entered = sync.recordsEntered = Completer<void>();
    sync.controller.add(null);
    await entered.future.timeout(const Duration(seconds: 2));
    final creating = service.createFolder('independent');
    try {
      expect(
        (await creating.timeout(const Duration(seconds: 1))).name,
        'independent',
      );
      expect(service.listFolders(), hasLength(1));
    } finally {
      sync.recordsGate = null;
      gate.complete();
      expect((await creating).name, 'independent');
    }
  });
  test('export probe returns when the owning cloud service closes', () async {
    final storage = _ExportProbeStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    final received = StreamController<String>.broadcast();
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(received.close);
    addTearDown(service.close);
    final bytes = _bytes(24);
    final item = await service.importContent(
      name: 'file.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    expect(await service.ensureLocal(item), true);
    final gate = Completer<void>(), entered = Completer<void>();
    storage.beforeLoad = (id) async {
      if (id != 'mf:${item.contentId}') return;
      if (!entered.isCompleted) entered.complete();
      await gate.future;
    };
    final exporting = service.prepareFileExport(item);
    await entered.future.timeout(const Duration(seconds: 2));
    try {
      await service.close().timeout(const Duration(milliseconds: 100));
      expect(
        await exporting.timeout(const Duration(milliseconds: 100)),
        isNull,
      );
    } finally {
      gate.complete();
      expect(await exporting, isNull);
    }
  });

  test(
    'duplicate progress cannot extend a cloud holder idle deadline',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final received = StreamController<String>.broadcast();
      final progress =
          StreamController<
            ({String contentId, int done, int total})
          >.broadcast();
      final failed = StreamController<String>.broadcast();
      final self = _id(1), remote = _id(2);
      final sync = _FakeSync(self)..memberList = [self, remote];
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        contentProgress: progress.stream,
        contentFailed: failed.stream,
        integrityChecks: false,
      );
      addTearDown(storage.close);
      addTearDown(received.close);
      addTearDown(progress.close);
      addTearDown(failed.close);
      addTearDown(service.close);
      final item = CloudItem(
        id: 'audit',
        kind: CloudItemKind.file,
        name: 'x.bin',
        contentId: 'a' * 64,
        size: 24,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      final started = Completer<void>();
      sync.onFetch = (_) async {
        started.complete();
        return true;
      };
      await runZoned(
        () async {
          await service.start();
          final reading = service.ensureLocal(item);
          await started.future.timeout(const Duration(seconds: 2));
          final pulse = Timer.periodic(
            const Duration(milliseconds: 10),
            (_) =>
                progress.add((contentId: item.contentId!, done: 1, total: 24)),
          );
          try {
            expect(
              await reading.timeout(const Duration(milliseconds: 250)),
              false,
            );
            expect(await storage.hasFile(item.contentId!), false);
            expect(sync.fetches, hasLength(1));
          } finally {
            pulse.cancel();
            failed.add(item.contentId!);
            expect(await reading, false);
          }
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 30)
                ? const Duration(milliseconds: 45)
                : d,
            c,
          ),
        ),
      );
    },
  );

  test('failed first holder falls back to healthy backup', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final received = StreamController<String>.broadcast();
    final bytes = _bytes(24);
    final manifest = ContentManifest.fromBytes('backup.bin', bytes);
    final item = CloudItem(
      id: 'audit',
      kind: CloudItemKind.file,
      name: manifest.name,
      contentId: manifest.contentId,
      size: bytes.length,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final self = _id(1), first = _id(2), second = _id(3);
    final sync = _FakeSync(self)..memberList = [self, first, second];
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(received.close);
    addTearDown(service.close);
    sync.onFetch = (_) async {
      if (sync.fetches.last.$2 == first) throw StateError('unavailable');
      await storage.storeFile(manifest.contentId, bytes);
      received.add(manifest.contentId);
      return true;
    };
    expect(await service.ensureLocal(item), true);
    expect(sync.fetches, [
      (manifest.contentId, first),
      (manifest.contentId, second),
    ]);
    expect(await storage.loadFile(manifest.contentId), bytes);
  });
  test('stalled holder inventory times out for all joined callers', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final received = StreamController<String>.broadcast();
    final self = _id(1), remote = _id(2);
    final sync = _FakeSync(self)..memberList = [self, remote];
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(received.close);
    addTearDown(service.close);
    await service.start();
    final item = CloudItem(
      id: 'audit',
      kind: CloudItemKind.file,
      name: 'x.bin',
      contentId: 'a' * 64,
      size: 24,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final gate = sync.memberGate = Completer<List<NodeId>>();
    try {
      await runZoned(
        () async {
          final first = service.ensureLocal(item);
          final second = service.ensureLocal(item);
          await Future.wait([
            expectLater(first, throwsA(isA<TimeoutException>())),
            expectLater(second, throwsA(isA<TimeoutException>())),
          ]);
          expect(sync.fetches, isEmpty);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, callback) {
            return parent.createTimer(
              zone,
              delay == const Duration(seconds: 20)
                  ? const Duration(milliseconds: 50)
                  : delay,
              callback,
            );
          },
        ),
      );
    } finally {
      gate.complete([self, remote]);
      sync.memberGate = null;
    }
    sync.onFetch = (_) async => false;
    expect(await service.ensureLocal(item), false);
  });
  test('preview duplicates share the actual transfer outcome', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final received = StreamController<String>.broadcast();
    final self = _id(1), remote = _id(2);
    final sync = _FakeSync(self)..memberList = [self, remote];
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(storage.close);
    addTearDown(received.close);
    addTearDown(service.close);
    await service.start();
    final item = CloudItem(
      id: 'audit',
      kind: CloudItemKind.file,
      name: 'x.jpg',
      contentId: 'a' * 64,
      thumbContentId: 'b' * 64,
      size: 24,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final started = Completer<void>(), gate = Completer<bool>();
    sync.onFetch = (_) {
      started.complete();
      return gate.future;
    };
    final first = service.ensureThumbnail(item);
    await started.future;
    try {
      final second = service.ensureThumbnail(item);
      await expectLater(
        second.timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      expect(await storage.hasFile(item.thumbContentId!), false);
      gate.complete(false);
      expect(await second, false);
    } finally {
      if (!gate.isCompleted) gate.complete(false);
      expect(await first, false);
    }
  });


  /// report27 X08 — the cloud tree travels in an archive.
  ///
  /// It is not a snapshot and cannot be: the cloud state IS a fold over LWW
  /// rows, so what an archive carries is the rows. What this pins is that the
  /// rows a device hands out are enough to rebuild the tree on a device that
  /// holds nothing — items, their folders, and the note history behind the
  /// winner.
  test('report27 X08: the cloud tree leaves as rows and is rebuilt from them', () async {
    var clock = 1000;
    final aStorage = FakeHvContainer().storage();
    await aStorage.open(password: 'pw', createIfMissing: true);
    var ids = 0;
    final a = CloudService(
      aStorage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'archived-${ids++}',
      integrityChecks: false,
    );
    await a.start();
    final folder = await a.createFolder('Kept');
    final note = await a.saveTextNote(
      title: 'Carried',
      body: 'v1',
      folderId: folder.id,
    );
    await a.saveTextNote(
      itemId: note.id,
      expectedRevision: note.revision,
      expectedContentId: note.contentId,
      title: 'Carried',
      body: 'v2',
    );

    final rows = await a.archivableCloudEvents();
    expect(rows, isNotEmpty, reason: 'premise: there is a tree to carry');

    // A device holding nothing.
    final bStorage = FakeHvContainer().storage();
    await bStorage.open(password: 'pw', createIfMissing: true);
    final b = CloudService(
      bStorage,
      _FakeSync(_id(2)),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'other',
      integrityChecks: false,
    );
    await b.start();
    expect(await b.listItems(), isEmpty, reason: 'premise: B holds nothing');

    final adopted = await b.adoptArchivedCloudEvents(rows);
    expect(adopted, greaterThan(0), reason: 'nothing was taken');

    final items = await b.listItems();
    expect(
      items.map((i) => i.name),
      contains('Carried'),
      reason:
          'the note did not arrive: the archive carried the blobs and not the '
          'tree, which is the shape of the defect this closes',
    );
    expect(
      items.single.folderId,
      folder.id,
      reason: 'the item arrived loose — its folder did not travel with it',
    );
    expect(
      b.listFolders().map((f) => f.name),
      contains('Kept'),
      reason: 'the folder itself did not travel',
    );

    // Idempotent, like every other row in an archive: importing twice is one
    // import. Anything else makes "try again" unsafe advice after a failure.
    expect(await b.adoptArchivedCloudEvents(rows), 0);
    expect((await b.listItems()).length, items.length);

      await a.close();
      await b.close();
    },
  );

  test(
    'an archived cloud index becomes visible only after publication',
    () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      CloudService open() => CloudService(
        storage,
        _FakeSync(_id(1))..connected = false,
        contentReceived: const Stream.empty(),
        newId: () => 'local',
        integrityChecks: false,
      );

      final service = open();
      addTearDown(service.close);
      final local = await service.createFolder('Local');
      final committedSlot = await storage.getSetting('cloud.index.v1.active');
      const folder = CloudFolder(
        id: 'archived-folder',
        name: 'Archived folder',
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      final note = CloudItem(
        id: 'archived-note',
        kind: CloudItemKind.note,
        name: 'Archived note',
        contentId: ContentManifest.fromBytes('note.md', _bytes(3)).contentId,
        size: 3,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
        folderId: folder.id,
      );
      final rows = [folder.toEvent(), note.toEvent()];
      const noSpace = FileSystemException(
        'write failed',
        '/storage/cloud-index',
        OSError('No space left on device', 28),
      );
      final publishing = Completer<void>();
      final refuse = Completer<void>();
      storage.beforePublish = () async {
        publishing.complete();
        await refuse.future;
        throw noSpace;
      };
      final refused = expectLater(
        service.adoptArchivedCloudEvents(rows),
        throwsA(same(noSpace)),
      );
      await publishing.future;
      final List<String> foldersWhileSaving;
      final List<CloudItem> itemsWhileSaving;
      try {
        foldersWhileSaving = service
            .listFolders()
            .map((row) => row.id)
            .toList();
        itemsWhileSaving = await service.listItems();
      } finally {
        refuse.complete();
        await refused;
      }

      expect(await storage.getSetting('cloud.index.v1.active'), committedSlot);
      expect(foldersWhileSaving, [local.id]);
      expect(itemsWhileSaving, isEmpty);
      expect(service.listFolders().map((row) => row.id), [local.id]);
      expect(await service.listItems(), isEmpty);
      expect((await service.archivableCloudEvents()).map((row) => row.key), [
        local.id,
      ]);

      expect(await service.adoptArchivedCloudEvents(rows), 2);
      expect(await service.adoptArchivedCloudEvents(rows), 0);
      await service.close();

      final restarted = open();
      addTearDown(restarted.close);
      expect(await restarted.adoptArchivedCloudEvents(rows), 0);
      expect((await restarted.listItems()).single.contentId, note.contentId);
      expect(restarted.listFolders().map((row) => row.id), [
        folder.id,
        local.id,
      ]);
    },
  );

  test('a closed service refuses changes instead of writing them', () async {
    // report21 X21-H2. `close()` is what an identity switch does to the
    // service it leaves. A screen that captured the OLD one keeps working —
    // a file picker still open, a note editor, an export sheet — and calls
    // back into it after the switch. Every one of those writes landed in the
    // store of the identity the user had already left, while the interface of
    // the identity they were now looking at reported success.
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final received = StreamController<String>.broadcast();
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      newId: () => 'note-1',
      integrityChecks: false,
    );

    // Vacuity: while the identity is active the write goes through, or every
    // assertion below passes on a service that refuses everything.
    final live = await service.saveTextNote(title: 'While active', body: 'x');
    expect(live.revision, 1);
    final before = (await storage.sharedContentReferenceSnapshot())
        .referencedContentIds
        .length;

    await service.close();
    expect(service.isClosed, isTrue);

    await expectLater(
      service.saveTextNote(title: 'After the switch', body: 'y'),
      throwsA(isA<CloudServiceClosed>()),
      reason: 'a note was written into the store of an identity the user had '
          'already left',
    );
    await expectLater(
      service.importContent(
        name: 'picked.bin',
        size: 4,
        readRange: (offset, length) async => Uint8List(length),
      ),
      throwsA(isA<CloudServiceClosed>()),
      reason: 'a picked file was imported into the store of an identity the '
          'user had already left',
    );

    // READS are refused too. An export is in a native save dialog when the
    // switch happens, writes nothing here, and would otherwise go on to fetch
    // the departed identity's bytes and copy them, in clear, to a path chosen
    // while looking at the other one.
    expect(
      await service.ensureLocal(live),
      isFalse,
      reason: 'a departed identity still fetched its content',
    );
    expect(
      await service.readContentRange(live, 0, 1),
      isNull,
      reason: 'a departed identity still handed out its plaintext',
    );

    // And nothing reached the store.
    expect(
      (await storage.sharedContentReferenceSnapshot())
          .referencedContentIds
          .length,
      before,
      reason: 'the refusal still wrote content',
    );

    await received.close();
    await storage.close();
  });

  test('text note edit retires old body into global GC quarantine', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final received = StreamController<String>.broadcast();
    var clock = 1000;
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'note-1',
      integrityChecks: false,
    );

    final created = await service.saveTextNote(
      title: 'Private note',
      body: 'first body',
    );
    final firstCid = created.contentId!;
    expect(created.kind, CloudItemKind.note);
    expect(created.revision, 1);
    expect(await service.loadTextNote(created), 'first body');

    final edited = await service.saveTextNote(
      itemId: created.id,
      expectedRevision: created.revision,
      expectedContentId: created.contentId,
      title: 'Renamed note',
      body: 'second body',
    );
    expect(edited.revision, 2);
    expect(edited.createdAtMs, created.createdAtMs);
    expect(await service.loadTextNote(edited), 'second body');
    expect(await storage.hasFile(firstCid), isTrue);
    expect(await storage.hasFile('mf:$firstCid'), isTrue);
    final reachability = await storage.sharedContentReferenceSnapshot();
    expect(reachability.complete, isTrue);
    expect(reachability.referencedContentIds, isNot(contains(firstCid)));
    expect(
      sync.rows
          .where((row) => row.event.kind == DeviceSyncKind.cloudEntry)
          .map((row) => CloudItem.fromEvent(row.event)?.revision),
      containsAllInOrder([1, 2]),
    );

    await service.close();
    await received.close();
    await storage.close();
  });

  test(
    'stale note editor gets an explicit conflict without overwrite',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        newId: () => 'note-conflict',
        integrityChecks: false,
      );
      final original = await service.saveTextNote(title: 'Note', body: 'v1');
      final current = await service.saveTextNote(
        itemId: original.id,
        expectedRevision: original.revision,
        expectedContentId: original.contentId,
        title: 'Note',
        body: 'v2 remote',
      );

      await expectLater(
        service.saveTextNote(
          itemId: original.id,
          expectedRevision: original.revision,
          expectedContentId: original.contentId,
          title: 'Note',
          body: 'stale local',
        ),
        throwsA(
          isA<CloudEditConflict>().having(
            (error) => error.current.revision,
            'current revision',
            current.revision,
          ),
        ),
      );
      expect(await service.loadTextNote(current), 'v2 remote');

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test(
    'remote note revision quarantines superseded local ciphertext',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      var clock = 3000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'remote-note',
        integrityChecks: false,
      );
      final original = await service.saveTextNote(title: 'Note', body: 'local');
      final oldCid = original.contentId!;
      final remoteBytes = Uint8List.fromList(utf8.encode('remote'));
      final remoteManifest = ContentManifest.fromBytes('Note', remoteBytes);
      final remote = CloudItem(
        id: original.id,
        kind: CloudItemKind.note,
        name: 'Note',
        contentId: remoteManifest.contentId,
        size: remoteBytes.length,
        mime: 'text/plain; charset=utf-8',
        createdAtMs: original.createdAtMs,
        modifiedAtMs: original.modifiedAtMs + 100,
        revision: original.revision + 1,
        deleted: false,
      );
      sync.rows.add((event: remote.toEvent(), author: _id(2)));
      sync.controller.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect((await service.listItems()).single.contentId, remote.contentId);
      expect(await storage.hasFile(oldCid), isTrue);
      expect(await storage.hasFile('mf:$oldCid'), isTrue);
      expect(
        (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
        isNot(contains(oldCid)),
      );
      final claims = foldCloudReplicaClaims(sync.rows);
      final localClaims = claims.values
          .where(
            (claim) =>
                claim.itemId == original.id &&
                claim.deviceId == sync.selfId &&
                claim.contentId == oldCid,
          )
          .toList();
      expect(localClaims, hasLength(1));
      final localClaim = localClaims.single;
      expect(localClaim.contentId, oldCid);
      expect(localClaim.present, isFalse);

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test(
    'concurrent note heads survive reconcile/restart and merge explicitly',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      var clock = 4000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'branch-note',
        integrityChecks: false,
      );
      final root = await service.saveTextNote(title: 'Note', body: 'root');
      final left = await service.saveTextNote(
        itemId: root.id,
        expectedRevision: root.revision,
        expectedContentId: root.contentId,
        title: 'Note',
        body: 'left branch',
      );
      final rightBytes = Uint8List.fromList(utf8.encode('right branch'));
      final rightManifest = ContentManifest.fromBytes('Note', rightBytes);
      await storage.storeFile(
        rightManifest.contentId,
        rightBytes,
        name: 'Note',
      );
      await storage.storeFile(
        'mf:${rightManifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(rightManifest.toJson()))),
      );
      final right = CloudItem(
        id: root.id,
        kind: CloudItemKind.note,
        name: 'Note',
        contentId: rightManifest.contentId,
        size: rightBytes.length,
        mime: 'text/plain; charset=utf-8',
        createdAtMs: root.createdAtMs,
        modifiedAtMs: left.modifiedAtMs + 100,
        revision: 2,
        deleted: false,
        parentContentIds: [root.contentId!],
      );
      sync.rows.add((event: right.toEvent(), author: _id(2)));
      sync.controller.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 400));

      final current = (await service.listItems()).single;
      expect(current.contentId, right.contentId);
      expect(service.noteHeads(current).map((item) => item.contentId), {
        left.contentId,
        right.contentId,
      });
      expect(await storage.hasFile(left.contentId!), isTrue);
      expect(await storage.hasFile(right.contentId!), isTrue);
      await expectLater(
        service.saveTextNote(
          itemId: left.id,
          expectedRevision: left.revision,
          expectedContentId: left.contentId,
          title: 'Note',
          body: 'must not bypass the equal-revision conflict',
        ),
        throwsA(
          isA<CloudEditConflict>().having(
            (error) => error.current.contentId,
            'current cid',
            right.contentId,
          ),
        ),
      );

      await service.close();
      await received.close();
      final sync2 = _FakeSync(_id(1), seed: sync.rows);
      final received2 = StreamController<String>.broadcast();
      final restarted = CloudService(
        storage,
        sync2,
        contentReceived: received2.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        integrityChecks: false,
      );
      final reloaded = (await restarted.listItems()).single;
      final heads = restarted.noteHeads(reloaded);
      expect(heads.map((item) => item.contentId), {
        left.contentId,
        right.contentId,
      });

      final merged = await restarted.saveTextNote(
        itemId: reloaded.id,
        expectedRevision: reloaded.revision,
        expectedContentId: reloaded.contentId,
        mergeParentContentIds: heads.map((item) => item.contentId!),
        title: 'Note',
        body: 'merged body',
      );
      expect(merged.revision, 3);
      expect(restarted.noteHeads(merged).single.contentId, merged.contentId);
      expect(await restarted.loadTextNote(merged), 'merged body');
      expect(await storage.hasFile(left.contentId!), isTrue);
      expect(await storage.hasFile(right.contentId!), isTrue);
      final reachability = await storage.sharedContentReferenceSnapshot();
      expect(
        reachability.referencedContentIds,
        isNot(contains(left.contentId)),
      );
      expect(
        reachability.referencedContentIds,
        isNot(contains(right.contentId)),
      );

      await restarted.close();
      await received2.close();
      await storage.close();
    },
  );

  test('text note bounds are enforced before storage mutation', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final received = StreamController<String>.broadcast();
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      newId: () => 'note-large',
      integrityChecks: false,
    );

    await expectLater(
      service.saveTextNote(
        title: 'Too large',
        body: List.filled(CloudService.maxTextNoteBytes + 1, 'x').join(),
      ),
      throwsArgumentError,
    );
    expect(await service.listItems(), isEmpty);

    await service.close();
    await received.close();
    await storage.close();
  });

  test('note save stays local-first when device sync never returns', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1))..postGate = Completer<bool>();
    final received = StreamController<String>.broadcast();
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      newId: () => 'offline-note',
      integrityChecks: false,
    );

    final note = await service
        .saveTextNote(title: 'Offline', body: 'durable first')
        .timeout(const Duration(seconds: 1));
    expect((await service.listItems()).single.id, note.id);
    expect(await service.loadTextNote(note), 'durable first');
    expect(await storage.hasFile(note.contentId!), isTrue);

    await service.close();
    await received.close();
    await storage.close();
  });

  test(
    'adopts verified capability bytes only after index publication',
    () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      final bytes = _bytes(4096);
      final manifest = ContentManifest.fromBytes('public.bin', bytes);
      await storage.storeFile(manifest.contentId, bytes, name: manifest.name);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        newId: () => 'public-item',
      );
      final capability = CloudCapability(
        shareId: Uint8List(32),
        key: Uint8List(32),
        servicePublicKey: Uint8List(32),
        appId: Uint8List(32),
        endpointId: 37,
        expiresAtMs: DateTime(2035).millisecondsSinceEpoch,
        manifest: manifest,
        revision: 4,
        mime: 'application/octet-stream',
      );
      await service.start();
      final refusal = StateError('cloud index write refused');
      storage.beforePublish = () async => throw refusal;
      await expectLater(
        service.adoptCapability(capability),
        throwsA(same(refusal)),
      );
      expect(await service.listItems(), isEmpty);

      var claimAttempts = 0;
      storage.beforeClaimPublish = () async {
        claimAttempts++;
        throw StateError('cloud claim write refused');
      };
      final item = await service.adoptCapability(capability);
      expect(claimAttempts, 1);
      expect(await service.adoptCapability(capability), same(item));
      expect(item.id, 'public-item');
      expect(item.contentId, manifest.contentId);
      expect(item.revision, 4);
      expect(await storage.loadFile(manifest.contentId), bytes);
      expect(
        sync.rows.where((row) => row.event.kind == DeviceSyncKind.cloudEntry),
        isNotEmpty,
      );
      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test(
    'RAM-bounded import persists blob, manifest, index and replica claim',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      var now = 100;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(now++),
        newId: () => 'cloud_item_1',
      );
      // Above the 3.8 MB whole-blob ceiling: exercises the truly streamed
      // large-object path rather than the small-file index-saving fast path.
      final bytes = _bytes(4000000);
      var largestRead = 0;
      final item = await service.importContent(
        name: 'archive.bin',
        size: bytes.length,
        readRange: (offset, length) async {
          if (length > largestRead) largestRead = length;
          return Uint8List.sublistView(bytes, offset, offset + length);
        },
        mime: 'application/octet-stream',
      );

      expect(item.id, 'cloud_item_1');
      expect(await storage.hasFile(item.contentId!), isTrue);
      expect(
        largestRead,
        lessThanOrEqualTo(ContentManifest.adaptivePieceSize(bytes.length)),
      );
      expect(await service.verifyItem(item), isTrue);
      expect(service.replicaCount(item), 1);
      expect(
        sync.rows.where((row) => row.event.kind == DeviceSyncKind.cloudEntry),
        isNotEmpty,
      );
      expect(
        sync.rows.where((row) => row.event.kind == DeviceSyncKind.cloudReplica),
        isNotEmpty,
      );

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test(
    'solo index survives restart and backfills once device sync exists',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final offline = _FakeSync(_id(1))..connected = false;
      final received = StreamController<String>.broadcast();
      final first = CloudService(
        storage,
        offline,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'solo',
      );
      final bytes = _bytes(1000);
      await first.importContent(
        name: 'solo.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      expect(
        (await storage.settingsKeys()).where(
          (key) => key.startsWith('filepiece:'),
        ),
        isEmpty,
        reason: 'small cloud files must not consume one index key per piece',
      );
      expect(offline.rows, isEmpty);
      await first.close();
      await storage.close();

      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final linked = _FakeSync(_id(1));
      final second = CloudService(
        reopened,
        linked,
        contentReceived: const Stream.empty(),
      );
      await second.start();
      expect((await second.listItems()).single.id, 'solo');
      expect(
        linked.rows.any((row) => row.event.kind == DeviceSyncKind.cloudEntry),
        isTrue,
      );
      expect(
        linked.rows.any((row) => row.event.kind == DeviceSyncKind.cloudReplica),
        isTrue,
      );
      await second.close();
      await reopened.close();
      await received.close();
    },
  );

  test(
    'materialized index exceeds one setting record and survives restart',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final author = _id(2);
      final seed = <DeviceSyncRecord>[
        for (var index = 1; index <= 80; index++)
          (
            event: CloudItem(
              id: 'bulk_$index',
              kind: CloudItemKind.file,
              name: 'bulk-$index.bin',
              contentId: index.toRadixString(16).padLeft(64, '0'),
              size: index,
              createdAtMs: index,
              modifiedAtMs: index,
              revision: 1,
              deleted: false,
            ).toEvent(),
            author: author,
          ),
      ];
      final first = CloudService(
        storage,
        _FakeSync(_id(1), seed: seed)..connected = false,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );

      expect((await first.listItems()).length, 80);
      final active = await storage.getSetting('cloud.index.v1.active');
      expect(active, anyOf('a', 'b'));
      final encoded = await storage.loadFile('cloud.index.v1.$active.p0');
      expect(encoded, isNotNull);
      expect(encoded!.length, greaterThan(4096));
      await first.close();
      final missingSlot = active == 'a' ? 'b' : 'a';
      expect(await storage.hasFile('cloud.index.v1.$missingSlot.p0'), isFalse);
      await storage.putSetting('cloud.index.v1.active', missingSlot);
      await storage.close();

      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final second = CloudService(
        reopened,
        _FakeSync(_id(1))..connected = false,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      expect((await second.listItems()).length, 80);
      expect(
        await reopened.hasFile('cloud.index.v1.$missingSlot.p0'),
        isTrue,
        reason:
            'save repairs into the missing slot without overwriting the '
            'only readable fallback first',
      );
      await second.close();
      await reopened.putSetting('cloud.index.v1.active', 'corrupt');
      await reopened.close();

      final pointerless = container.storage();
      await pointerless.open(password: 'pw');
      final third = CloudService(
        pointerless,
        _FakeSync(_id(1))..connected = false,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      expect((await third.listItems()).length, 80);
      await third.close();
      await pointerless.close();
    },
  );

  for (final damage in ['missing pages', 'unknown kind', 'future version']) {
    test('an unreadable published index survives startup ($damage)', () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      CloudService open() => CloudService(
        storage,
        _FakeSync(_id(1))..connected = false,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      final first = open();
      addTearDown(first.close);
      final original = await first.createFolder('Known folder');
      await first.close();
      final active = (await storage.getSetting('cloud.index.v1.active'))!;
      final other = active == 'a' ? 'b' : 'a';
      final page = 'cloud.index.v1.$active.p0';
      final saved = (await storage.loadFile(page))!;
      expect(await storage.hasFile('cloud.index.v1.$other.p0'), isTrue);

      Uint8List? corrupt;
      if (damage == 'missing pages') {
        await storage.deleteStoredFile(page);
        await storage.deleteStoredFile('cloud.index.v1.$other.p0');
      } else {
        final unknown = jsonDecode(original.toEvent().toBody()) as Map;
        if (damage == 'unknown kind') {
          unknown['k'] = 'futureCloudRow';
        } else {
          unknown['v'] = 2;
        }
        final rows = (jsonDecode(utf8.decode(saved)) as List).toList()
          ..add(jsonEncode(unknown));
        corrupt = Uint8List.fromList(utf8.encode(jsonEncode(rows)));
        await storage.storeFile(page, corrupt);
      }

      final cloud = open();
      addTearDown(cloud.close);
      await expectLater(
        cloud.start(),
        throwsA(isA<MaterializedViewUnreadable>()),
      );
      await expectLater(
        cloud.archivableCloudEvents(),
        throwsA(isA<MaterializedViewUnreadable>()),
      );
      expect(await storage.getSetting('cloud.index.v1.active'), active);
      expect(await storage.loadFile(page), corrupt);
      expect(
        (await storage.sharedContentReferenceSnapshot()).complete,
        isFalse,
      );

      await storage.storeFile(page, saved);
      await cloud.start();
      expect(cloud.listFolders().single.id, original.id);
    });
  }

  test('transport failure does not undo a durable local import', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1))..throwPosts = true;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(100),
      newId: () => 'offline_throw',
    );
    final bytes = _bytes(64);

    final item = await service.importContent(
      name: 'offline.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );

    expect((await service.listItems()).single.id, item.id);
    expect(await storage.hasFile(item.contentId!), isTrue);
    await service.close();
    await storage.close();
  });

  test('a superseded replica claim is retired instead of being re-published '
      'by the reconcile backfill', () async {
    // The cid is part of the claim key, so every revision mints a NEW key and
    // the old claim wins its own key forever: measured on the stand as 2748
    // device-log rows for nine cloud objects. Compaction can drop the row from
    // the signed log, but the backfill below re-posts anything still held in
    // the materialized claim set — so pruning one without the other achieves
    // nothing, which is what this test pins.
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    var clock = 5000;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'claim-gc',
      integrityChecks: false,
    );
    await service.start();
    final v1 = await service.saveTextNote(title: 'Note', body: 'v1');
    final v2 = await service.saveTextNote(
      itemId: v1.id,
      expectedRevision: v1.revision,
      expectedContentId: v1.contentId,
      title: 'Note',
      body: 'v2',
    );
    Set<String> claimedCids() => {
      for (final row in sync.rows)
        if (row.event.kind == DeviceSyncKind.cloudReplica)
          row.event.key.split('|').last,
    };
    expect(claimedCids(), containsAll([v1.contentId, v2.contentId]));

    // What compaction does to the signed log; the reconcile that follows is
    // where the claim would come back.
    sync.rows.removeWhere(
      (row) =>
          row.event.kind == DeviceSyncKind.cloudReplica &&
          row.event.key.endsWith('|${v1.contentId}'),
    );
    sync.controller.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(
      claimedCids(),
      isNot(contains(v1.contentId)),
      reason: 'no revision references it and the bytes are already dropped',
    );
    expect(
      claimedCids(),
      contains(v2.contentId),
      reason: 'the live head must still resolve to its holder',
    );

    await service.close();
    await storage.close();
  });

  group('replaceContent', () {
    test(
      'keeps the row and advances it, instead of minting a new item',
      () async {
        // A folder mirror re-uploads on every edit. A fresh item each time would
        // break the replica claims that say who holds the file, the version
        // history, and any share link already handed out.
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        // A DISTINCT id per call. With a constant one a minted item is
        // indistinguishable from the kept row, and the test proves nothing —
        // verified by breaking it.
        var minted = 0;
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: const Stream.empty(),
          now: () => DateTime.fromMillisecondsSinceEpoch(100),
          newId: () => 'item-${minted++}',
          integrityChecks: false,
        );
        final first = _bytes(64);
        final item = await service.importContent(
          name: 'doc.bin',
          size: first.length,
          readRange: _reader(first),
        );

        final second = _bytes(128);
        final updated = await service.replaceContent(
          itemId: item.id,
          size: second.length,
          readRange: _reader(second),
        );

        expect(updated.id, item.id);
        expect(
          updated.createdAtMs,
          item.createdAtMs,
          reason: 'the row survives',
        );
        expect(updated.revision, item.revision + 1);
        expect(updated.size, second.length);
        expect(updated.contentId, isNot(item.contentId));
        expect((await service.listItems()).single.id, item.id);
        expect(
          await storage.hasFile(updated.contentId!),
          isTrue,
          reason: 'the new bytes must be readable, not just referenced',
        );

        await service.close();
        await storage.close();
      },
    );

    test('refuses a note — its branches belong to saveTextNote', () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'note-guard',
        integrityChecks: false,
      );
      final note = await service.saveTextNote(title: 'N', body: 'b');

      await expectLater(
        service.replaceContent(
          itemId: note.id,
          size: 1,
          readRange: _reader(_bytes(1)),
        ),
        throwsA(isA<StateError>()),
      );

      await service.close();
      await storage.close();
    });

    test(
      'an unknown or deleted item is refused, not silently created',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: const Stream.empty(),
          now: () => DateTime.fromMillisecondsSinceEpoch(100),
          newId: () => 'gone',
          integrityChecks: false,
        );
        final item = await service.importContent(
          name: 'x.bin',
          size: 8,
          readRange: _reader(_bytes(8)),
        );
        await service.deleteItem(item.id);

        await expectLater(
          service.replaceContent(
            itemId: item.id,
            size: 1,
            readRange: _reader(_bytes(1)),
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          service.replaceContent(
            itemId: 'never-existed',
            size: 1,
            readRange: _reader(_bytes(1)),
          ),
          throwsA(isA<StateError>()),
        );

        await service.close();
        await storage.close();
      },
    );
  });

  test(
    'an UNRECOGNISED cloud index row stops collection — fail-closed',
    () async {
      // Found by break-checking: turning the unknown-kind refusal into a skip
      // failed nothing in the suite. The refusal is the reason this reader is
      // safe at all — a row it cannot parse may carry a content id, and
      // collecting without it deletes live content. The complementary case
      // (folders, which carry none) has its own test below, and the two must
      // not be confused: one is skipped ON PURPOSE, the other stops the pass.
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'gc-unknown',
        integrityChecks: false,
      );
      final bytes = _bytes(64);
      await service.importContent(
        name: 'kept.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      expect(
        (await storage.sharedContentReferenceSnapshot()).complete,
        isTrue,
        reason: 'the fixture must be collectable BEFORE the unknown row',
      );

      // A row from a future build: valid envelope, kind this reader never saw.
      // The index is double-buffered: the setting names the live slot ('a'/'b'),
      // the rows live in cloud.index.v1.<slot>.
      final slot = await storage.getSetting('cloud.index.v1.active');
      expect(
        slot,
        anyOf('a', 'b'),
        reason: 'the materialised index must exist',
      );
      // One page: these fixtures hold a handful of rows.
      final active = 'cloud.index.v1.$slot.p0';
      final raw = await storage.loadFile(active);
      final rows = (jsonDecode(utf8.decode(raw!)) as List).toList()
        ..add(
          jsonEncode({'v': 1, 'k': 'cloudSomethingNew', 'key': 'x', 'p': {}}),
        );
      await storage.storeFile(
        active,
        Uint8List.fromList(utf8.encode(jsonEncode(rows))),
      );

      expect(
        (await storage.sharedContentReferenceSnapshot()).complete,
        isFalse,
        reason: 'a row we cannot read may reference content we would delete',
      );

      await service.close();
      await storage.close();
    },
  );

  test(
    'an unreadable cloud index stops the blob sweep, not just the reader',
    () async {
      // The reader refusing to enumerate roots is only half the protection: the
      // SWEEP has to honour that refusal. If it collects anyway, it deletes
      // blobs whose only reference sits in the row it could not parse — silent
      // user data loss, and the reader's fail-closed answer bought nothing.
      Future<HiddenVolumeStorage> fixture({required bool breakIndex}) async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final peer = _id(9);
        await storage.upsertContact(
          Contact(nodeId: peer, name: 'Peer', status: ContactStatus.accepted),
        );
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: const Stream.empty(),
          now: () => DateTime.fromMillisecondsSinceEpoch(100),
          newId: () => 'sweep-fixture',
          integrityChecks: false,
        );
        // Something in the cloud index, so there IS an index to make unreadable.
        await service.importContent(
          name: 'indexed.bin',
          size: 64,
          readRange: _reader(_bytes(64)),
        );
        // A LEGACY attachment id: hash-cids are always deferred to the global
        // collector, so only a legacy id can show the sweep acting at all.
        await storage.storeFile('legacy-att-1', _bytes(32), name: 'att.bin');
        await storage.appendMessage(
          Message(
            id: 'att-post',
            conversationId: peer.hex,
            direction: MessageDirection.outgoing,
            body: '📎 att.bin',
            timestamp: DateTime.fromMillisecondsSinceEpoch(101),
            fileId: 'legacy-att-1',
            fileName: 'att.bin',
          ),
        );
        if (breakIndex) {
          final slot = await storage.getSetting('cloud.index.v1.active');
          // One page: these fixtures hold a handful of rows.
          final active = 'cloud.index.v1.$slot.p0';
          final rows =
              (jsonDecode(utf8.decode((await storage.loadFile(active))!))
                      as List)
                  .toList()
                ..add(
                  jsonEncode({
                    'v': 1,
                    'k': 'cloudSomethingNew',
                    'key': 'x',
                    'p': {},
                  }),
                );
          await storage.storeFile(
            active,
            Uint8List.fromList(utf8.encode(jsonEncode(rows))),
          );
        }
        await service.close();
        return storage;
      }

      // Control first: with roots enumerable, deleting the only reference DOES
      // collect the blob. Without this the assertion below would hold for a
      // sweep that never collects anything.
      final healthy = await fixture(breakIndex: false);
      expect((await healthy.sharedContentReferenceSnapshot()).complete, isTrue);
      await healthy.deleteMessage(_id(9).hex, 'att-post');
      expect(
        await healthy.hasFile('legacy-att-1'),
        isFalse,
        reason: 'a readable index lets the sweep collect the last reference',
      );
      await healthy.close();

      final broken = await fixture(breakIndex: true);
      expect((await broken.sharedContentReferenceSnapshot()).complete, isFalse);
      await broken.deleteMessage(_id(9).hex, 'att-post');
      expect(
        await broken.hasFile('legacy-att-1'),
        isTrue,
        reason: 'a row we cannot read may be the reference that keeps it alive',
      );
      await broken.close();
    },
  );

  test(
    'the settings sweep keeps per-content rows when roots are unknown',
    () async {
      // Sibling of the blob sweep above, and the more damaging half: these rows
      // include `file:mf:<cid>`, the manifest a restart or a re-offer needs. The
      // code comment is explicit that dropping stale bookkeeping is optional and
      // dropping the last manifest is not -- but nothing checked the guard that
      // makes that true.
      Future<HiddenVolumeStorage> fixture({required bool breakIndex}) async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: const Stream.empty(),
          now: () => DateTime.fromMillisecondsSinceEpoch(100),
          newId: () => 'settings-sweep',
          integrityChecks: false,
        );
        await service.importContent(
          name: 'indexed.bin',
          size: 64,
          readRange: _reader(_bytes(64)),
        );
        // A per-content row nothing references. Deliberately NOT hash-shaped:
        // hash-cids are handed to the global collector, so a hash-shaped row
        // would survive for that reason instead and prove nothing.
        await storage.storeFile(
          'mf:legacy-cid-1',
          _bytes(16),
          name: 'stale-mf',
        );
        if (breakIndex) {
          final slot = await storage.getSetting('cloud.index.v1.active');
          // One page: these fixtures hold a handful of rows.
          final active = 'cloud.index.v1.$slot.p0';
          final rows =
              (jsonDecode(utf8.decode((await storage.loadFile(active))!))
                      as List)
                  .toList()
                ..add(
                  jsonEncode({
                    'v': 1,
                    'k': 'cloudSomethingNew',
                    'key': 'x',
                    'p': {},
                  }),
                );
          await storage.storeFile(
            active,
            Uint8List.fromList(utf8.encode(jsonEncode(rows))),
          );
        }
        await service.close();
        return storage;
      }

      // Control: with roots enumerable the stale row IS collected, so the
      // assertion below cannot hold for a sweep that never collects.
      final healthy = await fixture(breakIndex: false);
      await healthy.sweepSettingsGarbage();
      expect(
        await healthy.hasFile('mf:legacy-cid-1'),
        isFalse,
        reason: 'a readable index lets the settings sweep drop a dead row',
      );
      await healthy.close();

      final broken = await fixture(breakIndex: true);
      await broken.sweepSettingsGarbage();
      expect(
        await broken.hasFile('mf:legacy-cid-1'),
        isTrue,
        reason: 'unknown roots must retain every per-content row',
      );
      await broken.close();
    },
  );

  test('a folder in the cloud index does not disable content GC', () async {
    // The GC's index reader is fail-closed: a row it does not understand may
    // hide a content id, so it refuses to collect. Folders describe structure
    // and carry no content, but they were not recognised — measured on the
    // stand as `stored=124 referenced=53 purged=0` with `k=cloudFolder`
    // stopping the reader on every pass, i.e. GC permanently off.
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(100),
      newId: () => 'gc-folder',
    );
    final bytes = _bytes(64);
    final item = await service.importContent(
      name: 'kept.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    await service.createFolder('Structure');

    final snapshot = await storage.sharedContentReferenceSnapshot();

    expect(
      snapshot.complete,
      isTrue,
      reason: 'a folder row is structure, not an unreadable content row',
    );
    expect(snapshot.referencedContentIds, contains(item.contentId));

    await service.close();
    await storage.close();
  });

  test('content reads back in ranges, and only while the item lives', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var ids = 0;
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(100),
      newId: () => 'ranged${ids++}',
    );
    final bytes = _bytes(4096);
    final item = await service.importContent(
      name: 'ranged.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    // A second reference to the same bytes, so deleting the first leaves them
    // in the store. Otherwise "a tombstone serves nothing" would pass for the
    // wrong reason — with the bytes gone, anything refuses.

    // Saving a file walks it in windows, so a window from the middle has to
    // be the same bytes the file has there — not the head, and not padded.
    expect(
      await service.readContentRange(item, 1000, 512),
      Uint8List.sublistView(bytes, 1000, 1512),
    );
    final whole = <int>[];
    for (var offset = 0; offset < bytes.length; offset += 1024) {
      whole.addAll((await service.readContentRange(item, offset, 1024))!);
    }
    expect(whole, bytes, reason: 'the windows must join back into the file');

    await service.deleteItem(item.id);
    final tombstone = (await service.listItems(
      includeDeleted: true,
    )).firstWhere((candidate) => candidate.id == item.id);
    expect(
      await service.readContentRange(tombstone, 0, 16),
      isNull,
      reason: 'a tombstone points at nothing, so it can serve nothing',
    );

    await service.close();
    await storage.close();
  });

  test(
    'contact sharing is accepted-only and delegates the existing cid',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final peer = _id(9);
      await storage.upsertContact(
        Contact(nodeId: peer, name: 'Peer', status: ContactStatus.accepted),
      );
      await storage.upsertContact(
        Contact(nodeId: _id(1), status: ContactStatus.accepted),
      );
      await storage.upsertContact(
        Contact(nodeId: _id(8), status: ContactStatus.blocked),
      );
      (NodeId, String)? shared;
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        shareStoredContent: (target, cid) async {
          shared = (target, cid);
          return true;
        },
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'share_me',
      );
      final bytes = _bytes(64);
      final item = await service.importContent(
        name: 'share.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );

      expect((await service.acceptedContacts()).single.nodeId, peer);
      expect(await service.shareWithContact(item, peer), isTrue);
      expect(shared, (peer, item.contentId!));

      await service.close();
      await storage.close();
    },
  );

  test(
    'cloud/chat deletion defers shared payload+manifest to global GC',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final peer = _id(9);
      await storage.upsertContact(
        Contact(nodeId: peer, name: 'Peer', status: ContactStatus.accepted),
      );
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'cloud_chat_shared',
      );
      final bytes = _bytes(64);
      final item = await service.importContent(
        name: 'shared.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      await storage.appendMessage(
        Message(
          id: 'share-post',
          conversationId: peer.hex,
          direction: MessageDirection.outgoing,
          body: '📎 shared.bin',
          timestamp: DateTime.fromMillisecondsSinceEpoch(101),
          fileId: cid,
          fileName: 'shared.bin',
        ),
      );

      await service.deleteItem(item.id);

      expect(
        await storage.hasFile(cid),
        isTrue,
        reason: 'the live chat post still owns the deduplicated payload',
      );
      expect(
        await storage.hasFile('mf:$cid'),
        isTrue,
        reason: 'restart/reoffer still needs the shared durable manifest',
      );

      await storage.deleteMessage(peer.hex, 'share-post');
      expect(await storage.hasFile(cid), isTrue);
      expect(await storage.hasFile('mf:$cid'), isTrue);
      expect(
        (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
        contains(cid),
        reason: 'the trash still holds the deleted row, so undo is possible',
      );

      expect(await service.emptyTrash(), 1);
      final reachability = await storage.sharedContentReferenceSnapshot();
      expect(reachability.complete, isTrue);
      expect(
        reachability.referencedContentIds,
        isNot(contains(cid)),
        reason: 'the global collector can now quarantine the last reference',
      );

      await service.close();
      await storage.close();
    },
  );

  for (final operation in ['import', 'replace', 'note']) {
    test('a failed cloud $operation keeps bytes committed to a chat', () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final peer = _id(9);
      await storage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final previous = operation == 'replace'
          ? await service.importContent(
              name: 'shared.bin',
              size: 3,
              readRange: _reader(_bytes(3)),
            )
          : null;
      await service.start();
      const body = 'shared attachment bytes';
      final bytes = Uint8List.fromList(utf8.encode(body));
      const name = 'shared.bin';
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      final refusal = StateError('cloud index write refused');

      storage.beforePublish = () async {
        expect(await storage.loadFile(cid), orderedEquals(bytes));
        expect((await service.listItems()).map((item) => item.contentId), [
          if (previous != null) previous.contentId,
        ]);
        await storage.appendMessage(
          Message(
            id: 'durable-chat-attachment',
            conversationId: peer.hex,
            direction: MessageDirection.outgoing,
            body: name,
            timestamp: DateTime.fromMillisecondsSinceEpoch(100),
            fileId: cid,
            fileName: name,
          ),
        );
        throw refusal;
      };

      Future<CloudItem> save() => switch (operation) {
        'replace' => service.replaceContent(
          itemId: previous!.id,
          size: bytes.length,
          readRange: _reader(bytes),
        ),
        'note' => service.saveTextNote(title: name, body: body),
        _ => service.importContent(
          name: name,
          size: bytes.length,
          readRange: _reader(bytes),
        ),
      };

      await expectLater(save(), throwsA(same(refusal)));
      final index = await service.listItems();
      expect(index.map((item) => item.contentId), [
        if (previous != null) previous.contentId,
      ]);
      final coverage = await storage.sharedContentReferenceSnapshot();
      expect(coverage.referencedContentIds, contains(cid));
      expect(await storage.loadFile(cid), orderedEquals(bytes));
      expect(await storage.hasFile('mf:$cid'), isTrue);

      final retried = await save();
      expect(retried.contentId, cid);
      expect((await service.listItems()).single.contentId, cid);
      expect(await storage.loadFile(cid), orderedEquals(bytes));
    });
  }

  for (final note in [false, true]) {
    test(
      'a committed cloud update survives a claim write refusal (note: $note)',
      () async {
        final storage = _CloudIndexWriteGate();
        await storage.open(password: 'pw', createIfMissing: true);
        addTearDown(storage.close);
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: const Stream.empty(),
          integrityChecks: false,
        );
        addTearDown(service.close);
        final old = note
            ? await service.saveTextNote(title: 'Update', body: 'old')
            : await service.importContent(
                name: 'Update',
                size: 3,
                readRange: _reader(_bytes(3)),
              );
        var attempts = 0;
        storage.beforeClaimPublish = () async {
          attempts++;
          throw StateError('replica claim write refused');
        };

        final updated = note
            ? await service.saveTextNote(
                itemId: old.id,
                expectedRevision: old.revision,
                expectedContentId: old.contentId,
                title: old.name,
                body: 'new',
              )
            : await service.replaceContent(
                itemId: old.id,
                size: 4,
                readRange: _reader(_bytes(4)),
              );
        expect(attempts, 2);
        expect(updated.revision, old.revision + 1);
        expect(updated.contentId, isNot(old.contentId));
        expect(service.replicaCount(updated), 1);
        final index = await readMaterializedView(
          key: 'cloud.index.v1',
          getSetting: storage.getSetting,
          loadFile: storage.loadFile,
        );
        expect(index, contains(updated.contentId!));
      },
    );
  }

  test(
    'index-only stays lazy; all mode pulls from a verified replica',
    () async {
      final source = _id(1);
      final target = _id(2);
      final item = CloudItem(
        id: 'remote',
        kind: CloudItemKind.file,
        name: 'remote.bin',
        contentId: List.filled(32, 'aa').join(),
        size: 12,
        createdAtMs: 10,
        modifiedAtMs: 10,
        revision: 1,
        deleted: false,
      );
      final claim = CloudReplicaClaim(
        itemId: item.id,
        deviceId: source,
        contentId: item.contentId!,
        present: true,
        verifiedAtMs: 11,
        size: item.size,
      );
      final sync = _FakeSync(
        target,
        seed: [
          (event: item.toEvent(), author: source),
          (event: claim.toEvent(), author: source),
        ],
      )..memberList = [source, target];
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
      );
      await service.start();
      expect(
        sync.fetches,
        isEmpty,
        reason: 'safe mobile default is index-only',
      );
      await service.setProfile(
        const CloudReplicationProfile(mode: CloudReplicationMode.all),
      );
      await Future<void>.delayed(Duration.zero);
      expect(sync.fetches, [(item.contentId!, source)]);
      await service.close();
      await storage.close();
    },
  );

  test('automatic replication admits only three different files at once', () async {
    final source = _id(1), target = _id(2);
    final records = <DeviceSyncRecord>[];
    for (var i = 0; i < 6; i++) {
      final item = CloudItem(id: 'remote-$i', kind: CloudItemKind.file,
        name: 'file-$i', contentId: i.toRadixString(16).padLeft(64, '0'),
        size: 12, createdAtMs: 10, modifiedAtMs: 10, revision: 1, deleted: false);
      final claim = CloudReplicaClaim(itemId: item.id, deviceId: source,
        contentId: item.contentId!, present: true, verifiedAtMs: 11, size: 12);
      records.add((event: item.toEvent(), author: source));
      records.add((event: claim.toEvent(), author: source));
    }
    final gate = Completer<bool>();
    final sync = _FakeSync(target, seed: records)
      ..memberList = [source, target]
      ..onFetch = (_) => gate.future;
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(storage, sync, contentReceived: const Stream.empty(), integrityChecks: false);
    addTearDown(storage.close); addTearDown(service.close);
    try {
      await service.start();
      await service.setProfile(const CloudReplicationProfile(mode: CloudReplicationMode.all));
      await pumpEventQueue();
      expect(sync.fetches, hasLength(3));
    } finally {
      gate.complete(false);
      await service.close();
    }
  });

  test('concurrent cloud readers wait for the same stored download', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final bytes = _bytes(24);
    final manifest = ContentManifest.fromBytes('remote.bin', bytes);
    final remote = CloudItem(
      id: 'remote-file',
      kind: CloudItemKind.file,
      name: manifest.name,
      contentId: manifest.contentId,
      size: manifest.size,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final self = _id(1), sibling = _id(2);
    final received = StreamController<String>.broadcast();
    addTearDown(received.close);
    final requested = Completer<void>();
    final admitted = Completer<bool>();
    final sync = _FakeSync(self)
      ..memberList = [self, sibling]
      ..onFetch = (_) {
        requested.complete();
        return admitted.future;
      };
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(service.close);
    try {
      var firstDone = false, secondDone = false;
      final first = service.ensureLocal(remote).then((value) {
        firstDone = true;
        return value;
      });
      await requested.future;
      final second = service.ensureLocal(remote).then((value) {
        secondDone = true;
        return value;
      });
      final retired = CloudExportCancellation();
      final cancelled = exportCloudItem(
        service,
        remote,
        cancellation: retired,
        pick: (_) async => fail('cancelled consumer must not open a picker'),
      );
      await Future<void>.delayed(Duration.zero);
      await retired.cancel();
      expect(await cancelled, CloudExportResult.cancelled);
      expect(firstDone || secondDone, isFalse);
      final destination = _MemoryExport();
      var picked = false;
      final export = exportCloudItem(
        service,
        remote,
        pick: (name) async {
          picked = true;
          return destination;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(secondDone, isFalse);

      admitted.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(firstDone || secondDone, isFalse);
      expect(await service.isLocal(remote), isFalse);
      expect(picked, isFalse);

      await storage.storeFile(manifest.contentId, bytes);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        utf8.encode(jsonEncode(manifest.toJson())),
      );
      received.add(manifest.contentId);
      expect(await Future.wait([first, second]), [true, true]);
      expect(await export, CloudExportResult.done);
      expect(destination.finished, isTrue);
      expect(destination.bytes.takeBytes(), bytes);
      expect(sync.fetches, [(manifest.contentId, sibling)]);
      expect(await service.readContentRange(remote, 0, bytes.length), bytes);
    } finally {
      if (!admitted.isCompleted) admitted.complete(false);
    }
  });

  test('cloud export waits for the manifest of a just-received file', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final bytes = _bytes(24);
    final manifest = ContentManifest.fromBytes('remote.bin', bytes);
    final cid = manifest.contentId;
    final item = CloudItem(
      id: 'remote-file',
      kind: CloudItemKind.file,
      name: manifest.name,
      contentId: cid,
      size: manifest.size,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final bodyArrived = Completer<void>();
    final received = StreamController<String>.broadcast();
    addTearDown(received.close);
    final self = _id(1), sibling = _id(2);
    final sync = _FakeSync(self)
      ..memberList = [self, sibling]
      ..onFetch = (_) async {
        await storage.storeFile(cid, bytes);
        bodyArrived.complete();
        return true;
      };
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );
    addTearDown(service.close);
    var done = false;
    final destination = _MemoryExport();
    final saving =
        exportCloudItem(service, item, pick: (_) async => destination).then((
          result,
        ) {
          done = true;
          return result;
        });
    await bodyArrived.future;
    await Future<void>.delayed(Duration.zero);
    expect(await storage.hasFile(cid), isTrue);
    expect(done, isFalse);
    await storage.storeFile(
      'mf:$cid',
      utf8.encode(jsonEncode(manifest.toJson())),
    );
    received.add(cid);

    expect(
      await saving.timeout(const Duration(seconds: 5)),
      CloudExportResult.done,
    );
    expect(destination.bytes.takeBytes(), bytes);
  });

  for (final changedDuringPicker in [false, true]) {
    test('cloud export refuses damaged bytes despite a local claim '
        '(changed during picker: $changedDuringPicker)', () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(ContentManifest.defaultPieceSize + 11);
      final item = await service.importContent(
        name: 'checked-export.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      expect(service.replicaCount(item), 1);
      final damaged = Uint8List.fromList(bytes)..[bytes.length - 1] ^= 0xff;
      if (!changedDuringPicker) await storage.storeFile(cid, damaged);

      final destination = _MemoryExport();
      final result = await exportCloudItem(
        service,
        item,
        pick: (_) async {
          if (changedDuringPicker) await storage.storeFile(cid, damaged);
          return destination;
        },
      );
      expect(result, CloudExportResult.integrityFailed);
      expect(destination.finished, isFalse);
      expect(destination.aborted, isTrue);
      expect(destination.bytesWritten, ContentManifest.defaultPieceSize);
      expect(destination.bytes.length, 0);
      expect(await storage.loadFile(cid), damaged);
    });
  }

  test(
    'cloud export keeps both the changed name and cleanup warning',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(24);
      final item = await service.importContent(
        name: 'changed.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final result = await exportCloudItem(
        service,
        item,
        pick: (_) async => throw const DocumentExportException(
          'destination-changed',
          partialMayRemain: true,
        ),
      );
      expect(result, CloudExportResult.destinationChangedWithPartial);
    },
  );

  for (final (kind, expected) in [
    ('missing manifest', CloudExportResult.manifestUnavailable),
    ('wrong manifest', CloudExportResult.manifestUnavailable),
    ('wrong length', CloudExportResult.integrityFailed),
  ]) {
    test('cloud export rejects $kind before choosing a destination', () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(24);
      final item = await service.importContent(
        name: 'checked-export.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      switch (kind) {
        case 'missing manifest':
          await storage.deleteStoredFile('mf:$cid');
        case 'wrong manifest':
          final manifest = ContentManifest.fromBytes('other.bin', bytes);
          await storage.storeFile(
            'mf:$cid',
            utf8.encode(jsonEncode(manifest.toJson())),
          );
        case 'wrong length':
          await storage.storeFile(cid, Uint8List(bytes.length + 1));
      }

      expect(
        await exportCloudItem(
          service,
          item,
          pick: (_) async => fail('the source is not safe to export'),
        ),
        expected,
      );
      expect(await storage.hasFile(cid), isTrue);
    });
  }

  test('cloud close aborts a pending document finish immediately', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);
    final bytes = _bytes(24);
    final item = await service.importContent(
      name: 'fixture.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    final document = _MemoryExport()
      ..finishEntered = Completer<void>()
      ..finishGate = Completer<void>();
    final saving = exportCloudItem(service, item, pick: (_) async => document);
    await document.finishEntered!.future;
    await service.close();
    expect(document.aborted, isTrue);
    expect(document.aborts, 1);
    document.finishGate!.complete();
    expect(await saving, CloudExportResult.cancelled);
    expect(document.aborts, 1);
  });

  test(
    'cloud export aborts when its identity closes during the picker',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(24);
      final item = await service.importContent(
        name: 'checked-export.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final destination = _MemoryExport();
      expect(
        await exportCloudItem(
          service,
          item,
          pick: (_) async {
            await service.close();
            return destination;
          },
        ),
        CloudExportResult.cancelled,
      );
      expect(destination.aborted, isTrue);
      expect(destination.finished, isFalse);
      expect(destination.bytes.length, 0);
    },
  );

  test(
    'a failed cloud fetch can try its backup before the first reply',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final received = StreamController<String>.broadcast();
      final failed = StreamController<String>.broadcast();
      final bytes = _bytes(24);
      final manifest = ContentManifest.fromBytes('backup.bin', bytes);
      final item = CloudItem(
        id: 'replicated',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      final self = _id(1), slow = _id(2), backup = _id(3);
      final entered = Completer<void>();
      final release = Completer<bool>();
      final sync = _FakeSync(self)..memberList = [self, slow, backup];
      sync.onFetch = (_) async {
        if (sync.fetches.last.$2 == slow) {
          entered.complete();
          return release.future;
        }
        await storage.storeFile(manifest.contentId, bytes);
        received.add(manifest.contentId);
        return true;
      };
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        contentFailed: failed.stream,
        integrityChecks: false,
      );
      try {
        final downloading = service.ensureLocal(item);
        await entered.future.timeout(const Duration(seconds: 2));
        final joining = service.ensureLocal(item);
        failed.add(manifest.contentId);
        expect(await downloading.timeout(const Duration(seconds: 3)), isTrue);
        expect(await joining, isTrue);
        expect(sync.fetches.last, (manifest.contentId, backup));
        expect(release.isCompleted, isFalse);
      } finally {
        if (!release.isCompleted) release.complete(false);
        await service.close();
        await received.close();
        await failed.close();
        await storage.close();
      }
    },
  );

  for (final sharedPreview in [false, true]) {
    test(
      'stalled second read leaves concurrent import available (sharedPreview=$sharedPreview)',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final received = StreamController<String>.broadcast();
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: received.stream,
          integrityChecks: false,
        );
        final bytes = _bytes(128);
        final other = sharedPreview
            ? (Uint8List.fromList(bytes)..[0] ^= 0xff)
            : bytes;
        final thumbnail = sharedPreview ? Uint8List.fromList([20, 1, 4]) : null;
        final entered = Completer<void>();
        final release = Completer<Uint8List>();
        var reads = 0;
        final first = service.importContent(
          name: 'slow.bin',
          size: bytes.length,
          thumbnail: thumbnail,
          readRange: (offset, length) async {
            if (++reads == 1) return bytes;
            if (!entered.isCompleted) entered.complete();
            return release.future;
          },
        );
        Future<CloudItem>? second;
        try {
          await entered.future.timeout(const Duration(seconds: 3));
          final cid = ContentManifest.fromBytes('slow.bin', bytes).contentId;
          expect(
            await tryPurgeSharedContent(
              storage,
              cid,
              sharedContentWriteEpoch(storage),
              () async {
                fail('staged content must stay pinned');
              },
            ),
            isFalse,
          );
          final independentHashed = Completer<void>();
          second = service.importContent(
            name: sharedPreview ? 'ready.bin' : 'slow.bin',
            size: other.length,
            thumbnail: thumbnail,
            readRange: (offset, length) async {
              if (!independentHashed.isCompleted) independentHashed.complete();
              return other;
            },
          );
          await independentHashed.future.timeout(const Duration(seconds: 3));
          expect(
            (await second.timeout(const Duration(seconds: 3))).name,
            sharedPreview ? 'ready.bin' : 'slow.bin',
          );
          expect(release.isCompleted, isFalse);
          release.complete(bytes);
          expect((await first).name, 'slow.bin');
        } finally {
          if (!release.isCompleted) release.complete(bytes);
          await first;
          await second;
          await service.close();
          await received.close();
          await storage.close();
        }
      },
    );
  }

  test('large import checks complete blob presence per bounded batch', () async {
    final storage = _CloudHasGateStorage();
    final directory = await Directory.systemTemp.createTemp('cloud-batch-');
    addTearDown(() => directory.delete(recursive: true));
    await storage.open(password: 'pw', createIfMissing: true);
    storage.useOnDiskTier(directory, minBytes: 1);
    addTearDown(storage.close);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);
    final bytes = _bytes(8 * 1024 * 1024 + 17);
    final item = await service.importContent(
      name: 'batch.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    final cid = item.contentId!;
    // 33 pieces, at most five two-MiB batches, plus normal import/claim
    // presence checks. The old implementation enumerated 33 times.
    expect(storage.seen.where((id) => id == cid).length, lessThan(14));
    expect(await storage.readFileRange(cid, 0, bytes.length), bytes);
  });

  test('incomplete storage cannot publish an apparently successful upload',
      () async {
    final storage = _CloudIncompleteStore();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);
    final bytes = _bytes(4 * 1024 * 1024);
    await expectLater(
      service.importContent(
        name: 'incomplete.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      ),
      throwsStateError,
    );
    expect(await service.listItems(), isEmpty);
  });

  for (final onDisk in [false, true]) {
    test('startup settings sweep cannot split a staged upload (disk=$onDisk)',
        () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      if (onDisk) {
        final dir = await Directory.systemTemp.createTemp('cloud-staged-gc-');
        addTearDown(() => dir.delete(recursive: true));
        storage.useOnDiskTier(dir, minBytes: 1);
      }
      addTearDown(storage.close);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(8 * 1024 * 1024 + 17);
      final manifest = ContentManifest.fromBytes('staged.bin', bytes);
      var reads = 0;
      var swept = false;
      final item = await service.importContent(
        name: manifest.name,
        size: bytes.length,
        readRange: (offset, length) async {
          if (++reads == manifest.pieceCount + 9) {
            // The first ingestion batch is durable, but the manifest and
            // cloud row are not published yet.
            expect(await storage.hasFile(manifest.contentId), isFalse);
            expect(await storage.fileSize(manifest.contentId), bytes.length);
            await storage.sweepSettingsGarbage();
            swept = true;
          }
          return Uint8List.sublistView(bytes, offset, offset + length);
        },
      );
      expect(swept, isTrue);
      expect(item.contentId, manifest.contentId);
      expect(await storage.hasFile(manifest.contentId), isTrue);
      expect(await storage.readFileRange(manifest.contentId, 0, bytes.length), bytes);
    });
  }

  for (final (onDisk, size) in [
    (false, ContentManifest.defaultPieceSize * 3 + 7),
    (true, ContentManifest.defaultPieceSize * 3 + 7),
    (true, 4 * 1024 * 1024 + 7),
  ]) {
    test(
      'local repair retains verified pieces and replaces damage (disk=$onDisk, size=$size)',
      () async {
        final container = FakeHvContainer();
        final storage = container.storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final directory = await Directory.systemTemp.createTemp(
          'cloud-repair-piece-',
        );
        addTearDown(() => directory.delete(recursive: true));
        if (onDisk) storage.useOnDiskTier(directory, minBytes: 1);
        addTearDown(storage.close);
        final service = CloudService(
          storage,
          _FakeSync(_id(1)),
          contentReceived: const Stream.empty(),
          integrityChecks: false,
        );
        addTearDown(service.close);
        final bytes = _bytes(size);
        final item = await service.importContent(
          name: 'repair.bin',
          size: size,
          readRange: _reader(bytes),
        );
        final manifest = ContentManifest.fromBytes(item.name, bytes);
        final cid = manifest.contentId;
        final originalManifestBytes = await storage.loadFile('mf:$cid');
        await storage.deleteStoredFile(cid);
        Uint8List piece(int index) => Uint8List.sublistView(
          bytes,
          index * manifest.pieceSize,
          index * manifest.pieceSize + manifest.pieceLength(index),
        );
        final damaged = Uint8List.fromList(piece(1))..[0] ^= 1;
        for (final (index, clear) in [(0, piece(0)), (1, damaged)]) {
          await storage.storeFilePiece(
            cid,
            index,
            manifest.pieceCount,
            manifest.pieceSize,
            size,
            clear,
            name: item.name,
          );
        }
        expect(await storage.hasFile(cid), isFalse);
        Future<Uint8List?> record(int index) async {
          if (onDisk) {
            final blob = directory.listSync().whereType<Directory>().single;
            return File('${blob.path}/p$index').readAsBytes();
          }
          return container
              .rawStoreFor('pw')!
              .get(
                Ns.settings,
                Uint8List.fromList(utf8.encode('filepiece:$cid:$index')),
              );
        }

        final goodBefore = Uint8List.fromList((await record(0))!);
        final badBefore = Uint8List.fromList((await record(1))!);
        final sourceReads = <int, int>{};
        var progress = 0;
        final restored = await service.restoreIncompleteFile(
          itemId: item.id,
          contentId: cid,
          size: size,
          modifiedAtMs: item.modifiedAtMs,
          readRange: (offset, length) async {
            sourceReads.update(offset, (count) => count + 1, ifAbsent: () => 1);
            return Uint8List.sublistView(bytes, offset, offset + length);
          },
          onProgress: () => progress++,
        );
        // Every source piece is hashed exactly once. Only bad/missing pieces
        // need a second read, even when the first batch contains a good piece.
        expect(sourceReads[0], 1);
        for (var i = 1; i < manifest.pieceCount; i++) {
          expect(sourceReads[i * manifest.pieceSize], 2);
        }
        expect(progress, greaterThanOrEqualTo(2));
        expect(restored?.id, item.id);
        expect(restored?.revision, item.revision);
        expect(await storage.hasFile(cid), isTrue);
        expect(await storage.readFileRange(cid, 0, size), bytes);
        expect(
          await record(0),
          goodBefore,
          reason: 'healthy piece was not rewritten',
        );
        expect(
          await record(1),
          isNot(badBefore),
          reason: 'damaged piece was replaced',
        );
        expect(await storage.loadFile('mf:$cid'), originalManifestBytes);
        expect((await service.listItems()).single.revision, item.revision);
      },
    );
  }

  test(
    'repair rechecks source bytes read after manifest authentication',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final service = CloudService(
        storage,
        _FakeSync(_id(1)),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final ps = ContentManifest.defaultPieceSize;
      final bytes = _bytes(ps + 7);
      final item = await service.importContent(
        name: 'source-change.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final manifest = ContentManifest.fromBytes(item.name, bytes);
      final cid = manifest.contentId;
      await storage.deleteStoredFile(cid);
      await storage.storeFilePiece(
        cid,
        0,
        manifest.pieceCount,
        ps,
        bytes.length,
        Uint8List.sublistView(bytes, 0, ps),
        name: item.name,
      );
      var lastReads = 0;
      var admitted = false;
      await expectLater(
        service.restoreIncompleteFile(
          itemId: item.id,
          contentId: cid,
          size: bytes.length,
          modifiedAtMs: item.modifiedAtMs,
          readRange: (offset, length) async {
            final clear = Uint8List.fromList(
              Uint8List.sublistView(bytes, offset, offset + length),
            );
            if (offset == ps && ++lastReads > 1) clear[0] ^= 1;
            return clear;
          },
          beforePublish: () => admitted = true,
        ),
        throwsA(isA<CloudFileIntegrityFailure>()),
      );
      expect(lastReads, 2);
      expect(admitted, isFalse);
      expect(await storage.hasFile(cid), isFalse);
      expect(
        await storage.readFileRange(cid, 0, ps),
        Uint8List.sublistView(bytes, 0, ps),
      );
    },
  );
  test('repair preserves a piece completed while reading the mirror', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final dir = await Directory.systemTemp.createTemp(
      'cloud-concurrent-repair-',
    );
    addTearDown(() => dir.delete(recursive: true));
    storage.useOnDiskTier(dir, minBytes: 1);
    addTearDown(storage.close);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);
    final ps = ContentManifest.defaultPieceSize;
    final bytes = _bytes(ps + 7);
    final item = await service.importContent(
      name: 'concurrent-repair.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    final manifest = ContentManifest.fromBytes(item.name, bytes);
    final cid = manifest.contentId;
    await storage.deleteStoredFile(cid);
    Future<void> storePiece(int index) => storage.storeFilePiece(
      cid,
      index,
      manifest.pieceCount,
      ps,
      bytes.length,
      Uint8List.sublistView(
        bytes,
        index * ps,
        index * ps + manifest.pieceLength(index),
      ),
      name: item.name,
    );
    await storePiece(0);
    final piece = File(
      '${dir.listSync().whereType<Directory>().single.path}/p1',
    );
    Uint8List? concurrentCiphertext;
    var lastReads = 0;
    final restored = await service.restoreIncompleteFile(
      itemId: item.id,
      contentId: cid,
      size: bytes.length,
      modifiedAtMs: item.modifiedAtMs,
      readRange: (offset, length) async {
        if (offset == ps && ++lastReads == 2) {
          await storePiece(1);
          concurrentCiphertext = await piece.readAsBytes();
        }
        return Uint8List.sublistView(bytes, offset, offset + length);
      },
    );
    expect(restored?.id, item.id);
    expect(concurrentCiphertext, isNotNull);
    expect(await piece.readAsBytes(), concurrentCiphertext);
    expect(await storage.readFileRange(cid, 0, bytes.length), bytes);
  });
  test('local repair cannot claim a silently refused piece write', () async {
    final storage = _CloudIncompleteStore();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);
    final bytes = _bytes(ContentManifest.defaultPieceSize + 7);
    final item = await service.importContent(
      name: 'repair-refusal.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    final manifest = ContentManifest.fromBytes(item.name, bytes);
    final cid = manifest.contentId;
    await storage.deleteStoredFile(cid);
    await storage.storeFilePiece(
      cid,
      0,
      manifest.pieceCount,
      manifest.pieceSize,
      bytes.length,
      Uint8List.sublistView(bytes, 0, manifest.pieceSize),
      name: item.name,
    );
    await expectLater(
      service.restoreIncompleteFile(
        itemId: item.id,
        contentId: cid,
        size: bytes.length,
        modifiedAtMs: item.modifiedAtMs,
        readRange: _reader(bytes),
      ),
      throwsA(isA<CloudFileIntegrityFailure>()),
    );
    expect(await storage.hasFile(cid), isFalse);
    expect((await service.listItems()).single.revision, item.revision);
  });
  for (final timeout in [false, true]) {
    test(
      'a stalled cloud download tries the next holder (timeout: $timeout)',
      () async {
        final idle = Completer<void Function()>();
        await runZoned(
          () async {
            final storage = FakeHvContainer().storage();
            await storage.open(password: 'pw', createIfMissing: true);
            addTearDown(storage.close);
            final received = StreamController<String>.broadcast();
            final failed = StreamController<String>.broadcast();
            addTearDown(received.close);
            addTearDown(failed.close);
            final bytes = _bytes(24);
            final manifest = ContentManifest.fromBytes('backup.bin', bytes);
            final item = CloudItem(
              id: 'replicated',
              kind: CloudItemKind.file,
              name: manifest.name,
              contentId: manifest.contentId,
              size: bytes.length,
              createdAtMs: 1,
              modifiedAtMs: 1,
              revision: 1,
              deleted: false,
            );
            final self = _id(1), slow = _id(2), backup = _id(3);
            final primaryAsked = Completer<void>();
            final primaryReply = Completer<bool>();
            addTearDown(() {
              if (!primaryReply.isCompleted) primaryReply.complete(false);
            });
            final backupAsked = Completer<void>();
            final sync = _FakeSync(self)..memberList = [self, slow, backup];
            sync.onFetch = (_) async {
              if (sync.fetches.last.$2 == slow) {
                primaryAsked.complete();
                // Timeout must run while the request itself is still pending.
                if (timeout) return primaryReply.future;
              } else {
                backupAsked.complete();
                await storage.storeFile(manifest.contentId, bytes);
                received.add(manifest.contentId);
              }
              return true;
            };
            final service = CloudService(
              storage,
              sync,
              contentReceived: received.stream,
              contentFailed: failed.stream,
              integrityChecks: false,
            );
            addTearDown(service.close);
            final download = service.ensureLocal(item);
            await primaryAsked.future;
            final joined = service.ensureLocal(item);
            if (timeout) {
              (await idle.future)();
            } else {
              failed.add(manifest.contentId);
            }
            await Future.any([backupAsked.future, download]);
            expect(backupAsked.isCompleted, isTrue);
            expect(await Future.wait([download, joined]), [true, true]);
            expect(sync.fetches, [
              (manifest.contentId, slow),
              (manifest.contentId, backup),
            ]);
            expect(await storage.loadFile(manifest.contentId), bytes);
            if (timeout) expect(primaryReply.isCompleted, isFalse);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              final timer = parent.createTimer(zone, delay, callback);
              if (timeout &&
                  delay == const Duration(seconds: 30) &&
                  !idle.isCompleted) {
                idle.complete(() {
                  timer.cancel();
                  callback();
                });
              }
              return timer;
            },
          ),
        );
      },
    );
  }

  for (final outcome in ['failed', 'cancelled', 'closed', 'roster refused']) {
    test('a cloud download completes without bytes when $outcome', () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final failed = StreamController<String>.broadcast();
      final cancelled = StreamController<String>.broadcast();
      addTearDown(failed.close);
      addTearDown(cancelled.close);
      final requested = Completer<void>();
      final self = _id(1), sibling = _id(2);
      final remote = CloudItem(
        id: 'remote-file',
        kind: CloudItemKind.file,
        name: 'remote.bin',
        contentId: 'a' * 64,
        size: 24,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      final sync = _FakeSync(self)
        ..memberList = [self, sibling, if (outcome != 'failed') _id(3)]
        ..fetchesFromRoster = outcome == 'roster refused'
        ..onFetch = (_) async {
          requested.complete();
          return outcome != 'roster refused';
        };
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        contentFailed: failed.stream,
        contentCancelled: cancelled.stream,
        integrityChecks: false,
      );
      addTearDown(service.close);

      final pending = service.ensureLocal(remote);
      await requested.future;
      switch (outcome) {
        case 'failed':
          failed.add(remote.contentId!);
        case 'cancelled':
          cancelled.add(remote.contentId!);
        case 'closed':
          await service.close();
      }
      expect(await pending.timeout(const Duration(seconds: 2)), isFalse);
      expect(await service.isLocal(remote), isFalse);
      if (outcome == 'failed') {
        sync.onFetch = (_) async => false;
        expect(await service.ensureLocal(remote), isFalse);
        expect(sync.fetches, hasLength(2));
      } else {
        expect(sync.fetches, [(remote.contentId!, sibling)]);
      }
    });
  }

  test('parallel replica checks publish separate index generations', () async {
    final storage = _CloudIndexWriteGate();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    CloudService open() => CloudService(
      storage,
      _FakeSync(_id(1))..connected = false,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final service = open();
    addTearDown(service.close);
    final first = await service.saveTextNote(title: 'First', body: 'one');
    final second = await service.saveTextNote(title: 'Second', body: 'two');
    await storage.deleteStoredFile(first.contentId!);
    await storage.deleteStoredFile(second.contentId!);
    expect(service.replicaCount(first), 1);
    expect(service.replicaCount(second), 1);

    final writing = Completer<void>();
    final release = Completer<void>();
    var commits = 0;
    storage.beforeClaimPublish = () async {
      if (++commits != 1) return;
      writing.complete();
      await release.future;
    };
    final firstCheck = service.verifyItem(first);
    await writing.future;
    final secondCheck = service.verifyItem(second);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(commits, 1, reason: 'the inactive slot is still in use');
      expect(service.replicaCount(second), 1);
    } finally {
      release.complete();
      expect(await Future.wait([firstCheck, secondCheck]), [false, false]);
    }

    expect(commits, 2);
    await service.close();
    final reopened = open();
    addTearDown(reopened.close);
    await reopened.start();
    expect(reopened.replicaCount(first), 0);
    expect(reopened.replicaCount(second), 0);
  });

  test(
    'a late successful check cannot re-advertise a replaced revision',
    () async {
      final storage = _CloudVerificationStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final old = await service.importContent(
        name: 'replaced.bin',
        size: 3,
        readRange: _reader(_bytes(3)),
      );
      final read = Completer<void>();
      final release = Completer<void>();
      storage.afterRead = (cid) async {
        if (cid == old.contentId) {
          read.complete();
          await release.future;
        }
      };
      final checking = service.verifyItem(old);
      await read.future;
      try {
        final updated = await service.replaceContent(
          itemId: old.id,
          size: 4,
          readRange: _reader(_bytes(4)),
        );
        expect(service.replicaCount(updated), 1);
        expect(service.replicaCount(old), 0);
      } finally {
        release.complete();
        expect(await checking, isTrue);
      }
      final oldClaims = sync.rows
          .map(
            (row) => CloudReplicaClaim.fromEvent(row.event, author: row.author),
          )
          .whereType<CloudReplicaClaim>()
          .where((claim) => claim.contentId == old.contentId);
      expect(oldClaims.last.present, isFalse);
      expect(service.replicaCount(old), 0);
    },
  );

  test(
    'reconciliation posts a local claim only after it can commit it',
    () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final note = await service.saveTextNote(
        title: 'Indexed',
        body: 'content',
      );
      final refusal = StateError('replica write refused');
      storage.beforeClaimPublish = () async => throw refusal;
      await storage.deleteStoredFile(note.contentId!);
      await expectLater(service.verifyItem(note), throwsA(same(refusal)));
      expect(service.replicaCount(note), 0);
      bool lastPosted() => sync.rows
          .map(
            (row) => CloudReplicaClaim.fromEvent(row.event, author: row.author),
          )
          .whereType<CloudReplicaClaim>()
          .last
          .present;

      final changes = StreamIterator(service.watchItems());
      addTearDown(changes.cancel);
      await changes.moveNext();
      sync.controller.add(null);
      expect(
        await changes.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      expect(lastPosted(), isTrue);

      storage.beforeClaimPublish = null;
      sync.controller.add(null);
      expect(
        await changes.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      expect(lastPosted(), isFalse);
    },
  );

  test(
    'repair keeps a verified replacement written after the failed read',
    () async {
      final storage = _CloudVerificationStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final sync = _FakeSync(_id(1))..memberList = [_id(1), _id(2)];
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(1024);
      final item = await service.importContent(
        name: 'repaired.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      final manifest = (await storage.loadFile('mf:$cid'))!;
      await storage.storeFile(cid, Uint8List(bytes.length));
      final read = Completer<void>();
      final release = Completer<void>();
      storage.afterRead = (id) async {
        if (id == cid) {
          storage.afterRead = null;
          read.complete();
          await release.future;
        }
      };
      sync.onFetch = (_) async => false;
      final checking = service.verifyItem(item, repair: true);
      await read.future;
      try {
        await storage.storeFile(cid, bytes);
      } finally {
        release.complete();
      }

      expect(await checking, isTrue);
      expect(await storage.loadFile(cid), bytes);
      expect(await storage.loadFile('mf:$cid'), manifest);
      expect(sync.fetches, isEmpty);
      expect(service.replicaCount(item), 1);
    },
  );

  test(
    'verification rejects a valid prefix with the wrong stored length',
    () async {
      final storage = _CloudVerificationStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(1024);
      final item = await service.importContent(
        name: 'wrong-length.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      final oversized = Uint8List.fromList([...bytes, 7]);
      await storage.storeFile(cid, oversized);
      expect(await storage.readFileRange(cid, 0, bytes.length), bytes);

      expect(await service.verifyItem(item), isFalse);
      expect(service.replicaCount(item), 0);
      expect(await storage.loadFile(cid), oversized);

      expect(await service.verifyItem(item, repair: true), isTrue);
      expect(await storage.loadFile(cid), bytes);
      expect(service.replicaCount(item), 1);
      expect(sync.fetches, isEmpty);

      storage.afterRead = (id) async {
        if (id == cid) {
          storage.afterRead = null;
          await storage.storeFile(cid, oversized);
        }
      };
      expect(await service.verifyItem(item), isFalse);
      expect(service.replicaCount(item), 0);
    },
  );

  test('verify all retries a locally lost replica after restart', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final self = _id(1), sibling = _id(2);
    final remote = CloudItem(
      id: 'remote-file',
      kind: CloudItemKind.file,
      name: 'remote.bin',
      contentId: 'a' * 64,
      size: 24,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final sync =
        _FakeSync(self, seed: [(event: remote.toEvent(), author: sibling)])
          ..memberList = [self, sibling]
          ..onFetch = (_) async => false;
    CloudService open(_FakeSync port) => CloudService(
      storage,
      port,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final service = open(sync);
    addTearDown(service.close);
    final bytes = _bytes(1024);
    final item = await service.importContent(
      name: 'lost.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    final cid = item.contentId!;
    await storage.storeFile(cid, Uint8List(bytes.length));
    expect(await service.verifyAll(repair: true), {item.id: false});
    expect(await storage.hasFile(cid), isFalse);
    expect(service.replicaCount(item), 0);
    expect(sync.fetches, [(cid, sibling)]);
    await service.close();

    final returned = _FakeSync(self, seed: sync.rows)
      ..memberList = [self, sibling]
      ..onFetch = (requested) async {
        expect(requested, cid);
        await storage.storeFile(cid, bytes);
        return true;
      };
    final reopened = open(returned);
    addTearDown(reopened.close);
    expect(await reopened.verifyAll(repair: true), {item.id: false});
    expect(returned.fetches, [(cid, sibling)]);
    expect(reopened.replicaCount(item), 1);
    expect(await storage.loadFile(cid), bytes);
  });

  for (final onDisk in [false, true]) {
    test(
      'incompatible streamed size preserves the stored pieces (disk: $onDisk)',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        if (onDisk) {
          final directory = await Directory.systemTemp.createTemp('xveil-size');
          addTearDown(() => directory.delete(recursive: true));
          storage.useOnDiskTier(directory, minBytes: 1);
        }
        addTearDown(storage.close);
        final sync = _FakeSync(_id(1));
        final service = CloudService(
          storage,
          sync,
          contentReceived: const Stream.empty(),
          integrityChecks: false,
        );
        addTearDown(service.close);
        final bytes = _bytes(1024);
        final item = await service.importContent(
          name: 'wrong-streamed-size.bin',
          size: bytes.length,
          readRange: _reader(bytes),
        );
        final cid = item.contentId!;
        final oversized = Uint8List.fromList([...bytes, 7]);
        await storage.deleteStoredFile(cid);
        await storage.storeFilePiece(
          cid,
          0,
          1,
          ContentManifest.defaultPieceSize,
          oversized.length,
          oversized,
        );

        await expectLater(
          service.verifyItem(item, repair: true),
          throwsA(isA<CloudFileIntegrityFailure>()),
        );
        expect(service.replicaCount(item), 0);
        expect(await storage.loadFile(cid), oversized);
        expect(sync.fetches, isEmpty);
      },
    );
  }

  for (final onDisk in [false, true]) {
    test(
      'repair resumes an incomplete blob without dropping stored pieces (on disk: $onDisk)',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        if (onDisk) {
          final directory = await Directory.systemTemp.createTemp(
            'xveil-cloud-repair-',
          );
          addTearDown(() => directory.delete(recursive: true));
          storage.useOnDiskTier(directory, minBytes: 1);
        }
        addTearDown(storage.close);
        final sync = _FakeSync(_id(1))..memberList = [_id(1), _id(2)];
        final service = CloudService(
          storage,
          sync,
          contentReceived: const Stream.empty(),
          integrityChecks: false,
        );
        addTearDown(service.close);
        final bytes = _bytes(ContentManifest.defaultPieceSize + 7);
        final item = await service.importContent(
          name: 'resumable.bin',
          size: bytes.length,
          readRange: _reader(bytes),
        );
        final manifest = ContentManifest.fromBytes(item.name, bytes);
        final cid = manifest.contentId;
        expect(item.contentId, cid);
        final metadata = (await storage.loadFile('mf:$cid'))!;
        Uint8List piece(int index) => Uint8List.sublistView(
          bytes,
          index * manifest.pieceSize,
          index * manifest.pieceSize + manifest.pieceLength(index),
        );
        Future<void> storePiece(int index) => storage.storeFilePiece(
          cid,
          index,
          manifest.pieceCount,
          manifest.pieceSize,
          bytes.length,
          piece(index),
        );
        await storage.deleteStoredFile(cid);
        await storePiece(0);
        expect(await storage.hasFile(cid), isFalse);
        sync.onFetch = (_) async {
          expect(
            await storage.readFileRange(cid, 0, manifest.pieceSize),
            piece(0),
          );
          expect(await storage.loadFile('mf:$cid'), metadata);
          await storePiece(1);
          return true;
        };

        expect(await service.verifyItem(item, repair: true), isFalse);
        expect(sync.fetches, [(cid, _id(2))]);
        expect(await storage.loadFile(cid), bytes);
        expect(await service.verifyItem(item), isTrue);
      },
    );
  }

  for (final (onDisk, remoteResult) in [
    (false, 'verified'),
    (true, 'verified'),
    (false, 'offline'),
    (true, 'offline'),
    (false, 'corrupt'),
    (true, 'corrupt'),
  ]) {
    test(
      'repair preserves verified pieces and checks its result ($remoteResult, disk: $onDisk)',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        addTearDown(storage.close);
        if (onDisk) {
          final blobs = await Directory.systemTemp.createTemp(
            'xveil-cloud-repair',
          );
          addTearDown(() => blobs.delete(recursive: true));
          storage.useOnDiskTier(blobs, minBytes: 1);
        }
        final self = _id(1), sibling = _id(2);
        final sync = _FakeSync(self)..memberList = [self, sibling];
        final service = CloudService(
          storage,
          sync,
          contentReceived: const Stream.empty(),
          integrityChecks: false,
        );
        addTearDown(service.close);
        final bytes = _bytes(2 * ContentManifest.defaultPieceSize + 11);
        final item = await service.importContent(
          name: 'repair-pieces.bin',
          size: bytes.length,
          readRange: _reader(bytes),
        );
        final manifest = ContentManifest.fromBytes(item.name, bytes);
        final cid = manifest.contentId;
        await storage.deleteStoredFile(cid);
        Uint8List piece(int index) => Uint8List.sublistView(
          bytes,
          index * manifest.pieceSize,
          index * manifest.pieceSize + manifest.pieceLength(index),
        );
        Future<void> put(int index, {bool corrupt = false}) {
          final data = Uint8List.fromList(piece(index));
          if (corrupt) data[0] ^= 0xff;
          return storage.storeFilePiece(
            cid,
            index,
            manifest.pieceCount,
            manifest.pieceSize,
            manifest.size,
            data,
          );
        }

        Future<Uint8List?> read(int index) => storage.readFileRange(
          cid,
          index * manifest.pieceSize,
          manifest.pieceLength(index),
        );
        await put(0, corrupt: true);
        await put(1);
        await put(2, corrupt: true);
        expect(await storage.hasFile(cid), isTrue);
        sync.onFetch = (_) async {
          expect(await storage.hasFile(cid), isFalse);
          expect(await read(0), isNull);
          expect(await read(1), piece(1));
          expect(await read(2), isNull);
          expect(service.replicaCount(item), 0);
          if (remoteResult == 'offline') return false;
          await put(0);
          await put(2, corrupt: remoteResult == 'corrupt');
          return true;
        };

        expect(await service.verifyItem(item, repair: true), isFalse);
        expect(sync.fetches, [(cid, sibling)]);
        expect(await read(1), piece(1));
        expect(service.replicaCount(item), remoteResult == 'verified' ? 1 : 0);
        if (remoteResult == 'verified') {
          expect(await storage.loadFile(cid), bytes);
        }
      },
    );
  }

  test(
    'corruption is claimed absent and only the damaged payload is discarded',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1))
        ..memberList = [_id(1), _id(2)]
        ..onFetch = (_) async => false;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'repair_me',
      );
      final bytes = _bytes(4096);
      final item = await service.importContent(
        name: 'repair.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      final metadata = (await storage.loadFile('mf:$cid'))!;
      await storage.storeFile(cid, Uint8List(bytes.length));
      sync.onFetch = (_) async {
        expect(await storage.hasFile(cid), isFalse);
        expect(await storage.loadFile('mf:$cid'), metadata);
        return false;
      };
      expect(await service.verifyItem(item, repair: true), isFalse);
      expect(sync.fetches.single.$1, item.contentId);
      expect(sync.fetches.single.$2, _id(2));
      final claims = sync.rows
          .where((row) => row.event.kind == DeviceSyncKind.cloudReplica)
          .map(
            (row) => CloudReplicaClaim.fromEvent(row.event, author: row.author),
          )
          .whereType<CloudReplicaClaim>();
      expect(claims.last.present, isFalse);
      await service.close();
      await storage.close();
    },
  );

  for (final offset in clockStandOffsets) {
    test(
      'integrity scheduling survives clock correction at ${offset}s',
      () async {
        const retryDelay = Duration(minutes: 1);
        const dailyDelay = Duration(hours: 24);
        const checkpoint = 'cloud.last_verify.v1';
        final base = DateTime.utc(2026, 12, 9, 12);
        var wall = base.add(Duration(seconds: offset));
        var armed = Completer<({Duration delay, void Function() run})>();
        Future<({Duration delay, void Function() run})> nextCheck() async {
          final result = await armed.future.timeout(const Duration(seconds: 5));
          armed = Completer();
          return result;
        }

        await runZoned(
          () async {
            final storage = _CloudVerificationStorage();
            await storage.open(password: 'pw', createIfMissing: true);
            await storage.putSetting(
              checkpoint,
              base.millisecondsSinceEpoch.toString(),
            );
            final service = CloudService(
              storage,
              _FakeSync(_id(1)),
              contentReceived: const Stream.empty(),
              now: () => wall,
            );
            try {
              await service.start();
              final first = await nextCheck();
              final elapsedEstimate = Duration(seconds: offset);
              expect(
                first.delay,
                offset > 0 && elapsedEstimate < dailyDelay
                    ? dailyDelay - elapsedEstimate
                    : retryDelay,
              );
              final checkedAt = wall;
              storage.afterCheckpoint = () {
                // A correction occurs after the checkpoint has reached disk,
                // before the scheduling of the next successful daily pass.
                wall = wall.subtract(Duration(seconds: offset));
              };
              first.run();
              expect((await nextCheck()).delay, dailyDelay);
              expect(
                await storage.getSetting(checkpoint),
                checkedAt.millisecondsSinceEpoch.toString(),
              );
            } finally {
              await service.close();
              await storage.close();
            }
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              final timer = parent.createTimer(zone, delay, callback);
              if (delay >= retryDelay && !armed.isCompleted) {
                armed.complete((
                  delay: delay,
                  run: () {
                    timer.cancel();
                    callback();
                  },
                ));
              }
              return timer;
            },
          ),
        );
      },
    );
  }

  test('scheduled repair retries I/O but preserves bad layouts', () async {
    const retryDelay = Duration(minutes: 1);
    const dailyDelay = Duration(hours: 24);
    var armed = Completer<({Duration delay, void Function() run})>();
    Future<({Duration delay, void Function() run})> nextCheck() async {
      final result = await armed.future.timeout(const Duration(seconds: 5));
      armed = Completer();
      return result;
    }

    await runZoned(
      () async {
        final storage = _CloudVerificationStorage();
        await storage.open(password: 'pw', createIfMissing: true);
        final sync = _FakeSync(_id(1));
        final service = CloudService(
          storage,
          sync,
          contentReceived: const Stream.empty(),
          now: () => DateTime(2026),
        );
        try {
          final bytes = _bytes(300);
          final item = await service.importContent(
            name: 'local.bin',
            size: bytes.length,
            readRange: _reader(bytes),
          );
          final cid = item.contentId!;
          storage.unreadableContent = cid;
          const checkpoint = 'cloud.last_verify.v1';
          final incompatible = await service.importContent(
            name: 'incompatible.bin',
            size: bytes.length,
            readRange: _reader(bytes),
          );
          final incompatibleId = incompatible.contentId!;
          final oversized = Uint8List.fromList([...bytes, 7]);
          await storage.deleteStoredFile(incompatibleId);
          await storage.storeFilePiece(
            incompatibleId,
            0,
            1,
            ContentManifest.defaultPieceSize,
            oversized.length,
            oversized,
          );

          final initial = await nextCheck();
          expect(initial.delay, retryDelay);
          initial.run();
          final retry = await nextCheck();
          expect(retry.delay, retryDelay);
          expect(await storage.getSetting(checkpoint), isNull);
          expect(await storage.loadFile(cid), orderedEquals(bytes));
          expect(await storage.hasFile('mf:$cid'), isTrue);
          expect(service.replicaCount(item), 1);

          await expectLater(
            service.verifyItem(item, repair: true),
            throwsA(same(_CloudVerificationStorage.refusal)),
          );
          storage.unreadableContent = null;
          retry.run();
          expect((await nextCheck()).delay, dailyDelay);
          expect(await storage.getSetting(checkpoint), isNotNull);
          expect(await service.verifyItem(item), isTrue);
          expect(service.replicaCount(incompatible), 0);
          expect(await storage.loadFile(incompatibleId), oversized);
          expect(sync.fetches, isEmpty);
        } finally {
          await service.close();
          await storage.close();
        }
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, delay, callback) {
          final timer = parent.createTimer(zone, delay, callback);
          if (delay == retryDelay || delay == dailyDelay) {
            armed.complete((
              delay: delay,
              run: () {
                timer.cancel();
                callback();
              },
            ));
          }
          return timer;
        },
      ),
    );
  });

  test(
    'failed verification with a missing manifest preserves the file',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final bytes = _bytes(1024);
      final item = await service.importContent(
        name: 'kept.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      final cid = item.contentId!;
      await storage.deleteStoredFile('mf:$cid');

      await expectLater(
        service.verifyItem(item, repair: true),
        throwsA(isA<CloudManifestUnavailable>()),
      );
      expect(await storage.loadFile(cid), orderedEquals(bytes));
      expect(sync.fetches, isEmpty);
    },
  );

  test(
    'cloud deletion covers every known branch and survives restore',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      CloudService open() => CloudService(
        storage,
        _FakeSync(_id(1))..connected = false,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(1000),
        integrityChecks: false,
      );
      CloudItem note(String byte, int revision, int timestamp) => CloudItem(
        id: 'note_1',
        kind: CloudItemKind.note,
        name: 'Note',
        contentId: byte * 64,
        size: 1,
        createdAtMs: 1,
        modifiedAtMs: timestamp,
        revision: revision,
        deleted: false,
        parentContentIds: ['a' * 64],
      );
      final recent = note('b', 2, 900);
      final deeper = note('c', 4, 899);
      final stale = note('d', 4, 1200);
      final service = open();
      addTearDown(service.close);
      await service.adoptArchivedCloudEvents([
        recent.toEvent(),
        deeper.toEvent(),
      ]);
      expect((await service.listItems()).single.contentId, recent.contentId);
      await service.deleteItem(recent.id);
      expect(
        (await service.listItems(includeDeleted: true)).single.revision,
        5,
      );
      await service.adoptArchivedCloudEvents([stale.toEvent()]);
      expect(await service.listItems(), isEmpty);
      expect(await service.restoreItem(recent.id), isTrue);
      expect(
        (await service.archivableCloudEvents())
            .map(CloudItem.fromEvent)
            .whereType<CloudItem>()
            .where((item) => item.deleted)
            .single
            .revision,
        5,
      );
      await service.close();

      final restarted = open();
      addTearDown(restarted.close);
      await restarted.adoptArchivedCloudEvents([stale.toEvent()]);
      final restored = (await restarted.listItems()).single;
      expect(restored.contentId, recent.contentId);
      expect(
        restarted.noteHeads(restored).map((head) => head.contentId),
        unorderedEquals([recent.contentId, deeper.contentId]),
      );
    },
  );

  test(
    'trash retains every note branch across a restart and an archive',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final anotherStorage = FakeHvContainer().storage();
      await anotherStorage.open(password: 'pw', createIfMissing: true);
      addTearDown(anotherStorage.close);
      final sync = _FakeSync(_id(1));
      var clock = 5000;
      CloudService open(HiddenVolumeStorage storage, _FakeSync sync) =>
          CloudService(
            storage,
            sync,
            contentReceived: const Stream.empty(),
            now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
            newId: () => 'note_in_trash',
            integrityChecks: false,
          );
      final cloud = open(storage, sync);
      addTearDown(cloud.close);
      final root = await cloud.saveTextNote(title: 'Branches', body: 'root');
      final left = await cloud.saveTextNote(
        itemId: root.id,
        expectedRevision: root.revision,
        expectedContentId: root.contentId,
        title: 'Branches',
        body: 'left version',
      );
      final rightBody = Uint8List.fromList(utf8.encode('right version'));
      final manifest = ContentManifest.fromBytes('Branches', rightBody);
      await storage.storeFile(manifest.contentId, rightBody);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final right = CloudItem(
        id: root.id,
        kind: CloudItemKind.note,
        name: root.name,
        contentId: manifest.contentId,
        size: rightBody.length,
        createdAtMs: root.createdAtMs,
        modifiedAtMs: left.modifiedAtMs + 1,
        revision: left.revision,
        deleted: false,
        parentContentIds: [root.contentId!],
      );
      await cloud.adoptArchivedCloudEvents([right.toEvent()]);
      final heads = cloud.noteHeads((await cloud.listItems()).single);
      final contentIds = {left.contentId!, right.contentId!};
      expect(heads.map((head) => head.contentId).toSet(), contentIds);

      await cloud.deleteItem(root.id);
      expect(await cloud.listItems(), isEmpty);
      expect(await cloud.trashedItems(), hasLength(1));
      final refs = await storage.sharedContentReferenceSnapshot();
      expect(refs.complete, isTrue);
      expect(refs.referencedContentIds, containsAll(contentIds));
      expect(refs.referencedContentIds, isNot(contains(root.contentId)));

      final archivedRows = await cloud.archivableCloudEvents();
      for (final cid in contentIds) {
        for (final key in [cid, 'mf:$cid']) {
          await anotherStorage.storeFile(key, (await storage.loadFile(key))!);
        }
      }
      await cloud.close();
      final restarted = open(storage, _FakeSync(_id(1)));
      addTearDown(restarted.close);
      final imported = open(
        anotherStorage,
        _FakeSync(_id(2))..connected = false,
      );
      addTearDown(imported.close);
      final decodedRows = [
        for (final row in archivedRows)
          DeviceSyncEvent.fromBody(row.toBody(), requireV1: true)!,
      ];
      expect(await imported.adoptArchivedCloudEvents(decodedRows), 3);
      expect(await imported.adoptArchivedCloudEvents(decodedRows), 0);
      expect(await imported.listItems(), isEmpty);

      // A concurrent edit can bring the note back before this device undoes
      // its local deletion. Restoring the trash must preserve that edit too.
      final remoteBody = Uint8List.fromList(utf8.encode('remote version'));
      final remoteManifest = ContentManifest.fromBytes(root.name, remoteBody);
      await anotherStorage.storeFile(remoteManifest.contentId, remoteBody);
      await anotherStorage.storeFile(
        'mf:${remoteManifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(remoteManifest.toJson()))),
      );
      final current = CloudItem(
        id: root.id,
        kind: CloudItemKind.note,
        name: root.name,
        contentId: remoteManifest.contentId,
        size: remoteBody.length,
        createdAtMs: root.createdAtMs,
        modifiedAtMs: right.modifiedAtMs + 100,
        revision: 4,
        deleted: false,
        parentContentIds: [right.contentId!],
      );
      await imported.adoptArchivedCloudEvents([current.toEvent()]);

      for (final restoredCloud in [restarted, imported]) {
        expect(await restoredCloud.restoreItem(root.id), isTrue);
        if (restoredCloud == imported) {
          await restoredCloud.adoptArchivedCloudEvents([current.toEvent()]);
        }
        final restored = (await restoredCloud.listItems()).single;
        final restoredHeads = restoredCloud.noteHeads(restored);
        expect(restored.contentId, right.contentId);
        expect(restoredHeads.map((head) => head.contentId).toSet(), {
          ...contentIds,
          if (restoredCloud == imported) current.contentId,
        });
        expect(
          {
            for (final head in restoredHeads)
              await restoredCloud.loadTextNote(head),
          },
          {
            'left version',
            'right version',
            if (restoredCloud == imported) 'remote version',
          },
        );
      }

      await restarted.deleteItem(root.id);
      expect(await restarted.purgeItem(root.id), isTrue);
      expect(
        (await storage.sharedContentReferenceSnapshot()).referencedContentIds
            .intersection(contentIds),
        isEmpty,
      );
    },
  );

  test(
    'deleting moves the row to the trash and restore brings it back',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      var clock = 5000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'undo_me',
      );
      final bytes = _bytes(600);
      final item = await service.importContent(
        name: 'undo.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );

      final downloads = AttachmentDownloads(storage);
      final original = await downloads.open(item.contentId!);
      expect(original, isNotNull);
      await service.deleteItem(item.id);
      expect(await original!.read(0, 1), isNull);
      expect(await downloads.open(item.contentId!), isNull);
      expect(
        (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
        contains(item.contentId),
      );

      expect(await service.listItems(), isEmpty);
      final trashed = await service.trashedItems();
      expect(trashed.single.item.id, item.id);
      expect(trashed.single.item.name, 'undo.bin');

      // The trash is this device's undo buffer: the tombstone replicates, the
      // trash row must not, or every other device would resurrect the item.
      expect(
        sync.rows.any(
          (row) => row.event.key.startsWith(CloudTrashEntry.keyPrefix),
        ),
        isFalse,
        reason: 'a trash row must never reach the device group',
      );

      expect(await service.restoreItem(item.id), isTrue);
      expect(await downloads.open(item.contentId!), isNotNull);
      expect(await service.trashedItems(), isEmpty);
      final restored = (await service.listItems()).single;
      expect(restored.id, item.id);
      expect(restored.name, 'undo.bin');
      expect(restored.contentId, item.contentId);
      expect(
        await service.readContentRange(restored, 0, bytes.length),
        bytes,
        reason: 'restore is worthless if the bytes went with the tombstone',
      );
      expect(await service.restoreItem(item.id), isFalse);

      await service.close();
      await storage.close();
    },
  );

  for (final operation in ['delete', 'restore', 'purge', 'empty']) {
    test(
      'a refused $operation leaves cloud data and trash retryable',
      () async {
        final storage = _CloudIndexWriteGate();
        await storage.open(password: 'pw', createIfMissing: true);
        addTearDown(storage.close);
        CloudService open() => CloudService(
          storage,
          _FakeSync(_id(1))..connected = false,
          contentReceived: const Stream.empty(),
          integrityChecks: false,
        );

        final service = open();
        addTearDown(service.close);
        final item = await service.saveTextNote(
          title: 'Document',
          body: 'Original',
        );
        if (operation != 'delete') await service.deleteItem(item.id);
        final second = await service.saveTextNote(
          title: 'Keep',
          body: 'Second',
        );
        await service.deleteItem(second.id);

        Future<Object?> mutate() async => switch (operation) {
          'delete' => await service.deleteItem(item.id).then((_) => true),
          'restore' => await service.restoreItem(item.id),
          'purge' => await service.purgeItem(item.id),
          _ => await service.emptyTrash(),
        };

        Future<Map<String, Set<String>>> view(CloudService cloud) async => {
          'live': {for (final item in await cloud.listItems()) item.id},
          'trash': {
            for (final entry in await cloud.trashedItems()) entry.item.id,
          },
        };
        final before = await view(service);
        const noSpace = FileSystemException(
          'write failed',
          '/storage/cloud-index',
          OSError('No space left on device', 28),
        );
        final writing = Completer<void>();
        final refuse = Completer<void>();
        storage.beforePublish = () async {
          writing.complete();
          await refuse.future;
          throw noSpace;
        };
        final refused = expectLater(mutate(), throwsA(same(noSpace)));
        await writing.future;
        try {
          expect(await view(service), before);
        } finally {
          refuse.complete();
          await refused;
        }

        expect(await view(service), before);
        final refs = await storage.sharedContentReferenceSnapshot();
        expect(
          refs.referencedContentIds,
          containsAll([item.contentId, second.contentId]),
        );

        expect(await mutate(), operation == 'empty' ? 2 : true);
        final after = <String, Set<String>>{
          'live': {if (operation == 'restore') item.id},
          'trash': {
            if (operation != 'empty') second.id,
            if (operation == 'delete') item.id,
          },
        };
        expect(await view(service), after);
        await service.close();

        final reopened = open();
        addTearDown(reopened.close);
        expect(await view(reopened), after);
        if (operation == 'restore') {
          expect(
            await reopened.loadTextNote((await reopened.listItems()).single),
            'Original',
          );
        }
      },
    );
  }

  test(
    'a trashed row keeps this device claiming the copy it still holds',
    () async {
      // Reconcile retires claims about content no surviving revision references.
      // A trashed row is such a reference -- the bytes are still here, which is
      // the whole reason restore works -- so dropping its claim would make the
      // device under-report its copies and the file look like it has none.
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      var clock = 9000;
      CloudService open() => CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'claimed',
      );

      final first = open();
      final bytes = _bytes(400);
      final item = await first.importContent(
        name: 'claimed.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      expect(first.replicaCount(item), 1);
      await first.deleteItem(item.id);
      await first.close();

      final second = open();
      await second.start();
      expect(await second.restoreItem(item.id), isTrue);
      final restored = (await second.listItems()).single;
      expect(
        second.replicaCount(restored),
        1,
        reason: 'the copy never left this device, so the claim must not either',
      );
      await second.close();
      await storage.close();
    },
  );

  test('a restored row outlives the tombstone that retired it', () async {
    // foldCloudItems absorbs any live row whose revision sits below the
    // highest tombstone for that id -- that guard is what stops a stale
    // replica from resurrecting a deleted file. A restore therefore has to
    // land ABOVE the tombstone; republished at its old revision it looks
    // exactly like such a stale row and is swallowed on the next fold, so the
    // file would come back in the UI and then quietly disappear again.
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    var clock = 7000;
    CloudService open() => CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'survivor',
    );

    final first = open();
    final bytes = _bytes(300);
    final item = await first.importContent(
      name: 'survivor.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    await first.deleteItem(item.id);
    expect(await first.restoreItem(item.id), isTrue);
    await first.close();

    final second = open();
    await second.start();
    final rows = await second.listItems();
    expect(
      rows.map((row) => row.id),
      [item.id],
      reason: 'the fold must not absorb the restore as a stale resurrection',
    );
    expect(rows.single.contentId, item.contentId);
    await second.close();
    await storage.close();
  });

  test(
    'tombstone converges and is retained in deniable materialized index',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'delete_me',
      );
      final bytes = _bytes(3);
      final item = await service.importContent(
        name: 'delete.bin',
        size: bytes.length,
        readRange: _reader(bytes),
      );
      await service.deleteItem(item.id);
      expect(await service.listItems(), isEmpty);
      expect(await storage.hasFile(item.contentId!), isTrue);
      expect(await storage.hasFile('mf:${item.contentId}'), isTrue);
      expect(
        (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
        contains(item.contentId),
        reason: 'the trash keeps the bytes reachable until it is released',
      );
      expect(await service.purgeItem(item.id), isTrue);
      expect(
        (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
        isNot(contains(item.contentId)),
      );
      final all = await service.listItems(includeDeleted: true);
      expect(all.single.deleted, isTrue);
      final active = await storage.getSetting('cloud.index.v1.active');
      final raw = utf8.decode(
        (await storage.loadFile('cloud.index.v1.$active.p0'))!,
      );
      final rows = jsonDecode(raw) as List;
      expect(
        CloudItem.fromEvent(
          DeviceSyncEvent.fromBody(rows.single as String)!,
        )?.deleted,
        isTrue,
      );
      await service.close();
      await storage.close();
    },
  );

  test('global roots preserve a cid shared by another live item', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final ids = ['first', 'second'].iterator;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(100),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
    );
    final bytes = _bytes(32);
    final first = await service.importContent(
      name: 'same.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    final second = await service.importContent(
      name: 'same.bin',
      size: bytes.length,
      readRange: _reader(bytes),
    );
    expect(second.contentId, first.contentId);

    await service.deleteItem(first.id);
    expect(await storage.hasFile(first.contentId!), isTrue);
    expect(
      (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
      contains(first.contentId),
    );
    await service.deleteItem(second.id);
    expect(await storage.hasFile(first.contentId!), isTrue);
    expect(await service.emptyTrash(), 2);
    expect(
      (await storage.sharedContentReferenceSnapshot()).referencedContentIds,
      isNot(contains(first.contentId)),
    );

    await service.close();
    await storage.close();
  });

  test(
    'a refused sync write stays invisible until the next publication',
    () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final sync = _FakeSync(_id(1))..connected = false;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(service.close);
      final folder = await service.createFolder('Local');
      final remote = CloudFolder(
        id: folder.id,
        name: 'Remote',
        createdAtMs: folder.createdAtMs,
        modifiedAtMs: folder.modifiedAtMs + 1,
        revision: folder.revision + 1,
        deleted: false,
      );

      final writing = Completer<void>();
      final release = Completer<void>();
      storage.beforePublish = () async {
        writing.complete();
        await release.future;
        throw StateError('cloud index write refused');
      };
      sync.rows.add((event: remote.toEvent(), author: _id(2)));
      sync.controller.add(null);
      await writing.future;
      try {
        expect(service.listFolders().single.name, 'Local');
      } finally {
        release.complete();
      }

      // A separate successful commit cannot pick up the rejected remote edit.
      final independent = await service.createFolder('Independent');
      expect(service.listFolders().map((folder) => folder.name), [
        independent.name,
        'Local',
      ]);

      var claimsRefused = 0;
      storage.beforeClaimPublish = () async {
        claimsRefused++;
        throw StateError('cloud claim write refused');
      };
      final retried = service.watchFolders().firstWhere(
        (folders) => folders.any((folder) => folder.name == remote.name),
      );
      sync.controller.add(null);
      expect(await retried.timeout(const Duration(seconds: 5)), hasLength(2));
      expect(claimsRefused, 1);
    },
  );

  for (final operation in [
    'create folder',
    'rename folder',
    'move folder',
    'delete folder',
    'move note',
    'rename file',
  ]) {
    test('a refused $operation stays invisible and can be retried', () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      CloudService open() => CloudService(
        storage,
        _FakeSync(_id(1))..connected = false,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );

      final service = open();
      addTearDown(service.close);
      final folder = await service.createFolder('Original folder');
      final target = await service.createFolder('Destination');
      final note = await service.saveTextNote(title: 'Note', body: 'Original');
      final file = await service.importContent(
        name: 'before.bin',
        size: 3,
        readRange: _reader(_bytes(3)),
      );
      Future<void> mutate() async {
        switch (operation) {
          case 'create folder':
            await service.createFolder('New folder');
          case 'rename folder':
            await service.renameFolder(folder.id, 'Renamed folder');
          case 'move folder':
            await service.moveFolder(folder.id, target.id);
          case 'delete folder':
            await service.deleteFolder(folder.id);
          case 'move note':
            await service.moveItemToFolder(note.id, target.id);
          case 'rename file':
            await service.renameItem(file.id, 'after.bin');
        }
      }

      Future<Set<String>> rows(CloudService cloud) async => {
        for (final row in await cloud.archivableCloudEvents()) row.toBody(),
      };
      final before = await rows(service);
      final writing = Completer<void>();
      final release = Completer<void>();
      const noSpace = FileSystemException(
        'write failed',
        '/storage/cloud-index',
        OSError('No space left on device', 28),
      );
      storage.beforePublish = () async {
        writing.complete();
        await release.future;
        throw noSpace;
      };
      final rejected = expectLater(mutate(), throwsA(same(noSpace)));
      await writing.future;
      try {
        expect(await rows(service), before);
      } finally {
        release.complete();
        await rejected;
      }
      expect(await rows(service), before);

      await mutate();
      final after = await rows(service);
      expect(after, isNot(before));
      await service.close();
      final reopened = open();
      addTearDown(reopened.close);
      await reopened.start();
      expect(await rows(reopened), after);
    });
  }

  test('folder lifecycle persists, syncs, and survives a restart', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    var clock = 10000;
    final ids = ['folder-a', 'note-a'].iterator;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );

    final folder = await service.createFolder('  Работа  ');
    expect(folder.name, 'Работа');
    expect(service.listFolders().single.id, folder.id);
    expect(
      sync.rows.where((row) => row.event.kind == DeviceSyncKind.cloudFolder),
      hasLength(1),
      reason: 'folder rows travel the signed device-group log',
    );

    final note = await service.saveTextNote(
      title: 'In folder',
      body: 'text',
      folderId: folder.id,
    );
    expect(note.folderId, folder.id);

    final renamed = await service.renameFolder(folder.id, 'Личное');
    expect(renamed.revision, 2);

    // A second service over the same storage sees folders and assignment.
    await service.close();
    final restarted = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      integrityChecks: false,
    );
    await restarted.start();
    expect(restarted.listFolders().single.name, 'Личное');
    final reloaded = (await restarted.listItems()).single;
    expect(reloaded.folderId, folder.id);
    expect(restarted.effectiveFolderId(reloaded), folder.id);
    await restarted.close();
    await storage.close();
  });

  test(
    'deleting a folder reassigns documents to root without rewrites',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      var clock = 20000;
      final ids = ['folder-b', 'file-b'].iterator;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () {
          ids.moveNext();
          return ids.current;
        },
        integrityChecks: false,
      );
      final folder = await service.createFolder('Docs');
      final bytes = _bytes(16);
      final file = await service.importContent(
        name: 'doc.bin',
        size: bytes.length,
        readRange: _reader(bytes),
        folderId: folder.id,
      );
      expect(service.effectiveFolderId(file), folder.id);

      final itemRowsBefore = sync.rows
          .where((row) => row.event.kind == DeviceSyncKind.cloudEntry)
          .length;
      await service.deleteFolder(folder.id);
      expect(service.listFolders(), isEmpty);
      final current = (await service.listItems()).single;
      expect(current.deleted, isFalse, reason: 'the document is never lost');
      expect(current.folderId, folder.id, reason: 'row is not rewritten');
      expect(
        service.effectiveFolderId(current),
        isNull,
        reason: 'dangling folder resolves to root at view time',
      );
      expect(
        sync.rows
            .where((row) => row.event.kind == DeviceSyncKind.cloudEntry)
            .length,
        itemRowsBefore,
        reason: 'folder delete must not repost item rows (no LWW clobber)',
      );

      // Tombstone wins the fold against the stale upsert on a fresh merge.
      final folded = foldCloudFolders([for (final row in sync.rows) row.event]);
      expect(folded[folder.id]?.deleted, isTrue);

      await expectLater(
        service.moveItemToFolder(current.id, folder.id),
        throwsA(isA<StateError>()),
      );
      await service.close();
      await storage.close();
    },
  );

  test('moves are metadata-only and remote folders reconcile in', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    var clock = 30000;
    final ids = ['folder-c', 'note-c'].iterator;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    final folder = await service.createFolder('Target');
    final note = await service.saveTextNote(title: 'Movable', body: 'v1');
    expect(note.folderId, isNull);

    final moved = await service.moveItemToFolder(note.id, folder.id);
    expect(moved.folderId, folder.id);
    expect(moved.revision, note.revision, reason: 'move is metadata-only');
    expect(moved.contentId, note.contentId);

    // The open-editor optimistic check still matches after a move, and the
    // edit keeps the note in its folder.
    final edited = await service.saveTextNote(
      itemId: note.id,
      expectedRevision: note.revision,
      expectedContentId: note.contentId,
      title: 'Movable',
      body: 'v2',
    );
    expect(edited.folderId, folder.id, reason: 'edits keep the folder');
    expect(edited.revision, note.revision + 1);

    // A folder authored on another device appears after reconcile.
    final remoteFolder = CloudFolder(
      id: 'remote-folder',
      name: 'From phone',
      createdAtMs: clock,
      modifiedAtMs: clock + 1,
      revision: 1,
      deleted: false,
    );
    sync.rows.add((event: remoteFolder.toEvent(), author: _id(2)));
    sync.controller.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(
      service.listFolders().map((entry) => entry.id),
      containsAll(['folder-c', 'remote-folder']),
    );
    await service.close();
    await storage.close();
  });

  test('folder tree: nesting, moves, subtree guard and breadcrumbs', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    var clock = 60000;
    final ids = ['tree-a', 'tree-b', 'tree-c', 'tree-note'].iterator;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    final a = await service.createFolder('A');
    final b = await service.createFolder('B', parentId: a.id);
    final c = await service.createFolder('C', parentId: b.id);
    expect(b.parentId, a.id);
    expect(service.childFolders(null).map((f) => f.id), [a.id]);
    expect(service.childFolders(a.id).map((f) => f.id), [b.id]);
    expect(service.folderPath(c.id).map((f) => f.name), ['A', 'B', 'C']);

    // Rename keeps the folder where it lives.
    final renamed = await service.renameFolder(b.id, 'B2');
    expect(renamed.parentId, a.id);

    // The local guard refuses self and own-subtree destinations.
    await expectLater(
      service.moveFolder(a.id, a.id),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      service.moveFolder(a.id, c.id),
      throwsA(isA<ArgumentError>()),
    );

    // A legal move re-parents the subtree.
    final movedC = await service.moveFolder(c.id, a.id);
    expect(movedC.parentId, a.id);
    expect(
      service.childFolders(a.id).map((f) => f.id),
      containsAll([b.id, c.id]),
    );

    // Deleting the middle folder lifts its contents to the nearest LIVE
    // ancestor: the note inside B2 and nothing is rewritten.
    final note = await service.saveTextNote(
      title: 'inside B2',
      body: 'x',
      folderId: b.id,
    );
    await service.deleteFolder(b.id);
    final row = (await service.listItems()).single;
    expect(row.folderId, b.id, reason: 'item row untouched');
    expect(
      service.effectiveFolderId(row),
      a.id,
      reason: 'item lifts to the nearest live ancestor, not the root',
    );
    expect(note.folderId, b.id);
    await service.close();
    await storage.close();
  });

  test('a cross-device parent cycle is broken deterministically', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    var clock = 70000;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      integrityChecks: false,
    );
    await service.start();
    // Two devices concurrently move A under B and B under A; the merged
    // fold weaves a live cycle no local guard could see.
    final cycleA = CloudFolder(
      id: 'cycle-aaa',
      name: 'A',
      createdAtMs: 1,
      modifiedAtMs: 100,
      revision: 2,
      deleted: false,
      parentId: 'cycle-bbb',
    );
    final cycleB = CloudFolder(
      id: 'cycle-bbb',
      name: 'B',
      createdAtMs: 1,
      modifiedAtMs: 101,
      revision: 2,
      deleted: false,
      parentId: 'cycle-aaa',
    );
    sync.rows.add((event: cycleA.toEvent(), author: _id(2)));
    sync.rows.add((event: cycleB.toEvent(), author: _id(3)));
    sync.controller.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    final parents = service.effectiveFolderParents();
    expect(
      parents['cycle-aaa'],
      isNull,
      reason: 'the smallest id of the cycle is promoted to the root',
    );
    expect(parents['cycle-bbb'], 'cycle-aaa');
    expect(service.childFolders(null).map((f) => f.id), ['cycle-aaa']);
    expect(service.childFolders('cycle-aaa').map((f) => f.id), ['cycle-bbb']);
    await service.close();
    await storage.close();
  });

  test(
    'a remote move with a newer clock cannot resurrect a deleted item',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      var clock = 50000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'gone-note',
        integrityChecks: false,
      );
      final note = await service.saveTextNote(title: 'Gone', body: 'v1');
      await service.deleteItem(note.id);
      expect(await service.listItems(), isEmpty);

      // Another device moved the note into a folder while offline, with a
      // wall clock AHEAD of the deletion. The tombstone must absorb it.
      final remoteMove = note.movedToFolder('some-folder', clock + 5000);
      sync.rows.add((event: remoteMove.toEvent(), author: _id(2)));
      sync.controller.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(await service.listItems(), isEmpty);
      final all = await service.listItems(includeDeleted: true);
      expect(all.single.deleted, isTrue);
      await service.close();
      await storage.close();
    },
  );

  test(
    'file rename is metadata-only and refuses notes and bad names',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      var clock = 90000;
      final ids = ['folder-e', 'file-e', 'note-e'].iterator;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () {
          ids.moveNext();
          return ids.current;
        },
        integrityChecks: false,
      );
      final folder = await service.createFolder('Docs');
      final bytes = _bytes(24);
      final file = await service.importContent(
        name: 'old-name.bin',
        size: bytes.length,
        readRange: _reader(bytes),
        folderId: folder.id,
      );

      final renamed = await service.renameItem(file.id, '  new-name.bin  ');
      expect(renamed.name, 'new-name.bin');
      expect(renamed.folderId, folder.id, reason: 'rename keeps the folder');
      expect(renamed.contentId, file.contentId);
      expect(
        renamed.revision,
        file.revision,
        reason: 'rename is metadata-only',
      );
      expect(renamed.modifiedAtMs, greaterThan(file.modifiedAtMs));
      expect((await service.listItems()).single.name, 'new-name.bin');
      expect(
        sync.rows
            .where((row) => row.event.kind == DeviceSyncKind.cloudEntry)
            .map((row) => CloudItem.fromEvent(row.event)?.name),
        contains('new-name.bin'),
        reason: 'the renamed row travels the signed device-group log',
      );

      await expectLater(
        service.renameItem(file.id, '   '),
        throwsArgumentError,
      );
      await expectLater(
        service.renameItem(file.id, 'x' * 513),
        throwsArgumentError,
      );

      final note = await service.saveTextNote(title: 'Note', body: 'x');
      await expectLater(
        service.renameItem(note.id, 'not-a-file'),
        throwsA(isA<StateError>()),
        reason: 'notes rename through the editor, never through renameItem',
      );

      await service.deleteItem(file.id);
      await expectLater(
        service.renameItem(file.id, 'zombie.bin'),
        throwsA(isA<StateError>()),
      );
      await service.close();
      await storage.close();
    },
  );

  test(
    'a concurrent edit is not clobbered by a folder move that wins LWW',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      var clock = 40000;
      final ids = ['folder-d', 'note-d'].iterator;
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () {
          ids.moveNext();
          return ids.current;
        },
        integrityChecks: false,
      );
      final folder = await service.createFolder('Race');
      final note = await service.saveTextNote(title: 'Raced', body: 'v1');
      // The local move happens with a LATER wall clock than the remote edit.
      clock += 1000;
      final moved = await service.moveItemToFolder(note.id, folder.id);

      // Another device edited the same note offline before the move's ts.
      final remoteEdit = CloudItem(
        id: note.id,
        kind: CloudItemKind.note,
        name: 'Raced',
        contentId: List.filled(64, 'e').join(),
        size: 9,
        mime: 'text/plain; charset=utf-8',
        createdAtMs: note.createdAtMs,
        modifiedAtMs: moved.modifiedAtMs - 500,
        revision: note.revision + 1,
        deleted: false,
        parentContentIds: [note.contentId!],
      );
      sync.rows.add((event: remoteEdit.toEvent(), author: _id(2)));
      sync.controller.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 400));

      final winner = (await service.listItems()).single;
      expect(
        winner.contentId,
        remoteEdit.contentId,
        reason: 'reconcile promotes the DAG head over the stale metadata row',
      );
      expect(
        winner.folderId,
        folder.id,
        reason: 'the promoted head carries the move destination',
      );
      expect(winner.revision, remoteEdit.revision);
      await service.close();
      await storage.close();
    },
  );

  test(
    'usage folds this disk, the whole index and every device that holds',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final self = _id(1);
      final sibling = _id(2);
      // The sibling advertises the item before we create it locally, which is the
      // ordinary case after a sync: its claim carries the size, so answering
      // "what is that device holding" costs no round trip to it.
      final sync = _FakeSync(
        self,
        seed: [
          (
            event: CloudReplicaClaim(
              itemId: 'note-1',
              deviceId: sibling,
              contentId: 'c' * 64,
              present: true,
              verifiedAtMs: 900,
              size: 4096,
            ).toEvent(),
            author: sibling,
          ),
        ],
      );
      final received = StreamController<String>.broadcast();
      var clock = 1000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'note-1',
        integrityChecks: false,
      );

      final note = await service.saveTextNote(title: 'n', body: 'a body');
      final usage = await service.usage();

      expect(usage.logicalItems, 1);
      expect(usage.logicalBytes, note.size);
      expect(
        usage.localBytes,
        note.size,
        reason: 'the bytes are on this disk, so they count against it',
      );
      expect(usage.localItems, 1);
      expect(usage.indexOnlyItems, 0);

      final devices = {for (final d in usage.devices) d.deviceId.hex: d};
      expect(
        devices.keys,
        containsAll([self.hex, sibling.hex]),
        reason: 'a sibling that claims a copy is part of the picture',
      );
      expect(devices[sibling.hex]!.bytes, 4096);
      expect(devices[sibling.hex]!.items, 1);
      expect(devices[sibling.hex]!.isSelf, isFalse);
      expect(devices[self.hex]!.isSelf, isTrue);

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test('a refused replication setting keeps the previous profile', () async {
    final storage = _CloudIndexWriteGate();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final service = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);
    await service.start();
    final refusal = StateError('replication setting refused');
    storage.beforeProfileWrite = () async {
      expect(service.profile.mode, CloudReplicationMode.indexOnly);
      throw refusal;
    };
    const requested = CloudReplicationProfile(mode: CloudReplicationMode.all);
    await expectLater(service.setProfile(requested), throwsA(same(refusal)));
    expect(service.profile.mode, CloudReplicationMode.indexOnly);
    await service.setProfile(requested);
    expect(service.profile.mode, CloudReplicationMode.all);

    final writing = Completer<void>();
    final release = Completer<void>();
    storage.beforeProfileWrite = () async {
      writing.complete();
      await release.future;
    };
    final changeMode = service.setReplicationMode(
      CloudReplicationMode.selected,
    );
    await writing.future;
    final select = service.setItemSelectedForReplication(
      'keep-local',
      selected: true,
    );
    try {
      await Future<void>.delayed(Duration.zero);
      expect(service.profile.mode, CloudReplicationMode.all);
      expect(service.profile.selectedItemIds, isEmpty);
    } finally {
      release.complete();
      await Future.wait([changeMode, select]);
    }
    expect(service.profile.mode, CloudReplicationMode.selected);
    expect(service.profile.selectedItemIds, {'keep-local'});
    await service.close();

    final reopened = CloudService(
      storage,
      _FakeSync(_id(1)),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(reopened.close);
    await reopened.start();
    expect(reopened.profile.mode, CloudReplicationMode.selected);
    expect(reopened.profile.selectedItemIds, {'keep-local'});
  });

  test(
    'a change made elsewhere stands out; our own and brand-new ones do not',
    () async {
      final storage = _CloudIndexWriteGate();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      var clock = 1000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'note-1',
        integrityChecks: false,
      );

      final mine = await service.saveTextNote(title: 'n', body: 'first');
      expect(
        service.changedElsewhere(mine),
        isFalse,
        reason: 'writing it here is not a change to be told about',
      );

      final edited = await service.saveTextNote(
        itemId: mine.id,
        expectedRevision: mine.revision,
        expectedContentId: mine.contentId,
        title: 'n',
        body: 'second',
      );
      expect(
        service.changedElsewhere(edited),
        isFalse,
        reason: 'our own later edit is still our own',
      );

      // The same item comes back a revision ahead without us touching it.
      final fromElsewhere = CloudItem.fromEvent(edited.toEvent())!;
      final remote = CloudItem(
        id: fromElsewhere.id,
        kind: fromElsewhere.kind,
        name: 'renamed over there',
        contentId: fromElsewhere.contentId,
        size: fromElsewhere.size,
        createdAtMs: fromElsewhere.createdAtMs,
        modifiedAtMs: fromElsewhere.modifiedAtMs + 1,
        revision: fromElsewhere.revision + 1,
        deleted: false,
      );
      expect(
        service.changedElsewhere(remote),
        isTrue,
        reason: 'it moved on after we last acknowledged it',
      );

      final refusal = StateError('view acknowledgement refused');
      storage.beforeSeenPublish = () async {
        expect(service.changedElsewhere(remote), isTrue);
        throw refusal;
      };
      await expectLater(service.markSeen(remote), throwsA(same(refusal)));
      expect(service.changedElsewhere(remote), isTrue);
      await service.markSeen(remote);
      await service.markSeen(mine);
      final saved = await readMaterializedView(
        key: 'cloud.seen.v1',
        getSetting: storage.getSetting,
        loadFile: storage.loadFile,
      );
      expect(jsonDecode(saved!), {remote.id: remote.revision});
      expect(
        service.changedElsewhere(remote),
        isFalse,
        reason: 'looking at it is acknowledging it',
      );

      // Something we have never acknowledged is new, not changed.
      final stranger = CloudItem(
        id: 'never-seen',
        kind: CloudItemKind.file,
        name: 'x',
        contentId: 'd' * 64,
        size: 1,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 7,
        deleted: false,
      );
      expect(service.changedElsewhere(stranger), isFalse);

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test(
    'an import-time preview is stored, replicated and survives a move',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final sync = _FakeSync(_id(1));
      final received = StreamController<String>.broadcast();
      var clock = 1000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'pic-1',
        integrityChecks: false,
      );

      final bytes = Uint8List.fromList(List.generate(4096, (i) => i & 0xff));
      final thumb = Uint8List.fromList(
        List.generate(128, (i) => (i * 3) & 0xff),
      );
      final item = await service.importContent(
        name: 'photo.jpg',
        size: bytes.length,
        mime: 'image/jpeg',
        readRange: (offset, length) async =>
            Uint8List.sublistView(bytes, offset, offset + length),
        thumbnail: thumb,
      );

      expect(item.thumbContentId, isNotNull);
      expect(await service.loadThumbnail(item), thumb);
      // Bytes alone are not enough to be a good neighbour: the serving side
      // refuses content it has no manifest for, so a preview stored without one
      // is held here and handed to nobody. Live cross-device verification is
      // what surfaced that; the fake fetch here always succeeds and cannot.
      expect(
        await storage.hasFile('mf:${item.thumbContentId}'),
        isTrue,
        reason: 'a preview without a manifest can never be served',
      );
      expect(
        CloudItem.fromEvent(item.toEvent())!.thumbContentId,
        item.thumbContentId,
        reason:
            'the preview travels with the row, so other devices learn of it',
      );

      // Moving must not cost the preview.
      final folder = await service.createFolder('Album');
      final moved = await service.moveItemToFolder(item.id, folder.id);
      expect(moved.thumbContentId, item.thumbContentId);

      // An oversized "preview" is refused rather than stored.
      final huge = Uint8List(CloudService.maxThumbnailBytes + 1);
      final second = await service.importContent(
        name: 'other.jpg',
        size: bytes.length,
        mime: 'image/jpeg',
        readRange: (offset, length) async =>
            Uint8List.sublistView(bytes, offset, offset + length),
        thumbnail: huge,
      );
      expect(second.thumbContentId, isNull);

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  for (final offset in clockStandOffsets) {
    test('preview retry follows elapsed time at ${offset}s', () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final self = _id(1);
      final sibling = _id(2);
      final sync = _FakeSync(self)
        ..memberList = [self, sibling]
        ..onFetch = (_) async => false;
      final base = DateTime.utc(2026, 12, 9, 12);
      var wall = base;
      var elapsed = base;
      final remote = CloudItem(
        id: 'preview',
        kind: CloudItemKind.file,
        name: 'photo.jpg',
        contentId: 'b' * 64,
        size: 4096,
        mime: 'image/jpeg',
        createdAtMs: base.millisecondsSinceEpoch,
        modifiedAtMs: base.millisecondsSinceEpoch,
        revision: 1,
        deleted: false,
        thumbContentId: 'a' * 64,
      );
      sync.rows.add((event: remote.toEvent(), author: sibling));
      final service = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        now: () => wall,
        retryNow: () => elapsed,
        integrityChecks: false,
      );
      try {
        expect(await service.ensureThumbnail(remote), isFalse);
        expect(sync.fetches, hasLength(1));

        elapsed = base.add(const Duration(seconds: 29));
        wall = elapsed.add(Duration(seconds: offset));
        expect(await service.ensureThumbnail(remote), isFalse);
        expect(sync.fetches, hasLength(1));

        elapsed = base.add(const Duration(seconds: 30));
        wall = elapsed.subtract(Duration(seconds: offset));
        sync.onFetch = (cid) async {
          await storage.storeFile(cid, _bytes(12));
          return true;
        };
        expect(await service.ensureThumbnail(remote), isTrue);
        expect(sync.fetches, hasLength(2));
      } finally {
        await service.close();
        await storage.close();
      }
    });
  }

  test(
    'a preview is pulled even on a device that keeps only the index',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final self = _id(1);
      final sibling = _id(2);
      final sync = _FakeSync(self)..memberList = [self, sibling];
      final received = StreamController<String>.broadcast();
      var clock = 1000;
      final service = CloudService(
        storage,
        sync,
        contentReceived: received.stream,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
        newId: () => 'pic-2',
        integrityChecks: false,
      );
      // "Index only" is a statement about CONTENT. A preview is a few kilobytes
      // and exists so this device can show what it is not storing.
      await service.setProfile(
        const CloudReplicationProfile(mode: CloudReplicationMode.indexOnly),
      );

      final thumbId = 'a' * 64;
      final remote = CloudItem(
        id: 'pic-2',
        kind: CloudItemKind.file,
        name: 'photo.jpg',
        contentId: 'b' * 64,
        size: 4096,
        mime: 'image/jpeg',
        createdAtMs: 900,
        modifiedAtMs: 900,
        revision: 1,
        deleted: false,
        thumbContentId: thumbId,
      );
      sync.rows.add((event: remote.toEvent(), author: sibling));

      sync.onFetch = (cid) async {
        await storage.storeFile(cid, _bytes(12));
        received.add(cid);
        return true;
      };
      expect(await service.ensureThumbnail(remote), isTrue);
      expect(
        sync.fetches.map((f) => f.$1),
        contains(thumbId),
        reason: 'the preview was asked for, not the file',
      );
      expect(
        sync.fetches.map((f) => f.$1),
        isNot(contains(remote.contentId)),
        reason: 'and the content this device declined to keep was left alone',
      );

      await service.close();
      await received.close();
      await storage.close();
    },
  );

  test('the holding device is told which previews it may serve', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = _id(1);
    final sibling = _id(2);
    final sync = _FakeSync(self)
      ..memberList = [self, sibling]
      ..enforceContentScope = true;
    final received = StreamController<String>.broadcast();
    var clock = 1000;
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'pic-3',
      integrityChecks: false,
    );

    final thumbId = 'c' * 64;
    final remote = CloudItem(
      id: 'pic-3',
      kind: CloudItemKind.file,
      name: 'photo.jpg',
      contentId: 'd' * 64,
      size: 4096,
      mime: 'image/jpeg',
      createdAtMs: 900,
      modifiedAtMs: 900,
      revision: 1,
      deleted: false,
      thumbContentId: thumbId,
    );
    sync.rows.add((event: remote.toEvent(), author: sibling));

    sync.onFetch = (cid) async {
      if (!(await sync.authorizedContent()).contains(cid)) return false;
      await storage.storeFile(cid, _bytes(12));
      received.add(cid);
      return true;
    };

    // Nothing in the device log names a preview: it is stored under its own
    // hash and no row carries it as an attachment. Unless this layer says so,
    // the holder refuses and the picture never crosses.
    expect(
      await service.ensureThumbnail(remote),
      isTrue,
      reason: 'the preview of a row in the index is servable',
    );
    expect(await sync.authorizedContent(), contains(thumbId));

    // The vouching is exactly as wide as the index and no wider.
    expect(
      await sync.authorizedContent(),
      isNot(contains('e' * 64)),
      reason: 'an id no row points at buys nothing',
    );

    // A tombstone withdraws it: a deleted row stops vouching for its preview.
    await service.deleteItem('pic-3');
    expect(
      await sync.authorizedContent(),
      isNot(contains(thumbId)),
      reason: 'the preview of a deleted row is no longer served',
    );

    await service.close();
    await received.close();
    await storage.close();
  });

  group('P2-21: a materialized view is paged, not one capped blob', () {
    test('an index larger than the store cap survives a restart', () async {
      // The bug: the view was ONE stored blob capped at ~3.6 MB, so a big
      // enough account made every later mutation fail and the device's idea of
      // it drift from the account.
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);

      // Long names so the encoded index crosses several pages without needing
      // thousands of items.
      final big = 'n' * 40000;
      for (var i = 0; i < 200; i++) {
        await storage.putSetting('unused.$i', 'x');
      }
      final payload = jsonEncode([
        for (var i = 0; i < 200; i++) {'id': 'item-$i', 'name': '$big-$i'},
      ]);
      expect(
        payload.length,
        greaterThan(kMaxStoredFileBytes),
        reason: 'the fixture must actually exceed the single-blob ceiling',
      );

      await writeMaterializedView(storage, 'cloud.test.v1', payload);
      final back = await readMaterializedView(
        key: 'cloud.test.v1',
        getSetting: storage.getSetting,
        loadFile: storage.loadFile,
      );

      expect(back, payload);
    });

    test('the page count is what makes a slot readable', () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);

      await writeMaterializedView(
        storage,
        'cloud.test.v1',
        jsonEncode([
          {'id': 'a'},
        ]),
      );
      final active = await storage.getSetting('cloud.test.v1.active');
      expect(await storage.getSetting('cloud.test.v1.$active.pages'), '1');
    });

    test('a slot missing a page is skipped, not read short', () async {
      // Returning the prefix would hand back a SHORTER index, which reconcile
      // reads as mass deletion rather than as a damaged slot.
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);

      final payload = jsonEncode([
        for (var i = 0; i < 40; i++) {'id': 'item-$i', 'name': 'x' * 40000},
      ]);
      await writeMaterializedView(storage, 'cloud.test.v1', payload);
      final active = await storage.getSetting('cloud.test.v1.active');
      final pages = int.parse(
        (await storage.getSetting('cloud.test.v1.$active.pages'))!,
      );
      expect(pages, greaterThan(1));
      await storage.deleteStoredFile('cloud.test.v1.$active.p${pages - 1}');

      expect(
        await readMaterializedView(
          key: 'cloud.test.v1',
          getSetting: storage.getSetting,
          loadFile: storage.loadFile,
        ),
        isNull,
      );
    });

    test('a legacy single-blob slot still loads after upgrade', () async {
      // An upgrade must not look like a wiped index: reconcile would then treat
      // every cloud item as new.
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);

      final legacy = jsonEncode([
        {'id': 'old-1'},
      ]);
      await storage.storeFile(
        'cloud.test.v1.a',
        Uint8List.fromList(utf8.encode(legacy)),
      );
      await storage.putSetting('cloud.test.v1.active', 'a');

      expect(
        await readMaterializedView(
          key: 'cloud.test.v1',
          getSetting: storage.getSetting,
          loadFile: storage.loadFile,
        ),
        legacy,
      );
    });

    test(
      'a view over quota is refused by name, not by PayloadTooLarge',
      () async {
        final container = FakeHvContainer();
        final storage = container.storage();
        await storage.open(password: 'pw', createIfMissing: true);

        expect(
          () => writeMaterializedView(
            storage,
            'cloud.test.v1',
            'x' * (kMaterializedViewMaxBytes + 1),
          ),
          throwsA(isA<StateError>()),
        );
      },
    );

    test('the pointer flips LAST, after every page and the page count', () {
      // The commit protocol is an ORDER, and an order is invisible in-process:
      // nothing crashes between two awaits, so no behavioural test can see it.
      // Record the calls instead. Flipping `active` early is the one reordering
      // that corrupts rather than merely fails — a slot that previously held
      // MORE pages would be read as fresh page 0 plus stale pages 1..n, a
      // document that parses and is wrong.
      final calls = <String>[];
      final settings = <String, String>{};

      return writeMaterializedViewWith(
        key: 'v',
        value: 'x' * (kMaterializedPageBytes * 2 + 5),
        getSetting: (k) async => settings[k],
        putSetting: (k, v) async {
          calls.add('set:$k');
          settings[k] = v;
        },
        storeFile: (id, _) async => calls.add('file:$id'),
        hasFile: (_) async => false,
      ).then((_) {
        expect(calls.last, 'set:v.active');
        expectBeforeIn(
          calls,
          'file:v.a.p2',
          'set:v.a.pages',
          reason: 'the page count must not appear before its last page',
        );
        expect(calls.where((c) => c.startsWith('file:')).toList(), [
          'file:v.a.p0',
          'file:v.a.p1',
          'file:v.a.p2',
        ]);
      });
    });
  });

  /// A close that lands while `start` is still running must not leave feeds
  /// attached to a closed service.
  ///
  /// `close` cancels the subscriptions once and sets the flag; `start`
  /// installs them AFTER two awaits. So a close in that window cancelled
  /// subscriptions that did not exist yet, and start then installed them on a
  /// service nobody will close again — a sync feed and a content feed still
  /// calling in, still scheduling reconciles, still writing (report9 X-15).
  ///
  /// The provider is written exactly this way — `unawaited(service.start())`
  /// with a `close()` on dispose — so an identity switch is the ordinary way
  /// to reach it, not a contrived one.
  test('a close during start leaves no feed attached', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _FakeSync(_id(1));
    final received = StreamController<String>.broadcast();
    addTearDown(received.close);
    final service = CloudService(
      storage,
      sync,
      contentReceived: received.stream,
      integrityChecks: false,
    );

    // Not awaited: start suspends on its first await and close runs inside it,
    // which is the interleaving under test.
    final starting = service.start();
    await service.close();
    await starting;

    expect(
      sync.controller.hasListener,
      isFalse,
      reason:
          'the sync feed is still attached to a closed service — every change '
          'schedules a reconcile on it for the rest of the session',
    );
    expect(
      received.hasListener,
      isFalse,
      reason: 'inbound content is still being handed to a closed service',
    );
    await storage.close();
  });
}
