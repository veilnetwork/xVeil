import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/media_library.dart';
import 'package:xveil/domain/media_playback_queue.dart';
import 'package:xveil/domain/range_source.dart';
import 'package:xveil/state/media_library_repository.dart';
import 'support/music_tag_fixture.dart';
import 'support/clock_stand_cases.dart';

class _Storage implements Storage {
  @override
  bool isOpen = true;
  final files = <String, Uint8List>{};
  final partial = <String, BytesBuilder>{};
  final deleted = <String>[];
  bool failDelete = false;
  bool failPublicationAfterCommit = false;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    final bytes = files[fileId];
    return bytes != null && (maxBytes == null || bytes.length <= maxBytes)
        ? bytes
        : null;
  }

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    files[fileId] = bytes;
    if (failPublicationAfterCommit &&
        fileId == mediaLibraryIndexId &&
        (jsonDecode(utf8.decode(bytes))['local'] as List).isNotEmpty) {
      failPublicationAfterCommit = false;
      throw StateError('publication acknowledgement lost');
    }
  }

  @override
  Future<bool> hasFile(String fileId) async => files.containsKey(fileId);

  @override
  Future<int?> fileSize(String fileId) async => files[fileId]?.length;

  @override
  Future<Uint8List?> readFileRange(
    String fileId,
    int offset,
    int length,
  ) async {
    final bytes = files[fileId];
    return bytes == null
        ? null
        : Uint8List.sublistView(bytes, offset, offset + length);
  }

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
    final index = jsonDecode(utf8.decode(files[mediaLibraryIndexId]!));
    expect(index['pending'], contains(fileId));
    final builder = partial.putIfAbsent(fileId, BytesBuilder.new);
    expect(builder.length, pieceIndex * pieceSize);
    builder.add(bytes);
    if (pieceIndex == pieceCount - 1) {
      expect(builder.length, totalSize);
      files[fileId] = builder.takeBytes();
      partial.remove(fileId);
    }
  }

  @override
  Future<void> deleteStoredFile(String fileId) async {
    if (failDelete) throw StateError('disk error');
    deleted.add(fileId);
    files.remove(fileId);
    partial.remove(fileId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RangeSource source(int size, {bool failAfterFirst = false}) => RangeSource(
  size: size,
  read: (offset, length) async {
    if (failAfterFirst && offset != 0) return null;
    return Uint8List(length)..fillRange(0, length, 42);
  },
);

void main() {
  test(
    'music tags persist on import and are bound to exact content revisions',
    () async {
      final storage = _Storage();
      final repo = MediaLibraryRepository(storage);
      final bytes = taggedMp3();
      final item = await repo.importLocal(
        name: 'original.mp3',
        source: RangeSource(
          size: bytes.length,
          read: (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
        ),
      );
      expect(item.displayTitle, 'Track name');
      expect(item.title, 'original.mp3');
      expect((await repo.read()).musicFor(item)?.artist, 'Альфа');
      final cloud = LibraryMediaItem(
        key: 'cloud:song',
        kind: LibraryMediaKind.audio,
        source: LibraryMediaSource.cloud,
        title: 'remote.mp3',
        size: bytes.length,
        modifiedAtMs: 1,
        contentId: 'a' * 64,
      );
      final missing = LibraryMediaItem(
        key: 'cloud:missing',
        kind: LibraryMediaKind.audio,
        source: LibraryMediaSource.cloud,
        title: 'missing.mp3',
        size: bytes.length,
        modifiedAtMs: 1,
        contentId: 'b' * 64,
      );
      storage.files[cloud.contentId!] = bytes;
      final result = await repo.refreshMusicTags([cloud, missing]);
      expect(result.tagged, 1);
      expect((await repo.read()).musicFor(cloud)?.title, 'Track name');
      expect((await repo.read()).musicFor(missing), isNull);
      await repo.close();
      final reopened = MediaLibraryRepository(storage);
      final restored = await reopened.read();
      expect(restored.musicFor(restored.local.single)?.album, 'Album One');
      expect(restored.musicFor(cloud)?.artist, 'Альфа');
      final replacement = LibraryMediaItem(
        key: cloud.key,
        kind: cloud.kind,
        source: cloud.source,
        title: cloud.title,
        size: cloud.size,
        modifiedAtMs: 2,
        contentId: 'c' * 64,
      );
      expect(restored.musicFor(replacement), isNull);
      await reopened.removeLocal(item.key);
      expect((await reopened.read()).musicTags.containsKey(item.key), isFalse);
      await reopened.close();
    },
  );

  test(
    'imports bounded pieces, persists playlists and marks per identity',
    () async {
      final storage = _Storage();
      final repository = MediaLibraryRepository(storage);
      final item = await repository.importLocal(
        name: 'movie.mp4',
        source: source(900000),
      );
      expect(item.source, LibraryMediaSource.device);
      expect(item.contentId, startsWith('media-local:'));
      expect(storage.files[item.contentId]!.length, 900000);
      expect((await repository.read()).pending, isEmpty);
      await repository.toggleFavorite(item.key);
      await repository.recordPlayback(item, 2500, 9000);
      final playlist = await repository.createPlaylist(
        'films',
        LibraryMediaKind.video,
      );
      await repository.updatePlaylist(playlist.withKeys([item.key]));
      await repository.close();

      final reopened = MediaLibraryRepository(storage);
      final state = await reopened.read();
      expect(state.local.single.key, item.key);
      expect(state.favorites, {item.key});
      expect(state.resumePositionMs(item), 2500);
      expect(state.playlists.single.keys, [item.key]);
      final other = MediaLibraryRepository(_Storage());
      expect((await other.read()).local, isEmpty);
      expect((await other.read()).history, isEmpty);
      await other.close();

      await reopened.removeLocal(item.key);
      final removed = await reopened.read();
      expect(removed.local, isEmpty);
      expect(removed.favorites, isEmpty);
      expect(removed.history, isEmpty);
      expect(removed.playlists.single.keys, isEmpty);
      expect(storage.files.containsKey(item.contentId), isFalse);
      await reopened.close();
    },
  );

  test(
    'interrupted import keeps durable cleanup intent until deletion works',
    () async {
      final storage = _Storage()..failDelete = true;
      final repository = MediaLibraryRepository(storage);
      await expectLater(
        repository.importLocal(
          name: 'music.flac',
          source: source(800000, failAfterFirst: true),
        ),
        throwsStateError,
      );
      final state = await repository.read();
      expect(state.local, isEmpty);
      final id = state.pending.single;
      expect(storage.partial.containsKey(id), isTrue);
      await repository.close();

      storage.failDelete = false;
      final reopened = MediaLibraryRepository(storage);
      expect((await reopened.read()).pending, isEmpty);
      expect(storage.deleted, [id]);
      expect(storage.partial, isEmpty);
      await reopened.close();
    },
  );

  test(
    'lost acknowledgement of completed import never deletes published blob',
    () async {
      final storage = _Storage()..failPublicationAfterCommit = true;
      final repository = MediaLibraryRepository(storage);
      await expectLater(
        repository.importLocal(name: 'music.mp3', source: source(2000)),
        throwsStateError,
      );
      final item = (await repository.read()).local.single;
      expect(storage.files[item.contentId], hasLength(2000));
      expect(storage.deleted, isEmpty);
      await repository.close();
    },
  );

  test(
    'malformed index is never reset or used to delete shared content',
    () async {
      final storage = _Storage();
      final data = MediaLibrarySnapshot(pending: ['a' * 64]).toJson();
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));
      storage.files[mediaLibraryIndexId] = bytes;
      final repository = MediaLibraryRepository(storage);
      await expectLater(repository.read(), throwsFormatException);
      await expectLater(
        repository.toggleFavorite('cloud:item'),
        throwsFormatException,
      );
      expect(storage.deleted, isEmpty);
      expect(storage.files[mediaLibraryIndexId], same(bytes));
      await repository.close();
    },
  );

  test('close waits for in-flight read and prevents further writes', () async {
    final storage = _Storage();
    final repository = MediaLibraryRepository(storage);
    final entered = Completer<void>();
    final response = Completer<Uint8List?>();
    final work = repository.importLocal(
      name: 'song.mp3',
      source: RangeSource(
        size: 100,
        read: (_, _) {
          entered.complete();
          return response.future;
        },
      ),
    );
    final failure = expectLater(work, throwsStateError);
    await entered.future;
    var closed = false;
    final closing = repository.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    response.complete(Uint8List(100));
    await failure;
    await closing;
    expect(storage.partial, isEmpty);
    expect(storage.deleted, hasLength(1));
    expect(storage.files.keys, [mediaLibraryIndexId]);
    await expectLater(repository.read(), throwsStateError);
  });

  test(
    'concurrent playlist additions do not overwrite an earlier edit',
    () async {
      final repo = MediaLibraryRepository(_Storage());
      final first = await repo.importLocal(name: 'one.mp3', source: source(10));
      final second = await repo.importLocal(
        name: 'two.mp3',
        source: source(10),
      );
      final playlist = await repo.createPlaylist(
        'Music',
        LibraryMediaKind.audio,
      );
      await Future.wait([
        repo.addPlaylistEntry(playlist.id, first),
        repo.addPlaylistEntry(playlist.id, second),
      ]);
      final current = (await repo.read()).playlists.single;
      expect(current.keys, [first.key, second.key]);
      await expectLater(
        repo.updatePlaylist(
          playlist.withKeys([second.key]),
          expected: playlist,
        ),
        throwsStateError,
      );
      expect((await repo.read()).playlists.single.keys, [
        first.key,
        second.key,
      ]);
      await repo.close();
    },
  );

  test('queue order and options survive reopen and local removal', () async {
    final storage = _Storage();
    final repo = MediaLibraryRepository(storage);
    final a = await repo.importLocal(name: 'one.mp3', source: source(10));
    final b = await repo.importLocal(name: 'two.mp3', source: source(10));
    const options = LibraryPlaybackOptions(
      shuffle: true,
      repeat: LibraryRepeat.all,
      sort: LibrarySort.title,
    );
    await repo.saveQueue(
      LibraryMediaKind.audio,
      LibraryQueueResume([
        LibraryQueueRef.fromItem(b),
        LibraryQueueRef.fromItem(a),
      ], a.key),
      options: options,
    );
    await repo.close();
    final reopened = MediaLibraryRepository(storage);
    final snapshot = await reopened.read();
    expect(snapshot.optionsFor(LibraryMediaKind.audio).shuffle, isTrue);
    expect(
      snapshot.optionsFor(LibraryMediaKind.audio).repeat,
      LibraryRepeat.all,
    );
    expect(
      snapshot.optionsFor(LibraryMediaKind.video).repeat,
      LibraryRepeat.off,
    );
    expect(snapshot.queues[LibraryMediaKind.audio]!.entries.map((e) => e.key), [
      b.key,
      a.key,
    ]);
    await reopened.removeLocal(b.key);
    expect(
      (await reopened.read())
          .queues[LibraryMediaKind.audio]!
          .entries
          .single
          .key,
      a.key,
    );
    await reopened.removeLocal(a.key);
    expect((await reopened.read()).queues, isEmpty);
    expect(
      (await reopened.read()).optionsFor(LibraryMediaKind.audio).shuffle,
      isTrue,
    );
    await reopened.close();
  });

  test(
    'add and play-next queue changes are atomic and revisions are explicit',
    () async {
      final repo = MediaLibraryRepository(_Storage());
      LibraryMediaItem item(String key, String cid) => LibraryMediaItem(
        key: 'cloud:$key',
        kind: LibraryMediaKind.audio,
        source: LibraryMediaSource.cloud,
        title: '$key.mp3',
        size: 10,
        modifiedAtMs: 1,
        contentId: cid,
      );
      final a = item('a', 'a' * 64);
      final b = item('b', 'b' * 64);
      final c = item('c', 'c' * 64);
      await Future.wait([repo.addQueueEntry(a), repo.addQueueEntry(b)]);
      await repo.addQueueEntry(c, playNext: true);
      final state = await repo.read();
      expect(state.queues[LibraryMediaKind.audio]!.entries.map((e) => e.key), [
        a.key,
        c.key,
        b.key,
      ]);
      final updated = item('b', 'd' * 64);
      await repo.addQueueEntry(updated, playNext: true);
      final latest = (await repo.read()).queues[LibraryMediaKind.audio]!;
      expect(latest.currentKey, a.key);
      expect(latest.entries.map((e) => e.key), [a.key, b.key, c.key]);
      expect(latest.entries[1].matches(updated), isTrue);
      expect(latest.entries[1].matches(b), isFalse);
      await repo.close();
    },
  );

  test('old catalogue without queue fields keeps compatible defaults', () {
    final old = MediaLibrarySnapshot().toJson()
      ..remove('playback')
      ..remove('queues');
    final restored = MediaLibrarySnapshot.fromJson(old);
    expect(restored.queues, isEmpty);
    expect(restored.optionsFor(LibraryMediaKind.audio).shuffle, isFalse);
  });

  test(
    'playback order and cap survive clock corrections and reopening',
    () async {
      final storage = _Storage();
      final reference = DateTime.utc(2026, 12, 10);
      var wall = reference;
      // A v1 catalogue with 1000 old calendar-only rows.
      final legacy = MediaLibrarySnapshot(
        history: {
          for (var i = 0; i < 1000; i++)
            'cloud:legacy-$i': LibraryPlaybackMark(
              contentId: 'a' * 64,
              positionMs: 1,
              durationMs: 1000,
              playedAtMs: reference.millisecondsSinceEpoch + i,
            ),
        },
      );
      await storage.storeFile(
        mediaLibraryIndexId,
        Uint8List.fromList(utf8.encode(jsonEncode(legacy.toJson()))),
      );
      LibraryMediaItem item(String key) => LibraryMediaItem(
        key: 'cloud:$key',
        kind: LibraryMediaKind.video,
        source: LibraryMediaSource.cloud,
        title: '$key.mp4',
        size: 1000,
        modifiedAtMs: 1,
        contentId: 'b' * 64,
      );
      var repo = MediaLibraryRepository(storage, wallClock: () => wall);
      final updates = <LibraryMediaItem>[];
      final dates = <int>[];
      for (final offset in clockStandOffsets) {
        wall = reference.add(Duration(seconds: offset));
        final row = item('new-${updates.length}');
        updates.add(row);
        dates.add(wall.millisecondsSinceEpoch);
        await repo.recordPlayback(row, 250, 1000);
      }
      await repo.close();
      // Preserve actual calendar presentation, even when it is before 1970.
      wall = DateTime.utc(1960);
      repo = MediaLibraryRepository(storage, wallClock: () => wall);
      final latest = item('legacy-999');
      await repo.recordPlayback(latest, 500, 1000);
      final snapshot = await repo.read();
      expect(snapshot.history, hasLength(1000));
      expect(
        snapshot.history[latest.key]?.playedAtMs,
        wall.millisecondsSinceEpoch,
      );
      expect(snapshot.resumePositionMs(latest), 500);
      for (var i = 0; i < updates.length; i++) {
        final mark = snapshot.history[updates[i].key]!;
        expect(mark.sequence, i + 1);
        expect(mark.playedAtMs, dates[i]);
        expect(snapshot.resumePositionMs(updates[i]), 250);
        expect(
          compareLibraryPlaybackRecency(snapshot.history[latest.key], mark),
          greaterThan(0),
        );
      }
      expect(snapshot.history['cloud:legacy-0'], isNull);
      final local = await repo.importLocal(
        name: 'local.mp4',
        source: source(100),
      );
      expect(local.modifiedAtMs, wall.millisecondsSinceEpoch);
      await repo.close();
      repo = MediaLibraryRepository(storage);
      expect(
        (await repo.read()).local.single.modifiedAtMs,
        wall.millisecondsSinceEpoch,
      );
      expect((await repo.read()).resumePositionMs(latest), 500);
      await repo.close();
    },
  );

  test('playback sequence compaction preserves the order and dates', () async {
    final storage = _Storage();
    final current = MediaLibrarySnapshot(
      history: {
        'cloud:a': LibraryPlaybackMark(
          contentId: 'a' * 64,
          positionMs: 1,
          durationMs: 1000,
          playedAtMs: 999,
          sequence: 0x1ffffffffffffe,
        ),
        'cloud:b': LibraryPlaybackMark(
          contentId: 'b' * 64,
          positionMs: 1,
          durationMs: 1000,
          playedAtMs: 1,
          sequence: 0x1fffffffffffff,
        ),
      },
    );
    await storage.storeFile(
      mediaLibraryIndexId,
      Uint8List.fromList(utf8.encode(jsonEncode(current.toJson()))),
    );
    final repo = MediaLibraryRepository(storage);
    await repo.recordPlayback(
      LibraryMediaItem(
        key: 'cloud:c',
        kind: LibraryMediaKind.video,
        source: LibraryMediaSource.cloud,
        title: 'c.mp4',
        size: 1000,
        modifiedAtMs: 1,
        contentId: 'c' * 64,
      ),
      25,
      1000,
    );
    final rows = (await repo.read()).history;
    expect(rows['cloud:a']?.sequence, 1);
    expect(rows['cloud:b']?.sequence, 2);
    expect(rows['cloud:c']?.sequence, 3);
    expect(rows['cloud:a']?.playedAtMs, 999);
    expect(rows['cloud:b']?.playedAtMs, 1);
    await repo.close();
  });

  test('resume mark never applies to replaced cloud content', () async {
    final storage = _Storage();
    final repository = MediaLibraryRepository(storage);
    LibraryMediaItem cloud(String cid) => LibraryMediaItem(
      key: 'cloud:logical',
      kind: LibraryMediaKind.video,
      source: LibraryMediaSource.cloud,
      title: 'file.mp4',
      size: 1000,
      modifiedAtMs: 1,
      contentId: cid,
    );
    await repository.recordPlayback(cloud('a' * 64), 250, 1000);
    final snapshot = await repository.read();
    expect(snapshot.resumePositionMs(cloud('a' * 64)), 250);
    expect(snapshot.resumePositionMs(cloud('b' * 64)), 0);
    await repository.close();
  });
}
