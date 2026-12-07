import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';

import 'package:xveil/domain/range_source.dart';
import 'package:xveil/domain/media_playback_queue.dart';
import 'package:xveil/domain/media_library.dart';
import 'package:xveil/state/media_library_repository.dart';

import '../support/music_tag_fixture.dart';

void main() {
  final available = ensureHiddenVolumeLoaded();
  test(
    'private imported media and catalogue survive native storage reopen',
    () async {
      final dir = await Directory.systemTemp.createTemp('xveil-media-store-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/media.store';
      HiddenVolumeStorage storage() =>
          HiddenVolumeStorage(hvSpaceOpener(path, argon: hv.ArgonPreset.min));
      final first = storage();
      expect(
        await first.open(password: 'test-media', createIfMissing: true),
        isTrue,
      );
      final repository = MediaLibraryRepository(first);
      final bytes = Uint8List.fromList(List.generate(640000, (i) => i % 251));
      final item = await repository.importLocal(
        name: 'movie.mp4',
        source: RangeSource(
          size: bytes.length,
          read: (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
        ),
      );
      final music = taggedMp3();
      final track = await repository.importLocal(
        name: 'track.mp3',
        source: RangeSource(
          size: music.length,
          read: (offset, length) async =>
              Uint8List.sublistView(music, offset, offset + length),
        ),
      );
      expect(track.displayTitle, 'Track name');
      await repository.toggleFavorite(item.key);
      await repository.saveQueue(
        LibraryMediaKind.video,
        LibraryQueueResume([LibraryQueueRef.fromItem(item)], item.key),
        options: const LibraryPlaybackOptions(repeat: LibraryRepeat.one),
      );
      await repository.close();
      await first.close();

      final reopened = storage();
      expect(await reopened.open(password: 'test-media'), isTrue);
      try {
        final repo = MediaLibraryRepository(reopened);
        final snapshot = await repo.read();
        expect(
          snapshot.local
              .firstWhere((e) => e.kind == LibraryMediaKind.video)
              .contentId,
          item.contentId,
        );
        final restoredTrack = snapshot.local.firstWhere(
          (e) => e.kind == LibraryMediaKind.audio,
        );
        expect(restoredTrack.contentId, track.contentId);
        expect(snapshot.musicFor(restoredTrack)?.artist, 'Альфа');
        expect(snapshot.musicFor(restoredTrack)?.album, 'Album One');
        expect(snapshot.favorites, {item.key});
        expect(snapshot.queues[LibraryMediaKind.video]!.currentKey, item.key);
        expect(
          snapshot.optionsFor(LibraryMediaKind.video).repeat,
          LibraryRepeat.one,
        );
        expect(
          await reopened.readFileRange(item.contentId!, 250000, 20000),
          bytes.sublist(250000, 270000),
        );
        final shared = await reopened.sharedContentReferenceSnapshot();
        expect(shared.storedContentIds, isNot(contains(item.contentId)));
        await repo.removeLocal(item.key);
        expect(await reopened.hasFile(item.contentId!), isFalse);
        await repo.removeLocal(track.key);
        expect((await repo.read()).musicTags, isEmpty);
        expect((await repo.read()).pending, isEmpty);
        await repo.close();
      } finally {
        await reopened.close();
      }
    },
    skip: available ? null : 'native hidden volume library unavailable',
  );
}
