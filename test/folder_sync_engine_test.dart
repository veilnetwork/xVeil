import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/folder_publication.dart';
import 'package:xveil/data/folder_scan.dart';
import 'package:xveil/data/storage/folder_sync_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/folder_sync.dart';
import 'package:xveil/state/folder_sync_engine.dart';

import 'support/fake_hv_container.dart';

/// A [RangeSource] over bytes the fake already holds.
RangeSource _sourceOf(Uint8List data) => RangeSource(
  size: data.length,
  read: (offset, length) async {
    if (offset >= data.length) return Uint8List(0);
    final end = offset + length;
    return Uint8List.sublistView(
      data,
      offset,
      end > data.length ? data.length : end,
    );
  },
);

/// Walk a range reader to the end — what the real sinks do.
Future<Uint8List> _drain(
  int size,
  Future<Uint8List> Function(int offset, int length) read,
) async {
  final out = BytesBuilder(copy: false);
  while (out.length < size) {
    final chunk = await read(out.length, size - out.length);
    if (chunk.isEmpty) break;
    out.add(chunk);
  }
  return out.toBytes();
}

class _FakeCloud implements FolderSyncCloud {
  final Map<String, RemoteFile> files = {};
  final Map<String, Uint8List> content = {};
  final List<String> calls = [];
  Object? failNextUpload;
  Future<void> Function()? uploadGate;
  Future<void> Function()? deleteGate;
  Future<void> Function()? listGate;

  @override
  Future<List<RemoteFile>> list(String? folderId) async {
    await listGate?.call();
    return files.values.toList();
  }

  @override
  Future<RemoteFile> upload({
    required String path,
    required String? folderId,
    required String? existingItemId,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readRange,
    void Function()? checkCurrent,
    void Function()? beforePublish,
  }) async {
    calls.add('upload:$path:${existingItemId ?? "new"}');
    await uploadGate?.call();
    final failure = failNextUpload;
    if (failure != null) {
      failNextUpload = null;
      throw failure;
    }
    // Pull through the range reader exactly as the real cloud does, so the
    // fake exercises the engine's streaming contract instead of a byte path
    // that no longer exists.
    final bytes = await _drain(size, readRange);
    beforePublish?.call();
    final id = existingItemId ?? 'item-$path';
    final stored = RemoteFile(
      path: path,
      itemId: id,
      contentId: 'cid-${utf8.decode(bytes)}',
      size: bytes.length,
      modifiedAtMs: 1,
    );
    files[path] = stored;
    content[id] = bytes;
    return stored;
  }

  @override
  Future<RangeSource?> openDownload(String itemId) async {
    calls.add('download:$itemId');
    final bytes = content[itemId];
    if (bytes == null) return null;
    return _sourceOf(bytes);
  }

  @override
  Future<void> delete(String itemId, {void Function()? beforeMutation}) async {
    await deleteGate?.call();
    beforeMutation?.call();
    calls.add('delete:$itemId');
    files.removeWhere((_, f) => f.itemId == itemId);
    content.remove(itemId);
  }

  @override
  Future<void> rename(
    String itemId,
    String path, {
    void Function()? beforeMutation,
  }) async {
    beforeMutation?.call();
    calls.add('rename:$itemId:$path');
    final old = files.entries.firstWhere((e) => e.value.itemId == itemId);
    files.remove(old.key);
    files[path] = RemoteFile(
      path: path,
      itemId: itemId,
      contentId: old.value.contentId,
      size: old.value.size,
      modifiedAtMs: old.value.modifiedAtMs,
    );
  }

  void seed(String path, String body) {
    final id = 'item-$path';
    files[path] = RemoteFile(
      path: path,
      itemId: id,
      contentId: 'cid-$body',
      size: body.length,
      modifiedAtMs: 1,
    );
    content[id] = Uint8List.fromList(utf8.encode(body));
  }
}

class _ProgressRepairCloud extends _FakeCloud implements FolderSyncRepairCloud {
  bool repairNeeded = false;
  bool repaired = false;
  Future<void> Function(void Function()?)? repairWork;

  @override
  Future<bool> needsRepair(RemoteFile expected) async => repairNeeded;

  @override
  Future<RemoteFile?> repair({
    required RemoteFile expected,
    required Future<Uint8List> Function(int, int) readRange,
    void Function()? beforePublish,
    void Function()? onProgress,
  }) async {
    await readRange(0, expected.size);
    await repairWork?.call(onProgress);
    beforePublish?.call();
    repaired = true;
    repairNeeded = false;
    return expected;
  }
}

class _FakeDisk implements FolderSyncDisk {
  final Map<String, String> files = {};
  final List<String> calls = [];
  bool truncated = false;
  bool rootMissing = false;
  List<String> unreadable = const [];

  /// Paths whose download refuses to publish — the real writer's behaviour
  /// when the remote copy stops being readable or the name is refused: the
  /// scratch file is dropped and the old file stays exactly as it was.
  Set<String> refuseWrites = const {};
  Object? writeError;

  FolderFsFailure? scanFailure;
  Future<void> Function()? scanGate;
  int scanCalls = 0;

  @override
  Future<FolderScan> scan(String root) async {
    scanCalls++;
    await scanGate?.call();
    if (scanFailure != null) throw scanFailure!;
    return FolderScan(
      files: [
        for (final entry in files.entries)
          LocalFile(
            path: entry.key,
            size: entry.value.length,
            modifiedAtMs: 100 + entry.value.length,
          ),
      ],
      unreadable: unreadable,
      truncated: truncated,
      rootMissing: rootMissing,
    );
  }

  @override
  Future<RangeSource?> openRead(String root, String path) async {
    final body = files[path];
    if (body == null) return null;
    return _sourceOf(Uint8List.fromList(utf8.encode(body)));
  }

  @override
  Future<bool> writeFrom(String root, String path, RangeSource source) async =>
      await _write(path, source) != null;

  Future<LocalFile?> _write(String path, RangeSource source) async {
    calls.add('write:$path');
    if (writeError case final error?) throw error;
    if (refuseWrites.contains(path)) {
      // Nothing is written and nothing is renamed: whatever was there stays.
      return null;
    }
    final bytes = await _drain(source.size, (o, l) async => (await source.read(o, l))!);
    final body = utf8.decode(bytes);
    files[path] = body;
    // This model publishes by one synchronous map assignment. Return its
    // stamp, never a later lookup which could observe a different mutation.
    return LocalFile(path: path, size: body.length, modifiedAtMs: 100 + body.length);
  }

  @override
  Future<LocalFile?> writeChecked(String root, String path, RangeSource source,
      {required LocalFile? expected}) async {
    if (!sameFolderSyncVersion(expected, await stat(root, path))) {
      throw const FolderSyncLocalChanged();
    }
    return _write(path, source);
  }

  @override
  Future<void> remove(
    String root,
    String path, {
    void Function()? beforeMutation,
  }) async {
    beforeMutation?.call();
    calls.add('remove:$path');
    files.remove(path);
  }

  @override
  Future<LocalFile?> stat(String root, String path) async {
    final body = files[path];
    return body == null
        ? null
        : LocalFile(
            path: path,
            size: body.length,
            modifiedAtMs: 100 + body.length,
          );
  }
}

void main() {
  late HiddenVolumeStorage storage;
  late FolderSyncStore store;
  late _FakeCloud cloud;
  late _FakeDisk disk;
  late FolderSyncEngine engine;
  const pair = FolderSyncPair(id: 'p1', localPath: '/local');

  setUp(() async {
    storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    store = FolderSyncStore(storage);
    cloud = _FakeCloud();
    disk = _FakeDisk();
    engine = FolderSyncEngine(cloud, disk, store, () => 7);
  });
  tearDown(() => storage.close());

  test('unreadable sync history does not perform file operations', () async {
    final raw = Uint8List.fromList(utf8.encode('{"base":[null]}'));
    await storage.storeFile('foldersync.state.v1:p1', raw);
    disk.files['new.txt'] = 'fixture';
    await expectLater(engine.runOnce(pair),
        throwsA(isA<FolderSyncMetadataUnreadable>()));
    expect(disk.calls, isEmpty);
    expect(cloud.calls, isEmpty);
    expect(await storage.loadFile('foldersync.state.v1:p1'), raw);
  });

  test(
    'timed out scans keep one worker and recover when it releases',
    () async {
      engine = FolderSyncEngine(
        cloud,
        disk,
        store,
        () => 7,
        scanTimeout: const Duration(milliseconds: 50),
      );
      disk.files['ready.txt'] = 'ready';
      final release = Completer<void>();
      disk.scanGate = () => release.future;
      try {
        final first = await engine
            .runOnce(pair)
            .timeout(const Duration(seconds: 2));
        expect(first.refusedReason, FolderSyncScanRefusal.busy.name);
        expect(
          (await engine.runOnce(pair)).refusedReason,
          FolderSyncScanRefusal.busy.name,
        );
        expect(disk.scanCalls, 1);
        expect(cloud.calls, isEmpty);
        release.complete();
        await pumpEventQueue();
        disk.scanGate = null;
        expect(
          (await engine.runOnce(pair)).applied.map((action) => action.path),
          ['ready.txt'],
        );
        expect(disk.scanCalls, 2);
      } finally {
        if (!release.isCompleted) release.complete();
        await pumpEventQueue();
      }
    },
  );

  test(
    'stalled cloud listing refuses a pass without changing the base',
    () async {
      engine = FolderSyncEngine(
        cloud,
        disk,
        store,
        () => 7,
        fileIdleTimeout: const Duration(milliseconds: 50),
      );
      disk.files['ready.txt'] = 'ready';
      final entered = Completer<void>();
      final release = Completer<void>();
      cloud.listGate = () async {
        entered.complete();
        await release.future;
      };
      final pass = engine.runOnce(pair);
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        final report = await pass.timeout(const Duration(seconds: 2));
        expect(report.isRefused, isTrue);
        expect(cloud.calls, isEmpty);
        expect(release.isCompleted, isFalse);
        release.complete();
        cloud.listGate = null;
        expect((await engine.runOnce(pair)).applied.map((a) => a.path), [
          'ready.txt',
        ]);
      } finally {
        if (!release.isCompleted) release.complete();
        await pass;
      }
    },
  );

  test(
    'a deferred deletion times out without blocking the next file or deleting late',
    () async {
      engine = FolderSyncEngine(
        cloud,
        disk,
        store,
        () => 7,
        fileIdleTimeout: const Duration(milliseconds: 50),
      );
      const pair = FolderSyncPair(
        id: 'p1',
        localPath: '/local',
        deletePropagates: true,
      );
      disk.files['a.txt'] = 'delete me';
      await engine.runOnce(pair);
      disk.files.remove('a.txt');
      disk.files['z.txt'] = 'still ready';
      final entered = Completer<void>();
      final release = Completer<void>();
      cloud.deleteGate = () async {
        entered.complete();
        await release.future;
      };
      final pass = engine.runOnce(pair);
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        final report = await pass.timeout(const Duration(seconds: 2));
        expect(report.applied.map((action) => action.path), ['z.txt']);
        expect(report.failed.map((entry) => entry.$1.path), ['a.txt']);
        expect(release.isCompleted, isFalse);
        release.complete();
        await pumpEventQueue();
        expect(cloud.files, contains('a.txt'));
        cloud.deleteGate = null;
        expect((await engine.runOnce(pair)).applied.map((a) => a.path), [
          'a.txt',
        ]);
      } finally {
        if (!release.isCompleted) release.complete();
        await pass;
      }
    },
  );

  test(
    'a timed out upload leaves the next file available and cannot publish late',
    () async {
      engine = FolderSyncEngine(
        cloud,
        disk,
        store,
        () => 7,
        fileIdleTimeout: const Duration(milliseconds: 100),
      );
      disk.files['a.txt'] = 'paused';
      disk.files['b.txt'] = 'ready';
      final entered = Completer<void>();
      final release = Completer<void>();
      cloud.uploadGate = () async {
        if (!entered.isCompleted) {
          entered.complete();
          await release.future;
        }
      };
      final pass = engine.runOnce(pair);
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        final report = await pass.timeout(const Duration(seconds: 2));
        expect(report.failed.map((entry) => entry.$1.path), ['a.txt']);
        expect(report.applied.map((entry) => entry.path), ['b.txt']);
        expect(release.isCompleted, isFalse);
        release.complete();
        await pumpEventQueue();
        expect(cloud.files.keys, ['b.txt']);
      } finally {
        if (!release.isCompleted) release.complete();
        await pass;
      }
    },
  );

  test(
    'checked repair batches renew the idle deadline without source reads',
    () async {
      final repairs = _ProgressRepairCloud();
      final repairEngine = FolderSyncEngine(
        repairs,
        disk,
        store,
        () => 7,
        fileIdleTimeout: const Duration(milliseconds: 150),
      );
      disk.files['repair.txt'] = 'fixture';
      await repairEngine.runOnce(pair);
      repairs.repairNeeded = true;
      var batches = 0;
      repairs.repairWork = (progress) async {
        for (var i = 0; i < 5; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          progress?.call();
          batches++;
        }
      };
      final report = await repairEngine
          .runOnce(pair)
          .timeout(const Duration(seconds: 3));
      expect(batches, 5);
      expect(report.failed, isEmpty);
      expect(report.applied.map((a) => a.kind), [SyncActionKind.repair]);
      expect(repairs.repaired, isTrue);
    },
  );

  test('a stalled repair cannot renew its deadline or claim late', () async {
    final repairs = _ProgressRepairCloud();
    final repairEngine = FolderSyncEngine(
      repairs,
      disk,
      store,
      () => 7,
      fileIdleTimeout: const Duration(milliseconds: 70),
    );
    disk.files['repair.txt'] = 'fixture';
    await repairEngine.runOnce(pair);
    repairs.repairNeeded = true;
    final entered = Completer<void>(), release = Completer<void>();
    final late = Completer<void>();
    repairs.repairWork = (progress) async {
      entered.complete();
      await release.future;
      try {
        progress?.call();
      } finally {
        late.complete();
      }
    };
    final pass = repairEngine.runOnce(pair);
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      final report = await pass.timeout(const Duration(seconds: 2));
      expect(report.applied, isEmpty);
      expect(report.failed.single.$2, isA<TimeoutException>());
      release.complete();
      await late.future;
      await pumpEventQueue();
      expect(repairs.repaired, isFalse);
    } finally {
      if (!release.isCompleted) release.complete();
      await pass;
    }
  });
  test(
    'a refused root is reported without advancing or changing the sync base',
    () async {
      disk.files['keep.txt'] = 'fixture';
      await engine.runOnce(pair);
      final before = await store.state(pair.id);
      disk.scanFailure = const FolderFsFailure(
        FolderFsFailureKind.unavailable,
        accessDenied: true,
      );
      cloud.calls.clear();
      final report = await engine.runOnce(pair);
      final after = await store.state(pair.id);
      expect(report.refusedReason, FolderSyncScanRefusal.accessDenied.name);
      expect(after.lastRefusal, report.refusedReason);
      expect(after.base.single.path, before.base.single.path);
      expect(after.lastPassAtMs, before.lastPassAtMs);
      expect(cloud.calls, isEmpty);

      disk.scanFailure = null;
      await engine.runOnce(pair);
      expect((await store.state(pair.id)).lastRefusal, isNull);
    },
  );

  test('conflict answered during upload survives the pass commit', () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    await engine.runOnce(pair);
    disk.files['b.txt'] = 'neighbour';
    final entered = Completer<void>();
    final release = Completer<void>();
    cloud.uploadGate = () async {
      entered.complete();
      await release.future;
    };
    final pass = engine.runOnce(pair);
    await entered.future;
    await engine.resolveConflict('p1', 'a.txt', keepLocal: true);
    release.complete();
    await pass;
    final after = await store.state('p1');
    expect(after.resolutions, {'a.txt': true});
    expect(after.pendingConflicts, isEmpty);
    cloud.uploadGate = null;
    final applied = await engine.runOnce(pair);
    expect(applied.applied.map((a) => a.path), ['a.txt']);
    expect((await store.state('p1')).resolutions, isEmpty);
    expect((await engine.runOnce(pair)).applied, isEmpty);
  });

  test('concurrent answers merge rather than overwrite each other', () async {
    await store.saveState('p1', const FolderSyncState(
      base: [], pendingConflicts: {'a.txt', 'b.txt'}));
    await Future.wait([
      engine.resolveConflict('p1', 'a.txt', keepLocal: true),
      engine.resolveConflict('p1', 'b.txt', keepLocal: false),
    ]);
    final after = await store.state('p1');
    expect(after.resolutions, {'a.txt': true, 'b.txt': false});
    expect(after.pendingConflicts, isEmpty);
  });

  test('same choice with a newer receipt is not consumed by an older pass', () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    await engine.runOnce(pair);
    await engine.resolveConflict('p1', 'a.txt', keepLocal: true);
    final entered = Completer<void>();
    final release = Completer<void>();
    cloud.uploadGate = () async { entered.complete(); await release.future; };
    final pass = engine.runOnce(pair);
    await entered.future;
    // Another observer has raised this conflict again while the old receipt
    // is being acted on. The user gives the same choice, with a new receipt.
    await store.updateState('p1', (current) => FolderSyncState(
      base: current.base, pendingConflicts: {'a.txt'},
      resolutions: current.resolutions, resolutionSerial: current.resolutionSerial,
      resolutionRevisions: current.resolutionRevisions));
    await engine.resolveConflict('p1', 'a.txt', keepLocal: true);
    final before = await store.state('p1');
    release.complete();
    await pass;
    final after = await FolderSyncStore(storage).state('p1');
    expect(after.resolutions, {'a.txt': true});
    expect(after.resolutionRevisions, before.resolutionRevisions);
    expect(after.resolutionSerial, 2);
  });

  test('a first pass moves files both ways and records what it did', () async {
    disk.files['mine.txt'] = 'local';
    cloud.seed('theirs.txt', 'remote');

    final report = await engine.runOnce(pair);

    expect(report.isRefused, isFalse);
    expect(cloud.files.keys, containsAll(['mine.txt', 'theirs.txt']));
    expect(disk.files.keys, containsAll(['mine.txt', 'theirs.txt']));
    final base = (await store.state('p1')).base.map((f) => f.path).toSet();
    expect(base, {'mine.txt', 'theirs.txt'});
  });

  test('a download that did not publish leaves base alone, even at equal size',
      () async {
    // report24 XV24-02. The old check was `stat.size != source.size`, and the
    // OLD file passes it whenever the new version happens to be the same
    // length — which is ordinary, not contrived: three bytes replaced by three
    // bytes. Base then recorded the NEW content id over unchanged bytes, and
    // the next pass saw nothing to do, so the copies stayed apart for good.
    disk.files['a.txt'] = 'old';
    await engine.runOnce(pair);

    cloud.seed('a.txt', 'NEW'); // same length, different content
    disk.refuseWrites = {'a.txt'};

    final report = await engine.runOnce(pair);

    expect(disk.files['a.txt'], 'old', reason: 'nothing was published');
    final base = (await store.state('p1')).base
        .firstWhere((f) => f.path == 'a.txt');
    expect(
      base.contentId,
      isNot(cloud.files['a.txt']?.contentId),
      reason: 'base must not claim a version that never landed',
    );
    expect(report.applied.map((a) => a.kind), isNot(contains(SyncActionKind.download)));

    // And the retry actually happens: with the writer working again, the next
    // pass downloads it. A base that had moved would have skipped this.
    disk.refuseWrites = const {};
    await engine.runOnce(pair);
    expect(disk.files['a.txt'], 'NEW');
  });

  test('publishes the local write failure until the next successful pass', () async {
    cloud.seed('denied.txt', 'payload');
    disk.writeError = const FileSystemException(
      'permission denied',
      'denied.txt',
      OSError('access denied', 13),
    );
    final report = await engine.runOnce(pair);
    expect(report.failed.single.$1.path, 'denied.txt');
    expect(
      (await store.state(pair.id)).writeIssue,
      (path: 'denied.txt', reason: Platform.isWindows
          ? FolderSyncAccessRefusal.cannotVerify
          : FolderSyncAccessRefusal.accessDenied),
    );

    disk.writeError = null;
    await engine.runOnce(pair);
    expect(disk.files['denied.txt'], 'payload');
    expect((await store.state(pair.id)).writeIssue, isNull);
  });

  test('a second pass with nothing changed does nothing at all', () async {
    disk.files['a.txt'] = 'x';
    await engine.runOnce(pair);
    cloud.calls.clear();
    disk.calls.clear();

    final report = await engine.runOnce(pair);

    expect(report.applied, isEmpty);
    expect(cloud.calls, isEmpty);
    expect(disk.calls, isEmpty);
  });

  test('an edit replaces the SAME cloud item, it does not mint a new one', () async {
    disk.files['a.txt'] = 'one';
    await engine.runOnce(pair);
    final originalId = cloud.files['a.txt']!.itemId;
    cloud.calls.clear();

    disk.files['a.txt'] = 'two-longer';
    await engine.runOnce(pair);

    expect(cloud.calls, ['upload:a.txt:$originalId']);
    expect(
      cloud.files['a.txt']!.itemId,
      originalId,
      reason: 'a fresh item per edit would break claims, history and shares',
    );
  });

  test('a conflict is recorded and applied to NEITHER side', () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    // Both sides move, differently.
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    cloud.calls.clear();
    disk.calls.clear();

    final report = await engine.runOnce(pair);

    expect(report.conflicts, {'a.txt'});
    expect(cloud.calls, isEmpty, reason: 'the cloud copy must not be replaced');
    expect(disk.calls, isEmpty, reason: 'the local copy must not be replaced');
    expect(disk.files['a.txt'], 'local-edit');
    expect((await store.state('p1')).pendingConflicts, {'a.txt'});
  });

  test('a pending conflict does not stop its neighbours, and clears when '
      'answered', () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    await engine.runOnce(pair);

    disk.files['b.txt'] = 'new';
    final second = await engine.runOnce(pair);
    expect(
      second.applied.map((a) => a.path),
      ['b.txt'],
      reason: 'one undecided file must not freeze the folder',
    );

    await engine.resolveConflict('p1', 'a.txt', keepLocal: true);
    expect((await store.state('p1')).pendingConflicts, isEmpty);
  });

  test('answering "keep mine" uploads my copy on the next pass', () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    await engine.runOnce(pair);
    expect((await store.state('p1')).pendingConflicts, {'a.txt'});

    await engine.resolveConflict('p1', 'a.txt', keepLocal: true);
    cloud.calls.clear();
    disk.calls.clear();
    final report = await engine.runOnce(pair);

    expect(report.applied.map((a) => a.kind), [SyncActionKind.upload]);
    expect(disk.files['a.txt'], 'local-edit');
    expect(cloud.content['item-a.txt'], isNotNull);
    expect(
      (await store.state('p1')).pendingConflicts,
      isEmpty,
      reason: 'un-marking alone would let the next pass ask again forever',
    );
  });

  test('answering "keep theirs" downloads their copy on the next pass',
      () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    await engine.runOnce(pair);

    await engine.resolveConflict('p1', 'a.txt', keepLocal: false);
    cloud.calls.clear();
    final report = await engine.runOnce(pair);

    expect(report.applied.map((a) => a.kind), [SyncActionKind.download]);
    expect(disk.files['a.txt'], 'remote-edit');
  });

  test('an answered conflict does not come back on the pass after', () async {
    disk.files['a.txt'] = 'same';
    await engine.runOnce(pair);
    disk.files['a.txt'] = 'local-edit';
    cloud.seed('a.txt', 'remote-edit');
    await engine.runOnce(pair);
    await engine.resolveConflict('p1', 'a.txt', keepLocal: true);
    await engine.runOnce(pair);

    final third = await engine.runOnce(pair);

    expect(third.conflicts, isEmpty);
    expect(third.applied, isEmpty);
  });

  test('a local delete removes the cloud copy', () async {
    for (var i = 0; i < 6; i++) {
      disk.files['f$i.txt'] = 'body$i';
    }
    await engine.runOnce(pair);
    disk.files.remove('f0.txt');
    cloud.calls.clear();

    await engine.runOnce(pair);

    expect(cloud.calls, ['delete:item-f0.txt']);
    expect(cloud.files.containsKey('f0.txt'), isFalse);
  });

  test('a truncated scan can never delete anything', () async {
    // A truncated scan looks exactly like mass deletion. The engine has the
    // information to tell them apart; the differ does not, so the decision is
    // taken before it is asked.
    for (var i = 0; i < 6; i++) {
      disk.files['f$i.txt'] = 'body$i';
    }
    await engine.runOnce(pair);
    disk.files.remove('f0.txt');
    disk.truncated = true;
    cloud.calls.clear();

    await engine.runOnce(pair);

    expect(cloud.calls.where((c) => c.startsWith('delete')), isEmpty);
    expect(cloud.files.containsKey('f0.txt'), isTrue);
  });

  test('an unreadable directory can never delete anything either', () async {
    for (var i = 0; i < 6; i++) {
      disk.files['f$i.txt'] = 'body$i';
    }
    await engine.runOnce(pair);
    disk.files.remove('f0.txt');
    disk.unreadable = const ['some/dir'];
    cloud.calls.clear();

    await engine.runOnce(pair);

    expect(cloud.calls.where((c) => c.startsWith('delete')), isEmpty);
  });

  test('a MISSING local root never deletes, even below the brake floor',
      () async {
    // An unmounted drive or a moved folder is not "the user emptied it", and
    // with only three tracked files the proportional brake does not fire.
    // A root that does not exist is a different fact from a root that is
    // empty, and only the scanner can tell them apart.
    for (var i = 0; i < 3; i++) {
      disk.files['f$i.txt'] = 'body$i';
    }
    await engine.runOnce(pair);
    expect(cloud.files, hasLength(3));

    disk.files.clear();
    disk.rootMissing = true;
    cloud.calls.clear();

    final report = await engine.runOnce(pair);

    expect(cloud.calls, isEmpty, reason: 'the cloud copies are all that is left');
    expect(cloud.files, hasLength(3));
    expect(report.isRefused, isTrue);
  });

  test('a pair pointed at a folder that does not exist YET still pulls down',
      () async {
    // Nothing is tracked, so nothing can have been lost; refusing here would
    // make "add a pair, then let it create the folder" impossible.
    disk.rootMissing = true;
    cloud.seed('theirs.txt', 'remote');

    final report = await engine.runOnce(pair);

    expect(report.isRefused, isFalse);
    expect(report.applied.map((a) => a.kind), [SyncActionKind.download]);
  });

  test('an EMPTY cloud listing must not wipe the local folder', () async {
    // The brake guards the cloud against a bad local scan. Nothing guarded the
    // local folder against a bad cloud listing — an empty list reads as "the
    // other side deleted everything", and every tracked file would be removed
    // from disk. A listing can come back empty because the pair's cloud folder
    // was deleted, or because a call failed and returned nothing.
    for (var i = 0; i < 6; i++) {
      disk.files['f$i.txt'] = 'body$i';
    }
    await engine.runOnce(pair);
    expect(cloud.files, hasLength(6));

    cloud.files.clear(); // the whole listing vanishes
    disk.calls.clear();

    final report = await engine.runOnce(pair);

    expect(
      disk.files,
      hasLength(6),
      reason: 'the local folder is the user\'s; an empty listing is not proof',
    );
    expect(disk.calls.where((c) => c.startsWith('remove')), isEmpty);
    expect(report.isRefused, isTrue);
  });

  test('the mass-deletion brake stops the pass and says why', () async {
    for (var i = 0; i < 6; i++) {
      disk.files['f$i.txt'] = 'body$i';
    }
    await engine.runOnce(pair);
    disk.files.clear();
    cloud.calls.clear();

    final report = await engine.runOnce(pair);

    expect(report.isRefused, isTrue);
    expect(report.refusedReason, contains('6 of 6'));
    expect(cloud.calls, isEmpty);
    final state = await store.state('p1');
    expect(state.base, hasLength(6), reason: 'the base must survive a refusal');
    expect(state.lastRefusal, isNotNull);
  });

  test('one failing file does not fail the pass, and is not recorded as '
      'synced', () async {
    disk.files['good.txt'] = 'g';
    disk.files['bad.txt'] = 'b';
    cloud.failNextUpload = StateError('transport down');

    final report = await engine.runOnce(pair);

    expect(report.failed, hasLength(1));
    expect(report.applied, hasLength(1));
    final base = (await store.state('p1')).base.map((f) => f.path).toSet();
    expect(
      base,
      hasLength(1),
      reason: 'a failed upload recorded as synced would read as a cloud '
          'deletion on the next pass',
    );
  });
}
