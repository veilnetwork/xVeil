import '../../state/hosted_calls.dart';
import '../home/identity_rows.dart';

import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../data/range_sources.dart';
import '../../data/storage/storage.dart';
import '../../domain/media_library.dart';
import '../../domain/media_subtitles.dart';
import '../../domain/media_object.dart';
import '../spaces/video_publication_media.dart';
import '../spaces/space_post_body.dart';
import '../spaces/space_post_reactions.dart';
import '../../domain/space_post.dart' show SpacePostVisibility;
import '../../domain/media_playback_queue.dart';
import 'media_queue_dialog.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../../state/cloud_service.dart';
import '../../state/group_service_providers.dart';
import '../../state/media_library_providers.dart';
import '../../state/media_library_repository.dart';
import '../../state/messaging_providers.dart';
import '../../state/providers.dart';
import '../chat/video_player_screen.dart';

class MediaLibraryScreen extends ConsumerWidget {
  const MediaLibraryScreen({super.key, required this.kind});
  final LibraryMediaKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final video = kind == LibraryMediaKind.video;
    return IdentityOverview(
      title: video ? l.navVideo : l.navMusic,
      section: video ? 'video' : 'music',
      overview: (owners, open) =>
          _CombinedMedia(owners: owners, kind: kind, open: open),
      detail: (title, key) => Consumer(
        builder: (context, ref, _) {
          final owner = ref.watch(mediaLibraryRepositoryProvider);
          if (owner == null) {
            return Scaffold(
              appBar: AppBar(leading: const RootedBackButton(), title: title),
            );
          }
          return _LibraryView(
            key: ObjectKey(owner),
            kind: kind,
            repository: owner,
            title: title,
            initialKey: key,
          );
        },
      ),
    );
  }
}

enum _ItemAction { favorite, playlist, queue, playNext, details, remove }

class _LibraryView extends ConsumerStatefulWidget {
  final Widget title;
  final String? initialKey;
  const _LibraryView({
    super.key,
    required this.title,
    required this.initialKey,
    required this.kind,
    required this.repository,
  });
  final LibraryMediaKind kind;
  final MediaLibraryRepository repository;

  @override
  ConsumerState<_LibraryView> createState() => _LibraryViewState();
}

class _MusicPanelSession {
  _MusicPanelSession(this.queue, this.builder);
  final LibraryPlaybackQueue? queue;
  final Widget Function(bool compact) builder;
  final key = UniqueKey();
  final done = Completer<LibraryQueueNavigation?>();
  bool finish(LibraryQueueNavigation? movement) {
    if (done.isCompleted) return false;
    done.complete(movement);
    return true;
  }
}

class _LibraryViewState extends ConsumerState<_LibraryView> {
  final _search = TextEditingController();
  LibraryMediaFilter _filter = LibraryMediaFilter.all;
  String? _playlistId;
  int _postLimit = 200;
  bool _opened = false;
  String _query = '';
  String? _tag;
  String? _musicField;
  Completer<void>? _stop;
  double? _progress;
  bool _importing = false;
  _MusicPanelSession? _musicPanel;
  bool _musicMinimized = false;
  bool _switchingMusic = false;
  Completer<void>? _playFinished;

  MediaLibraryRepository get _repo => widget.repository;
  bool get _video => widget.kind == LibraryMediaKind.video;

  @override
  void dispose() {
    _cancel();
    _musicPanel?.finish(null);
    _search.dispose();
    super.dispose();
  }

  void _cancel() {
    final signal = _stop;
    if (signal != null && !signal.isCompleted) signal.complete();
    _musicPanel?.finish(null);
  }

  bool _current(IdentityLease lease) =>
      mounted &&
      identical(ref.read(storageProvider), _repo.storage) &&
      identical(ref.read(mediaLibraryRepositoryProvider), _repo) &&
      ref.read(appControllerProvider.notifier).holdsIdentity(lease);

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  String _label(AppL10n l, LibraryMediaFilter filter) => switch (filter) {
    LibraryMediaFilter.all => l.mediaAll,
    LibraryMediaFilter.device => l.mediaDevice,
    LibraryMediaFilter.cloud => l.mediaCloud,
    LibraryMediaFilter.channel => l.mediaChannels,
    LibraryMediaFilter.favorites => l.mediaFavorites,
    LibraryMediaFilter.history => l.mediaHistory,
  };

  Future<void> _import() async {
    if (_stop != null) return;
    final l = AppL10n.of(context);
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final stop = Completer<void>();
    setState(() {
      _stop = stop;
      _importing = true;
      _progress = null;
    });
    bool current() => !stop.isCompleted && _current(lease);
    try {
      final picked = await FilePicker.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: _video
            ? ['mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'ogv', 'mpeg', 'mpg']
            : [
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
              ],
        withData: false,
      );
      if (!current() || picked == null) return;
      var failed = 0;
      for (final file in picked.files) {
        if (!current()) break;
        if (file.path == null ||
            libraryMediaKind(file.name, null) != widget.kind) {
          failed++;
          continue;
        }
        final source = await fileRangeSource(file.path!);
        if (source == null) {
          failed++;
          continue;
        }
        try {
          if (!current()) break;
          await _repo.importLocal(
            name: file.name,
            source: source,
            cancelled: () => !current(),
            onProgress: (done, total) {
              if (current()) setState(() => _progress = done / total);
            },
          );
        } catch (_) {
          failed++;
        } finally {
          await source.dispose();
        }
      }
      if (current() && failed > 0) _message(l.mediaImportFailed);
    } catch (_) {
      if (current()) _message(l.mediaImportFailed);
    } finally {
      if (mounted && identical(_stop, stop)) {
        setState(() {
          _stop = null;
          _importing = false;
          _progress = null;
        });
      }
    }
  }

  Future<T?> _showOwnedDialog<T>({required WidgetBuilder builder}) {
    final owner = _repo.storage;
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    return showDialog<T>(
      context: context,
      builder: (_) =>
          _OwnedLibraryDialog(owner: owner, lease: lease, builder: builder),
    );
  }

  Future<String?> _askName({String initial = ''}) {
    final l = AppL10n.of(context);
    var value = initial;
    return _showOwnedDialog<String>(
      builder: (dialog) => AlertDialog(
        title: Text(l.mediaPlaylistName),
        content: TextFormField(
          autofocus: true,
          initialValue: initial,
          maxLength: 255,
          onChanged: (v) => value = v,
          onFieldSubmitted: (v) {
            if (v.trim().isNotEmpty) Navigator.pop(dialog, v.trim());
          },
          decoration: InputDecoration(labelText: l.mediaPlaylistName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            onPressed: () {
              if (value.trim().isNotEmpty) Navigator.pop(dialog, value.trim());
            },
            child: Text(l.actionSave),
          ),
        ],
      ),
    );
  }

  Future<void> _createPlaylist({LibraryMediaItem? item}) async {
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final name = await _askName();
    if (name == null || !_current(lease)) return;
    try {
      final playlist = await _repo.createPlaylist(
        name,
        widget.kind,
        initialKey: item?.key,
      );
      if (_current(lease)) setState(() => _playlistId = playlist.id);
    } catch (_) {
      if (mounted && _current(lease)) {
        _message(AppL10n.of(context).mediaUpdateFailed);
      }
    }
  }

  Future<void> _addToPlaylist(
    LibraryMediaItem item,
    MediaLibrarySnapshot snapshot,
  ) async {
    final l = AppL10n.of(context);
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final playlists = snapshot.playlists
        .where((p) => p.kind == widget.kind)
        .toList();
    final result = await _showOwnedDialog<String>(
      builder: (dialog) => SimpleDialog(
        title: Text(l.mediaAddToPlaylist),
        children: [
          for (final playlist in playlists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, playlist.id),
              child: Text(playlist.title),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, ''),
            child: Text(l.mediaNewPlaylist),
          ),
        ],
      ),
    );
    if (result == null || !_current(lease)) return;
    if (result.isEmpty) {
      await _createPlaylist(item: item);
      return;
    }
    try {
      await _repo.addPlaylistEntry(result, item);
      if (_current(lease)) _message(l.mediaAddedToPlaylist);
    } catch (_) {
      if (_current(lease)) _message(l.mediaUpdateFailed);
    }
  }

  Future<void> _itemAction(
    _ItemAction action,
    LibraryMediaItem item,
    MediaLibrarySnapshot snapshot, {
    LibraryMediaEntry? entry,
  }) async {
    final l = AppL10n.of(context);
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    try {
      switch (action) {
        case _ItemAction.favorite:
          await _repo.toggleFavorite(item.key);
        case _ItemAction.playlist:
          await _addToPlaylist(item, snapshot);
        case _ItemAction.queue:
        case _ItemAction.playNext:
          await _repo.addQueueEntry(
            item,
            playNext: action == _ItemAction.playNext,
          );
          if (_current(lease)) _message(l.mediaAddedToQueue);
        case _ItemAction.details:
          if (entry?.channel != null) await _showVideoDetails(entry!, lease);
        case _ItemAction.remove:
          final confirmed = await _showOwnedDialog<bool>(
            builder: (dialog) => AlertDialog(
              title: Text(l.mediaRemoveLocal),
              content: Text(l.mediaRemoveLocalBody),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(l.actionCancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(l.actionRemove),
                ),
              ],
            ),
          );
          if (confirmed == true && _current(lease)) {
            await _repo.removeLocal(item.key);
          }
      }
    } on LibraryQueueLimitReached {
      if (_current(lease)) _message(l.mediaQueueLimit(maxLibraryQueueEntries));
    } catch (_) {
      if (_current(lease)) _message(l.mediaUpdateFailed);
    }
  }

  Future<void> _showVideoDetails(
    LibraryMediaEntry selected,
    IdentityLease lease,
  ) async {
    bool current() => _current(lease);
    final entry = await _refreshEntry(selected, current);
    if (!current() || entry?.channel == null || !mounted) return;
    final row = entry!.channel!;
    final l = AppL10n.of(context);
    final service = ref.read(groupServiceProvider);
    if (service == null) return;
    final details = entry.videoPublication;
    final messaging = details?.cover == null
        ? null
        : ref.read(messagingServiceProvider);
    final action = await _showOwnedDialog<String>(
      builder: (dialog) => AlertDialog(
        title: Text(entry.item.title),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.spaceName,
                  style: Theme.of(dialog).textTheme.titleMedium,
                ),
                if (details?.cover != null)
                  Center(
                    child: _LibraryVideoCover(
                      storage: _repo.storage,
                      cover: details!.cover!,
                      large: true,
                      loadCover: messaging == null
                          ? null
                          : (cancelled) => loadPublishedVideoCover(
                              details: details,
                              service: service,
                              messaging: messaging,
                              storage: _repo.storage,
                              spaceId: row.spaceId,
                              postId: row.post.postId,
                              publicOnly: row.publicOnly,
                              current: current,
                              cancelled: cancelled,
                            ),
                    ),
                  ),
                SpacePostBody(details?.description ?? row.post.body),
                if (entry.item.tags.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final tag in entry.item.tags)
                        Chip(label: Text('#$tag')),
                    ],
                  ),
                if (details?.subtitles.isNotEmpty == true)
                  Text(l.mediaSubtitleTrackCount(details!.subtitles.length)),
                Consumer(
                  builder: (context, dialogRef, _) {
                    final state = dialogRef.watch(
                      mediaLibraryChannelsProvider(_postLimit),
                    );
                    final fresh = state.isLoading || state.hasError
                        ? null
                        : state.value?.entries
                              .where((e) => e.item.key == entry.item.key)
                              .firstOrNull;
                    if (fresh?.channel == null) return const SizedBox.shrink();
                    return SpacePostReactionBar(
                      postId: row.post.postId,
                      reactions: fresh!.channel!.reactions,
                      selfId: service.selfId,
                      onReact: row.publicOnly
                          ? null
                          : (emoji) async {
                              if (!current() ||
                                  !identical(
                                    ref.read(groupServiceProvider),
                                    service,
                                  )) {
                                return false;
                              }
                              return service.reactToSpacePost(
                                row.spaceId,
                                row.post.postId,
                                emoji,
                              );
                            },
                      onPublicReact:
                          !row.publicOnly &&
                              row.post.visibility == SpacePostVisibility.public
                          ? (emoji) async {
                              if (!current() ||
                                  !identical(
                                    ref.read(groupServiceProvider),
                                    service,
                                  )) {
                                return false;
                              }
                              return service.reactToSpacePost(
                                row.spaceId,
                                row.post.postId,
                                emoji,
                                publiclyVisible: true,
                              );
                            }
                          : null,
                    );
                  },
                ),
                TextButton.icon(
                  icon: const Icon(Icons.comment_outlined),
                  label: Text(l.mediaVideoComments),
                  onPressed: () => Navigator.pop(dialog, 'comments'),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.subscriptions_outlined),
                  label: Text(l.mediaOpenChannel),
                  onPressed: () => Navigator.pop(dialog, 'channel'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.actionDone),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.play_arrow),
            label: Text(l.mediaPlayNow),
            onPressed: () => Navigator.pop(dialog, 'play'),
          ),
        ],
      ),
    );
    if (!mounted || !current() || action == null) return;
    switch (action) {
      case 'play':
        await _play([entry]);
      case 'comments':
        context.push(
          '/space/${row.spaceId.hex}/${row.publicOnly ? 'public-comments' : 'comments'}?post=${Uri.encodeQueryComponent(row.post.postId)}',
        );
      case 'channel':
        context.push(
          row.publicOnly
              ? '/space/${row.spaceId.hex}/public-posts?post=${Uri.encodeQueryComponent(row.post.postId)}'
              : '/space/${row.spaceId.hex}/posts',
        );
    }
  }

  Future<void> _editPlaylist(
    LibraryPlaylist playlist,
    Map<String, LibraryMediaEntry> entries,
  ) async {
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final result = await _showOwnedDialog<_PlaylistEdit>(
      builder: (_) => _PlaylistEditor(playlist: playlist, entries: entries),
    );
    if (result == null || !_current(lease)) return;
    try {
      if (result.delete) {
        await _repo.deletePlaylist(playlist.id);
        if (_current(lease)) setState(() => _playlistId = null);
      } else {
        await _repo.updatePlaylist(result.playlist!, expected: playlist);
      }
    } catch (_) {
      if (mounted && _current(lease)) {
        _message(AppL10n.of(context).mediaUpdateFailed);
      }
    }
  }

  /// Re-resolve the selected logical row against the current admitted view.
  /// In particular an old favorite is not authority to open a deleted cloud
  /// item or a channel post which disappeared during an asynchronous fetch.
  Future<LibraryMediaEntry?> _refreshEntry(
    LibraryMediaEntry selected,
    bool Function() current,
  ) async {
    final item = selected.item;
    switch (item.source) {
      case LibraryMediaSource.device:
        final state = await _repo.read();
        return state.local
            .where((e) => e.key == item.key && e.contentId == item.contentId)
            .map(LibraryMediaEntry.new)
            .firstOrNull;
      case LibraryMediaSource.cloud:
        final service = ref.read(cloudServiceProvider);
        if (service == null) return null;
        final items = await service.listItems();
        if (!current() || !identical(service, ref.read(cloudServiceProvider))) {
          return null;
        }
        return projectLibraryCloud(items)
            .where(
              (e) =>
                  e.item.key == item.key && e.item.contentId == item.contentId,
            )
            .firstOrNull;
      case LibraryMediaSource.channel:
        final service = ref.read(groupServiceProvider);
        if (service == null) return null;
        final loaded = await readLibraryChannelPage(service, _postLimit);
        if (!current() || !identical(service, ref.read(groupServiceProvider))) {
          return null;
        }
        return loaded.entries
            .where(
              (e) =>
                  e.item.key == item.key && e.item.contentId == item.contentId,
            )
            .firstOrNull;
    }
  }

  Future<bool> _waitForChannel(
    LibraryMediaEntry selected,
    Completer<void> stop,
    bool Function() current,
  ) async {
    final channel = selected.channel!;
    final cid = selected.item.contentId!;
    final service = ref.read(groupServiceProvider);
    final messaging = ref.read(messagingServiceProvider);
    if (service == null) return false;
    final outcome = Completer<bool>();
    Timer? idle;
    var lastDone = -1;
    void restartIdle() {
      idle?.cancel();
      idle = Timer(const Duration(seconds: 90), () {
        if (!outcome.isCompleted) outcome.complete(false);
      });
    }

    restartIdle();
    void done(bool ok) {
      if (!outcome.isCompleted) outcome.complete(ok);
    }

    final subscriptions = <StreamSubscription<dynamic>>[
      messaging.contentReceived
          .where((e) => e.contentId == cid && e.savedToPath == null)
          .listen((_) => done(true)),
      messaging.contentDownloadFailed
          .where((id) => id == cid)
          .listen((_) => done(false)),
      messaging.contentDownloadCancelled
          .where((id) => id == cid)
          .listen((_) => done(false)),
      messaging.contentProgress.where((e) => e.contentId == cid).listen((e) {
        if (current() && e.total > 0) {
          if (e.done > lastDone) {
            lastDone = e.done;
            restartIdle();
          }
          setState(() => _progress = (e.done / e.total).clamp(0.0, 1.0));
        }
      }),
    ];
    try {
      final started = await Future.any<bool>([
        channel.publicOnly
            ? service.requestSubscribedPublicSpaceMedia(channel.spaceId, cid)
            : service.fetchGroupContent(
                channel.spaceId,
                cid,
                channel.post.author,
              ),
        stop.future.then((_) => false),
        outcome.future,
      ]);
      if (!current()) return false;
      if (await _repo.storage.hasFile(cid)) return true;
      if (!started) return false;
      return await Future.any<bool>([
        outcome.future,
        stop.future.then((_) => false),
      ]);
    } finally {
      idle?.cancel();
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    }
  }

  Future<LibraryQueueNavigation?> _playOne(
    LibraryMediaEntry selected,
    Completer<void> stop,
    IdentityLease lease, {
    required bool resumePosition,
    LibraryPlaybackQueue? queue,
    Map<String, String> labels = const {},
  }) async {
    bool current() => !stop.isCompleted && _current(lease);
    if (!current()) return null;
    final l = AppL10n.of(context);
    try {
      var entry = await _refreshEntry(selected, current);
      if (!current()) return null;
      if (entry == null) {
        _message(l.mediaUnavailable);
        return null;
      }
      final item = entry.item;
      final cid = item.contentId!;
      String? sourcePath;
      var held = await _repo.storage.hasFile(cid);
      if (!current()) return null;
      switch (item.source) {
        case LibraryMediaSource.device:
          break;
        case LibraryMediaSource.cloud:
          final cloud = ref.read(cloudServiceProvider);
          if (cloud == null) return null;
          held = await Future.any<bool>([
            cloud.ensureLocal(entry.cloud!),
            stop.future.then((_) => false),
          ]);
        case LibraryMediaSource.channel:
          if (!held) {
            final messaging = ref.read(messagingServiceProvider);
            sourcePath = await messaging.verifiedGroupContentSourcePath(cid);
            if (!current()) return null;
            if (sourcePath == null) {
              held = await _waitForChannel(entry, stop, current);
            }
          }
      }
      if (!current()) return null;
      if (!held && sourcePath == null) {
        _message(l.mediaUnavailable);
        return null;
      }
      entry = await _refreshEntry(selected, current);
      if (!current()) return null;
      if (entry == null) {
        _message(l.mediaUnavailable);
        return null;
      }
      final state = await _repo.read();
      if (!mounted || !current()) return null;
      final app = ref.read(appControllerProvider.notifier);
      final publication = entry.videoPublication;
      final channel = entry.channel;
      final group = channel == null ? null : ref.read(groupServiceProvider);
      final subtitles = publication == null || channel == null || group == null
          ? const <MediaSubtitleOption>[]
          : videoPublicationSubtitleOptions(
              details: publication,
              service: group,
              messaging: ref.read(messagingServiceProvider),
              storage: _repo.storage,
              spaceId: channel.spaceId,
              postId: channel.post.postId,
              publicOnly: channel.publicOnly,
              current: current,
            );
      Widget player(
        bool Function(LibraryQueueNavigation) navigate, {
        bool compact = false,
        VoidCallback? onTogglePanel,
        VoidCallback? onDismiss,
      }) => VideoPlayerScreen(
        name: state.musicFor(item)?.title ?? item.title,
        sourceName: item.fileName ?? item.title,
        subtitleOptions: subtitles,
        ownerStorage: _repo.storage,
        audioOnly: item.kind == LibraryMediaKind.audio,
        fileKey: sourcePath == null ? cid : null,
        sourcePath: sourcePath,
        initialPositionMs: resumePosition ? state.resumePositionMs(item) : 0,
        playbackQueue: queue,
        queueLabels: labels,
        onQueueChanged: queue == null
            ? null
            : () => _persistQueue(queue, lease),
        onQueueNavigate: queue == null ? null : navigate,
        onProgress: (position, duration) {
          if (!stop.isCompleted && app.holdsIdentity(lease)) {
            unawaited(
              _repo
                  .recordPlayback(item, position, duration)
                  .catchError((Object _) {}),
            );
          }
        },
        onCompleted: queue == null
            ? null
            : () => navigate(
                const LibraryQueueNavigation(LibraryQueueMove.completed),
              ),
        compactMusic: compact,
        allowBackgroundMusic:
            item.kind == LibraryMediaKind.audio &&
            state.optionsFor(LibraryMediaKind.audio).backgroundMusic,
        onToggleMusicPanel: onTogglePanel,
        onDismissMusic: onDismiss,
      );
      final LibraryQueueNavigation? navigation;
      if (item.kind == LibraryMediaKind.audio) {
        late final _MusicPanelSession panel;
        panel = _MusicPanelSession(
          queue,
          (compact) => player(
            (movement) =>
                current() &&
                identical(_musicPanel, panel) &&
                panel.finish(movement),
            compact: compact,
            onTogglePanel: () {
              if (current() && identical(_musicPanel, panel)) {
                setState(() => _musicMinimized = !_musicMinimized);
              }
            },
            onDismiss: () => panel.finish(null),
          ),
        );
        setState(() => _musicPanel = panel);
        navigation = await panel.done.future;
        if (mounted && identical(_musicPanel, panel)) {
          setState(() => _musicPanel = null);
        }
      } else {
        navigation = await Navigator.of(context).push<LibraryQueueNavigation>(
          MaterialPageRoute(
            builder: (playerContext) => player((movement) {
              if (current() &&
                  playerContext.mounted &&
                  ModalRoute.of(playerContext)?.isCurrent == true) {
                Navigator.of(playerContext).pop(movement);
                return true;
              }
              return false;
            }),
          ),
        );
      }
      return current() ? navigation : null;
    } catch (_) {
      if (current()) _message(l.mediaUnavailable);
      return null;
    }
  }

  Future<void> _persistQueue(
    LibraryPlaybackQueue queue,
    IdentityLease lease,
  ) async {
    if (!_current(lease)) return;
    try {
      await _repo.saveQueue(widget.kind, queue.resume, options: queue.options);
    } catch (_) {
      if (mounted && _current(lease)) {
        _message(AppL10n.of(context).mediaUpdateFailed);
      }
    }
  }

  Future<void> _indexMusic(Map<String, LibraryMediaEntry> entries) async {
    if (_stop != null) return;
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final l = AppL10n.of(context);
    final stop = Completer<void>();
    setState(() {
      _stop = stop;
      _progress = null;
      _importing = false;
    });
    bool current() => !stop.isCompleted && _current(lease);
    try {
      final result = await _repo.refreshMusicTags(
        entries.values.map((entry) => entry.item),
        cancelled: () => !current(),
        onProgress: (done, total) {
          if (current()) {
            setState(() => _progress = total == 0 ? null : done / total);
          }
        },
      );
      if (current()) {
        _message(
          result.capped
              ? l.mediaMusicTagLimit
              : l.mediaMusicTagged(result.tagged, result.total),
        );
      }
    } catch (_) {
      if (current()) _message(l.mediaUpdateFailed);
    } finally {
      if (mounted && identical(_stop, stop)) {
        setState(() {
          _stop = null;
          _progress = null;
        });
      }
    }
  }

  Map<String, String> _musicCategories(
    Iterable<LibraryMediaItem> items,
    AppL10n l,
  ) {
    final result = <String, String>{};
    for (final item in items) {
      if (item.kind != LibraryMediaKind.audio) continue;
      final info = item.music;
      for (final field in [
        (key: 'artist:', label: l.mediaMusicArtist, value: info?.artist),
        (key: 'album:', label: l.mediaMusicAlbum, value: info?.album),
        (key: 'genre:', label: l.mediaMusicGenre, value: info?.genre),
      ]) {
        final value = field.value;
        if (value != null) {
          result[field.key + value.toLowerCase()] = '${field.label}: $value';
        }
      }
    }
    return result;
  }

  bool _matchesMusicCategory(LibraryMediaItem item, String key) {
    final info = item.music;
    final index = key.indexOf(':');
    if (info == null || index < 0) return false;
    final value = switch (key.substring(0, index)) {
      'artist' => info.artist,
      'album' => info.album,
      'genre' => info.genre,
      _ => null,
    };
    return value?.toLowerCase() == key.substring(index + 1);
  }

  Future<void> _editLibraryOptions(MediaLibrarySnapshot snapshot) async {
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final result = await _showOwnedDialog<LibraryPlaybackOptions>(
      builder: (_) => MediaLibraryOptionsDialog(
        initial: snapshot.optionsFor(widget.kind),
        includeBackgroundMusic: !_video,
      ),
    );
    if (result == null || !_current(lease)) return;
    try {
      await _repo.savePlaybackOptions(widget.kind, result);
    } catch (_) {
      if (mounted && _current(lease)) {
        _message(AppL10n.of(context).mediaUpdateFailed);
      }
    }
  }

  Future<void> _editSavedQueue(
    MediaLibrarySnapshot snapshot,
    Map<String, LibraryMediaEntry> entries,
  ) async {
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final saved = snapshot.queues[widget.kind];
    if (saved == null) return;
    final queue = LibraryPlaybackQueue(
      entries: saved.entries,
      startKey: saved.currentKey,
      options: snapshot.optionsFor(widget.kind),
      preserveOrder: true,
    );
    final labels = <String, String>{};
    for (final reference in saved.entries) {
      final item = entries[reference.key]?.item;
      if (item != null && reference.matches(item)) {
        labels[reference.key] = item.displayTitle;
      }
    }
    final edit = await _showOwnedDialog<LibraryQueueEdit>(
      builder: (_) =>
          MediaQueueDialog(queue: queue, labels: labels, active: false),
    );
    if (edit == null || !_current(lease)) return;
    try {
      queue.edit(edit.order, edit.options);
      if (edit.playKey != null) queue.jump(edit.playKey!);
      await _persistQueue(queue, lease);
      if (edit.playKey != null && _current(lease)) {
        await _play(
          entries.values.toList(),
          sequential: true,
          saved: queue.resume,
        );
      }
    } catch (_) {
      if (mounted && _current(lease)) {
        _message(AppL10n.of(context).mediaUpdateFailed);
      }
    }
  }

  Future<void> _clearSavedQueue() async {
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    try {
      await _repo.clearQueue(widget.kind);
    } catch (_) {
      if (mounted && _current(lease)) {
        _message(AppL10n.of(context).mediaUpdateFailed);
      }
    }
  }

  Future<void> _chooseMusic(List<LibraryMediaEntry> entries, String key) async {
    if (_stop == null) {
      await _play(entries, sequential: true, startKey: key);
      return;
    }
    final panel = _musicPanel;
    final selected = entries.where((e) => e.item.key == key).firstOrNull;
    if (!_musicMinimized ||
        panel == null ||
        selected == null ||
        _switchingMusic) {
      return;
    }
    if (panel.queue?.entries.any((e) => e.matches(selected.item)) == true) {
      if (panel.queue?.current.matches(selected.item) == true) {
        setState(() => _musicMinimized = false);
      } else {
        panel.finish(LibraryQueueNavigation(LibraryQueueMove.jump, key: key));
      }
      return;
    }
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final previous = _playFinished;
    if (previous == null) return;
    _switchingMusic = true;
    try {
      panel.finish(null);
      await previous.future;
    } finally {
      _switchingMusic = false;
    }
    if (_current(lease) && _stop == null) {
      await _play(entries, sequential: true, startKey: key);
    }
  }

  Future<void> _play(
    List<LibraryMediaEntry> entries, {
    bool sequential = false,
    String? startKey,
    LibraryQueueResume? saved,
  }) async {
    if (_stop != null || entries.isEmpty) return;
    final l = AppL10n.of(context);
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final stop = Completer<void>();
    final finished = Completer<void>();
    _playFinished = finished;
    setState(() {
      _stop = stop;
      _progress = null;
      _importing = false;
      _musicMinimized = false;
    });
    bool current() => !stop.isCompleted && _current(lease);
    try {
      if (!sequential && saved == null) {
        await _playOne(entries.first, stop, lease, resumePosition: true);
        return;
      }
      final state = await _repo.read();
      if (!current()) return;
      final available = {for (final entry in entries) entry.item.key: entry};
      final refs =
          saved?.entries ??
          [for (final entry in entries) LibraryQueueRef.fromItem(entry.item)];
      if (refs.length > maxLibraryQueueEntries) {
        _message(l.mediaQueueLimit(maxLibraryQueueEntries));
        return;
      }
      final queue = LibraryPlaybackQueue(
        entries: refs,
        startKey: saved?.currentKey ?? startKey ?? refs.first.key,
        options: state.optionsFor(widget.kind),
        preserveOrder: saved != null,
      );
      LibraryMediaEntry? resolve(LibraryQueueRef reference) {
        final entry = available[reference.key];
        return entry != null &&
                entry.item.kind == widget.kind &&
                reference.matches(entry.item)
            ? entry
            : null;
      }

      // A saved queue can contain a channel row not loaded yet, or an old
      // cloud revision. Never play a different file by merely matching its key.
      if (resolve(queue.current) == null) {
        final candidates = queue.entries;
        final next = [
          ...candidates.skip(queue.index + 1),
          ...candidates.take(queue.index),
        ].where((reference) => resolve(reference) != null).firstOrNull;
        _message(l.mediaSomeUnavailable);
        if (next == null) return;
        queue.jump(next.key);
      }
      final labels = {
        for (final reference in refs)
          if (resolve(reference) case final entry?)
            reference.key: entry.item.displayTitle,
      };
      var resumePosition = true;
      while (current()) {
        await _persistQueue(queue, lease);
        if (!current()) break;
        final entry = resolve(queue.current);
        if (entry == null) {
          _message(l.mediaSomeUnavailable);
          break;
        }
        final movement = await _playOne(
          entry,
          stop,
          lease,
          resumePosition: resumePosition,
          queue: queue,
          labels: labels,
        );
        if (!current() || movement == null) break;
        final moved = switch (movement.move) {
          LibraryQueueMove.completed => queue.complete(),
          LibraryQueueMove.next => queue.next(),
          LibraryQueueMove.previous => queue.previous(),
          LibraryQueueMove.jump =>
            movement.key != null && queue.jump(movement.key!),
        };
        if (!moved) {
          // A queue which reached its natural end has nothing to resume.
          if (movement.move == LibraryQueueMove.completed) {
            await _clearSavedQueue();
          }
          break;
        }
        resumePosition = false;
      }
    } catch (_) {
      if (current()) _message(l.mediaUpdateFailed);
    } finally {
      if (identical(_playFinished, finished)) _playFinished = null;
      finished.complete();
      if (mounted && identical(_stop, stop)) {
        setState(() {
          _stop = null;
          _progress = null;
          _musicPanel = null;
          _musicMinimized = false;
        });
      }
    }
  }

  T? _fresh<T>(AsyncValue<T> value) =>
      value.hasError || value.isLoading ? null : value.value;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final localState = ref.watch(mediaLibrarySnapshotProvider);
    final cloudState = ref.watch(cloudItemsProvider);
    final channelsState = ref.watch(mediaLibraryChannelsProvider(_postLimit));
    final snapshot = _fresh(localState);
    final channelPage = _fresh(channelsState);
    final cloudItems = _fresh(cloudState);
    final entries = <String, LibraryMediaEntry>{
      if (snapshot != null)
        for (final item in snapshot.local) item.key: LibraryMediaEntry(item),
      if (cloudItems != null)
        for (final e in projectLibraryCloud(cloudItems)) e.item.key: e,
      if (channelPage != null)
        for (final e in channelPage.entries) e.item.key: e,
    };
    if (!_opened && widget.initialKey != null) {
      final entry = entries[widget.initialKey];
      if (entry != null && entry.item.kind == widget.kind) {
        _opened = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_play([entry]));
        });
      } else if (!localState.isLoading &&
          !cloudState.isLoading &&
          !channelsState.isLoading) {
        _opened = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _message(AppL10n.of(context).mediaSourceError);
        });
      }
    }
    if (!_video && snapshot != null) {
      for (final row in entries.entries.toList()) {
        final entry = row.value;
        final info = snapshot.musicFor(entry.item);
        if (info == null) continue;
        entries[row.key] = LibraryMediaEntry(
          entry.item.withMusicMetadata(info),
          cloud: entry.cloud,
          channel: entry.channel,
          videoPublication: entry.videoPublication,
        );
      }
    }
    final playlists =
        snapshot?.playlists.where((p) => p.kind == widget.kind).toList() ??
        <LibraryPlaylist>[];
    final playlist = playlists.where((p) => p.id == _playlistId).firstOrNull;
    final filtered = filterLibraryMedia(
      entries.values.map((e) => e.item),
      kind: widget.kind,
      filter: playlist != null ? LibraryMediaFilter.all : _filter,
      query: _query,
      favorites: snapshot?.favorites ?? {},
      history: snapshot?.history.keys.toSet() ?? {},
    );
    final tags = <String, String>{
      for (final e in entries.values)
        if (e.item.kind == LibraryMediaKind.video)
          for (final tag in e.item.tags) tag.toLowerCase(): tag,
    };
    final currentTag = tags.containsKey(_tag) ? _tag : null;
    final musicCategories = _video
        ? <String, String>{}
        : _musicCategories(entries.values.map((e) => e.item), l);
    final currentMusic = musicCategories.containsKey(_musicField)
        ? _musicField
        : null;
    final displayed = _video && currentTag != null && playlist == null
        ? filtered
              .where(
                (item) =>
                    item.tags.any((tag) => tag.toLowerCase() == currentTag),
              )
              .toList()
        : !_video && currentMusic != null && playlist == null
        ? filtered
              .where((item) => _matchesMusicCategory(item, currentMusic))
              .toList()
        : filtered;
    final visible = {for (final item in displayed) item.key: item};
    final items = playlist == null
        ? displayed
        : [for (final key in playlist.keys) ?visible[key]];
    if (playlist == null) {
      final sort = snapshot?.optionsFor(widget.kind).sort ?? LibrarySort.recent;
      switch (sort) {
        case LibrarySort.recent:
          if (_filter == LibraryMediaFilter.history) {
            items.sort((a, b) {
              final order = compareLibraryPlaybackRecency(
                snapshot?.history[b.key],
                snapshot?.history[a.key],
              );
              return order != 0 ? order : a.key.compareTo(b.key);
            });
          }
        case LibrarySort.title:
          items.sort((a, b) {
            final title = a.displayTitle.toLowerCase().compareTo(
              b.displayTitle.toLowerCase(),
            );
            return title == 0 ? a.key.compareTo(b.key) : title;
          });
        case LibrarySort.size:
          items.sort((a, b) {
            final size = b.size.compareTo(a.size);
            return size == 0 ? a.key.compareTo(b.key) : size;
          });
      }
    }
    final busy = _stop != null;
    final panel = _musicPanel;
    final browsing = !busy || panel != null && _musicMinimized;
    final scaffold = Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: widget.title,
        actions: [
          if (_video)
            PopupMenuButton<String>(
              icon: const Icon(Icons.settings_outlined),
              tooltip: l.mediaLibrarySettings,
              enabled: !busy,
              onSelected: (action) {
                if (action == 'creator') {
                  context.push('/video/creator');
                } else if (snapshot != null) {
                  _editLibraryOptions(snapshot);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'settings',
                  enabled: snapshot != null,
                  child: Text(l.mediaLibrarySettings),
                ),
                PopupMenuItem(
                  value: 'creator',
                  child: Text(l.mediaCreatorStudio),
                ),
              ],
            )
          else
            PopupMenuButton<String>(
              icon: const Icon(Icons.settings_outlined),
              tooltip: l.mediaLibrarySettings,
              enabled: !busy && snapshot != null,
              onSelected: (action) {
                if (action == 'index') {
                  _indexMusic(entries);
                } else if (snapshot != null) {
                  _editLibraryOptions(snapshot);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'settings',
                  child: Text(l.mediaLibrarySettings),
                ),
                PopupMenuItem(
                  value: 'index',
                  child: Text(l.mediaMusicIndexTags),
                ),
              ],
            ),
          IconButton(
            icon: const Icon(Icons.create_new_folder_outlined),
            tooltip: l.mediaNewPlaylist,
            onPressed: busy || snapshot == null
                ? null
                : () => _createPlaylist(),
          ),
          IconButton(
            icon: const Icon(Icons.add_to_photos_outlined),
            tooltip: l.mediaImport,
            onPressed: busy || snapshot == null ? null : _import,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                controller: _search,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: l.searchHint,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _search.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
              ),
            ),
            SizedBox(
              height: 48,
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                scrollDirection: Axis.horizontal,
                children: [
                  for (final filter in LibraryMediaFilter.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(_label(l, filter)),
                        selected: playlist == null && _filter == filter,
                        onSelected: !browsing
                            ? null
                            : (_) => setState(() {
                                _playlistId = null;
                                _filter = filter;
                              }),
                      ),
                    ),
                ],
              ),
            ),
            if (_video && tags.isNotEmpty && playlist == null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: currentTag ?? '',
                  items: [
                    DropdownMenuItem(value: '', child: Text(l.mediaAllTopics)),
                    for (final tag in tags.entries)
                      DropdownMenuItem(
                        value: tag.key,
                        child: Text(
                          '#${tag.value}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: !browsing
                      ? null
                      : (value) =>
                            setState(() => _tag = value == '' ? null : value),
                ),
              ),
            if (!_video && musicCategories.isNotEmpty && playlist == null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DropdownButton<String>(
                  key: const ValueKey('music-category'),
                  isExpanded: true,
                  value: currentMusic ?? '',
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(l.mediaMusicAllTracks),
                    ),
                    for (final entry in musicCategories.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(
                          entry.value,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: !browsing
                      ? null
                      : (value) => setState(
                          () => _musicField = value == '' ? null : value,
                        ),
                ),
              ),
            if (playlists.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: playlist?.id ?? '',
                  icon: const Icon(Icons.expand_more),
                  items: [
                    DropdownMenuItem(value: '', child: Text(l.mediaPlaylists)),
                    for (final p in playlists)
                      DropdownMenuItem(
                        value: p.id,
                        child: Text(
                          p.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: !browsing
                      ? null
                      : (value) => setState(() {
                          _playlistId = value == '' ? null : value;
                        }),
                ),
              ),
            if (playlist != null)
              ListTile(
                title: Text(playlist.title),
                leading: IconButton(
                  tooltip: l.mediaPlayAll,
                  icon: const Icon(Icons.play_arrow),
                  onPressed: busy || items.isEmpty
                      ? null
                      : () => _play([
                          for (final item in items) entries[item.key]!,
                        ], sequential: true),
                ),
                trailing: IconButton(
                  tooltip: l.mediaEditPlaylist,
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: busy
                      ? null
                      : () => _editPlaylist(playlist, entries),
                ),
                subtitle: playlist.keys.any((key) => !entries.containsKey(key))
                    ? Text(l.mediaSomeUnavailable)
                    : null,
              ),
            if (!busy && snapshot?.queues[widget.kind] != null)
              ListTile(
                leading: const Icon(Icons.queue_music),
                title: Text(l.mediaResumeQueue),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: l.mediaQueue,
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _editSavedQueue(snapshot!, entries),
                    ),
                    IconButton(
                      tooltip: l.mediaClearQueue,
                      onPressed: _clearSavedQueue,
                      icon: const Icon(Icons.clear),
                    ),
                  ],
                ),
                onTap: entries.isEmpty
                    ? null
                    : () => _play(
                        entries.values.toList(),
                        sequential: true,
                        saved: snapshot!.queues[widget.kind],
                      ),
              ),
            if (busy && panel == null)
              ListTile(
                title: Text(_importing ? l.mediaImporting : l.mediaPreparing),
                subtitle: LinearProgressIndicator(value: _progress),
                trailing: TextButton(
                  onPressed: _cancel,
                  child: Text(_importing ? l.actionCancel : l.mediaStopWaiting),
                ),
              ),
            if (localState.hasError ||
                cloudState.hasError ||
                channelsState.hasError)
              ListTile(
                title: Text(l.mediaSourceError),
                trailing: TextButton(
                  onPressed: busy
                      ? null
                      : () {
                          ref.invalidate(mediaLibrarySnapshotProvider);
                          ref.invalidate(cloudItemsProvider);
                          ref.invalidate(
                            mediaLibraryChannelsProvider(_postLimit),
                          );
                        },
                  child: Text(l.mediaRetry),
                ),
              ),
            if (snapshot == null && localState.isLoading ||
                cloudState.isLoading ||
                channelsState.isLoading)
              const LinearProgressIndicator(),
            Expanded(
              child: ListView.builder(
                padding: EdgeInsets.only(
                  bottom: panel != null && _musicMinimized
                      ? 150 + MediaQuery.paddingOf(context).bottom
                      : 16,
                ),
                itemCount: items.length + 1,
                itemBuilder: (context, index) {
                  if (index == items.length) {
                    return Column(
                      children: [
                        if (items.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              l.mediaEmpty,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        if (channelPage?.hasMore == true)
                          TextButton.icon(
                            icon: const Icon(Icons.expand_more),
                            label: Text(l.mediaLoadOlder),
                            onPressed: busy
                                ? null
                                : () => setState(() => _postLimit += 200),
                          ),
                        if (items.isEmpty && snapshot != null)
                          TextButton.icon(
                            icon: const Icon(Icons.add),
                            label: Text(l.mediaImport),
                            onPressed: busy ? null : _import,
                          ),
                      ],
                    );
                  }
                  final item = items[index];
                  final source = switch (item.source) {
                    LibraryMediaSource.device => l.mediaDevice,
                    LibraryMediaSource.cloud => l.mediaCloud,
                    LibraryMediaSource.channel =>
                      item.sourceName ?? l.mediaChannels,
                  };
                  final fav = snapshot?.favorites.contains(item.key) ?? false;
                  return ListTile(
                    key: ValueKey(item.key),
                    leading: entries[item.key]?.videoPublication?.cover != null
                        ? _LibraryVideoCover(
                            storage: _repo.storage,
                            cover: entries[item.key]!.videoPublication!.cover!,
                          )
                        : Icon(
                            _video
                                ? Icons.movie_outlined
                                : Icons.music_note_outlined,
                          ),
                    title: Text(
                      item.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        ?item.musicSummary,
                        source,
                        formatBytes(item.size),
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: !browsing
                        ? null
                        : () {
                            if (!_video) {
                              unawaited(
                                _chooseMusic([
                                  for (final media in items)
                                    entries[media.key]!,
                                ], item.key),
                              );
                              return;
                            }
                            final queued = !_video || playlist != null;
                            _play(
                              queued
                                  ? [
                                      for (final media in items)
                                        entries[media.key]!,
                                    ]
                                  : [entries[item.key]!],
                              sequential: queued,
                              startKey: item.key,
                            );
                          },
                    trailing: PopupMenuButton<_ItemAction>(
                      enabled: !busy && snapshot != null,
                      icon: Icon(fav ? Icons.favorite : Icons.more_vert),
                      onSelected: (action) => _itemAction(
                        action,
                        item,
                        snapshot!,
                        entry: entries[item.key],
                      ),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: _ItemAction.favorite,
                          child: Text(
                            fav ? l.mediaRemoveFavorite : l.mediaAddFavorite,
                          ),
                        ),
                        PopupMenuItem(
                          value: _ItemAction.playlist,
                          child: Text(l.mediaAddToPlaylist),
                        ),
                        PopupMenuItem(
                          value: _ItemAction.queue,
                          child: Text(l.mediaAddToQueue),
                        ),
                        PopupMenuItem(
                          value: _ItemAction.playNext,
                          child: Text(l.mediaPlayNext),
                        ),
                        if (_video && item.source == LibraryMediaSource.channel)
                          PopupMenuItem(
                            value: _ItemAction.details,
                            child: Text(l.mediaVideoDetails),
                          ),
                        if (item.source == LibraryMediaSource.device)
                          PopupMenuItem(
                            value: _ItemAction.remove,
                            child: Text(l.mediaRemoveLocal),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (panel == null) return scaffold;
    return PopScope(
      canPop: _musicMinimized,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && mounted && !_musicMinimized) {
          setState(() => _musicMinimized = true);
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(offstage: !_musicMinimized, child: scaffold),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            top: _musicMinimized ? null : 0,
            child: KeyedSubtree(
              key: panel.key,
              child: panel.builder(_musicMinimized),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dialog routes can outlive the page that created them. Never render the old
/// identity's playlist names while the new identity is being activated.
class _OwnedLibraryDialog extends ConsumerWidget {
  const _OwnedLibraryDialog({
    required this.owner,
    required this.lease,
    required this.builder,
  });
  final Storage owner;
  final IdentityLease lease;
  final WidgetBuilder builder;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appControllerProvider);
    final current =
        identical(ref.watch(storageProvider), owner) &&
        ref.read(appControllerProvider.notifier).holdsIdentity(lease);
    if (current) return builder(context);
    final route = ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    return const SizedBox.shrink();
  }
}

class _PlaylistEdit {
  const _PlaylistEdit({this.playlist, this.delete = false});
  final LibraryPlaylist? playlist;
  final bool delete;
}

class _PlaylistEditor extends StatefulWidget {
  const _PlaylistEditor({required this.playlist, required this.entries});
  final LibraryPlaylist playlist;
  final Map<String, LibraryMediaEntry> entries;
  @override
  State<_PlaylistEditor> createState() => _PlaylistEditorState();
}

class _PlaylistEditorState extends State<_PlaylistEditor> {
  late final List<String> _keys = [...widget.playlist.keys];
  late String _title = widget.playlist.title;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      title: Text(l.mediaEditPlaylist),
      content: SizedBox(
        width: 440,
        height: MediaQuery.sizeOf(context).height * .45,
        child: Column(
          children: [
            TextFormField(
              initialValue: _title,
              maxLength: 255,
              decoration: InputDecoration(labelText: l.mediaPlaylistName),
              onChanged: (v) => _title = v,
            ),
            Expanded(
              child: ReorderableListView.builder(
                itemCount: _keys.length,
                buildDefaultDragHandles: false,
                onReorderItem: (oldIndex, newIndex) => setState(() {
                  _keys.insert(newIndex, _keys.removeAt(oldIndex));
                }),
                itemBuilder: (_, index) {
                  final key = _keys[index];
                  return ListTile(
                    key: ValueKey('$index:$key'),
                    leading: ReorderableDragStartListener(
                      index: index,
                      child: const Icon(Icons.drag_handle),
                    ),
                    title: Text(
                      widget.entries[key]?.item.displayTitle ??
                          l.mediaUnavailable,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: l.actionRemove,
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => _keys.removeAt(index)),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: Text(l.mediaDeletePlaylist),
                content: Text(l.mediaDeletePlaylistBody),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(l.actionCancel),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(l.actionRemove),
                  ),
                ],
              ),
            );
            if (confirmed == true && context.mounted) {
              Navigator.pop(context, const _PlaylistEdit(delete: true));
            }
          },
          child: Text(l.mediaDeletePlaylist),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () {
            if (_title.trim().isEmpty) return;
            Navigator.pop(
              context,
              _PlaylistEdit(
                playlist: LibraryPlaylist(
                  id: widget.playlist.id,
                  title: _title.trim(),
                  kind: widget.playlist.kind,
                  keys: _keys,
                ),
              ),
            );
          },
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}

class _LibraryVideoCover extends ConsumerStatefulWidget {
  const _LibraryVideoCover({
    required this.storage,
    required this.cover,
    this.large = false,
    this.loadCover,
  });
  final Storage storage;
  final MediaObject cover;
  final bool large;
  final Future<Uint8List?> Function(Future<void> cancelled)? loadCover;
  @override
  ConsumerState<_LibraryVideoCover> createState() => _LibraryVideoCoverState();
}

class _LibraryVideoCoverState extends ConsumerState<_LibraryVideoCover> {
  late Future<Uint8List?> _bytes;
  Completer<void>? _cancel;
  void _startRead() {
    if (_cancel != null && !_cancel!.isCompleted) _cancel!.complete();
    final cancel = _cancel = Completer<void>();
    _bytes =
        widget.loadCover?.call(cancel.future) ??
        readHeldVideoCover(widget.storage, widget.cover);
  }

  @override
  void dispose() {
    if (_cancel != null && !_cancel!.isCompleted) _cancel!.complete();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _startRead();
  }

  @override
  void didUpdateWidget(covariant _LibraryVideoCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.storage, widget.storage) ||
        oldWidget.cover.contentId != widget.cover.contentId) {
      _startRead();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(ref.watch(storageProvider), widget.storage)) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) {
        final bytes = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        if (bytes == null) {
          return widget.large &&
                  snapshot.connectionState != ConnectionState.done
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: CircularProgressIndicator(),
                )
              : const Icon(Icons.movie_outlined);
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.memory(
            bytes,
            width: widget.large ? 320 : 64,
            height: widget.large ? 180 : 48,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Icon(Icons.movie_outlined),
          ),
        );
      },
    );
  }
}

final _readLocal = FutureProvider.autoDispose(
  (ref) => MediaLibraryRepository.readIndex(ref.watch(storageProvider)),
);
typedef _Catalog = ({List<LibraryMediaItem> items, bool loading, bool failed});
final _catalog = Provider.autoDispose.family<_Catalog, bool>((ref, hosted) {
  final local = hosted
      ? ref.watch(_readLocal)
      : ref.watch(mediaLibrarySnapshotProvider);
  final cloud = ref.watch(cloudItemsProvider);
  final channels = ref.watch(mediaLibraryChannelsProvider(200));
  final items = <String, LibraryMediaItem>{
    for (final item in local.asData?.value.local ?? const <LibraryMediaItem>[])
      item.key: item,
    for (final e in projectLibraryCloud(cloud.asData?.value ?? const []))
      e.item.key: e.item,
    for (final e
        in channels.asData?.value.entries ?? const <LibraryMediaEntry>[])
      e.item.key: e.item,
  };
  return (
    items: items.values.toList(),
    loading: local.isLoading || cloud.isLoading || channels.isLoading,
    failed: local.hasError || cloud.hasError || channels.hasError,
  );
});
final _hostCatalog = StreamProvider.autoDispose
    .family<_Catalog, HostedIdentity>(
      (ref, host) => hostedUpdates(ref, host, _catalog(true)),
    );

class _CombinedMedia extends ConsumerStatefulWidget {
  const _CombinedMedia({
    required this.owners,
    required this.kind,
    required this.open,
  });
  final List<Owner> owners;
  final LibraryMediaKind kind;
  final void Function(Owner, String?) open;
  @override
  ConsumerState<_CombinedMedia> createState() => _CombinedState();
}

class _CombinedState extends ConsumerState<_CombinedMedia> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final rows = <(Owner, LibraryMediaItem)>[];
    bool pending = false;
    bool failed = false;
    for (final owner in widget.owners) {
      final catalog = owner.host == null
          ? ref.watch(_catalog(false))
          : ref.watch(_hostCatalog(owner.host!)).asData?.value;
      pending |= catalog == null || catalog.loading;
      failed |= catalog?.failed ?? false;
      if (catalog == null) continue;
      for (final item in catalog.items) {
        if (item.kind == widget.kind &&
            item.title.toLowerCase().contains(query)) {
          rows.add((owner, item));
        }
      }
    }
    rows.sort((a, b) => b.$2.modifiedAtMs.compareTo(a.$2.modifiedAtMs));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: l.searchHint,
            ),
            onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
          ),
        ),
        if (pending) const LinearProgressIndicator(),
        if (failed) Text(l.mediaSourceError),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Text(
                    pending || failed
                        ? ''
                        : query.isEmpty
                        ? l.mediaEmpty
                        : l.searchNoResults,
                  ),
                )
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final (owner, item) = rows[index];
                    final source = switch (item.source) {
                      LibraryMediaSource.cloud => l.mediaCloud,
                      LibraryMediaSource.device => l.mediaDevice,
                      LibraryMediaSource.channel => l.mediaChannels,
                    };
                    return ListTile(
                      leading: const Icon(Icons.play_circle_outline),
                      title: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text('${owner.label} · $source'),
                      onTap: () => widget.open(owner, item.key),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
