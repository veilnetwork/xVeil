import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../core/document_export.dart' show DocumentExportException;
import '../data/serve_source.dart' show PrivateExportFile;
import '../data/storage/managed_fs_platform.dart';

// Temporary names are distinct even when several exports share a destination.
String _suffix() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

typedef StreamedFileWrites = ({
  Future<void> Function(Uint8List) write,
  Future<void> Function() flush,
  Future<void> Function() close,
});

/// Stream through the private creation handle until all bytes are ready to
/// publish. Tests can use [wrapWrites] to delay or fail the bound operations.
Future<bool> writeStreamedFile({
  required File file,
  required int size,
  required Future<List<int>?> Function(int offset, int want) read,
  int chunk = 4 * 1024 * 1024,
  StreamedFileWrites Function(StreamedFileWrites writes)? wrapWrites,
  bool replaceExisting = true,
  File Function()? onDestinationOccupied,
  bool Function()? stillOurs,
}) async {
  if (size < 0 || chunk <= 0 || stillOurs?.call() == false) return false;
  const fs = ManagedFsPlatform();
  final sibling = File(
    '${file.parent.path}${Platform.pathSeparator}.xveil-part-${_suffix()}',
  );
  PrivateExportFile? staging;
  var published = false;
  (Object, StackTrace)? interrupted;
  try {
    final stage = staging = await PrivateExportFile.open(sibling.path);
    stage.verifyVersion();
    bool canContinue() => stillOurs?.call() != false;

    if (!canContinue()) return false;
    final boundWrites = (
      write: stage.write,
      flush: stage.flush,
      close: stage.close,
    );
    final writes = wrapWrites?.call(boundWrites) ?? boundWrites;
    var written = 0;
    while (written < size) {
      final want = min(size - written, chunk);
      final part = await read(written, want);
      if (part == null ||
          part.isEmpty ||
          part.length > want ||
          !canContinue()) {
        return false;
      }
      await writes.write(part is Uint8List ? part : Uint8List.fromList(part));
      written += part.length;
      if (!canContinue()) return false;
    }
    try {
      await writes.flush();
      await writes.close();
    } on FileSystemException catch (error, stack) {
      if (error.osError != null) {
        throw FileSystemException(error.message, file.path, error.osError);
      }
      interrupted = (error, stack);
      return false;
    }
    // Test wrappers can refuse I/O, but only the creation owner releases it.
    await stage.close();
    stage.verifyVersion();
    if (!canContinue() ||
        sibling.lengthSync() != size ||
        !fs.requirePrivateFile(sibling.path).sameObject(stage.witness)) {
      return false;
    }
    try {
      if (replaceExisting) {
        if (!canContinue()) return false;
        stage.verifyVersion();
        sibling.renameSync(file.path);
        return published = true;
      }
      var destination = file;
      for (var attempt = 0; attempt < 16 && canContinue(); attempt++) {
        stage.verifyVersion();
        if (fs.publishFileNoReplace(sibling.path, destination.path)) {
          return published = true;
        }
        if (onDestinationOccupied == null) return false;
        destination = onDestinationOccupied();
      }
    } on FileSystemException catch (error) {
      if (error.osError != null) rethrow;
    }
    return false;
  } catch (error, stack) {
    interrupted = (error, stack);
    if (error is ManagedFsFailure &&
        error.kind == ManagedFsFailureKind.changed) {
      return false;
    }
    rethrow;
  } finally {
    if (staging != null && !published) {
      try {
        await staging.close();
      } catch (_) {
        // The original write or close failure takes precedence.
      }
      try {
        staging.discard();
      } catch (cleanup, stack) {
        final (error, trace) =
            interrupted ?? (const DocumentExportException('finish'), stack);
        final failure = DocumentExportException.filesystem('finish', error);
        Error.throwWithStackTrace(failure.withCleanupFailure(cleanup), trace);
      }
    }
  }
}
