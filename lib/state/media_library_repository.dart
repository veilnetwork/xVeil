import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../data/storage/storage.dart';
import '../domain/content_manifest.dart';
import '../domain/file_names.dart';
import '../domain/media_library.dart';
import '../domain/music_metadata.dart';
import '../domain/media_playback_queue.dart';
import '../domain/range_source.dart';

const mediaLibraryIndexId = 'media-library-state-v1';
const _maxIndexBytes = 2 * 1024 * 1024;
const _maxMusicTagEntries = 2000;
const _maxPlaybackHistory = 1000;
// Keep the additive JSON integer exact even in readers using JS numbers.
const _maxPlaybackSequence = 0x1fffffffffffff;
bool _calendarMsValid(int value) =>
    value >= -8640000000000000 && value <= 8640000000000000;
final _sharedBlob = RegExp(r'^[0-9a-f]{64}$');
final _privateBlob = RegExp(r'^media-local:[a-f0-9]{32}$');
final _playlistId = RegExp(r'^[a-f0-9]{32}$');

String _randomId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class LibraryPlaylist {
  LibraryPlaylist({
    required this.id,
    required this.title,
    required this.kind,
    required Iterable<String> keys,
  }) : keys = List.unmodifiable(keys);
  final String id;
  final String title;
  final LibraryMediaKind kind;
  final List<String> keys;

  LibraryPlaylist withKeys(Iterable<String> next) =>
      LibraryPlaylist(id: id, title: title, kind: kind, keys: next);
}

class LibraryPlaybackMark {
  const LibraryPlaybackMark({
    required this.contentId,
    required this.positionMs,
    required this.durationMs,
    required this.playedAtMs,
    this.sequence = 0,
  });
  final String contentId;
  final int positionMs;
  final int durationMs;

  /// The displayed calendar date. It does not rank recent playback.
  final int playedAtMs;

  /// Local durable write order; zero means a legacy, calendar-only row.
  final int sequence;

  LibraryPlaybackMark _withSequence(int next) => LibraryPlaybackMark(
    contentId: contentId,
    positionMs: positionMs,
    durationMs: durationMs,
    playedAtMs: playedAtMs,
    sequence: next,
  );
}

/// Ascending recency. An observed local playback is newer than any legacy
/// row, even if the system clock was corrected backwards in the meantime.
int compareLibraryPlaybackRecency(
  LibraryPlaybackMark? a,
  LibraryPlaybackMark? b,
) {
  if (a == null) return b == null ? 0 : -1;
  if (b == null) return 1;
  final order = a.sequence.compareTo(b.sequence);
  return order != 0 ? order : a.playedAtMs.compareTo(b.playedAtMs);
}

int _compareHistoryEntries(
  MapEntry<String, LibraryPlaybackMark> a,
  MapEntry<String, LibraryPlaybackMark> b,
) {
  final order = compareLibraryPlaybackRecency(a.value, b.value);
  return order != 0 ? order : a.key.compareTo(b.key);
}

class LibraryMusicTag {
  const LibraryMusicTag(this.contentId, this.info);
  final String contentId;
  final MusicMetadata info;
  Map<String, Object> toJson() => {'cid': contentId, 'tags': info.toJson()};
}

/// Local-only catalogue and preferences. Remote rows are never persisted here:
/// a bookmark must still resolve against the current cloud/channel projection.
class MediaLibrarySnapshot {
  MediaLibrarySnapshot({
    Iterable<LibraryMediaItem> local = const [],
    Iterable<String> favorites = const [],
    Map<String, LibraryPlaybackMark> history = const {},
    Iterable<LibraryPlaylist> playlists = const [],
    Iterable<String> pending = const [],
    Map<LibraryMediaKind, LibraryPlaybackOptions> playbackOptions = const {},
    Map<LibraryMediaKind, LibraryQueueResume> queues = const {},
    Map<String, LibraryMusicTag> musicTags = const {},
  }) : local = List.unmodifiable(local),
       favorites = Set.unmodifiable(favorites),
       history = Map.unmodifiable(history),
       playlists = List.unmodifiable(playlists),
       pending = Set.unmodifiable(pending),
       playbackOptions = Map.unmodifiable(playbackOptions),
       queues = Map.unmodifiable(queues),
       musicTags = Map.unmodifiable(musicTags);

  final List<LibraryMediaItem> local;
  final Set<String> favorites;
  final Map<String, LibraryPlaybackMark> history;
  final List<LibraryPlaylist> playlists;
  // Durable cleanup intentions, never shared-content IDs.
  final Set<String> pending;
  final Map<LibraryMediaKind, LibraryPlaybackOptions> playbackOptions;
  final Map<LibraryMediaKind, LibraryQueueResume> queues;
  final Map<String, LibraryMusicTag> musicTags;
  MusicMetadata? musicFor(LibraryMediaItem item) {
    if (item.kind != LibraryMediaKind.audio) return null;
    final tag = musicTags[item.key];
    return tag?.contentId == item.contentId ? tag?.info : null;
  }

  LibraryPlaybackOptions optionsFor(LibraryMediaKind kind) =>
      playbackOptions[kind] ?? const LibraryPlaybackOptions();

  int resumePositionMs(LibraryMediaItem item) {
    final mark = history[item.key];
    if (mark == null ||
        mark.contentId != item.contentId ||
        mark.positionMs >= mark.durationMs) {
      return 0;
    }
    return mark.positionMs;
  }

  MediaLibrarySnapshot copyWith({
    Iterable<LibraryMediaItem>? local,
    Iterable<String>? favorites,
    Map<String, LibraryPlaybackMark>? history,
    Iterable<LibraryPlaylist>? playlists,
    Iterable<String>? pending,
    Map<LibraryMediaKind, LibraryPlaybackOptions>? playbackOptions,
    Map<LibraryMediaKind, LibraryQueueResume>? queues,
    Map<String, LibraryMusicTag>? musicTags,
  }) => MediaLibrarySnapshot(
    local: local ?? this.local,
    favorites: favorites ?? this.favorites,
    history: history ?? this.history,
    playlists: playlists ?? this.playlists,
    pending: pending ?? this.pending,
    playbackOptions: playbackOptions ?? this.playbackOptions,
    queues: queues ?? this.queues,
    musicTags: musicTags ?? this.musicTags,
  );

  Map<String, Object> toJson() => {
    'v': 1,
    'local': [
      for (final item in local)
        {
          'id': item.contentId,
          'name': item.title,
          'size': item.size,
          'at': item.modifiedAtMs,
          'mime': item.mime,
        },
    ],
    'favorites': favorites.toList(),
    'history': {
      for (final entry in history.entries)
        entry.key: {
          'cid': entry.value.contentId,
          'position': entry.value.positionMs,
          'duration': entry.value.durationMs,
          'at': entry.value.playedAtMs,
          if (entry.value.sequence > 0) 'seq': entry.value.sequence,
        },
    },
    'playlists': [
      for (final p in playlists)
        {'id': p.id, 'title': p.title, 'kind': p.kind.name, 'keys': p.keys},
    ],
    'pending': pending.toList(),
    'playback': {
      for (final e in playbackOptions.entries) e.key.name: e.value.toJson(),
    },
    'queues': {for (final e in queues.entries) e.key.name: e.value.toJson()},
    if (musicTags.isNotEmpty)
      'musicTags': {for (final e in musicTags.entries) e.key: e.value.toJson()},
  };

  factory MediaLibrarySnapshot.fromJson(Map<String, dynamic> json) {
    if (json['v'] != 1) throw const FormatException('media library version');
    final local = <LibraryMediaItem>[];
    final ids = <String>{};
    for (final row in json['local'] as List) {
      final id = row['id'] as String;
      final name = row['name'] as String;
      final mime = row['mime'] as String?;
      final size = row['size'] as int;
      final at = row['at'] as int;
      final kind = libraryMediaKind(name, mime);
      if (!_privateBlob.hasMatch(id) ||
          !ids.add(id) ||
          !isSafeFileLabel(name) ||
          kind == null ||
          size <= 0 ||
          !_calendarMsValid(at)) {
        throw const FormatException('invalid local media');
      }
      local.add(
        LibraryMediaItem(
          key: 'device:$id',
          kind: kind,
          source: LibraryMediaSource.device,
          title: name,
          size: size,
          modifiedAtMs: at,
          contentId: id,
          mime: mime,
        ),
      );
    }
    final pending = (json['pending'] as List).cast<String>().toSet();
    if (pending.any((id) => !_privateBlob.hasMatch(id) || ids.contains(id))) {
      throw const FormatException('invalid media cleanup intent');
    }
    final history = <String, LibraryPlaybackMark>{};
    for (final entry in (json['history'] as Map<String, dynamic>).entries) {
      final row = entry.value;
      final position = row['position'] as int;
      final duration = row['duration'] as int;
      final at = row['at'] as int;
      if (position < 0 || duration < position || !_calendarMsValid(at)) {
        throw const FormatException('invalid media playback mark');
      }
      final order = row['seq'];
      history[entry.key] = LibraryPlaybackMark(
        contentId: row['cid'] as String,
        positionMs: position,
        durationMs: duration,
        playedAtMs: at,
        sequence: order is int && order > 0 && order <= _maxPlaybackSequence
            ? order
            : 0,
      );
    }
    final playlists = <LibraryPlaylist>[];
    final playlistIds = <String>{};
    for (final row in json['playlists'] as List) {
      final id = row['id'] as String;
      final title = row['title'] as String;
      if (!_playlistId.hasMatch(id) ||
          !playlistIds.add(id) ||
          title.trim().isEmpty ||
          title.length > 255) {
        throw const FormatException('invalid media playlist');
      }
      playlists.add(
        LibraryPlaylist(
          id: id,
          title: title,
          kind: LibraryMediaKind.values.byName(row['kind'] as String),
          keys: (row['keys'] as List).cast<String>(),
        ),
      );
    }
    final musicTags = <String, LibraryMusicTag>{};
    final rawTags = json['musicTags'];
    if (rawTags is Map) {
      for (final entry in rawTags.entries.take(_maxMusicTagEntries)) {
        final key = entry.key, row = entry.value;
        if (key is! String ||
            key.length > 1024 ||
            row is! Map ||
            row['cid'] is! String ||
            row['tags'] is! Map) {
          continue;
        }
        final cid = row['cid'] as String;
        if (key.startsWith('device:')) {
          if (!_privateBlob.hasMatch(cid) ||
              key != 'device:$cid' ||
              !ids.contains(cid)) {
            continue;
          }
        } else if (!(key.startsWith('cloud:') || key.startsWith('channel:')) ||
            !_sharedBlob.hasMatch(cid)) {
          continue;
        }
        final info = MusicMetadata.fromJson(row['tags'] as Map);
        if (!info.isEmpty) musicTags[key] = LibraryMusicTag(cid, info);
      }
    }
    return MediaLibrarySnapshot(
      local: local,
      pending: pending,
      favorites: (json['favorites'] as List).cast<String>(),
      history: history,
      playlists: playlists,
      playbackOptions: {
        for (final entry
            in (json['playback'] as Map<String, dynamic>? ?? const {}).entries)
          LibraryMediaKind.values.byName(
            entry.key,
          ): LibraryPlaybackOptions.fromJson(
            entry.value as Map<String, dynamic>,
          ),
      },
      queues: {
        for (final entry
            in (json['queues'] as Map<String, dynamic>? ?? const {}).entries)
          LibraryMediaKind.values.byName(entry.key):
              LibraryQueueResume.fromJson(entry.value as Map<String, dynamic>),
      },
      musicTags: musicTags,
    );
  }
}

/// Single writer, owned by a single open identity storage. Imports have a
/// durable intent before the first byte, then publish the index only once all
/// pieces exist. An interruption can leave retriable cleanup work, not a
/// playable partial file or an untracked blob.
class MediaLibraryRepository {
  MediaLibraryRepository(this.storage, {DateTime Function()? wallClock})
    : _wallClock = wallClock ?? DateTime.now;

  final DateTime Function() _wallClock;

  final Storage storage;
  Future<void> _tail = Future.value();
  MediaLibrarySnapshot? _snapshot;
  bool _closed = false;
  final _changes = StreamController<MediaLibrarySnapshot>.broadcast();

  Stream<MediaLibrarySnapshot> get changes => _changes.stream;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final work = _tail.then((_) {
      _checkOpen();
      return action();
    });
    _tail = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  void _checkOpen() {
    if (_closed || !storage.isOpen) throw StateError('media library closed');
  }

  /// Read another live owner's catalog without starting a second writer or
  /// processing pending deletes in the overview.
  static Future<MediaLibrarySnapshot> readIndex(Storage storage) async {
    final bytes = await storage.loadFile(
      mediaLibraryIndexId,
      maxBytes: _maxIndexBytes,
    );
    if (bytes == null && await storage.hasFile(mediaLibraryIndexId)) {
      throw const FormatException('media library index unreadable');
    }
    return bytes == null
        ? MediaLibrarySnapshot()
        : MediaLibrarySnapshot.fromJson(
            jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
          );
  }

  Future<MediaLibrarySnapshot> _load() async {
    final cached = _snapshot;
    if (cached != null) return cached;
    final loaded = await readIndex(storage);
    _snapshot = loaded;
    // Do not discard a cleanup intent when the underlying delete fails.
    await _cleanPending(loaded);
    return _snapshot!;
  }

  Future<void> _publish(MediaLibrarySnapshot next) async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(next.toJson())));
    if (bytes.length > _maxIndexBytes) {
      throw StateError('media library index full');
    }
    try {
      await storage.storeFile(mediaLibraryIndexId, bytes);
    } catch (_) {
      // Publication may have committed before the backend reported failure.
      // Re-read the durable index before making another decision about blobs.
      _snapshot = null;
      rethrow;
    }
    _snapshot = next;
    if (!_closed) _changes.add(next);
  }

  Future<void> _cleanPending(MediaLibrarySnapshot state) async {
    final done = <String>{};
    for (final id in state.pending) {
      try {
        await storage.deleteStoredFile(id);
        done.add(id);
      } catch (_) {
        // Keep the durable intent; retry on a later read/operation.
      }
    }
    if (done.isNotEmpty) {
      await _publish(state.copyWith(pending: state.pending.difference(done)));
    }
  }

  Future<MediaLibrarySnapshot> read() => _serialized(() async {
    final state = await _load();
    if (state.pending.isNotEmpty) await _cleanPending(state);
    return _snapshot!;
  });

  /// The caller owns [source] and must dispose it after this completes.
  Future<LibraryMediaItem> importLocal({
    required String name,
    required RangeSource source,
    String? mime,
    bool Function()? cancelled,
    void Function(int bytes, int total)? onProgress,
  }) => _serialized(() async {
    final state = await _load();
    final label = safeFileLeaf(name);
    final kind = libraryMediaKind(label, mime);
    if (kind == null || source.size <= 0) {
      throw ArgumentError('not a media file');
    }
    final id = 'media-local:${_randomId()}';
    final staged = state.copyWith(pending: {...state.pending, id});
    await _publish(staged);
    final size = source.size;
    try {
      // Bound RAM, including a huge local media file.
      final pieceSize = min(
        ContentManifest.adaptivePieceSize(size),
        1024 * 1024,
      );
      final count = (size + pieceSize - 1) ~/ pieceSize;
      for (var i = 0; i < count; i++) {
        _checkOpen();
        if (cancelled?.call() == true) {
          throw StateError('media import cancelled');
        }
        final offset = i * pieceSize;
        final length = min(pieceSize, size - offset);
        final bytes = await source.read(offset, length);
        if (bytes == null || bytes.length != length) {
          throw StateError('media source became unreadable');
        }
        _checkOpen();
        if (cancelled?.call() == true) {
          throw StateError('media import cancelled');
        }
        await storage.storeFilePiece(
          id,
          i,
          count,
          pieceSize,
          size,
          bytes,
          name: label,
        );
        onProgress?.call(offset + length, size);
      }
      _checkOpen();
      if (cancelled?.call() == true) throw StateError('media import cancelled');
      if (!await storage.hasFile(id) || await storage.fileSize(id) != size) {
        throw StateError('incomplete media import');
      }
      _checkOpen();
    } catch (_) {
      // Leave the intention durable if either cleanup or its publication fails.
      // Never let a cleanup error replace the actual import error.
      try {
        await _cleanPending(staged);
      } catch (_) {}
      rethrow;
    }
    final item = LibraryMediaItem(
      key: 'device:$id',
      kind: kind,
      source: LibraryMediaSource.device,
      title: label,
      size: size,
      modifiedAtMs: _wallClock().millisecondsSinceEpoch,
      contentId: id,
      mime: mime,
    );
    var next = staged.copyWith(
      local: [...state.local, item],
      pending: state.pending,
    );
    MusicMetadata? music;
    if (kind == LibraryMediaKind.audio &&
        state.musicTags.length < _maxMusicTagEntries) {
      music = await _readMusic(item, cancelled);
      _checkOpen();
      if (cancelled?.call() == true) {
        try {
          await _cleanPending(staged);
        } catch (_) {}
        throw StateError('media import cancelled');
      }
      if (!music.isEmpty) {
        final tagged = next.copyWith(
          musicTags: {...next.musicTags, item.key: LibraryMusicTag(id, music)},
        );
        if (utf8.encode(jsonEncode(tagged.toJson())).length <= _maxIndexBytes) {
          next = tagged;
        } else {
          music = null;
        }
      }
    }
    await _publish(next);
    return item.withMusicMetadata(music?.isEmpty == true ? null : music);
  });

  Future<MusicMetadata> _readMusic(
    LibraryMediaItem item,
    bool Function()? cancelled,
  ) async {
    final cid = item.contentId;
    if (cid == null ||
        item.kind != LibraryMediaKind.audio ||
        _closed ||
        cancelled?.call() == true) {
      return const MusicMetadata();
    }
    try {
      if (!await storage.hasFile(cid).timeout(const Duration(seconds: 3)) ||
          await storage.fileSize(cid).timeout(const Duration(seconds: 3)) !=
              item.size ||
          _closed ||
          cancelled?.call() == true) {
        return const MusicMetadata();
      }
      return readMusicMetadata(
        RangeSource(
          size: item.size,
          read: (offset, length) async {
            if (_closed || cancelled?.call() == true || !storage.isOpen) {
              return null;
            }
            return storage.readFileRange(cid, offset, length);
          },
        ),
        cancelled: () => _closed || cancelled?.call() == true,
      );
    } catch (_) {
      return const MusicMetadata();
    }
  }

  /// Explicitly index only held bytes. No fetch or publication permission comes
  /// from music tags. The UI still resolves source keys and revisions.
  Future<({int tagged, int total, bool capped})> refreshMusicTags(
    Iterable<LibraryMediaItem> items, {
    bool Function()? cancelled,
    void Function(int done, int total)? onProgress,
  }) => _serialized(() async {
    final state = await _load();
    final candidates = items
        .where(
          (item) =>
              item.kind == LibraryMediaKind.audio && item.contentId != null,
        )
        .toList();
    final tags = {...state.musicTags};
    final keys = candidates.map((item) => item.key).toSet();
    // Derived remote tags outside this currently shown catalogue are a cache;
    // evict them only if needed rather than preventing a new local scan.
    if (tags.length >= _maxMusicTagEntries) {
      tags.removeWhere(
        (key, _) => !key.startsWith('device:') && !keys.contains(key),
      );
    }
    var done = 0, tagged = 0, capped = false;
    for (final item in candidates) {
      if (_closed || cancelled?.call() == true) break;
      if (tags.length >= _maxMusicTagEntries && !tags.containsKey(item.key)) {
        capped = true;
        break;
      }
      final previous = tags[item.key];
      if (previous?.contentId == item.contentId) {
        tagged++;
      } else {
        tags.remove(item.key);
        final info = await _readMusic(item, cancelled);
        if (_closed || cancelled?.call() == true) break;
        if (!info.isEmpty) {
          tags[item.key] = LibraryMusicTag(item.contentId!, info);
          tagged++;
        }
      }
      onProgress?.call(++done, candidates.length);
    }
    if (!_closed && cancelled?.call() != true) {
      final next = state.copyWith(musicTags: tags);
      if (utf8.encode(jsonEncode(next.toJson())).length <= _maxIndexBytes) {
        await _publish(next);
      } else {
        capped = true;
        tagged = candidates
            .where((item) => state.musicFor(item) != null)
            .length;
      }
    }
    return (tagged: tagged, total: candidates.length, capped: capped);
  });

  Future<void> savePlaybackOptions(
    LibraryMediaKind kind,
    LibraryPlaybackOptions options,
  ) => _serialized(() async {
    final state = await _load();
    await _publish(
      state.copyWith(
        playbackOptions: {...state.playbackOptions, kind: options},
      ),
    );
  });

  Future<void> saveQueue(
    LibraryMediaKind kind,
    LibraryQueueResume queue, {
    LibraryPlaybackOptions? options,
  }) => _serialized(() async {
    final state = await _load();
    await _publish(
      state.copyWith(
        queues: {...state.queues, kind: queue},
        playbackOptions: options == null
            ? state.playbackOptions
            : {...state.playbackOptions, kind: options},
      ),
    );
  });

  /// Queue additions are serialized alongside edits. Selecting the same
  /// logical item explicitly may refresh its content revision, but simply
  /// loading a new cloud projection never changes saved queue references.
  Future<void> addQueueEntry(
    LibraryMediaItem item, {
    bool playNext = false,
  }) => _serialized(() async {
    final state = await _load();
    final entry = LibraryQueueRef.fromItem(item);
    final old = state.queues[item.kind];
    final entries = old == null ? <LibraryQueueRef>[] : [...old.entries];
    final current = old?.currentKey ?? entry.key;
    final existing = entries.indexWhere((e) => e.key == entry.key);
    if (existing >= 0) {
      entries[existing] = entry;
      if (playNext && entry.key != current) {
        entries.removeAt(existing);
        entries.insert(entries.indexWhere((e) => e.key == current) + 1, entry);
      }
    } else {
      if (entries.length >= maxLibraryQueueEntries) {
        throw const LibraryQueueLimitReached();
      }
      if (playNext && entries.isNotEmpty) {
        entries.insert(entries.indexWhere((e) => e.key == current) + 1, entry);
      } else {
        entries.add(entry);
      }
    }
    await _publish(
      state.copyWith(
        queues: {
          ...state.queues,
          item.kind: LibraryQueueResume(entries, current),
        },
      ),
    );
  });

  Future<void> clearQueue(LibraryMediaKind kind) => _serialized(() async {
    final state = await _load();
    if (!state.queues.containsKey(kind)) return;
    await _publish(state.copyWith(queues: {...state.queues}..remove(kind)));
  });

  Future<void> toggleFavorite(String key) => _serialized(() async {
    final state = await _load();
    final favorites = {...state.favorites};
    if (!favorites.remove(key)) favorites.add(key);
    await _publish(state.copyWith(favorites: favorites));
  });

  Future<void> recordPlayback(
    LibraryMediaItem item,
    int positionMs,
    int durationMs,
  ) => _serialized(() async {
    final state = await _load();
    if (item.contentId == null || durationMs <= 0 || positionMs < 0) return;
    final history = {...state.history};
    var latestSequence = history.values.fold<int>(
      0,
      (latest, mark) => max(latest, mark.sequence),
    );
    if (latestSequence >= _maxPlaybackSequence) {
      // A bounded catalogue can rebase safely in its single write lane.
      // The order, including legacy rows, remains the same.
      final ordered = history.entries.toList()..sort(_compareHistoryEntries);
      latestSequence = 0;
      for (final entry in ordered) {
        history[entry.key] = entry.value._withSequence(++latestSequence);
      }
    }
    history[item.key] = LibraryPlaybackMark(
      contentId: item.contentId!,
      positionMs: min(positionMs, durationMs),
      durationMs: durationMs,
      playedAtMs: _wallClock().millisecondsSinceEpoch,
      sequence: latestSequence + 1,
    );
    // Keep the most recently written marks, not the greatest calendar dates.
    if (history.length > _maxPlaybackHistory) {
      final oldest = history.entries.toList()..sort(_compareHistoryEntries);
      for (final entry in oldest.take(history.length - _maxPlaybackHistory)) {
        history.remove(entry.key);
      }
    }
    await _publish(state.copyWith(history: history));
  });

  Future<LibraryPlaylist> createPlaylist(
    String title,
    LibraryMediaKind kind, {
    String? initialKey,
  }) => _serialized(() async {
    final state = await _load();
    final label = title.trim();
    if (label.isEmpty || label.length > 255) {
      throw ArgumentError('invalid playlist title');
    }
    final playlist = LibraryPlaylist(
      id: _randomId(),
      title: label,
      kind: kind,
      keys: [?initialKey],
    );
    await _publish(state.copyWith(playlists: [...state.playlists, playlist]));
    return playlist;
  });

  /// Append under the writer gate, not a read/modify/write in the UI.
  Future<void> addPlaylistEntry(String id, LibraryMediaItem item) =>
      _serialized(() async {
        final state = await _load();
        final playlist = state.playlists.where((p) => p.id == id).single;
        if (playlist.kind != item.kind) throw ArgumentError('wrong media kind');
        if (playlist.keys.contains(item.key)) return;
        await _publish(
          state.copyWith(
            playlists: [
              for (final p in state.playlists)
                p.id == id ? p.withKeys([...p.keys, item.key]) : p,
            ],
          ),
        );
      });

  Future<void> updatePlaylist(
    LibraryPlaylist playlist, {
    LibraryPlaylist? expected,
  }) => _serialized(() async {
    final state = await _load();
    final previous = state.playlists.where((p) => p.id == playlist.id).single;
    if (expected != null &&
        (expected.id != previous.id ||
            expected.title != previous.title ||
            expected.kind != previous.kind ||
            previous.keys.length != expected.keys.length ||
            !Iterable.generate(
              previous.keys.length,
              (i) => i,
            ).every((i) => previous.keys[i] == expected.keys[i]))) {
      throw StateError('playlist changed during edit');
    }
    if (previous.kind != playlist.kind ||
        playlist.title.trim().isEmpty ||
        playlist.title.length > 255) {
      throw ArgumentError('invalid playlist');
    }
    await _publish(
      state.copyWith(
        playlists: [
          for (final p in state.playlists) p.id == playlist.id ? playlist : p,
        ],
      ),
    );
  });

  Future<void> deletePlaylist(String id) => _serialized(() async {
    final state = await _load();
    await _publish(
      state.copyWith(playlists: state.playlists.where((p) => p.id != id)),
    );
  });

  Future<void> removeLocal(String key) => _serialized(() async {
    final state = await _load();
    final item = state.local.where((e) => e.key == key).single;
    final id = item.contentId!;
    if (!_privateBlob.hasMatch(id)) {
      throw StateError('not a private media blob');
    }
    final staged = state.copyWith(
      local: state.local.where((e) => e.key != key),
      favorites: state.favorites.where((e) => e != key),
      musicTags: {...state.musicTags}..remove(key),
      history: {...state.history}..remove(key),
      playlists: state.playlists.map(
        (p) => p.withKeys(p.keys.where((e) => e != key)),
      ),
      queues: {
        for (final entry in state.queues.entries)
          if (entry.value.currentKey != key)
            entry.key: LibraryQueueResume(
              entry.value.entries.where((e) => e.key != key),
              entry.value.currentKey,
            ),
      },
      pending: {...state.pending, id},
    );
    await _publish(staged);
    await _cleanPending(staged);
  });

  Future<void> close() async {
    _closed = true;
    await _tail;
    // A paused broadcast listener must not hold identity shutdown.
    unawaited(_changes.close());
  }
}
