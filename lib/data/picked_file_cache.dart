import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/boot_session_clock.dart';
import '../core/posix_file_facts.dart';

const _indexName = '.xveil-picked-age-v1.json';
const _maxIndexEntries = 4096;
const _maxIndexBytes = 1024 * 1024;

/// The picker cache contains disposable copies, but a pending attachment can
/// still need one to re-serve its bytes. File dates identify an observed
/// snapshot; they do not establish its age. Reclaim by age only after observing
/// that same snapshot for the full interval within one OS boot. Keep the
/// independent size-pressure cleanup even without a readable boot clock.
Future<int> sweepPickedFileCache(
  Directory root, {
  required BootSessionClock? bootClock,
  Duration keep = const Duration(hours: 24),
  int maxBytes = 512 * 1024 * 1024,
}) async {
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return 0;
  }
  final index = File(p.join(root.path, _indexName));
  final prior = await _readIndex(index);
  final entries = <_PickedEntry>[];
  var removed = 0;
  try {
    await for (final entity in root.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (name == _indexName || name == '$_indexName.tmp') continue;
      final snapshot = await _snapshot(entity);
      if (snapshot == null) continue;
      final stamp = prior[snapshot.fingerprint];
      final age = stamp?.age(bootClock, snapshot.modifiedMs);
      if (age != null && age >= keep && await _remove(snapshot)) {
        removed++;
        continue;
      }
      entries.add(
        _PickedEntry(
          snapshot,
          age ?? Duration.zero,
          age != null
              ? stamp
              : BootElapsedStamp.observe(bootClock, snapshot.modifiedMs),
        ),
      );
    }
  } catch (_) {
    // An incomplete listing cannot safely replace the observation index.
    return removed;
  }

  // Prefer entries observed for longer. If their relative age is unknown or
  // equal, reclaim larger copies first to disturb fewer attachments. Neither
  // pressure ordering nor the budget depends on the system date.
  entries.sort((a, b) {
    final byAge = b.age.compareTo(a.age);
    if (byAge != 0) return byAge;
    final byBytes = b.snapshot.bytes.compareTo(a.snapshot.bytes);
    return byBytes != 0
        ? byBytes
        : a.snapshot.fingerprint.compareTo(b.snapshot.fingerprint);
  });
  var total = entries.fold<int>(0, (sum, e) => sum + e.snapshot.bytes);
  final surviving = <String, BootElapsedStamp>{};
  for (final entry in entries) {
    final snapshot = entry.snapshot;
    if (total > maxBytes && await _remove(snapshot)) {
      total -= snapshot.bytes;
      removed++;
      continue;
    }
    final stamp = entry.stamp;
    if (stamp != null && surviving.length < _maxIndexEntries) {
      surviving[snapshot.fingerprint] = stamp;
    }
  }
  await _writeIndex(index, surviving);
  return removed;
}

class _PickedEntry {
  const _PickedEntry(this.snapshot, this.age, this.stamp);
  final _PickedSnapshot snapshot;
  final Duration age;
  final BootElapsedStamp? stamp;
}

class _PickedSnapshot {
  const _PickedSnapshot(
    this.entity,
    this.fingerprint,
    this.modifiedMs,
    this.bytes,
  );
  final FileSystemEntity entity;
  final String fingerprint;
  final int modifiedMs;
  final int bytes;
}

Future<_PickedSnapshot?> _snapshot(FileSystemEntity entity) async {
  if (entity is! Directory && entity is! File) return null;
  try {
    final rows = <String>[];
    var bytes = 0;
    // The record contains a hash only, not the names or contents of files.
    // Include child metadata so a changed cache copy starts a fresh local
    // observation instead of inheriting the age of its former contents.
    Future<FileStat> add(FileSystemEntity item) async {
      final expected = item is Directory
          ? FileSystemEntityType.directory
          : FileSystemEntityType.file;
      if (await FileSystemEntity.type(item.path, followLinks: false) !=
          expected) {
        throw const FileSystemException('cache entry changed');
      }
      final stat = await item.stat();
      if (stat.type != expected) {
        throw const FileSystemException('cache entry changed');
      }
      final facts = posixLstat(item.path);
      rows.add(
        jsonEncode([
          p.relative(item.path, from: entity.parent.path),
          stat.type.toString(),
          stat.modified.microsecondsSinceEpoch,
          stat.changed.microsecondsSinceEpoch,
          stat.size,
          facts?.deviceId,
          facts?.inode,
        ]),
      );
      if (item is File) bytes += stat.size;
      return stat;
    }

    final first = await add(entity);
    if (entity is Directory) {
      await for (final child in entity.list(
        recursive: true,
        followLinks: false,
      )) {
        if (child is File || child is Directory) await add(child);
      }
    }
    rows.sort();
    final fingerprint = sha256
        .convert(utf8.encode(jsonEncode(rows)))
        .toString();
    return _PickedSnapshot(
      entity,
      fingerprint,
      first.modified.millisecondsSinceEpoch,
      bytes,
    );
  } catch (_) {
    return null;
  }
}

Future<bool> _remove(_PickedSnapshot expected) async {
  try {
    // I/O has yielded since enumeration: do not delete a new/replaced entry.
    final actual = await _snapshot(expected.entity);
    if (actual?.fingerprint != expected.fingerprint) return false;
    await expected.entity.delete(recursive: true);
    return true;
  } catch (_) {
    return false;
  }
}

Future<Map<String, BootElapsedStamp>> _readIndex(File index) async {
  try {
    if (await FileSystemEntity.type(index.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await index.length() > _maxIndexBytes) {
      return {};
    }
    final value = jsonDecode(await index.readAsString());
    if (value is! Map || value.length > _maxIndexEntries) return {};
    final stamps = <String, BootElapsedStamp>{};
    final hashPattern = RegExp(r'^[0-9a-f]{64}$');
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String || !hashPattern.hasMatch(key)) continue;
      final stamp = BootElapsedStamp.parse(entry.value);
      if (stamp != null) stamps[key] = stamp;
    }
    return stamps;
  } catch (_) {
    return {};
  }
}

Future<void> _writeIndex(
  File index,
  Map<String, BootElapsedStamp> stamps,
) async {
  final temp = File('${index.path}.tmp');
  try {
    final type = await FileSystemEntity.type(temp.path, followLinks: false);
    if (type == FileSystemEntityType.file) await temp.delete();
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      return;
    }
    await temp.create(exclusive: true);
    await temp.writeAsString(
      jsonEncode(stamps.map((key, value) => MapEntry(key, value.toJson()))),
      flush: true,
    );
    await temp.rename(index.path);
  } catch (_) {
    // Cache metadata is disposable. A failed write never justifies age
    // eviction during a later launch.
  }
}
