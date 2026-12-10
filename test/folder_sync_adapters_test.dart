import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/folder_publication.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/data/storage/folder_sync_store.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/domain/folder_sync.dart';
import 'package:xveil/domain/range_source.dart' show rangeChunks;
import 'package:xveil/state/folder_sync_adapters.dart';
import 'package:xveil/state/folder_sync_engine.dart';

import 'support/folder_fs_fixture.dart';
import 'support/range_source_util.dart';

import 'support/fake_hv_container.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

/// The transport is irrelevant here: these tests exercise the mapping between
/// a folder tree and the cloud index, not delivery.
class _NullSync implements CloudSyncPort {
  final _changes = StreamController<void>.broadcast();
  @override
  NodeId get selfId => _id(1);
  @override
  Stream<void> get changes => _changes.stream;
  @override
  Future<List<DeviceSyncRecord>> records() async => const [];
  @override
  Future<bool> postItem(CloudItem item) async => true;
  @override
  Future<bool> postFolder(CloudFolder folder) async => true;
  @override
  Future<bool> postClaim(CloudReplicaClaim claim) async => true;
  @override
  Future<List<NodeId>> members() async => const [];
  @override
  void vouchForContent(Future<Set<String>> Function() ids) {}
  @override
  bool get fetchesFromRoster => false;

  @override
  Future<bool> fetch(String contentId, NodeId holder) async => false;
  @override
  Future<void> close() => _changes.close();
}

class _CountingCloudService extends CloudService {
  _CountingCloudService(
    super.storage,
    super.sync, {
    required super.contentReceived,
    super.now,
    super.newId,
    super.integrityChecks,
  });

  final rangeReads = <(int, int)>[];

  @override
  Future<Uint8List?> readContentRange(CloudItem item, int offset, int length) {
    rangeReads.add((offset, length));
    return super.readContentRange(item, offset, length);
  }
}

Uint8List _bytes(String body) => Uint8List.fromList(body.codeUnits);

void main() {
  group('the disk adapter', () {
    late Directory root;
    final disk = folderDiskFixture();

    setUp(() => root = Directory.systemTemp.createTempSync('xveil-disk'));
    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test(
      'a completed write leaves a settled intent and no partial file',
      () async {
        await writeBytes(disk, root.path, 'nested/a.txt', _bytes('hello'));

        expect(File('${root.path}/nested/a.txt').readAsStringSync(), 'hello');
        final names = Directory(
          '${root.path}/nested',
        ).listSync().map((e) => e.path.replaceAll(r'\', '/').split('/').last).toList();
        expect(names, hasLength(2));
        expect(names, contains('a.txt'));
        expect(
          names.where(
            (name) => RegExp(r'^\.xveil-[0-9a-f]{32}\.intent$').hasMatch(name),
          ),
          hasLength(1),
        );
        expect((await disk.scan(root.path)).files.map((f) => f.path), [
          'nested/a.txt',
        ]);
      },
    );

    // The native process-exit tests qualify each publication boundary. Here
    // the real adapter must recover that state before returning an inventory.
    test(
      'scan recovers an interrupted publication before reporting absence',
      () async {
        await writeBytes(disk, root.path, 'nested/a.txt', _bytes('old'));
        await writeBytes(disk, root.path, 'nested/a.txt', _bytes('new'));
        final parent = Directory('${root.path}/nested');
        final previous = parent.listSync().whereType<File>().singleWhere(
          (f) => f.path.endsWith('.previous'),
        );
        final incoming = previous.path.replaceFirst(
          RegExp(r'\.previous$'),
          '.incoming',
        );
        File('${parent.path}/a.txt').renameSync(incoming);
        final journal = File(
          previous.path.replaceFirst(RegExp(r'\.previous$'), '.intent'),
        );
        final record = journal.readAsBytesSync();
        expect(record[8], 1);
        record[8] = 0;
        journal.writeAsBytesSync(record, flush: true);
        final scan = await disk.scan(root.path);
        expect(scan.files.map((f) => f.path), ['nested/a.txt']);
        expect(File('${parent.path}/a.txt').readAsStringSync(), 'old');
        expect(File(incoming).readAsStringSync(), 'new');
        expect(
          previous.existsSync(),
          isFalse,
        ); // Recovery moved it back to a.txt.
      },
    );

    test(
      'network staging does not hold the folder admission or create target parents',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        final writing = disk.writeFrom(
          root.path,
          'not-yet/a.txt',
          RangeSource(
            size: 3,
            read: (offset, length) async {
              entered.complete();
              await release.future;
              return _bytes('new');
            },
          ),
        );
        try {
          await entered.future;
          final independent = NativeFolderSession.open(
            root.path,
            lib: disk.library,
          );
          independent.close();
          final entries = root.listSync();
          // Windows pins admission with a persistent no-delete-share lockfile;
          // Unix locks the directory itself. Neither creates target parents.
          expect(
            entries.map((e) => e.path.replaceAll(r'\', '/').split('/').last),
            Platform.isWindows ? ['.xveil-sync.lock'] : isEmpty,
          );
          expect((await disk.scan(root.path)).files, isEmpty);
        } finally {
          release.complete();
          expect(await writing, isTrue);
        }
        expect(File('${root.path}/not-yet/a.txt').readAsStringSync(), 'new');
      },
    );

    test('debris from a crashed write is invisible to the scan', () async {
      await writeBytes(disk, root.path, 'a.txt', _bytes('original'));
      File('${root.path}/a.txt$kPartialSuffix').writeAsStringSync('trunc');

      expect(File('${root.path}/a.txt').readAsStringSync(), 'original');
      final scan = await disk.scan(root.path);
      expect(scan.files.map((f) => f.path), ['a.txt']);
    });

    test('debris does not defeat the next write of the same file', () async {
      // A legacy scratch-like name is not proof that these bytes are ours to
      // erase. The new protocol neither adopts it nor sweeps it automatically.
      File(
        '${root.path}/a.txt.deadbeef$kPartialSuffix',
      ).writeAsStringSync('stale');

      await writeBytes(disk, root.path, 'a.txt', _bytes('fresh'));

      expect(File('${root.path}/a.txt').readAsStringSync(), 'fresh');
      expect(
        File('${root.path}/a.txt.deadbeef$kPartialSuffix').readAsStringSync(),
        'stale',
      );
      expect((await disk.scan(root.path)).files.map((f) => f.path), ['a.txt']);
    });

    test('a user file that merely looks like scratch is left alone', () async {
      // A scratch-like filename alone grants no authority to erase user data.
      final bystander = File('${root.path}/b.txt.deadbeef$kPartialSuffix')
        ..writeAsStringSync('mine');

      await writeBytes(disk, root.path, 'a.txt', _bytes('fresh'));

      expect(bystander.existsSync(), isTrue);
      expect(bystander.readAsStringSync(), 'mine');
    });

    test(
      'removing the last file keeps publication recovery metadata',
      () async {
        await writeBytes(disk, root.path, 'a/b/c.txt', _bytes('x'));

        await disk.remove(root.path, 'a/b/c.txt');

        expect(Directory('${root.path}/a').existsSync(), isTrue);
        expect(File('${root.path}/a/b/c.txt').existsSync(), isFalse);
        expect(
          Directory('${root.path}/a/b').listSync().single.path,
          endsWith('.intent'),
        );
        expect((await disk.scan(root.path)).files, isEmpty);
        expect(
          root.existsSync(),
          isTrue,
          reason: 'removing the folder the user chose looks like an uninstall',
        );
      },
    );

    test('a folder with other files in it is kept', () async {
      await writeBytes(disk, root.path, 'a/one.txt', _bytes('1'));
      await writeBytes(disk, root.path, 'a/two.txt', _bytes('2'));

      await disk.remove(root.path, 'a/one.txt');

      expect(Directory('${root.path}/a').existsSync(), isTrue);
    });

    test('stat reports what is on disk, and null for what is not', () async {
      await writeBytes(disk, root.path, 'a.txt', _bytes('abcd'));
      expect((await disk.stat(root.path, 'a.txt'))!.size, 4);
      expect(await disk.stat(root.path, 'nope.txt'), isNull);
      expect(await readAllFrom(disk, root.path, 'nope.txt'), isNull);
    });
  });

  group('the cloud adapter', () {
    late HiddenVolumeStorage storage;
    late _CountingCloudService cloud;
    late CloudServiceFolderSync adapter;

    setUp(() async {
      storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      var minted = 0;
      cloud = _CountingCloudService(
        storage,
        _NullSync(),
        contentReceived: const Stream.empty(),
        now: () => DateTime.fromMillisecondsSinceEpoch(100),
        newId: () => 'item-${minted++}',
        integrityChecks: false,
      );
      adapter = CloudServiceFolderSync(cloud);
    });
    tearDown(() async {
      await cloud.close();
      await storage.close();
    });

    test('a nested path creates the folder chain once and reads back', () async {
      await uploadBytes(adapter, 
        path: 'docs/2026/notes.txt',
        folderId: null,
        existingItemId: null,
        bytes: _bytes('body'),
      );
      await uploadBytes(adapter, 
        path: 'docs/2026/other.txt',
        folderId: null,
        existingItemId: null,
        bytes: _bytes('more'),
      );

      final listed = await adapter.list(null);
      expect(
        listed.map((f) => f.path).toSet(),
        {'docs/2026/notes.txt', 'docs/2026/other.txt'},
      );
      final notes = listed.singleWhere((f) => f.path.endsWith('notes.txt'));
      final retained = await adapter.retainedManifest(SyncedFile(
        path: notes.path, contentId: notes.contentId, size: notes.size,
        localModifiedAtMs: 1,
      ));
      expect(retained?.contentId, notes.contentId);
      expect(retained?.verifyWhole(_bytes('body')), isTrue);
      expect(
        cloud.listFolders().where((f) => f.name == '2026'),
        hasLength(1),
        reason: 'the second upload must reuse the folder, not duplicate it',
      );
    });

    test('listing a pair rooted at a folder excludes everything outside it',
        () async {
      final inside = await cloud.createFolder('mirror');
      await uploadBytes(adapter, 
        path: 'in.txt',
        folderId: inside.id,
        existingItemId: null,
        bytes: _bytes('a'),
      );
      await uploadBytes(adapter, 
        path: 'out.txt',
        folderId: null,
        existingItemId: null,
        bytes: _bytes('b'),
      );

      final listed = await adapter.list(inside.id);

      expect(listed.map((f) => f.path), ['in.txt']);
    });

    test('re-uploading an existing path advances the SAME item', () async {
      final first = await uploadBytes(adapter, 
        path: 'a.txt',
        folderId: null,
        existingItemId: null,
        bytes: _bytes('one'),
      );
      final second = await uploadBytes(adapter, 
        path: 'a.txt',
        folderId: null,
        existingItemId: first.itemId,
        bytes: _bytes('two'),
      );

      expect(second.itemId, first.itemId);
      expect(second.contentId, isNot(first.contentId));
      expect(await adapter.list(null), hasLength(1));
    });

    test('a folder read refuses same-length bytes that do not match the manifest',
        () async {
      final original = _bytes('version one');
      final item = await uploadBytes(
        adapter,
        path: 'version.txt',
        folderId: null,
        existingItemId: null,
        bytes: original,
      );
      final wrong = Uint8List.fromList(original)..[0] ^= 1;
      // A readable, authenticated storage record of the announced size is not
      // evidence that the content matches the advertised content ID.
      await storage.storeFile(item.contentId, wrong);
      final source = await adapter.openDownload(item.itemId);
      expect(source, isNotNull);
      addTearDown(source!.dispose);
      await expectLater(
        source.read(0, wrong.length),
        throwsA(isA<CloudFileIntegrityFailure>()),
      );
    });

    test(
      'folder download reads bounded verified batches and owns its cache',
      () async {
        final bytes = Uint8List.fromList(
          List.generate(5000000, (i) => i % 251),
        );
        final blobs = await Directory.systemTemp.createTemp(
          'xveil-batched-read-',
        );
        addTearDown(() => blobs.delete(recursive: true));
        storage.useOnDiskTier(blobs, minBytes: 1);
        final item = await uploadBytes(
          adapter,
          path: 'batches.bin',
          folderId: null,
          existingItemId: null,
          bytes: bytes,
        );
        final first = (await adapter.openDownload(item.itemId))!;
        final second = (await adapter.openDownload(item.itemId))!;
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        final reads = await Future.wait([
          first.read(0, 12),
          second.read(0, 12),
        ]);
        reads[0]!.fillRange(0, 12, 255);
        await first.dispose();
        expect(await second.read(0, 12), Uint8List.sublistView(bytes, 0, 12));
        final received = BytesBuilder(copy: false);
        await for (final chunk in rangeChunks(second, 0, bytes.length)) {
          received.add(chunk);
        }
        expect(received.takeBytes(), bytes);
        // One initial request per source, then the next two batches. Reading
        // 20 manifest pieces must not require 20 vault metadata lookups.
        expect(cloud.rangeReads, [
          (0, 2097152),
          (0, 2097152),
          (2097152, 2097152),
          (4194304, 805696),
        ]);
      },
    );

    test(
      'a damaged later piece is not exposed through the buffered batch',
      () async {
        final ps = ContentManifest.defaultPieceSize;
        final bytes = Uint8List(ps * 16 + 5);
        final blobs = await Directory.systemTemp.createTemp(
          'xveil-batch-damaged-',
        );
        addTearDown(() => blobs.delete(recursive: true));
        storage.useOnDiskTier(blobs, minBytes: 1);
        final item = await uploadBytes(
          adapter,
          path: 'damaged.bin',
          folderId: null,
          existingItemId: null,
          bytes: bytes,
        );
        final manifest = ContentManifest.fromBytes(item.path, bytes);
        final wrong = Uint8List(ps)..[0] = 1;
        await storage.storeFilePiece(
          item.contentId,
          2,
          manifest.pieceCount,
          ps,
          bytes.length,
          wrong,
          name: item.path,
        );
        final source = (await adapter.openDownload(item.itemId))!;
        addTearDown(source.dispose);
        await expectLater(
          source.read(0, 1),
          throwsA(isA<CloudFileIntegrityFailure>()),
        );
      },
    );
    for (final mode in ['partial', 'missing', 'same-stamp-edit']) {
      test(
        mode == 'same-stamp-edit'
            ? 'mirror publishes edited bytes even when the local date is unchanged'
            : 'unchanged mirror handles $mode without changing cloud revision',
        () async {
          final root = await Directory.systemTemp.createTemp(
            'xveil-mirror-repair-',
          );
          addTearDown(() => root.delete(recursive: true));
          // Use a different tier directory than the scanned folder.
          final blobs = await Directory.systemTemp.createTemp(
            'xveil-mirror-blobs-',
          );
          addTearDown(() => blobs.delete(recursive: true));
          storage.useOnDiskTier(blobs, minBytes: 1);
          final bytes = Uint8List.fromList(
            List.generate(4000000, (i) => i % 251),
          );
          final path = 'file.bin';
          final file = await File('${root.path}/$path').writeAsBytes(bytes);
          await file.setLastModified(DateTime.utc(2026, 1, 1));
          final disk = folderDiskFixture();
          final version = (await disk.stat(root.path, path))!;
          final initial = await uploadBytes(
            adapter,
            path: path,
            folderId: null,
            existingItemId: null,
            bytes: bytes,
          );
          final original = (await cloud.listItems()).single;
          final cid = initial.contentId;
          final manifest = ContentManifest.fromBytes(path, bytes);
          expect(cid, manifest.contentId);
          await storage.deleteStoredFile(cid);
          if (mode != 'missing') {
            await storage.storeFilePiece(
              cid,
              0,
              manifest.pieceCount,
              manifest.pieceSize,
              bytes.length,
              Uint8List.sublistView(bytes, 0, manifest.pieceSize),
              name: path,
            );
          }
          expect(await storage.hasFile(cid), isFalse);
          if (mode == 'same-stamp-edit') {
            final stamp = await file.lastModified();
            final changed = Uint8List.fromList(bytes)..[0] ^= 1;
            await file.writeAsBytes(changed);
            await file.setLastModified(stamp);
            expect(
              sameFolderSyncVersion(version, await disk.stat(root.path, path)),
              isTrue,
            );
          }
          final store = FolderSyncStore(storage);
          final pair = FolderSyncPair(id: 'repair-pair', localPath: root.path);
          await store.saveState(
            pair.id,
            FolderSyncState(
              base: [
                SyncedFile(
                  path: path,
                  contentId: cid,
                  size: version.size,
                  localModifiedAtMs: version.modifiedAtMs,
                ),
              ],
              pendingConflicts: const {},
            ),
          );
          final engine = FolderSyncEngine(adapter, disk, store, () => 1000);
          final report = await engine.runOnce(pair);
          if (mode == 'partial') {
            expect(report.failed, isEmpty);
            expect(report.applied.map((a) => a.kind), [SyncActionKind.repair]);
            expect(await storage.hasFile(cid), isTrue);
            expect(await storage.readFileRange(cid, 0, bytes.length), bytes);
            expect((await engine.runOnce(pair)).applied, isEmpty);
          } else if (mode == 'same-stamp-edit') {
            // The clock audit recognizes a real edit, not a repair of the
            // original immutable blob. Publish a new revision normally.
            final edited = Uint8List.fromList(bytes)..[0] ^= 1;
            final editedCid = ContentManifest.fromBytes(path, edited).contentId;
            expect(report.failed, isEmpty);
            expect(report.applied.map((a) => a.kind), [SyncActionKind.upload]);
            expect(await storage.hasFile(cid), isFalse);
            expect(await storage.readFileRange(editedCid, 0, edited.length), edited);
            expect(await file.readAsBytes(), edited);
            final current = (await cloud.listItems()).single;
            expect(current.id, original.id);
            expect(current.revision, isNot(original.revision));
            expect(current.contentId, editedCid);
            expect((await store.state(pair.id)).base.single.contentId, editedCid);
            expect((await engine.runOnce(pair)).applied, isEmpty);
            return;
          } else {
            expect(report.applied, isEmpty);
            expect(await storage.hasFile(cid), isFalse);
            expect(report.failed, isEmpty);
          }
          final current = (await cloud.listItems()).single;
          expect(current.id, original.id);
          expect(current.revision, original.revision);
          expect(current.modifiedAtMs, original.modifiedAtMs);
          expect(current.contentId, cid);
          expect((await store.state(pair.id)).base.single.contentId, cid);
        },
      );
    }

    test('repair does not claim or republish a superseded cloud row', () async {
      final bytes = Uint8List(ContentManifest.defaultPieceSize + 1);
      final original = await uploadBytes(
        adapter,
        path: 'old.bin',
        folderId: null,
        existingItemId: null,
        bytes: bytes,
      );
      final manifest = ContentManifest.fromBytes(original.path, bytes);
      await storage.deleteStoredFile(original.contentId);
      await storage.storeFilePiece(
        original.contentId,
        0,
        manifest.pieceCount,
        manifest.pieceSize,
        bytes.length,
        Uint8List.sublistView(bytes, 0, manifest.pieceSize),
        name: original.path,
      );
      expect(await adapter.needsRepair(original), isTrue);
      RemoteFile? newer;
      var admitted = false;
      final result = await adapter.repair(
        expected: original,
        readRange: (offset, length) async {
          newer ??= await uploadBytes(
            adapter,
            path: original.path,
            folderId: null,
            existingItemId: original.itemId,
            bytes: _bytes('new'),
          );
          return Uint8List.sublistView(bytes, offset, offset + length);
        },
        beforePublish: () => admitted = true,
      );
      expect(result, isNull);
      expect(admitted, isFalse);
      final current = (await adapter.list(null)).single;
      expect(current.itemId, original.itemId);
      expect(current.contentId, newer!.contentId);
      expect(await storage.loadFile(current.contentId), _bytes('new'));
      expect((await cloud.listItems()).single.revision, 2);
    });
    test('a note is not mirrored — its branches cannot survive a file',
        () async {
      await cloud.saveTextNote(title: 'N', body: 'b');
      await uploadBytes(adapter, 
        path: 'a.txt',
        folderId: null,
        existingItemId: null,
        bytes: _bytes('a'),
      );

      expect((await adapter.list(null)).map((f) => f.path), ['a.txt']);
    });

    test('rename moves the item inside the pair, not to the cloud root',
        () async {
      final pairRoot = await cloud.createFolder('mirror');
      final file = await uploadBytes(adapter, 
        path: 'old/name.txt',
        folderId: pairRoot.id,
        existingItemId: null,
        bytes: _bytes('x'),
      );

      await adapter.rename(file.itemId, 'new/renamed.txt');

      final listed = await adapter.list(pairRoot.id);
      expect(listed.map((f) => f.path), ['new/renamed.txt']);
      expect(
        listed.single.itemId,
        file.itemId,
        reason: 'a move must keep the item, not replace it',
      );
    });

    test('a deleted item disappears from the listing', () async {
      final file = await uploadBytes(adapter, 
        path: 'a.txt',
        folderId: null,
        existingItemId: null,
        bytes: _bytes('a'),
      );

      await adapter.delete(file.itemId);

      expect(await adapter.list(null), isEmpty);
      expect(await downloadBytes(adapter, file.itemId), isNull);
    });
  });

  group('folder sync moves files in ranges, not whole (P0-5)', () {
    late Directory root;

    setUp(() {
      final tmp = Directory.systemTemp.createTempSync('xveil_ranges');
      addTearDown(() => tmp.deleteSync(recursive: true));
      root = Directory('${tmp.path}/root')..createSync();
    });

    test(
      'scan classifies a native access refusal on the root',
      () async {
        expect(Process.runSync('/bin/chmod', ['0200', root.path]).exitCode, 0);
        try {
          await expectLater(
            folderDiskFixture().scan(root.path),
            throwsA(
              isA<FolderFsFailure>().having(
                (error) => error.accessDenied,
                'access denied',
                isTrue,
              ),
            ),
          );
        } finally {
          expect(
            Process.runSync('/bin/chmod', ['0700', root.path]).exitCode,
            0,
          );
        }
      },
      skip: !(Platform.isMacOS || Platform.isLinux),
    );

    test('openRead serves slices without reading the file whole', () async {
      final disk = folderDiskFixture();
      await writeBytes(disk, root.path, 'a.bin', _bytes('abcdefghij'));

      final source = (await disk.openRead(root.path, 'a.bin'))!;
      try {
        expect(source.size, 10);
        expect(await source.read(0, 3), _bytes('abc'));
        expect(await source.read(4, 3), _bytes('efg'));
        // A read running past the end returns what exists, not an error.
        expect(await source.read(8, 100), _bytes('ij'));
      } finally {
        await source.dispose();
      }
    });

    test('openRead is null for a file that is not there', () async {
      final disk = folderDiskFixture();
      expect(await disk.openRead(root.path, 'nope.bin'), isNull);
    });

    test('openRead reports a denied file separately from a missing file', () async {
      final file = File('${root.path}/denied.bin')..writeAsStringSync('fixture');
      final changed = Process.runSync('/bin/chmod', ['000', file.path]);
      expect(changed.exitCode, 0);
      final disk = folderDiskFixture();
      await expectLater(
        disk.openRead(root.path, 'denied.bin'),
        throwsA(isA<FolderSyncReadFailure>().having(
          (error) => error.reason, 'reason', FolderSyncAccessRefusal.accessDenied,
        )),
      );
    }, skip: !(Platform.isMacOS || Platform.isLinux));

    test('mirror reads require the native containment check', () {
      final source = File(
        'lib/state/folder_sync_adapters.dart',
      ).readAsStringSync();
      final start = source.indexOf('Future<RangeSource?> openRead(');
      final body = source.substring(start, source.indexOf('  }', start));
      expect(body, contains('veilOpenBeneath('));
      expect(body, isNot(contains('mirrorPathWithin(')));
      expect(body, isNot(contains('fileRangeSource(')));
    });

    test('openRead does not follow a link out of the mirrored folder', () async {
      // The containment check decides by NAME and the open resolves that name
      // again, so a component swapped between the two hands this read a file
      // from outside the root — and the bytes go up to the cloud
      // (report27 X14). The native walk holds each directory open and follows
      // no link. If the native walk is unavailable, the read is refused.
      final disk = folderDiskFixture();
      final outside = File('${root.parent.path}/secret.txt')
        ..writeAsStringSync('not yours');
      addTearDown(() {
        if (outside.existsSync()) outside.deleteSync();
      });
      try {
        Link('${root.path}/link.txt').createSync(outside.path);
      } on FileSystemException {
        return; // a platform without symlinks has nothing to prove here
      }

      await expectLater(
        disk.openRead(root.path, 'link.txt'),
        throwsA(isA<FolderSyncReadFailure>()),
      );
    });

    test('writeFrom pulls in bounded hops, never the whole file', () async {
      final disk = folderDiskFixture();
      final asked = <int>[];
      final size = kFolderSyncChunkBytes * 2 + 17;
      final source = RangeSource(
        size: size,
        read: (offset, length) async {
          asked.add(length);
          return Uint8List(length);
        },
      );

      await disk.writeFrom(root.path, 'big.bin', source);

      expect(File('${root.path}/big.bin').lengthSync(), size);
      expect(
        asked.every((n) => n <= kFolderSyncChunkBytes),
        isTrue,
        reason: 'a hop larger than the chunk defeats the bound',
      );
      expect(asked.length, greaterThan(1));
    });

    test('a source that dies partway publishes nothing', () async {
      // The property that matters most here: renaming a short file into place
      // would make the next scan read the truncation as a deliberate user edit
      // and faithfully upload the damage over the good cloud copy.
      final disk = folderDiskFixture();
      var hops = 0;
      final source = RangeSource(
        size: kFolderSyncChunkBytes * 3,
        read: (offset, length) async {
          hops++;
          return hops > 1 ? null : Uint8List(length);
        },
      );

      await disk.writeFrom(root.path, 'half.bin', source);

      expect(
        File('${root.path}/half.bin').existsSync(),
        isFalse,
        reason: 'a truncated download must never reach the mirrored path',
      );
    });

    test('an existing file is replaced only once the write completes', () async {
      final disk = folderDiskFixture();
      await writeBytes(disk, root.path, 'keep.txt', _bytes('good'));

      var hops = 0;
      await disk.writeFrom(
        root.path,
        'keep.txt',
        RangeSource(
          size: kFolderSyncChunkBytes * 2,
          read: (offset, length) async {
            hops++;
            return hops > 1 ? null : Uint8List(length);
          },
        ),
      );

      expect(
        await readAllFrom(disk, root.path, 'keep.txt'),
        _bytes('good'),
        reason: 'the previous contents must survive a failed replacement',
      );
    });
  });
}
