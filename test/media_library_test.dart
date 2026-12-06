import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/media_library.dart';
import 'package:xveil/domain/media_object.dart';

CloudItem cloud(
  String id,
  String name,
  String? mime, {
  bool deleted = false,
  int modified = 1,
}) => CloudItem(
  id: id,
  kind: CloudItemKind.file,
  name: name,
  contentId: 'a' * 64,
  size: 100,
  createdAtMs: 1,
  modifiedAtMs: modified,
  revision: 1,
  deleted: deleted,
  mime: mime,
);

void main() {
  test(
    'media classification is scoped to audio/video MIME or known extensions',
    () {
      expect(libraryMediaKind('album.FLAC', null), LibraryMediaKind.audio);
      expect(libraryMediaKind('file', 'video/mp4'), LibraryMediaKind.video);
      expect(libraryMediaKind('video.mp4', 'text/plain'), isNull);
      expect(libraryMediaKind('notes.txt', null), isNull);
    },
  );

  test(
    'cloud tombstones stay absent and logical identity survives revision',
    () {
      expect(
        LibraryMediaItem.fromCloud(
          cloud('x', 'old.mp4', 'video/mp4', deleted: true),
        ),
        isNull,
      );
      final old = LibraryMediaItem.fromCloud(
        cloud('x', 'old.mp4', 'video/mp4'),
      )!;
      final updated = LibraryMediaItem.fromCloud(
        cloud('x', 'new.mp4', 'video/mp4', modified: 2),
      )!;
      expect(old.key, updated.key);
      final items = filterLibraryMedia([
        updated,
        old,
      ], kind: LibraryMediaKind.video);
      expect(items.single.title, 'new.mp4');
    },
  );

  test(
    'cloud and channel references never collapse or cross source filters',
    () {
      final personal = LibraryMediaItem.fromCloud(
        cloud('x', 'song.mp3', 'audio/mpeg'),
      )!;
      final channel = LibraryMediaItem.fromChannel(
        channelId: 'group',
        channelName: 'Live music',
        postId: 'post',
        publishedAtMs: 5,
        media: MediaObject(
          kind: 'audio',
          name: 'song.mp3',
          mimeType: 'audio/mpeg',
          contentId: 'a' * 64,
          size: 100,
        ),
      )!;
      expect(personal.contentId, channel.contentId);
      expect(personal.key, isNot(channel.key));
      expect(
        filterLibraryMedia([personal, channel], kind: LibraryMediaKind.audio),
        hasLength(2),
      );
      expect(
        filterLibraryMedia(
          [personal, channel],
          kind: LibraryMediaKind.audio,
          filter: LibraryMediaFilter.channel,
        ).single,
        channel,
      );
      expect(
        filterLibraryMedia(
          [personal, channel],
          kind: LibraryMediaKind.audio,
          query: 'live music',
        ).single,
        channel,
      );
      expect(
        filterLibraryMedia(
          [personal, channel],
          kind: LibraryMediaKind.audio,
          filter: LibraryMediaFilter.favorites,
          favorites: {personal.key},
        ).single,
        personal,
      );
    },
  );
}
