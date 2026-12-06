import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../core/log.dart';
import '../core/posix_file_facts.dart' show posixProcessAlive;
import 'storage/managed_fs_platform.dart';
import 'veil_stack.dart' show isRuntimeLeaseMarker, kRuntimeDirMarker;

String archiveSpoolPrefix(int processId) => 'xveil-archive-$processId';

final _spoolName = RegExp(r'^xveil-archive-(\d+)-[0-9a-f]{8}$');
final _pieceName = RegExp(r'^p(0|[1-9]\d*)$');
final _pieceStageName = RegExp(r'^\.piece-[A-Za-z0-9_-]+$');
const _maxEntries = 65536;

typedef _SpoolEntry = ({
  String path,
  ManagedPathWitness witness,
  DateTime modified,
});

/// Only abandoned archive staging, never arbitrary runtime or user data.
/// The directory must have the exact lease marker and expected layout,
/// private ownership and stable ancestry. Reclaim individual named objects,
/// not a recursive tree: an unexpected entry makes the directory ineligible.
/// On platforms without a liveness answer, recent activity keeps a lease.
Future<int> sweepStaleArchiveSpools(
  String base, {
  int? selfPid,
  bool? Function(int)? pidAlive,
  DateTime Function()? now,
  Duration staleAfter = const Duration(hours: 24),
}) async {
  final self = selfPid ?? pid;
  final alive = pidAlive ?? posixProcessAlive;
  final clock = now ?? DateTime.now;
  var removed = 0;
  try {
    final baseAccess = ManagedDirectoryAccess.capture(base);
    if (baseAccess.warnings.isNotEmpty) return 0;
    await for (final entry in Directory(
      baseAccess.canonicalPath,
    ).list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = _spoolName.firstMatch(p.basename(entry.path));
      final owner = int.tryParse(name?.group(1) ?? '');
      if (owner == null || owner <= 0 || owner == self) continue;
      try {
        baseAccess.verify();
        final live = alive(owner);
        if (live == true) continue;
        if (await _removeSpool(
          entry.path,
          baseAccess: baseAccess,
          mayRemove: (newest) {
            // Recheck after the scan. Unknown liveness needs age evidence
            // even if an earlier check answered "dead".
            final current = alive(owner);
            return current == false ||
                (current == null && clock().difference(newest) >= staleAfter);
          },
        )) {
          removed++;
        }
      } catch (_) {
        // A changed object, OS refusal or incomplete inventory is not a
        // license to delete it. The next launch can try again.
      }
    }
  } catch (_) {
    // Optional maintenance must not block startup.
  }
  if (removed > 0) {
    devLog(() => 'xVeil[archive]: reclaimed $removed stale encrypted spool(s)');
  }
  return removed;
}

/// Run the filesystem inventory outside the UI isolate. Even a failed
/// helper launch is optional maintenance, not a startup failure.
Future<void> sweepArchiveSpoolsInBackground() async {
  try {
    await Isolate.run(() => sweepStaleArchiveSpools(Directory.systemTemp.path));
  } catch (_) {}
}

Future<bool> _removeSpool(
  String path, {
  required ManagedDirectoryAccess baseAccess,
  required bool Function(DateTime newest) mayRemove,
}) async {
  const fs = ManagedFsPlatform();
  final access = ManagedDirectoryAccess.capture(path);
  baseAccess.verify();
  if (access.canonicalPath != path || access.warnings.isNotEmpty) return false;

  _SpoolEntry capture(String entryPath) {
    final facts = fs.inspect(entryPath);
    if (!facts.ownedByCurrentUser || !facts.safeAncestor) {
      throw StateError('archive spool ownership cannot be established');
    }
    return (
      path: entryPath,
      witness: facts,
      modified: FileStat.statSync(entryPath).modified,
    );
  }

  final root = capture(path);
  if (!root.witness.directory || !root.witness.ownerOnly) return false;
  final markerPath = p.join(path, kRuntimeDirMarker);
  if (FileSystemEntity.typeSync(markerPath, followLinks: false) !=
      FileSystemEntityType.file) {
    return false;
  }
  final marker = capture(markerPath);
  final markerFile = File(markerPath);
  // Bounded read of the fixed-size marker, including if a file grew.
  final handle = await markerFile.open();
  final String markerText;
  try {
    markerText = utf8.decode(await handle.read(512));
    if (!isRuntimeLeaseMarker(markerText) || (await handle.readByte()) != -1) {
      return false;
    }
  } finally {
    await handle.close();
  }

  final files = <_SpoolEntry>[];
  final directories = <String, _SpoolEntry>{path: root};
  var newest = root.modified.isAfter(marker.modified)
      ? root.modified
      : marker.modified;
  void remember(_SpoolEntry entry) {
    if (entry.modified.isAfter(newest)) newest = entry.modified;
    if (entry.witness.directory) {
      directories[entry.path] = entry;
    } else {
      files.add(entry);
    }
    if (files.length + directories.length > _maxEntries) {
      throw StateError('archive spool inventory exceeds limit');
    }
  }

  // Inventory first. No deletion occurs if the layout contains an unknown
  // file, link, or directory at any level.
  await for (final entry in Directory(path).list(followLinks: false)) {
    if (entry.path == markerPath && entry is File) continue;
    if (p.basename(entry.path) != 'payload' || entry is! Directory) {
      return false;
    }
    remember(capture(entry.path));
    await for (final piece in entry.list(followLinks: false)) {
      final name = p.basename(piece.path);
      if (piece is File && _pieceName.hasMatch(name)) {
        remember(capture(piece.path));
      } else if (piece is Directory && _pieceStageName.hasMatch(name)) {
        remember(capture(piece.path));
        await for (final staged in piece.list(followLinks: false)) {
          if (staged is! File || p.basename(staged.path) != 'data') {
            return false;
          }
          remember(capture(staged.path));
        }
      } else {
        return false;
      }
    }
  }
  if (!mayRemove(newest)) return false;

  void verify(_SpoolEntry expected) {
    final current = fs.inspect(expected.path);
    if (!current.sameObject(expected.witness) ||
        current.accessPolicy != expected.witness.accessPolicy ||
        current.directory != expected.witness.directory ||
        !current.ownedByCurrentUser ||
        !current.safeAncestor) {
      throw StateError('archive spool object changed');
    }
  }

  void verifyMarker() {
    verify(marker);
    if (markerFile.statSync().modified != marker.modified) {
      throw StateError('archive spool marker changed');
    }
  }

  void verifyEntry(_SpoolEntry entry) {
    access.verify();
    verifyMarker();
    var parent = p.dirname(entry.path);
    while (parent != path) {
      final expected = directories[parent];
      if (expected == null) throw StateError('archive spool parent changed');
      verify(expected);
      parent = p.dirname(parent);
    }
    verify(entry);
    if (!entry.witness.directory &&
        FileStat.statSync(entry.path).modified != entry.modified) {
      throw StateError('archive spool file changed');
    }
  }

  // No recursive delete, even after verification. Keep the marker until
  // all expected children have gone so a failed cleanup can be retried.
  for (final file in files) {
    verifyEntry(file);
    await File(file.path).delete();
  }
  final children = directories.values.where((d) => d.path != path).toList()
    ..sort((a, b) => b.path.length.compareTo(a.path.length));
  for (final child in children) {
    verifyEntry(child);
    await Directory(child.path).delete();
  }
  access.verify();
  verifyMarker();
  await markerFile.delete();
  access.verify();
  await Directory(path).delete();
  return true;
}
