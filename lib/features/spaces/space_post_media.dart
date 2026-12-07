import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/document_export.dart';
import '../../core/log.dart';
import '../common/document_export_review.dart';
import '../common/attachment_image.dart';
import '../common/attachment_image_viewer.dart';
import '../../core/ids.dart';
import '../../state/app_controller.dart';
import '../../core/filesystem_errors.dart';
import '../../data/serve_source.dart';
import '../../data/storage/storage.dart';
import '../../domain/chat_file_export.dart';
import '../../domain/media_file_name.dart';
import '../../domain/media_object.dart' show kInlineImageMaxBytes;
import '../../domain/space_post.dart';
import '../../domain/video_publication.dart';
import '../../domain/media_subtitles.dart';
import 'video_publication_media.dart';
import '../../l10n/app_localizations.dart';
import '../../state/group_service_providers.dart';
import '../../state/messaging.dart'
    show
        contentDownloadStatusProvider,
        kMaxIncomingFileBytes,
        messagingServiceProvider;
import '../../state/providers.dart';
import '../chat/cancelable_download_progress.dart';
import '../chat/video_player_screen.dart';

typedef SpacePostMediaPickResult = ({List<MediaObject> media, int rejected});

/// Registers recorder output through the same content-addressed path as picked
/// publication files. Recorder bytes never enter the signed post or draft;
/// only this strict [MediaObject] reference does.
Future<MediaObject?> registerSpacePostRecording(
  WidgetRef ref, {
  required Uint8List bytes,
  required String name,
  required String kind,
  required String mimeType,
  required int durationMs,
}) async {
  if (bytes.isEmpty || name.isEmpty || kind.isEmpty || durationMs < 0) {
    return null;
  }
  final contentId = await ref
      .read(messagingServiceProvider)
      .registerGroupContent(bytes, name: name);
  final media = MediaObject(
    contentId: contentId,
    kind: kind,
    name: name,
    mimeType: mimeType,
    size: bytes.length,
    durationMs: durationMs,
  );
  return media.isStructurallyValid ? media : null;
}

String spacePostMediaKind(String name) {
  if (isImageFileName(name)) return 'image';
  if (isVideoFileName(name)) return 'video';
  final lower = name.toLowerCase();
  if (lower.endsWith('.mp3') ||
      lower.endsWith('.m4a') ||
      lower.endsWith('.aac') ||
      lower.endsWith('.ogg') ||
      lower.endsWith('.opus') ||
      lower.endsWith('.wav') ||
      lower.endsWith('.flac')) {
    return 'audio';
  }
  return 'file';
}

String? spacePostMediaMimeType(String name) {
  final lower = name.toLowerCase();
  const known = <String, String>{
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.png': 'image/png',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.bmp': 'image/bmp',
    '.mp4': 'video/mp4',
    '.m4v': 'video/x-m4v',
    '.mov': 'video/quicktime',
    '.webm': 'video/webm',
    '.mkv': 'video/x-matroska',
    '.mp3': 'audio/mpeg',
    '.m4a': 'audio/mp4',
    '.aac': 'audio/aac',
    '.ogg': 'audio/ogg',
    '.opus': 'audio/opus',
    '.wav': 'audio/wav',
    '.flac': 'audio/flac',
    '.pdf': 'application/pdf',
    '.txt': 'text/plain',
  };
  for (final entry in known.entries) {
    if (lower.endsWith(entry.key)) return entry.value;
  }
  return null;
}

/// Registers user-picked publication media in the existing content-addressed
/// group path. Small files enter the encrypted blob store; large path-backed
/// files keep a verified, restart-durable streaming source. The returned refs
/// are metadata only — bytes never enter the signed SpacePost row.
Future<SpacePostMediaPickResult> pickAndRegisterSpacePostMedia(
  WidgetRef ref, {
  required int remaining,
}) async {
  if (remaining <= 0) {
    return (media: const <MediaObject>[], rejected: 0);
  }
  // Both taken BEFORE the picker: a file dialog hands control to the platform
  // for as long as the user wants it, and in all-online mode the identity can
  // change while it is open. Reading the service AFTER the await registered
  // the blobs against whoever was active by then, while the caller went on to
  // sign a post in the Space it started in — a row naming content only the
  // other identity holds (report21 X21-M1).
  final app = ref.read(appControllerProvider.notifier);
  final lease = app.leaseIdentity();
  final messaging = ref.read(messagingServiceProvider);

  final picked = await FilePicker.pickFiles(allowMultiple: true);
  if (picked == null || !app.holdsIdentity(lease)) {
    return (media: const <MediaObject>[], rejected: 0);
  }
  String? deniedPath;
  final media = <MediaObject>[];
  var rejected = picked.files.length > remaining
      ? picked.files.length - remaining
      : 0;
  for (final file in picked.files.take(remaining)) {
    if (file.name.isEmpty || file.name.length > 255) {
      rejected++;
      continue;
    }
    var size = file.size;
    if (file.path != null) {
      try {
        size = await File(file.path!).length();
      } catch (_) {}
    }
    if (size <= 0) {
      rejected++;
      continue;
    }
    final String contentId;
    try {
      if (size <= kMaxIncomingFileBytes) {
        final bytes =
            file.bytes ??
            (file.path == null ? null : await File(file.path!).readAsBytes());
        if (bytes == null || bytes.length != size) {
          rejected++;
          continue;
        }
        contentId = await messaging.registerGroupContent(
          bytes,
          name: file.name,
        );
      } else {
        final path = file.path;
        if (path == null) {
          rejected++;
          continue;
        }
        final absolutePath = File(path).absolute.path;
        final source = await veilOpenSourceForSend(
          absolutePath,
          onAccessDenied: (error) => deniedPath ??= error.path ?? absolutePath,
        );
        if (source == null) {
          rejected++;
          continue;
        }
        size = source.size;
        contentId = await messaging.registerGroupContentStreaming(
          file.name,
          source.size,
          source.read,
          close: source.close,
          sourcePath: absolutePath,
        );
      }
    } on FileSystemException catch (error) {
      if (fileSystemAccessDenied(error)) deniedPath ??= error.path ?? file.path;
      rejected++;
      continue;
    } catch (_) {
      rejected++;
      continue;
    }
    final reference = MediaObject(
      contentId: contentId,
      kind: spacePostMediaKind(file.name),
      name: file.name,
      mimeType: spacePostMediaMimeType(file.name),
      size: size,
    );
    if (!reference.isStructurallyValid) {
      rejected++;
      continue;
    }
    media.add(reference);
  }
  if (deniedPath != null && app.holdsIdentity(lease)) {
    final context = ref.context;
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            AppL10n.of(context).sendSourceAccessDenied(deniedPath!),
          ),
        ),
      );
    }
  }
  return (media: media, rejected: rejected);
}

class SpacePostMediaList extends StatelessWidget {
  const SpacePostMediaList({
    super.key,
    required this.spaceId,
    required this.post,
    this.compact = false,
    this.publicOnly = false,
  });

  final NodeId spaceId;
  final SpacePostView post;
  final bool compact;
  final bool publicOnly;

  @override
  Widget build(BuildContext context) {
    if (post.mediaHiddenByRetention) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          children: [
            const Icon(Icons.hide_image_outlined, size: 18),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                AppL10n.of(context).spaceRetentionMediaExpired,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      );
    }
    return MediaObjectList(
      spaceId: spaceId,
      author: post.author,
      media: post.media,
      postId: post.postId,
      postTitle: post.title,
      videoPublication: VideoPublicationDetails.fromPost(post),
      compact: compact,
      publicOnly: publicOnly,
    );
  }
}

/// Renders references from any Space-owned object through the same content
/// fetch/open/save path. Publications and comments intentionally share this
/// component so neither can accidentally grow a parallel media store.
class MediaObjectList extends StatelessWidget {
  const MediaObjectList({
    super.key,
    required this.spaceId,
    required this.author,
    required this.media,
    this.compact = false,
    this.publicOnly = false,
    this.postId,
    this.postTitle,
    this.videoPublication,
  });

  final NodeId spaceId;
  final NodeId author;
  final List<MediaObject> media;
  final bool compact;
  final bool publicOnly;
  final String? postId, postTitle;
  final VideoPublicationDetails? videoPublication;

  @override
  Widget build(BuildContext context) {
    if (media.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final item in media)
            _SpacePostMediaTile(
              key: ValueKey('space-post-media-${item.contentId}'),
              spaceId: spaceId,
              author: author,
              media: item,
              compact: compact,
              publicOnly: publicOnly,
              postId: postId,
              postTitle: postTitle,
              videoPublication:
                  videoPublication?.video.contentId == item.contentId
                  ? videoPublication
                  : null,
            ),
        ],
      ),
    );
  }
}

class _SpacePostMediaTile extends ConsumerStatefulWidget {
  const _SpacePostMediaTile({
    super.key,
    required this.spaceId,
    required this.author,
    required this.media,
    required this.compact,
    required this.publicOnly,
    this.postId,
    this.postTitle,
    this.videoPublication,
  });

  final NodeId spaceId;
  final NodeId author;
  final MediaObject media;
  final bool compact;
  final bool publicOnly;
  final String? postId, postTitle;
  final VideoPublicationDetails? videoPublication;

  @override
  ConsumerState<_SpacePostMediaTile> createState() =>
      _SpacePostMediaTileState();
}

class _SpacePostMediaTileState extends ConsumerState<_SpacePostMediaTile> {
  Uint8List? _image;
  Storage? _imageStorage;
  Object? _imageRead;
  bool _imageReadAttempted = false;
  Object? _tap;
  ChatFileExportCancellation? _saveCancellation;
  bool Function()? _saveCurrent;
  bool get _busy => _tap != null;
  String get _cid => widget.media.contentId!;
  bool get _isImage =>
      widget.media.kind == 'image' || widget.media.kind == videoCoverKind;

  List<MediaSubtitleOption> _subtitles(
    Storage storage,
    bool Function() current,
  ) {
    final details = widget.videoPublication;
    final postId = widget.postId;
    if (details == null || postId == null) return const [];
    final service = ref.read(groupServiceProvider);
    if (service == null) return const [];
    return videoPublicationSubtitleOptions(
      details: details,
      service: service,
      messaging: ref.read(messagingServiceProvider),
      storage: storage,
      spaceId: widget.spaceId,
      postId: postId,
      publicOnly: widget.publicOnly,
      current: current,
    );
  }

  @override
  void didUpdateWidget(covariant _SpacePostMediaTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    _retireSave();
  }

  void _retireSave({bool all = false}) {
    final cancellation = _saveCancellation;
    if (cancellation != null &&
        !cancellation.cancelled &&
        (all || _saveCurrent?.call() != true)) {
      unawaited(
        cancellation.cancel().catchError((Object error) {
          devLog(() => 'space: export cleanup failed (${error.runtimeType})');
        }),
      );
    }
  }

  @override
  void dispose() {
    _retireSave(all: true);
    super.dispose();
  }

  Future<void> _loadImage(Storage storage) async {
    if (_imageRead != null || _imageReadAttempted) return;
    // The size the SENDER declared is a hint, not a bound: it was `(size ?? 0) >
    // limit`, so a post that simply omitted one read as zero and sailed through
    // to a whole-file read of any size at all. The real ceiling is enforced by
    // the store, against the size it recorded itself; this only saves the round
    // trip when the declared size already says no.
    final declared = widget.media.size;
    if (declared != null && declared > kInlineImageMaxBytes) return;
    _imageReadAttempted = true;
    final request = _imageRead = Object();
    Uint8List? bytes;
    try {
      bytes = widget.media.kind == videoCoverKind
          ? await readHeldVideoCover(storage, widget.media)
          : await storage.loadFile(_cid, maxBytes: kInlineImageMaxBytes);
    } catch (_) {}
    if (!mounted ||
        !identical(_imageRead, request) ||
        !identical(ref.read(storageProvider), storage)) {
      return;
    }
    _imageRead = null;
    if (bytes != null) setState(() => _image = bytes);
  }

  Future<void> _saveHeld(bool Function() ownsTap) async {
    if (!ownsTap()) return;
    final cancellation = ChatFileExportCancellation();
    bool current() => !cancellation.cancelled && ownsTap();
    _saveCancellation = cancellation;
    _saveCurrent = current;
    // A feed can contain hundreds of tiles. Only a live export needs these
    // subscriptions; idle attachments do not observe every session update.
    final appSubscription = ref.listenManual(
      appControllerProvider,
      (_, _) => _retireSave(),
    );
    final storageSubscription = ref.listenManual(
      storageProvider,
      (_, _) => _retireSave(),
    );
    final storage = ref.read(storageProvider);
    final cid = _cid;
    final l = AppL10n.of(context);
    String message;
    try {
      final saved = await exportStoredChatFile(
        storage: storage,
        fileId: cid,
        name: widget.media.name,
        stillOurs: current,
        cancellation: cancellation,
        pick: (name) =>
            openReviewedExportDocument(context, name, stillCurrent: current),
      );
      if (!saved) return;
      message = l.chatFileSaved;
    } on DocumentExportException catch (error) {
      if (mounted &&
          current() &&
          await showDocumentExportAccessFailure(context, error)) {
        return;
      }
      message = documentExportFailureText(l, error, l.chatFileSaveFailed);
    } catch (_) {
      message = l.chatFileSaveFailed;
    } finally {
      appSubscription.close();
      storageSubscription.close();
      if (identical(_saveCancellation, cancellation)) {
        _saveCancellation = null;
        _saveCurrent = null;
      }
    }
    if (mounted && current()) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _openOrFetch(bool held, bool Function() current) async {
    final storage = ref.read(storageProvider);
    final cid = _cid;
    final name = widget.media.name ?? '';
    if (held) {
      if (widget.media.kind == 'video') {
        final subtitles = _subtitles(storage, current);
        final title =
            widget.videoPublication != null &&
                widget.postTitle?.trim().isNotEmpty == true
            ? widget.postTitle!
            : name;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => VideoPlayerScreen(
              fileKey: cid,
              name: title,
              sourceName: name,
              subtitleOptions: subtitles,
              ownerStorage: storage,
            ),
          ),
        );
      } else if (_isImage) {
        // The same ceiling as the inline render above. `maxBytes` is opt-in
        // — without it `loadFile` builds the whole blob in RAM and
        // `Image.memory` decodes on top of that, at a size whoever sent it
        // chose. Over the ceiling `loadFile` returns null, and the null arm
        // below already offers to save the file instead of showing it.
        final preview = identical(_imageStorage, storage) ? _image : null;
        final bytes =
            preview ??
            (widget.media.kind == videoCoverKind
                ? await readHeldVideoCover(storage, widget.media)
                : await storage.loadFile(_cid, maxBytes: kInlineImageMaxBytes));
        if (!mounted || !current()) return;
        if (bytes != null) {
          final save = await showDialog<bool>(
            context: context,
            builder: (_) => AttachmentImageViewer(
              owner: storage,
              builder: (_) => Dialog(
                child: InteractiveViewer(
                  child: AttachmentImage.memory(
                    bytes,
                    errorBuilder: (context, _, _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.broken_image_outlined),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(true),
                          child: Text(AppL10n.of(context).chatFileSaveAs),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          if (current() && save == true) await _saveHeld(current);
        } else {
          await _saveHeld(current);
        }
      } else {
        await _saveHeld(current);
      }
      return;
    }
    final messaging = ref.read(messagingServiceProvider);
    final sourcePath = await messaging.verifiedGroupContentSourcePath(_cid);
    if (!mounted || !current()) return;
    if (sourcePath != null) {
      if (widget.media.kind == 'video') {
        final subtitles = _subtitles(storage, current);
        final title =
            widget.videoPublication != null &&
                widget.postTitle?.trim().isNotEmpty == true
            ? widget.postTitle!
            : name;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => VideoPlayerScreen(
              sourcePath: sourcePath,
              name: title,
              sourceName: name,
              subtitleOptions: subtitles,
              ownerStorage: storage,
            ),
          ),
        );
      } else if (widget.media.kind == 'image') {
        await showDialog<void>(
          context: context,
          builder: (_) => AttachmentImageViewer(
            owner: storage,
            builder: (_) => Dialog(
              child: InteractiveViewer(
                child: AttachmentImage.file(File(sourcePath)),
              ),
            ),
          ),
        );
      } else {
        await _openSource(sourcePath, current);
      }
      return;
    }
    final service = ref.read(groupServiceProvider);
    final started =
        service != null &&
        (widget.publicOnly
            ? await service.requestSubscribedPublicSpaceMedia(
                widget.spaceId,
                _cid,
              )
            : await service.fetchGroupContent(
                widget.spaceId,
                _cid,
                widget.author,
              ));
    if (!started && mounted && current()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).spaceOperationFailed)),
      );
    }
  }

  Future<void> _openSource(String path, bool Function() current) async {
    try {
      if (Platform.isMacOS) {
        await Process.run('open', [path]);
        return;
      }
      if (Platform.isLinux) {
        await Process.run('xdg-open', [path]);
        return;
      }
      if (Platform.isWindows) {
        await Process.run('explorer', [path]);
        return;
      }
    } catch (_) {}
    if (current()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${AppL10n.of(context).chatFileSaved}: $path')),
      );
    }
  }

  void _cancelDownload() {
    unawaited(
      cancelFileDownload(context, ref.read(messagingServiceProvider), _cid),
    );
  }

  Future<void> _handleTap(bool held) async {
    if (_busy) return;
    final app = ref.read(appControllerProvider.notifier);
    final lease = app.leaseIdentity();
    if (!app.holdsIdentity(lease)) return;
    final storage = ref.read(storageProvider);
    final attachment = widget;
    final tap = Object();
    bool current() =>
        mounted &&
        identical(_tap, tap) &&
        app.holdsIdentity(lease) &&
        identical(ref.read(storageProvider), storage) &&
        widget.spaceId == attachment.spaceId &&
        widget.author == attachment.author &&
        widget.publicOnly == attachment.publicOnly &&
        widget.media.contentId == attachment.media.contentId &&
        widget.media.kind == attachment.media.kind;

    setState(() => _tap = tap);
    try {
      await _openOrFetch(held, current);
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).spaceOperationFailed)),
        );
      }
    } finally {
      if (mounted && identical(_tap, tap)) setState(() => _tap = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storage = ref.watch(storageProvider);
    if (!identical(_imageStorage, storage)) {
      _imageStorage = storage;
      _image = null;
      _imageRead = null;
      _imageReadAttempted = false;
      _tap = null;
    }
    final (progress: progress, pending: downloading, :paused) = ref.watch(
      contentDownloadStatusProvider(_cid),
    );
    final cid = _cid;
    final service = ref.read(messagingServiceProvider);
    void resume() => service.resumePausedContentDownload(cid);
    if (downloading && _isImage) {
      _imageReadAttempted = false;
    } else if (_image == null && _isImage) {
      unawaited(_loadImage(storage));
    }
    return FutureBuilder<bool>(
      key: ObjectKey(storage),
      future: storage.hasFile(_cid).catchError((_) => false),
      builder: (context, snapshot) {
        final held = snapshot.data ?? false;
        final scheme = Theme.of(context).colorScheme;
        final width = widget.compact ? 180.0 : 230.0;
        return Semantics(
          button: true,
          label: widget.media.name ?? widget.media.kind,
          child: InkWell(
            onTap: paused
                ? resume
                : downloading
                ? _cancelDownload
                : _busy
                ? null
                : () => unawaited(_handleTap(held)),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: width,
              constraints: BoxConstraints(minHeight: _isImage ? 128 : 72),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: _isImage && _image != null
                  ? Stack(
                      fit: StackFit.passthrough,
                      children: [
                        SizedBox(
                          height: 132,
                          child: AttachmentImage.memory(
                            _image!,
                            fit: BoxFit.cover,
                            width: 512,
                            height: 512,
                          ),
                        ),
                        Positioned(
                          left: 8,
                          right: 8,
                          bottom: 6,
                          child: Text(
                            widget.media.name ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              shadows: [Shadow(blurRadius: 5)],
                            ),
                          ),
                        ),
                        if (_busy || downloading)
                          Positioned.fill(
                            child: ColoredBox(
                              color: Colors.black38,
                              child: Center(
                                child: downloading
                                    ? CancelableDownloadProgress(
                                        paused: paused,
                                        onResume: resume,
                                        progress: progress,
                                        onCancel: _cancelDownload,
                                        size: 32,
                                        strokeWidth: 3,
                                      )
                                    : const CircularProgressIndicator(),
                              ),
                            ),
                          ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Icon(spacePostMediaIcon(widget.media.kind), size: 28),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.media.name ?? widget.media.kind,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  downloading
                                      ? paused
                                            ? AppL10n.of(
                                                context,
                                              ).fileDownloadPaused
                                            : progress == null
                                            ? AppL10n.of(context).fileResuming
                                            : '${(progress * 100).floor()}%'
                                      : _formatBytes(widget.media.size),
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              ],
                            ),
                          ),
                          if (_busy && !downloading)
                            const SizedBox.square(
                              dimension: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                              ),
                            )
                          else if (downloading)
                            CancelableDownloadProgress(
                              paused: paused,
                              onResume: resume,
                              progress: progress,
                              onCancel: _cancelDownload,
                              size: 24,
                              strokeWidth: 2.5,
                            )
                          else
                            Icon(
                              held
                                  ? Icons.check_circle_outline
                                  : Icons.download_outlined,
                              size: 21,
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}

IconData spacePostMediaIcon(String kind) => switch (kind) {
  'image' || videoCoverKind => Icons.image_outlined,
  videoSubtitleKind => Icons.subtitles_outlined,
  'video' => Icons.movie_outlined,
  'audio' => Icons.audio_file_outlined,
  'voice' => Icons.mic_none_outlined,
  'vnote' => Icons.video_camera_front_outlined,
  _ => Icons.insert_drive_file_outlined,
};

String _formatBytes(int? bytes) {
  if (bytes == null) return '';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  return '${(mb / 1024).toStringAsFixed(1)} GB';
}
