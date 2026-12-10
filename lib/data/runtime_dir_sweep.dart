import 'dart:io';

import 'package:xveil/core/log.dart';

import 'local_process_liveness.dart';
import 'veil_stack.dart' show runtimeDirIsOurs;

/// The names this project's runtime-dir generator ACTUALLY produces.
///
/// `claimRuntimeDirUnder` names the directory after the pid, and appends
/// `-<attempt>` when that name is already taken — so `xveil-rt-4321-1` is one
/// of ours, and on a busy or recycled-pid host it is the common case rather
/// than the exotic one.
///
/// The sweeper used to take everything after `xveil-rt-` and parse it as an
/// integer. On a collision name that yields null, and null meant "skip". Not
/// "skip this time": the name never changes, so the directory was skipped by
/// every launch, forever. Inside it are the node's unix sockets and the public
/// obfuscation key — no attacker anywhere in this, just a permanent record on
/// disk that an identity ran here, which is the one thing this directory is
/// deleted to avoid (audit XV-14).
final RegExp _ourRuntimeDirName = RegExp(r'^xveil-rt-(\d+)(?:-(\d+))?$');

/// Ask the OS directly. An unavailable verdict must not be interpreted
/// using a file's calendar age.
Future<bool?> defaultPidAlive(int otherPid) async =>
    localProcessAlive(otherPid);

/// Most recent mtime under [dir] (the dir itself + every file inside). Errors
/// on individual entries are skipped — the sweep must never throw.
Future<DateTime> newestMtimeUnder(Directory dir) async {
  var newest = DateTime.fromMillisecondsSinceEpoch(0);
  try {
    newest = (await dir.stat()).modified;
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      try {
        final m = (await e.stat()).modified;
        if (m.isAfter(newest)) newest = m;
      } catch (_) {}
    }
  } catch (_) {}
  return newest;
}

/// Best-effort reaper for abandoned app-owned runtime directories.
/// A known dead owner plus the existing ownership marker allows cleanup.
/// A clock correction is not evidence that a process has exited. Unknown
/// process state and native working directories without a provable owner
/// are deliberately left alone for the owner or OS to clean up.
Future<int> sweepStaleRuntimeDirs(
  String runtimeBase, {
  int? selfPid,
  bool singleInstanceHost = false,
  Future<bool?> Function(int pid)? pidAlive,
}) async {
  final self = selfPid ?? pid;
  final alive = pidAlive ?? defaultPidAlive;
  // Mobile runs a single instance per package, so any pid but ours is a dead
  // launch. Desktop keeps a directory whose pid is still alive (dev
  // multi-instance); a recycled pid there merely defers the reclaim to the
  // OS's periodic temp cleanup, which is never worth risking a live dir over.
  final singleInstance =
      singleInstanceHost || Platform.isAndroid || Platform.isIOS;
  var removed = 0;
  try {
    await for (final e in Directory(runtimeBase).list(followLinks: false)) {
      // A symlink is not a directory here (followLinks: false), so a link
      // planted under our name is skipped rather than followed into.
      if (e is! Directory) continue;
      final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      try {
        final ours = _ourRuntimeDirName.firstMatch(name);
        if (ours != null) {
          final dirPid = int.parse(ours.group(1)!);
          if (dirPid == self) continue;
          if (!singleInstance && await alive(dirPid) != false) continue;
          if (!runtimeDirIsOurs(e.path)) {
            devLog(
              () =>
                  'xVeil[sweep]: $name carries our name but not our marker — '
                  'leaving it alone',
            );
            continue;
          }
          if (!singleInstance && await alive(dirPid) != false) continue;
          // The second OS probe yielded control. Recheck the marker and
          // directory type before the existing cleanup operation.
          if (FileSystemEntity.typeSync(e.path, followLinks: false) !=
                  FileSystemEntityType.directory ||
              !runtimeDirIsOurs(e.path)) {
            continue;
          }
        } else {
          continue;
        }
        await e.delete(recursive: true);
        removed++;
      } catch (_) {
        // best-effort per entry — a locked/vanished dir must not stop the sweep
      }
    }
  } catch (_) {
    // base dir unreadable — nothing to sweep
  }
  if (removed > 0) {
    devLog(() => 'xVeil[sweep]: reaped $removed stale runtime dir(s)');
  }
  return removed;
}
