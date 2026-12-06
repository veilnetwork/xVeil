import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/storage/folder_sync_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/folder_sync.dart';

import 'support/fake_hv_container.dart';

void main() {
  late HiddenVolumeStorage storage;
  late FolderSyncStore store;

  setUp(() async {
    storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    store = FolderSyncStore(storage);
  });
  tearDown(() => storage.close());

  test('pairs round-trip, including the root-folder mapping', () async {
    await store.savePairs(const [
      FolderSyncPair(id: 'p1', localPath: '/home/a', cloudFolderId: 'f1'),
      FolderSyncPair(id: 'p2', localPath: '/home/b', deletePropagates: false),
    ]);

    final read = await store.pairs();

    expect(read.map((p) => p.id), ['p1', 'p2']);
    expect(read[0].cloudFolderId, 'f1');
    expect(read[1].cloudFolderId, isNull, reason: 'null means the cloud root');
    expect(read[1].deletePropagates, isFalse);
  });

  test('state round-trips base rows and unanswered conflicts', () async {
    await store.saveState(
      'p1',
      const FolderSyncState(
        base: [
          SyncedFile(
            path: 'a.txt',
            contentId: 'cid-a',
            size: 3,
            localModifiedAtMs: 111,
          ),
        ],
        pendingConflicts: {'b.txt'},
        lastPassAtMs: 999,
        lastRefusal: 'folder looked unavailable',
      ),
    );

    final read = await store.state('p1');

    expect(read.base.single.path, 'a.txt');
    expect(read.base.single.contentId, 'cid-a');
    expect(read.base.single.localModifiedAtMs, 111);
    expect(read.pendingConflicts, {'b.txt'});
    expect(read.lastPassAtMs, 999);
    expect(read.lastRefusal, 'folder looked unavailable');
  });

  test('a large base lands in the CHUNKED file store, not in a setting',
      () async {
    // Three times this project has shipped a deferred PayloadTooLarge by
    // putting an unbounded blob in a setting record (~2-3 KiB). The in-memory
    // fake enforces no cap, so asserting "5000 rows round-trip" proves
    // nothing — it passes just as happily on putSetting, which is how the
    // previous three got shipped. The observable that actually distinguishes
    // the two is WHERE the record lives.
    final base = [
      for (var i = 0; i < 5000; i++)
        SyncedFile(
          path: 'folder/sub/file-$i.bin',
          contentId: 'c' * 64,
          size: i,
          localModifiedAtMs: i,
        ),
    ];
    await store.saveState(
      'big',
      FolderSyncState(base: base, pendingConflicts: const {}),
    );

    expect(
      await storage.hasFile('foldersync.state.v1:big'),
      isTrue,
      reason: 'a setting record could not hold ~250 KB on a real container',
    );
    final read = await store.state('big');
    expect(read.base, hasLength(5000));
    expect(read.base.last.path, 'folder/sub/file-4999.bin');
  });

  test('an unknown pair reads as empty, not as an error', () async {
    final read = await store.state('never-seen');
    expect(read.base, isEmpty);
    expect(read.pendingConflicts, isEmpty);
  });

  test('corrupt metadata is not an editable empty snapshot', () async {
    final bad = Uint8List.fromList(utf8.encode('{not json at all'));
    await storage.storeFile('foldersync.state.v1:p1', bad);
    await storage.storeFile('foldersync.pairs.v1', bad);
    const unreadable = TypeMatcher<FolderSyncMetadataUnreadable>();
    await expectLater(store.state('p1'), throwsA(unreadable));
    await expectLater(store.pairs(), throwsA(unreadable));
    var changed = false;
    await expectLater(store.updatePairs((_) {
      changed = true;
      return [];
    }), throwsA(unreadable));
    await expectLater(store.updateState('p1', (_) {
      changed = true;
      return FolderSyncState.empty;
    }), throwsA(unreadable));
    expect(changed, isFalse);
    expect(await storage.loadFile('foldersync.state.v1:p1'), bad);
    expect(await storage.loadFile('foldersync.pairs.v1'), bad);
  });

  test('one malformed row refuses the whole history', () async {
    final raw = Uint8List.fromList(utf8.encode(jsonEncode({
      'base': [
        {'p': 'good.txt', 'c': 'cid', 's': 1, 'm': 2},
        {'p': 'no-size.txt', 'c': 'cid'},
      ],
      'conflicts': ['x.txt'],
    })));
    await storage.storeFile('foldersync.state.v1:p1', raw);
    await expectLater(store.state('p1'),
        throwsA(isA<FolderSyncMetadataUnreadable>()));
    expect(await storage.loadFile('foldersync.state.v1:p1'), raw);
  });

  test('a partial registry and invalid field types are refused', () async {
    const key = 'foldersync.pairs.v1';
    final valid = {'id': 'p1', 'local': '/fixture'};
    for (final rows in [
      [valid, {'id': 'bad'}],
      [valid, valid],
      [valid, {'id': 'p2', 'local': '/other', 'del': 'false'}],
      [valid, {'id': 'p2', 'local': '/other', 'del': null}],
      [valid, {'id': 'p2', 'local': '/other', 'folder': 7}],
    ]) {
      final raw = Uint8List.fromList(utf8.encode(jsonEncode(rows)));
      await storage.storeFile(key, raw);
      await expectLater(store.pairs(), throwsA(isA<FolderSyncMetadataUnreadable>()));
      expect(await storage.loadFile(key), raw);
    }
    await storage.storeFile(key, Uint8List.fromList([0xff]));
    await expectLater(store.pairs(), throwsA(isA<FolderSyncMetadataUnreadable>()));
  });

  test('missing payload with recorded size is not an absent record', () async {
    final partial = FolderSyncStore(_MissingPayloadStorage());
    await expectLater(partial.pairs(), throwsA(isA<FolderSyncMetadataUnreadable>()));
    await expectLater(partial.state('p1'), throwsA(isA<FolderSyncMetadataUnreadable>()));
  });

  test('legacy forgotten state and omitted optional fields remain readable', () async {
    await storage.storeFile('foldersync.state.v1:old', Uint8List(0));
    expect(await store.state('old'), same(FolderSyncState.empty));
    await storage.storeFile('foldersync.pairs.v1', Uint8List.fromList(
      utf8.encode('[{"id":"old","local":"/fixture"}]'),
    ));
    expect((await store.pairs()).single.deletePropagates, isTrue);
    await storage.storeFile('foldersync.state.v1:old', Uint8List.fromList(
      utf8.encode('{"base":[],"conflicts":null}'),
    ));
    await expectLater(store.state('old'), throwsA(isA<FolderSyncMetadataUnreadable>()));
    await store.forget('old');
    expect((await store.state('old')).base, isEmpty);
  });

  test('duplicate new pair cannot replace existing valid registry', () async {
    const pair = FolderSyncPair(id: 'p', localPath: '/fixture');
    await store.savePairs([pair]);
    final before = await storage.loadFile('foldersync.pairs.v1');
    await expectLater(store.updatePairs((rows) => [...rows, pair]),
        throwsArgumentError);
    expect(await storage.loadFile('foldersync.pairs.v1'), before);
  });

  test('history reset uses its own lane and preserves unreadable rows', () async {
    const id = 'foldersync.pairs.v1';
    await store.updatePairs((rows) async {
      await store.resetReadableHistory(id);
      return [...rows, const FolderSyncPair(id: id, localPath: '/fixture')];
    }).timeout(const Duration(seconds: 2));
    expect((await store.pairs()).single.id, id);
    const stateKey = 'foldersync.state.v1:$id';
    final damaged = Uint8List.fromList([0xff]);
    await storage.storeFile(stateKey, damaged);
    await expectLater(store.resetReadableHistory(id),
        throwsA(isA<FolderSyncMetadataUnreadable>()));
    expect(await storage.loadFile(stateKey), damaged);
  });

  test('forget clears a pair without touching its neighbour', () async {
    const file = SyncedFile(
      path: 'a',
      contentId: 'c',
      size: 1,
      localModifiedAtMs: 1,
    );
    await store.saveState(
      'p1',
      const FolderSyncState(base: [file], pendingConflicts: {}),
    );
    await store.saveState(
      'p2',
      const FolderSyncState(base: [file], pendingConflicts: {}),
    );

    await store.forget('p1');

    expect((await store.state('p1')).base, isEmpty);
    expect((await store.state('p2')).base, hasLength(1));
  });
}

class _MissingPayloadStorage extends Fake implements Storage {
  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async => null;
  @override
  Future<int?> fileSize(String fileId) async => 10;
}
