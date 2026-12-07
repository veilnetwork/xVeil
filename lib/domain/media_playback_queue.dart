import 'dart:math';

import 'media_library.dart';

enum LibraryRepeat { off, all, one }

enum LibrarySort { recent, title, size }

class LibraryPlaybackOptions {
  const LibraryPlaybackOptions({
    this.shuffle = false,
    this.repeat = LibraryRepeat.off,
    this.sort = LibrarySort.recent,
    this.backgroundMusic = false,
  });
  final bool shuffle;
  final LibraryRepeat repeat;
  final LibrarySort sort;
  final bool backgroundMusic;

  LibraryPlaybackOptions copyWith({
    bool? shuffle,
    LibraryRepeat? repeat,
    LibrarySort? sort,
    bool? backgroundMusic,
  }) => LibraryPlaybackOptions(
    shuffle: shuffle ?? this.shuffle,
    repeat: repeat ?? this.repeat,
    sort: sort ?? this.sort,
    backgroundMusic: backgroundMusic ?? this.backgroundMusic,
  );
  Map<String, Object> toJson() => {
    'shuffle': shuffle,
    'repeat': repeat.name,
    'sort': sort.name,
    if (backgroundMusic) 'backgroundMusic': true,
  };
  factory LibraryPlaybackOptions.fromJson(Map<String, dynamic> json) =>
      LibraryPlaybackOptions(
        shuffle: json['shuffle'] as bool,
        repeat: LibraryRepeat.values.byName(json['repeat'] as String),
        sort: LibrarySort.values.byName(json['sort'] as String),
        backgroundMusic: json['backgroundMusic'] == true,
      );
}

const int maxLibraryQueueEntries = 2000;

class LibraryQueueLimitReached implements Exception {
  const LibraryQueueLimitReached();
}

/// Source-specific key plus current immutable content revision. A saved
/// queue is not authorization, and cannot open a replacement cloud revision.
class LibraryQueueRef {
  const LibraryQueueRef(this.key, this.contentId);
  factory LibraryQueueRef.fromItem(LibraryMediaItem item) =>
      LibraryQueueRef(item.key, item.contentId!);
  final String key, contentId;

  Map<String, String> toJson() => {'key': key, 'cid': contentId};
  factory LibraryQueueRef.fromJson(Map<String, dynamic> json) =>
      LibraryQueueRef(json['key'] as String, json['cid'] as String);

  bool matches(LibraryMediaItem item) =>
      key == item.key && contentId == item.contentId;
}

class LibraryQueueResume {
  LibraryQueueResume(Iterable<LibraryQueueRef> entries, this.currentKey)
    : entries = List.unmodifiable(entries) {
    if (this.entries.isEmpty ||
        this.entries.length > maxLibraryQueueEntries ||
        this.entries.map((e) => e.key).toSet().length != this.entries.length ||
        !this.entries.any((e) => e.key == currentKey) ||
        this.entries.any(
          (e) =>
              e.key.isEmpty ||
              e.key.length > 1024 ||
              e.contentId.isEmpty ||
              e.contentId.length > 128,
        )) {
      throw const FormatException('invalid playback queue');
    }
  }
  final List<LibraryQueueRef> entries;
  final String currentKey;
  Map<String, Object> toJson() => {
    'entries': [for (final entry in entries) entry.toJson()],
    'current': currentKey,
  };
  factory LibraryQueueResume.fromJson(Map<String, dynamic> json) =>
      LibraryQueueResume(
        (json['entries'] as List).map(
          (e) => LibraryQueueRef.fromJson(e as Map<String, dynamic>),
        ),
        json['current'] as String,
      );
}

/// One mutable session queue; every change preserves the current entry and
/// immutable revision. Only the UI owner controls it, and only the current
/// source projection can resolve its entries into playable data.
class LibraryPlaybackQueue {
  LibraryPlaybackQueue({
    required Iterable<LibraryQueueRef> entries,
    required String startKey,
    required LibraryPlaybackOptions options,
    bool preserveOrder = false,
    Random? random,
  }) : // Keep the public named argument distinct from the private field.
       // ignore: prefer_initializing_formals
       _options = options,
       _random = random ?? Random() {
    final unique = <String, LibraryQueueRef>{};
    for (final entry in entries) {
      unique.putIfAbsent(entry.key, () => entry);
    }
    final validated = LibraryQueueResume(unique.values, startKey);
    _entries = [...validated.entries];
    _index = _entries.indexWhere((e) => e.key == startKey);
    if (_options.shuffle && !preserveOrder) {
      final first = _entries.removeAt(_index);
      _entries.shuffle(_random);
      _entries.insert(0, first);
      _index = 0;
    }
  }

  late List<LibraryQueueRef> _entries;
  late int _index;
  LibraryPlaybackOptions _options;
  final Random _random;

  List<LibraryQueueRef> get entries => List.unmodifiable(_entries);
  LibraryQueueRef get current => _entries[_index];
  int get index => _index;
  LibraryPlaybackOptions get options => _options;
  LibraryQueueResume get resume => LibraryQueueResume(_entries, current.key);

  bool get canNext =>
      _index + 1 < _entries.length ||
      (_options.repeat == LibraryRepeat.all && _entries.length > 1);
  bool get canPrevious =>
      _index > 0 ||
      (_options.repeat == LibraryRepeat.all && _entries.length > 1);

  /// Automatic repeat-one differs from explicit next/previous.
  bool complete() {
    if (_options.repeat == LibraryRepeat.one) return true;
    if (_options.repeat == LibraryRepeat.all && _entries.length == 1) {
      return true;
    }
    return next();
  }

  bool next() {
    if (!canNext) return false;
    _index = (_index + 1) % _entries.length;
    return true;
  }

  bool previous() {
    if (!canPrevious) return false;
    _index = (_index - 1 + _entries.length) % _entries.length;
    return true;
  }

  bool jump(String key) {
    final index = _entries.indexWhere((e) => e.key == key);
    if (index < 0) return false;
    _index = index;
    return true;
  }

  /// Reorder/remove a subset using keys from this exact session. The
  /// currently playing entry cannot be lost in an edit. Enabling shuffle
  /// mixes only upcoming entries; history and current are not disturbed.
  void edit(List<String> order, LibraryPlaybackOptions options) {
    final currentKey = current.key;
    final known = {for (final entry in _entries) entry.key: entry};
    if (!order.contains(currentKey) ||
        order.toSet().length != order.length ||
        order.any((key) => !known.containsKey(key))) {
      throw ArgumentError('invalid queue edit');
    }
    _entries = [for (final key in order) known[key]!];
    _index = _entries.indexWhere((e) => e.key == currentKey);
    if (!_options.shuffle && options.shuffle) {
      final upcoming = _entries.sublist(_index + 1)..shuffle(_random);
      _entries = [..._entries.take(_index + 1), ...upcoming];
    }
    _options = options;
  }
}

enum LibraryQueueMove { completed, next, previous, jump }

class LibraryQueueNavigation {
  const LibraryQueueNavigation(this.move, {this.key});
  final LibraryQueueMove move;
  final String? key;
}

class LibraryQueueEdit {
  LibraryQueueEdit({
    required Iterable<String> order,
    required this.options,
    this.playKey,
  }) : order = List.unmodifiable(order);
  final List<String> order;
  final LibraryPlaybackOptions options;
  final String? playKey;
}
