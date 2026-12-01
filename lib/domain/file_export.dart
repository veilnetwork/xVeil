import 'dart:io';
import 'dart:math';

import '../core/filesystem_errors.dart';
import '../data/serve_source.dart'
    show discardPlainDownloadDestination, plainDownloadDestinationIdentity;
import '../data/storage/managed_fs_platform.dart';

// Temporary names are distinct even when several exports share a destination.
String _suffix() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

Future<bool> writeStreamedFile({
  required File file,
  required int size,
  required Future<List<int>?> Function(int offset, int want) read,
  int chunk = 4 * 1024 * 1024,
  IOSink Function(File file)? openSink,
  bool replaceExisting = true,
  File Function()? onDestinationOccupied,
  bool Function()? stillOurs,
}) async {
  if (size < 0 || chunk <= 0 || stillOurs?.call() == false) return false;
  const fs = ManagedFsPlatform();
  final open = openSink ?? (f) => f.openWrite(mode: FileMode.append);
  final sibling = File(
    '${file.parent.path}${Platform.pathSeparator}.xveil-part-${_suffix()}',
  );
  fs.reserveNewFile(sibling.path);
  final stagingIdentity = plainDownloadDestinationIdentity(sibling.path);
  bool canContinue() =>
      stillOurs?.call() != false &&
      stagingIdentity != null &&
      plainDownloadDestinationIdentity(sibling.path) == stagingIdentity;

  var published = false;
  try {
    if (!canContinue()) return false;
    fs.restrictNewFile(sibling.path);
    final sink = open(sibling);
    // The awaited flush/close report the I/O errors to this caller.
    sink.done.ignore();
    var written = 0;
    var complete = false;
    try {
      // Start the non-truncating open even for a zero-byte export.
      sink.add(const []);
      await sink.flush();
      while (written < size && canContinue()) {
        final want = min(size - written, chunk);
        final part = await read(written, want);
        if (part == null ||
            part.isEmpty ||
            part.length > want ||
            !canContinue()) {
          break;
        }
        sink.add(part);
        await sink.flush();
        written += part.length;
      }
      complete = written == size;
    } finally {
      try {
        await sink.close();
      } on FileSystemException catch (error) {
        if (fileSystemAccessDenied(error)) rethrow;
        complete = false;
      }
    }
    if (!complete || !canContinue() || sibling.lengthSync() != size) {
      return false;
    }
    try {
      if (replaceExisting) {
        sibling.renameSync(file.path);
        return published = true;
      }
      var destination = file;
      for (var attempt = 0; attempt < 16 && canContinue(); attempt++) {
        if (fs.publishFileNoReplace(sibling.path, destination.path)) {
          return published = true;
        }
        if (onDestinationOccupied == null) return false;
        destination = onDestinationOccupied();
      }
    } on FileSystemException catch (error) {
      if (fileSystemAccessDenied(error)) rethrow;
    }
    return false;
  } finally {
    if (!published) {
      discardPlainDownloadDestination(sibling.path, stagingIdentity);
    }
  }
}
