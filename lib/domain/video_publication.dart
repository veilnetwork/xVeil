import 'media_library.dart';
import 'media_subtitles.dart';
import 'space_post.dart';

/// Video supplements use ordinary signed media references. Adding fields to
/// the legacy canonical post would change its signature on older peers;
/// these kind labels leave the old JSON shape and its content grants intact.
const videoCoverKind = 'video-cover';
const videoSubtitleKind = 'video-subtitle';
const int maxVideoCoverBytes = 64000;
const int maxVideoCoverDimension = 512;
const int maxVideoSubtitleTracks = 16;
const int maxVideoTags = 12;

enum VideoPublicationSupplement { cover, subtitle }

bool isVideoPublicationType(SpacePostType type) =>
    type == SpacePostType.video || type == SpacePostType.shortVideo;

bool isVideoSupplement(MediaObject media) =>
    media.kind == videoCoverKind || media.kind == videoSubtitleKind;

bool isPrimaryVideo(MediaObject media) =>
    media.kind == 'video' &&
    media.isStructurallyValid &&
    media.name != null &&
    media.size != null &&
    libraryMediaKind(media.name!, media.mimeType) == LibraryMediaKind.video;

bool validVideoCover(MediaObject media) =>
    media.kind == videoCoverKind &&
    media.isStructurallyValid &&
    media.name != null &&
    media.mimeType == 'image/png' &&
    media.size != null &&
    media.size! <= maxVideoCoverBytes &&
    media.width != null &&
    media.height != null &&
    media.width! <= maxVideoCoverDimension &&
    media.height! <= maxVideoCoverDimension;

bool validVideoSubtitle(MediaObject media) =>
    media.kind == videoSubtitleKind &&
    media.isStructurallyValid &&
    media.name != null &&
    media.size != null &&
    media.size! <= maxMediaSubtitleBytes &&
    ((media.name!.toLowerCase().endsWith('.srt') &&
            media.mimeType == 'application/x-subrip') ||
        (media.name!.toLowerCase().endsWith('.vtt') &&
            media.mimeType == 'text/vtt'));

/// Supplement references are scoped to a single primary video in the same
/// signed publication. Never infer an association for multi-video posts.
bool validVideoSupplements(SpacePostType type, Iterable<MediaObject> media) {
  final supplements = media.where(isVideoSupplement).toList();
  if (supplements.isEmpty) return true;
  if (!isVideoPublicationType(type) ||
      media.where(isPrimaryVideo).length != 1) {
    return false;
  }
  final covers = supplements.where((e) => e.kind == videoCoverKind).toList();
  final subtitles = supplements
      .where((e) => e.kind == videoSubtitleKind)
      .toList();
  return covers.length <= 1 &&
      covers.every(validVideoCover) &&
      subtitles.length <= maxVideoSubtitleTracks &&
      subtitles.every(validVideoSubtitle);
}

/// Tags remain readable hashtags in a trailing paragraph of the existing
/// signed body. Older clients display them naturally, not as a hidden
/// serialization extension.
final _tagPattern = RegExp(r'^[\p{L}\p{N}_-]{1,40}$', unicode: true);

List<String> parseVideoTagInput(String input) {
  if (input.trim().isEmpty) return const [];
  final tags = <String>[];
  final seen = <String>{};
  for (final raw in input.split(',')) {
    final tag = raw
        .trim()
        .replaceFirst(RegExp(r'^#'), '')
        .replaceAll(RegExp(r'\s+'), '_');
    if (!_tagPattern.hasMatch(tag)) {
      throw const FormatException('invalid video tag');
    }
    if (seen.add(tag.toLowerCase())) tags.add(tag);
    if (tags.length > maxVideoTags) {
      throw const FormatException('too many video tags');
    }
  }
  return List.unmodifiable(tags);
}

({String description, List<String> tags}) splitVideoBody(String body) {
  final endTrimmed = body.trimRight();
  final split = endTrimmed.lastIndexOf('\n\n');
  final line = split < 0 ? endTrimmed : endTrimmed.substring(split + 2);
  final words = line.split(RegExp(r'[ \t]+'));
  if (words.isEmpty ||
      words.length > maxVideoTags ||
      words.any(
        (word) =>
            !word.startsWith('#') || !_tagPattern.hasMatch(word.substring(1)),
      )) {
    return (description: body, tags: const []);
  }
  final tags = <String>[];
  final seen = <String>{};
  for (final word in words) {
    final tag = word.substring(1);
    if (seen.add(tag.toLowerCase())) tags.add(tag);
  }
  return (
    description: split < 0 ? '' : endTrimmed.substring(0, split),
    tags: tags,
  );
}

String composeVideoBody(String description, Iterable<String> tags) {
  final normalized = parseVideoTagInput(tags.join(','));
  if (normalized.isEmpty) return description;
  final body = description.trimRight();
  final line = normalized.map((tag) => '#$tag').join(' ');
  return body.isEmpty ? line : '$body\n\n$line';
}

class VideoPublicationDetails {
  const VideoPublicationDetails({
    required this.video,
    required this.description,
    required this.tags,
    this.cover,
    this.subtitles = const [],
  });
  final MediaObject video;
  final MediaObject? cover;
  final List<MediaObject> subtitles;
  final String description;
  final List<String> tags;

  static VideoPublicationDetails? fromPost(SpacePostView post) {
    if (!isVideoPublicationType(post.type) || post.mediaHiddenByRetention) {
      return null;
    }
    final video = post.media.where(isPrimaryVideo).toList();
    if (video.length != 1 || !validVideoSupplements(post.type, post.media)) {
      return null;
    }
    final body = splitVideoBody(post.body);
    return VideoPublicationDetails(
      video: video.single,
      description: body.description,
      tags: List.unmodifiable(body.tags),
      cover: post.media.where(validVideoCover).firstOrNull,
      subtitles: List.unmodifiable(post.media.where(validVideoSubtitle)),
    );
  }
}
