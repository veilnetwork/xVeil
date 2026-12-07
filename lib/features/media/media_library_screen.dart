import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../data/range_sources.dart';
import '../../data/storage/storage.dart';
import '../../domain/media_library.dart';
import '../../l10n/app_localizations.dart';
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
    final owner = ref.watch(mediaLibraryRepositoryProvider);
    final l = AppL10n.of(context);
    if (owner == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(kind == LibraryMediaKind.video ? l.navVideo : l.navMusic),
        ),
        body: const SizedBox.shrink(),
      );
    }
    // A switch destroys the old screen state (search, playlist, waiting dialog,
    // scroll position) even if the routes themselves stay mounted.
    return _LibraryView(key: ObjectKey(owner), kind: kind, repository: owner);
  }
}

enum _ItemAction { favorite, playlist, remove }

class _LibraryView extends ConsumerStatefulWidget {
  const _LibraryView({super.key, required this.kind, required this.repository});
  final LibraryMediaKind kind;
  final MediaLibraryRepository repository;

  @override
  ConsumerState<_LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends ConsumerState<_LibraryView> {
  final _search = TextEditingController();
  LibraryMediaFilter _filter = LibraryMediaFilter.all;
  String? _playlistId;
  int _postLimit = 200;
  String _query = '';
  Completer<void>? _stop;
  double? _progress;
  bool _importing = false;

  MediaLibraryRepository get _repo => widget.repository;
  bool get _video => widget.kind == LibraryMediaKind.video;

  @override
  void dispose() {
    _cancel();
    _search.dispose();
    super.dispose();
  }

  void _cancel() {
    final signal = _stop;
    if (signal != null && !signal.isCompleted) signal.complete();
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
    MediaLibrarySnapshot snapshot,
  ) async {
    final l = AppL10n.of(context);
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    try {
      switch (action) {
        case _ItemAction.favorite:
          await _repo.toggleFavorite(item.key);
        case _ItemAction.playlist:
          await _addToPlaylist(item, snapshot);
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
    } catch (_) {
      if (_current(lease)) _message(l.mediaUpdateFailed);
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

  Future<bool> _playOne(
    LibraryMediaEntry selected,
    Completer<void> stop,
    IdentityLease lease, {
    required bool advance,
  }) async {
    bool current() => !stop.isCompleted && _current(lease);
    if (!current()) return false;
    final l = AppL10n.of(context);
    try {
      var entry = await _refreshEntry(selected, current);
      if (!current()) return false;
      if (entry == null) {
        _message(l.mediaUnavailable);
        return false;
      }
      final item = entry.item;
      final cid = item.contentId!;
      String? sourcePath;
      var held = await _repo.storage.hasFile(cid);
      if (!current()) return false;
      switch (item.source) {
        case LibraryMediaSource.device:
          break;
        case LibraryMediaSource.cloud:
          final cloud = ref.read(cloudServiceProvider);
          if (cloud == null) return false;
          held = await Future.any<bool>([
            cloud.ensureLocal(entry.cloud!),
            stop.future.then((_) => false),
          ]);
        case LibraryMediaSource.channel:
          if (!held) {
            final messaging = ref.read(messagingServiceProvider);
            sourcePath = await messaging.verifiedGroupContentSourcePath(cid);
            if (!current()) return false;
            if (sourcePath == null) {
              held = await _waitForChannel(entry, stop, current);
            }
          }
      }
      if (!current()) return false;
      if (!held && sourcePath == null) {
        _message(l.mediaUnavailable);
        return false;
      }
      entry = await _refreshEntry(selected, current);
      if (!current()) return false;
      if (entry == null) {
        _message(l.mediaUnavailable);
        return false;
      }
      final state = await _repo.read();
      if (!mounted || !current()) return false;
      final app = ref.read(appControllerProvider.notifier);
      final completed = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (playerContext) => VideoPlayerScreen(
            name: item.title,
            ownerStorage: _repo.storage,
            audioOnly: item.kind == LibraryMediaKind.audio,
            fileKey: sourcePath == null ? cid : null,
            sourcePath: sourcePath,
            initialPositionMs: state.resumePositionMs(item),
            onProgress: (position, duration) {
              if (!stop.isCompleted && app.holdsIdentity(lease)) {
                unawaited(
                  _repo
                      .recordPlayback(item, position, duration)
                      .catchError((Object _) {}),
                );
              }
            },
            onCompleted: advance
                ? () {
                    if (current() &&
                        playerContext.mounted &&
                        ModalRoute.of(playerContext)?.isCurrent == true) {
                      Navigator.of(playerContext).pop(true);
                    }
                  }
                : null,
          ),
        ),
      );
      return current() && completed == true;
    } catch (_) {
      if (current()) _message(l.mediaUnavailable);
      return false;
    }
  }

  Future<void> _play(
    List<LibraryMediaEntry> entries, {
    bool sequential = false,
  }) async {
    if (_stop != null || entries.isEmpty) return;
    final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
    final stop = Completer<void>();
    setState(() {
      _stop = stop;
      _progress = null;
      _importing = false;
    });
    try {
      for (final entry in entries) {
        if (!_current(lease) || stop.isCompleted) break;
        final next = await _playOne(entry, stop, lease, advance: sequential);
        if (!next) break;
      }
    } finally {
      if (mounted && identical(_stop, stop)) {
        setState(() {
          _stop = null;
          _progress = null;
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
    final playlists =
        snapshot?.playlists.where((p) => p.kind == widget.kind).toList() ??
        <LibraryPlaylist>[];
    final playlist = playlists.where((p) => p.id == _playlistId).firstOrNull;
    final displayed = filterLibraryMedia(
      entries.values.map((e) => e.item),
      kind: widget.kind,
      filter: playlist != null ? LibraryMediaFilter.all : _filter,
      query: _query,
      favorites: snapshot?.favorites ?? {},
      history: snapshot?.history.keys.toSet() ?? {},
    );
    final visible = {for (final item in displayed) item.key: item};
    final items = playlist == null
        ? displayed
        : [for (final key in playlist.keys) ?visible[key]];
    if (_filter == LibraryMediaFilter.history && playlist == null) {
      items.sort(
        (a, b) => (snapshot?.history[b.key]?.playedAtMs ?? 0).compareTo(
          snapshot?.history[a.key]?.playedAtMs ?? 0,
        ),
      );
    }
    final busy = _stop != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(_video ? l.navVideo : l.navMusic),
        actions: [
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
                        onSelected: busy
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
                  onChanged: busy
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
            if (busy)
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
                padding: const EdgeInsets.only(bottom: 16),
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
                    leading: Icon(
                      _video ? Icons.movie_outlined : Icons.music_note_outlined,
                    ),
                    title: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text('$source · ${formatBytes(item.size)}'),
                    onTap: busy ? null : () => _play([entries[item.key]!]),
                    trailing: PopupMenuButton<_ItemAction>(
                      enabled: !busy && snapshot != null,
                      icon: Icon(fav ? Icons.favorite : Icons.more_vert),
                      onSelected: (action) =>
                          _itemAction(action, item, snapshot!),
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
                      widget.entries[key]?.item.title ?? l.mediaUnavailable,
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
