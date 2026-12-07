import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/range_sources.dart';
import '../../core/ids.dart';
import '../../data/storage/storage.dart';
import '../../domain/space_post.dart';
import '../../state/group_service.dart';
import '../../state/messaging_core.dart';
import '../../domain/file_names.dart';
import '../../domain/media_object.dart' show kInlineImageMaxBytes;
import '../../domain/media_subtitles.dart';
import '../../domain/video_publication.dart';
import '../../state/app_controller.dart';
import '../../state/messaging_providers.dart';
import '../../state/thumbnail.dart';

/// A cover is a newly generated bounded PNG, never the selected original or
/// its EXIF metadata. Inspect dimensions before asking the codec to decode.
Future<({Uint8List bytes, int width, int height})?> prepareVideoCover(
  Uint8List bytes,
) async {
  if (bytes.isEmpty || bytes.length > kInlineImageMaxBytes) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 ||
        height <= 0 ||
        width > 12000 ||
        height > 12000 ||
        width * height > 40000000) {
      return null;
    }
    final cover = await makeInlineImageB64(bytes, rawMax: maxVideoCoverBytes);
    if (cover == null ||
        cover.w > maxVideoCoverDimension ||
        cover.h > maxVideoCoverDimension) {
      return null;
    }
    return (bytes: base64Decode(cover.b64), width: cover.w, height: cover.h);
  } catch (_) {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}

Future<MediaObject?> pickAndRegisterVideoSupplement(
  WidgetRef ref,
  VideoPublicationSupplement supplement,
) async {
  final app = ref.read(appControllerProvider.notifier);
  final lease = app.leaseIdentity();
  final messaging = ref.read(messagingServiceProvider);
  final cover = supplement == VideoPublicationSupplement.cover;
  final result = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: cover ? ['png', 'jpg', 'jpeg', 'webp'] : ['srt', 'vtt'],
    allowMultiple: false,
    withData: false,
  );
  if (!app.holdsIdentity(lease) || result == null || result.files.isEmpty) {
    return null;
  }
  final file = result.files.single;
  final path = file.path;
  if (path == null) return null;
  final source = await fileRangeSource(path);
  if (source == null) return null;
  final Uint8List? raw;
  try {
    final limit = cover ? kInlineImageMaxBytes : maxMediaSubtitleBytes;
    if (!app.holdsIdentity(lease) || source.size <= 0 || source.size > limit) {
      return null;
    }
    raw = await source.read(0, source.size);
    if (raw == null || raw.length != source.size) return null;
  } finally {
    await source.dispose();
  }
  if (!app.holdsIdentity(lease)) return null;
  final Uint8List payload;
  final String name, mime;
  int? width, height;
  if (cover) {
    final resized = await prepareVideoCover(raw);
    if (resized == null || !app.holdsIdentity(lease)) return null;
    payload = resized.bytes;
    width = resized.width;
    height = resized.height;
    name = 'cover.png';
    mime = 'image/png';
  } else {
    name = safeFileLeaf(file.name);
    final lower = name.toLowerCase();
    if (!lower.endsWith('.srt') && !lower.endsWith('.vtt')) return null;
    try {
      MediaSubtitleTrack.parse(name, raw);
    } on FormatException {
      return null;
    }
    payload = raw;
    mime = lower.endsWith('.vtt') ? 'text/vtt' : 'application/x-subrip';
  }
  if (!app.holdsIdentity(lease)) return null;
  final cid = await messaging.registerGroupContent(payload, name: name);
  if (!app.holdsIdentity(lease)) return null;
  final media = MediaObject(
    kind: cover ? videoCoverKind : videoSubtitleKind,
    contentId: cid,
    name: name,
    mimeType: mime,
    size: payload.length,
    width: width,
    height: height,
  );
  return (cover ? validVideoCover(media) : validVideoSubtitle(media))
      ? media
      : null;
}

/// Resolve only the current signed publication in the same access scope.
/// A caption reference does not grant access to an arbitrary stored blob.
Future<({MediaObject media, NodeId author})?> _currentSupplement({
  required GroupService service,
  required NodeId spaceId,
  required String postId,
  required String videoCid,
  required String supplementCid,
  required VideoPublicationSupplement kind,
  required bool publicOnly,
}) async {
  final posts = publicOnly
      ? (await service.publicSpaceSubscription(spaceId))?.feed.posts ??
            const <SpacePostView>[]
      : await service.postsOf(spaceId);
  final post = posts.where((p) => p.postId == postId).firstOrNull;
  if (post == null) return null;
  final details = VideoPublicationDetails.fromPost(post);
  if (details == null || details.video.contentId != videoCid) return null;
  final media = kind == VideoPublicationSupplement.cover
      ? (details.cover?.contentId == supplementCid ? details.cover : null)
      : details.subtitles
            .where((s) => s.contentId == supplementCid)
            .firstOrNull;
  return media == null ? null : (media: media, author: post.author);
}

List<MediaSubtitleOption> videoPublicationSubtitleOptions({
  required VideoPublicationDetails details,
  required GroupService service,
  required MessagingService messaging,
  required Storage storage,
  required NodeId spaceId,
  required String postId,
  required bool publicOnly,
  required bool Function() current,
}) => [
  for (final subtitle in details.subtitles)
    MediaSubtitleOption(
      label: subtitle.name!,
      load: (cancelled) async {
        final loaded = await _loadPublishedSupplement(
          service: service,
          messaging: messaging,
          storage: storage,
          spaceId: spaceId,
          postId: postId,
          videoCid: details.video.contentId!,
          supplementCid: subtitle.contentId!,
          kind: VideoPublicationSupplement.subtitle,
          publicOnly: publicOnly,
          current: current,
          cancelled: cancelled,
        );
        if (loaded == null) return null;
        try {
          return MediaSubtitleTrack.parse(loaded.media.name!, loaded.bytes);
        } on FormatException {
          return null;
        }
      },
    ),
];

Future<({MediaObject media, Uint8List bytes})?> _loadPublishedSupplement({
  required GroupService service,
  required MessagingService messaging,
  required Storage storage,
  required NodeId spaceId,
  required String postId,
  required String videoCid,
  required String supplementCid,
  required VideoPublicationSupplement kind,
  required bool publicOnly,
  required bool Function() current,
  required Future<void> cancelled,
}) async {
  var retired = false;
  unawaited(cancelled.then((_) => retired = true));
  bool alive() => !retired && current() && storage.isOpen;
  Future<({MediaObject media, NodeId author})?> admitted() =>
      _currentSupplement(
        service: service,
        spaceId: spaceId,
        postId: postId,
        videoCid: videoCid,
        supplementCid: supplementCid,
        kind: kind,
        publicOnly: publicOnly,
      );
  try {
    if (!alive()) return null;
    final initial = await admitted();
    if (initial == null || !alive()) return null;
    if (!await storage.hasFile(supplementCid)) {
      final result = Completer<bool>();
      void finish(bool ok) {
        if (!result.isCompleted) result.complete(ok);
      }

      Timer? idle;
      var lastProgress = -1;
      void resetIdle() {
        idle?.cancel();
        idle = Timer(const Duration(seconds: 45), () => finish(false));
      }

      resetIdle();
      final subscriptions = <StreamSubscription<dynamic>>[
        messaging.contentReceived
            .where((e) => e.contentId == supplementCid && e.savedToPath == null)
            .listen((_) => finish(true)),
        messaging.contentDownloadFailed
            .where((id) => id == supplementCid)
            .listen((_) => finish(false)),
        messaging.contentDownloadCancelled
            .where((id) => id == supplementCid)
            .listen((_) => finish(false)),
        messaging.contentProgress
            .where((e) => e.contentId == supplementCid)
            .listen((e) {
              if (e.done > lastProgress) {
                lastProgress = e.done;
                resetIdle();
              }
            }),
      ];
      try {
        if (!alive()) return null;
        final started = await Future.any<bool>([
          publicOnly
              ? service.requestSubscribedPublicSpaceMedia(
                  spaceId,
                  supplementCid,
                )
              : service.fetchGroupContent(
                  spaceId,
                  supplementCid,
                  initial.author,
                ),
          result.future,
          cancelled.then((_) => false),
        ]);
        if (!alive()) return null;
        final held = await storage.hasFile(supplementCid);
        if (!held &&
            (!started ||
                !await Future.any<bool>([
                  result.future,
                  cancelled.then((_) => false),
                ]))) {
          return null;
        }
      } finally {
        idle?.cancel();
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
      }
    }
    if (!alive()) return null;
    final projection = await admitted();
    if (projection == null || !alive()) return null;
    final media = projection.media;
    final bytes = await storage.loadFile(
      supplementCid,
      maxBytes: kind == VideoPublicationSupplement.cover
          ? maxVideoCoverBytes
          : maxMediaSubtitleBytes,
    );
    if (!alive() || bytes == null || bytes.length != media.size) return null;
    final afterRead = await admitted();
    if (!alive() || afterRead == null || afterRead.media.size != bytes.length) {
      return null;
    }
    return (media: afterRead.media, bytes: bytes);
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> loadPublishedVideoCover({
  required VideoPublicationDetails details,
  required GroupService service,
  required MessagingService messaging,
  required Storage storage,
  required NodeId spaceId,
  required String postId,
  required bool publicOnly,
  required bool Function() current,
  required Future<void> cancelled,
}) async {
  final cover = details.cover;
  if (cover == null) return null;
  final loaded = await _loadPublishedSupplement(
    service: service,
    messaging: messaging,
    storage: storage,
    spaceId: spaceId,
    postId: postId,
    videoCid: details.video.contentId!,
    supplementCid: cover.contentId!,
    kind: VideoPublicationSupplement.cover,
    publicOnly: publicOnly,
    current: current,
    cancelled: cancelled,
  );
  if (loaded == null || !current()) return null;
  return _validatedCoverBytes(loaded.bytes, loaded.media);
}

/// Read only already-held cover bytes for list previews. The real encoded
/// dimensions, not just signed metadata, must satisfy the thumbnail cap.
Future<Uint8List?> readHeldVideoCover(
  Storage storage,
  MediaObject cover,
) async {
  if (!validVideoCover(cover)) return null;
  try {
    final bytes = await storage.loadFile(
      cover.contentId!,
      maxBytes: maxVideoCoverBytes,
    );
    if (bytes == null) return null;
    return _validatedCoverBytes(bytes, cover);
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> _validatedCoverBytes(
  Uint8List bytes,
  MediaObject cover,
) async {
  if (!validVideoCover(cover) ||
      bytes.length != cover.size ||
      bytes.length < 8 ||
      !const [
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
      ].indexed.every((e) => bytes[e.$1] == e.$2)) {
    return null;
  }
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width != cover.width ||
        descriptor.height != cover.height ||
        descriptor.width > maxVideoCoverDimension ||
        descriptor.height > maxVideoCoverDimension) {
      return null;
    }
    return bytes;
  } catch (_) {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}
