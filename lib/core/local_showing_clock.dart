import 'dart:typed_data';

// A presentation-only showing record: (coverage, original local wall date).
typedef ShowingEntry = (int, int);

/// Keep the elapsed starts of the active showing records in this process.
/// A record restored from disk is projected from its original local date
/// exactly once; a future date supplies no evidence of elapsed time.
/// Never persist the process-local elapsed values.
class LocalShowingClock<K> {
  // Each scope has at most the existing durable entry limit. Keep its
  // coverage/wall/start triples as 24 bytes per entry, rather than retaining
  // a hash map and a record object for every showing of every open chat.
  final _starts = <K, Int64List>{};

  Map<ShowingEntry, int> observe(
    K scope,
    List<ShowingEntry> entries, {
    required int wallMs,
    required int elapsedMs,
  }) {
    final packed = _starts[scope];
    final prior = <ShowingEntry, int>{
      if (packed != null)
        for (var i = 0; i < packed.length; i += 3)
          (packed[i], packed[i + 1]): packed[i + 2],
    };
    final starts = {
      for (final entry in entries)
        entry:
            prior[entry] ??
            (elapsedMs - (wallMs > entry.$2 ? wallMs - entry.$2 : 0)),
    };
    replace(scope, starts);
    return starts;
  }

  void replace(K scope, Map<ShowingEntry, int> starts) {
    if (starts.isEmpty) {
      _starts.remove(scope);
    } else {
      final packed = Int64List(starts.length * 3);
      var i = 0;
      for (final entry in starts.entries) {
        packed[i++] = entry.key.$1;
        packed[i++] = entry.key.$2;
        packed[i++] = entry.value;
      }
      _starts[scope] = packed;
    }
  }

  void clear() => _starts.clear();

  /// Preserve the bounded durable layout. Merging two adjacent coverage
  /// entries keeps the earlier actual observation and its original date,
  /// which need not be the lesser calendar date after a clock correction.
  static void append(
    List<ShowingEntry> entries,
    Map<ShowingEntry, int> starts,
    ShowingEntry entry, {
    required int elapsedMs,
    required int cap,
  }) {
    entries.add(entry);
    starts[entry] = elapsedMs;
    while (entries.length > cap) {
      final a = entries.removeAt(0);
      final b = entries.removeAt(0);
      final aStart = starts[a]!;
      final bStart = starts[b]!;
      starts.remove(a);
      starts.remove(b);
      final older = aStart <= bStart ? a : b;
      final merged = (b.$1, older.$2);
      entries.insert(0, merged);
      starts[merged] = aStart <= bStart ? aStart : bStart;
    }
  }
}
