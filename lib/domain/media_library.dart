import 'dart:convert';

import 'cloud.dart';
import 'media_object.dart';
import 'music_metadata.dart';

enum LibraryMediaKind { video, audio }

enum LibraryMediaSource { device, cloud, channel }

enum LibraryMediaFilter { all, device, cloud, channel, favorites, history }

/// Classifies an admitted media object. The name is only a fallback when
/// no useful MIME type is available; neither value is treated as a decoder
/// capability or permission to open arbitrary files.
LibraryMediaKind? libraryMediaKind(String name, String? mime) {
  final type = mime?.split(';').first.trim().toLowerCase();
  if (type?.startsWith('video/') ?? false) return LibraryMediaKind.video;
  if (type?.startsWith('audio/') ?? false) return LibraryMediaKind.audio;
  if (type != null && type.isNotEmpty && type != 'application/octet-stream') {
    return null;
  }
  final extension = name.toLowerCase().split('.').last;
  if (const {
    'mp4',
    'm4v',
    'mov',
    'webm',
    'mkv',
    'avi',
    'ogv',
    'mpeg',
    'mpg',
  }.contains(extension)) {
    return LibraryMediaKind.video;
  }
  if (const {
    'mp3',
    'm4a',
    'aac',
    'ogg',
    'opus',
    'wav',
    'flac',
    'aiff',
    'wma',
    'alac',
  }.contains(extension)) {
    return LibraryMediaKind.audio;
  }
  return null;
}

/// References an object without copying or weakening its ownership.
/// A channel reference is scoped to its post; a personal cloud item's
/// logical ID survives content replacement. Equal bytes on different
/// sources do not make those sources interchangeable.
class LibraryMediaItem {
  const LibraryMediaItem({
    required this.key,
    required this.kind,
    required this.source,
    required this.title,
    required this.size,
    required this.modifiedAtMs,
    this.contentId,
    this.mime,
    this.sourceName,
    this.localPath,
    this.channelId,
    this.postId,
    this.durationMs,
    this.fileName,
    this.tags = const [],
    this.music,
  });

  final String key;
  final LibraryMediaKind kind;
  final LibraryMediaSource source;
  final String title;
  final int size;
  final int modifiedAtMs;
  final String? contentId;
  final String? mime;
  final String? sourceName;
  final String? localPath;
  final String? channelId;
  final String? postId;
  final int? durationMs;
  // A publication title is a display label, never the decoder's file name.
  final String? fileName;
  final List<String> tags;
  final MusicMetadata? music;

  String get displayTitle => music?.title ?? title;
  String? get musicSummary {
    final fields = [
      music?.artist,
      music?.album,
      music?.genre,
    ].whereType<String>();
    return fields.isEmpty ? null : fields.join(' · ');
  }

  LibraryMediaItem withMusicMetadata(MusicMetadata? metadata) =>
      LibraryMediaItem(
        key: key,
        kind: kind,
        source: source,
        title: title,
        size: size,
        modifiedAtMs: modifiedAtMs,
        contentId: contentId,
        mime: mime,
        sourceName: sourceName,
        localPath: localPath,
        channelId: channelId,
        postId: postId,
        durationMs: durationMs,
        fileName: fileName,
        tags: tags,
        music: metadata,
      );

  static LibraryMediaItem? fromCloud(CloudItem item) {
    if (item.deleted ||
        item.kind != CloudItemKind.file ||
        item.contentId == null) {
      return null;
    }
    final kind = libraryMediaKind(item.name, item.mime);
    if (kind == null) return null;
    return LibraryMediaItem(
      key: 'cloud:${item.id}',
      kind: kind,
      source: LibraryMediaSource.cloud,
      title: item.name,
      size: item.size,
      modifiedAtMs: item.modifiedAtMs,
      contentId: item.contentId,
      mime: item.mime,
    );
  }

  static LibraryMediaItem? fromChannel({
    required String channelId,
    required String channelName,
    required String postId,
    required int publishedAtMs,
    required MediaObject media,
    String? publicationTitle,
    List<String> tags = const [],
  }) {
    final name = media.name;
    final size = media.size;
    if (!media.isStructurallyValid ||
        media.contentId == null ||
        name == null ||
        size == null) {
      return null;
    }
    final kind = libraryMediaKind(name, media.mimeType);
    if (kind == null) return null;
    // JSON component framing avoids ambiguous concatenations of IDs.
    final identity = jsonEncode([channelId, postId, media.contentId]);
    return LibraryMediaItem(
      key: 'channel:$identity',
      kind: kind,
      source: LibraryMediaSource.channel,
      title: publicationTitle?.trim().isNotEmpty == true
          ? publicationTitle!
          : name,
      fileName: name,
      tags: List.unmodifiable(tags),
      size: size,
      modifiedAtMs: publishedAtMs,
      contentId: media.contentId,
      mime: media.mimeType,
      sourceName: channelName,
      channelId: channelId,
      postId: postId,
      durationMs: media.durationMs,
    );
  }
}

List<LibraryMediaItem> filterLibraryMedia(
  Iterable<LibraryMediaItem> items, {
  required LibraryMediaKind kind,
  LibraryMediaFilter filter = LibraryMediaFilter.all,
  String query = '',
  Set<String> favorites = const {},
  Set<String> history = const {},
}) {
  final needle = query.trim().toLowerCase();
  final unique = <String, LibraryMediaItem>{};
  for (final item in items) {
    if (item.kind != kind) continue;
    final matches = switch (filter) {
      LibraryMediaFilter.all => true,
      LibraryMediaFilter.device => item.source == LibraryMediaSource.device,
      LibraryMediaFilter.cloud => item.source == LibraryMediaSource.cloud,
      LibraryMediaFilter.channel => item.source == LibraryMediaSource.channel,
      LibraryMediaFilter.favorites => favorites.contains(item.key),
      LibraryMediaFilter.history => history.contains(item.key),
    };
    if (!matches) continue;
    if (needle.isNotEmpty &&
        !item.title.toLowerCase().contains(needle) &&
        !(item.music?.matches(needle) ?? false) &&
        !(item.sourceName?.toLowerCase().contains(needle) ?? false) &&
        !(item.fileName?.toLowerCase().contains(needle) ?? false) &&
        !item.tags.any(
          (tag) =>
              tag.toLowerCase().contains(needle) ||
              '#${tag.toLowerCase()}'.contains(needle),
        )) {
      continue;
    }
    final previous = unique[item.key];
    if (previous == null || item.modifiedAtMs >= previous.modifiedAtMs) {
      unique[item.key] = item;
    }
  }
  return unique.values.toList()..sort((a, b) {
    final byDate = b.modifiedAtMs.compareTo(a.modifiedAtMs);
    return byDate == 0 ? a.key.compareTo(b.key) : byDate;
  });
}
