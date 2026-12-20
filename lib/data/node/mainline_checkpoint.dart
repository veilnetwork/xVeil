import 'dart:async';
import 'dart:convert';

import '../storage/storage.dart';

/// Mainline UDP contacts are independent of authenticated Veil peers.
/// Only the encrypted profile holds the snapshot between embedded node boots.
/// The native client validates addresses, timestamps and subnet limits.
final class MainlineCheckpoint {
  MainlineCheckpoint._(this._storage, this._scope, this._saved);

  static const _setting = 'node.mainline.contacts.v1';
  static const _limit = 8192;
  static const _settingBytes = 2048;
  static final _validScope = RegExp(r'^[0-9a-f]{64}$');
  String? _lastSnapshot;
  final Storage _storage;
  final String _scope;
  final Map<String, String> _saved;
  Timer? _timer;
  Future<void>? _pending;
  String? Function()? _read;
  bool _closed = false;
  final Stopwatch _sinceWrite = Stopwatch();

  static Future<MainlineCheckpoint?> open(
    Storage storage,
    String? scope,
  ) async {
    if (scope == null || !_validScope.hasMatch(scope)) return null;
    final saved = <String, String>{};
    try {
      final raw = await storage.getSetting(_setting);
      if (raw != null && raw.length <= _settingBytes) {
        final map = jsonDecode(raw);
        if (map is Map<String, dynamic>) {
          for (final entry in map.entries.take(4)) {
            final value = entry.value;
            if (_validScope.hasMatch(entry.key) &&
                value is List &&
                value.isNotEmpty) {
              saved[entry.key] = jsonEncode(value);
            }
          }
        }
      }
    } on FormatException {
      // A damaged cache can be replaced after a successful cold search.
    } on Object {
      // Never clobber a snapshot that could not be read from storage.
      return null;
    }
    return MainlineCheckpoint._(storage, scope, saved);
  }

  String? get initial => _saved[_scope];

  void start(
    String? Function() read, {
    Duration every = const Duration(seconds: 30),
  }) {
    if (_closed || _timer != null) return;
    _read = read;
    _timer = Timer.periodic(every, (_) => unawaited(flush()));
    unawaited(flush());
  }

  Future<void> flush() {
    if (_closed) return Future.value();
    return _pending ??= _save().whenComplete(() => _pending = null);
  }

  Future<void> _save() async {
    try {
      // Each write to the append-only volume costs a padded bucket. Persist
      // the first successful result immediately, then coalesce refreshes.
      if (!_closed &&
          _sinceWrite.isRunning &&
          _sinceWrite.elapsed < const Duration(hours: 1)) {
        return;
      }
      final rows = _read?.call();
      if (rows == null ||
          rows.isEmpty ||
          rows == '[]' ||
          rows.length > _limit ||
          rows == initial ||
          rows == _lastSnapshot) {
        return;
      }
      final next = <String, String>{_scope: rows};
      for (final entry in _saved.entries) {
        if (next.length >= 4) break;
        next.putIfAbsent(entry.key, () => entry.value);
      }
      // Share a single 2048-byte setting across at most four networks.
      // Keep the most useful rows of each, measuring actual encoded bytes.
      final kept = <String, List<dynamic>>{};
      var remaining = _settingBytes;
      var count = next.length;
      for (final entry in next.entries) {
        final candidates = jsonDecode(entry.value) as List;
        final contacts = <dynamic>[];
        final allowance = remaining ~/ count--;
        // Account for quotes, colon, both brackets, comma and outer braces.
        var used = entry.key.length + 8;
        for (final row in candidates.take(64)) {
          used += utf8.encode(jsonEncode(row)).length + 1;
          if (used > allowance) break;
          contacts.add(row);
        }
        if (contacts.isEmpty) continue;
        kept[entry.key] = contacts;
        remaining -= utf8.encode(jsonEncode({entry.key: contacts})).length;
      }
      if (!kept.containsKey(_scope)) return;
      final payload = jsonEncode(kept);
      if (utf8.encode(payload).length > _settingBytes) return;
      await _storage.putSetting(_setting, payload);
      _lastSnapshot = rows;
      _saved
        ..clear()
        ..addAll(kept.map((key, value) => MapEntry(key, jsonEncode(value))));
      _sinceWrite
        ..reset()
        ..start();
    } on Object {
      // Discovery remains usable without the cache. Retry the next tick.
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    await _pending;
    await _save();
    _read = null;
  }
}
