import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../l10n/app_localizations.dart';
import '../../core/document_export.dart';
import '../../core/filesystem_errors.dart';
import '../../core/log.dart';
import '../../data/storage/managed_fs_contract.dart';
import '../../domain/chat_file_export.dart';
import '../../domain/cloud.dart';
import '../../domain/file_export.dart';
import '../../domain/file_names.dart';
import '../../state/cloud_service.dart';

/// What a caller needs to bring ONE cloud item in or out: the file-picker
/// import, the export back to an ordinary file, and the size line both of them
/// are shown next to. It lives apart from the cloud screen because the note
/// body renders single items too — an attachment chip has to import and export
/// through exactly the same path, not a second one that drifts.

enum CloudExportResult {
  done,
  cancelled,
  permissionDenied,
  permissionDeniedWithPartial,
  partial,
  accessPolicy,
  destinationChanged,
  destinationChangedWithPartial,
  destinationType,
  manifestUnavailable,
  integrityFailed,
  integrityFailedWithPartial,
  failed,
}

String cloudExportResultText(AppL10n l, CloudExportResult result) =>
    switch (result) {
      CloudExportResult.done => l.cloudExportDone,
      CloudExportResult.permissionDenied => l.chatFileSavePermissionDenied,
      CloudExportResult.permissionDeniedWithPartial =>
        '${l.chatFileSavePermissionDenied} ${l.exportPartialMayRemain}',
      CloudExportResult.partial =>
        '${l.cloudExportFailed} ${l.exportPartialMayRemain}',
      CloudExportResult.accessPolicy => l.exportAccessPolicyCannotBePreserved,
      CloudExportResult.destinationChanged => l.exportDestinationChanged,
      CloudExportResult.destinationChangedWithPartial =>
        '${l.exportDestinationChanged} ${l.exportPartialMayRemain}',
      CloudExportResult.destinationType => l.exportDestinationNotFile,
      CloudExportResult.manifestUnavailable => l.cloudManifestUnavailable,
      CloudExportResult.integrityFailed => l.chatFileIntegrityFailed,
      CloudExportResult.integrityFailedWithPartial =>
        '${l.chatFileIntegrityFailed} ${l.exportPartialMayRemain}',
      _ => l.cloudExportFailed,
    };

/// Pick a file and import it into [service]. Returns the new row, or null when
/// the picker was dismissed; import failures throw, as [CloudService] reports
/// them.
Future<CloudItem?> importPickedCloudFile(
  CloudService service, {
  String? folderId,
}) async {
  final picked = await FilePicker.pickFiles(
    allowMultiple: false,
    withData: false,
    withReadStream: false,
  );
  final path = picked?.files.single.path;
  if (picked == null || path == null) return null;
  final name = picked.files.single.name;
  final file = await File(path).open();
  final reader = _RangeFileReader(file);
  try {
    final size = await file.length();
    // The preview and the content hash must describe the same bytes even if
    // the source is edited while the cloud service is starting. Only images
    // already small enough for preview decoding need an in-memory snapshot.
    final snapshot = _canPreview(name, size)
        ? await reader.read(0, size)
        : null;
    if (snapshot != null && snapshot.length != size) {
      throw FileSystemException('File changed while importing', path);
    }
    return await service.importContent(
      name: name,
      size: size,
      readRange: snapshot == null
          ? reader.read
          : (offset, length) async =>
                Uint8List.sublistView(snapshot, offset, offset + length),
      folderId: folderId,
      thumbnail: snapshot == null ? null : await _previewOf(snapshot),
    );
  } finally {
    await reader.close();
  }
}

/// Owns one cloud export's observations and destination. Interrupting the
/// caller does not cancel another consumer's shared content download.
class CloudExportCancellation {
  final _reads = ExportReadCancellation();
  final _document = ChatFileExportCancellation();
  bool get cancelled => _reads.cancelled;

  Future<void> cancel() async {
    _reads.cancel();
    await _document.cancel();
  }
}

/// Copy one item's content out of the volume and into an ordinary file.
///
/// Verify each piece as it leaves local storage, even if the device has
/// already claimed a complete replica.
Future<CloudExportResult> exportCloudItem(
  CloudService service,
  CloudItem item, {
  ExportDocumentPicker pick = openExportDocument,
  Future<bool> Function(Object)? onExportFailure,
  bool Function()? stillOurs,
  CloudExportCancellation? cancellation,
}) async {
  if (item.contentId == null || item.deleted) return CloudExportResult.failed;
  final owner = cancellation ?? CloudExportCancellation();
  bool current() =>
      !owner.cancelled && !service.isClosed && stillOurs?.call() != false;
  if (!current()) return CloudExportResult.cancelled;
  final closing = service.closing.listen((_) {
    unawaited(
      owner.cancel().catchError((Object error) {
        devLog(() => 'cloud: export cleanup failed (${error.runtimeType})');
      }),
    );
  });
  try {
    // The bytes may live only on another device. Waiting for them is the whole
    // point of the action, so unlike a preview this one blocks.
    final manifest = await owner._reads.observe(
      () => service.prepareFileExport(item),
    );
    if (!current()) return CloudExportResult.cancelled;
    if (manifest == null) return CloudExportResult.failed;
    final name = safeCloudExportName(item.name);
    Future<Uint8List?> read(int offset, int want) =>
        service.readContentRange(item, offset, want);
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final directory = (await getApplicationDocumentsDirectory()).path;
        File chooseDestination() => File(uncontestedPath(directory, name));
        final destination = chooseDestination();
        if (!current()) return CloudExportResult.cancelled;
        final complete = await writeStreamedFile(
          file: destination,
          size: manifest.size,
          chunk: manifest.pieceSize,
          read: (offset, want) async => requireVerifiedExportPiece(
            manifest,
            offset,
            await read(offset, want),
          ),
          replaceExisting: false,
          onDestinationOccupied: chooseDestination,
          stillOurs: current,
          cancellation: owner._reads,
        );
        if (!current()) return CloudExportResult.cancelled;
        return complete ? CloudExportResult.done : CloudExportResult.failed;
      } catch (error) {
        if (error is FileSystemException || error is ManagedFsFailure) {
          throw DocumentExportException.filesystem('finish', error);
        }
        rethrow;
      }
    }
    final saved = await exportChatFile(
      name: name,
      size: manifest.size,
      manifest: manifest,
      stillOurs: current,
      read: (offset, want) => owner._reads.observe(() => read(offset, want)),
      pick: pick,
      cancellation: owner._document,
    );
    return saved ? CloudExportResult.done : CloudExportResult.cancelled;
  } on DocumentExportException catch (error) {
    if (!current()) return CloudExportResult.cancelled;
    try {
      if (await onExportFailure?.call(error) == true || !current()) {
        return CloudExportResult.cancelled;
      }
    } catch (reviewError) {
      devLog(
        () =>
            'cloud: export failure review failed (${reviewError.runtimeType})',
      );
      if (!current()) return CloudExportResult.cancelled;
    }
    return switch ((
      error.permissionDenied,
      error.partialMayRemain,
      error.stage,
    )) {
      (true, true, _) => CloudExportResult.permissionDeniedWithPartial,
      (true, false, _) => CloudExportResult.permissionDenied,
      (false, true, 'source-integrity') =>
        CloudExportResult.integrityFailedWithPartial,
      (false, false, 'source-integrity') => CloudExportResult.integrityFailed,
      (false, true, 'destination-changed') =>
        CloudExportResult.destinationChangedWithPartial,
      (false, true, _) => CloudExportResult.partial,
      (_, _, 'access-policy') => CloudExportResult.accessPolicy,
      (_, _, 'destination-changed') => CloudExportResult.destinationChanged,
      (_, _, 'destination-type') => CloudExportResult.destinationType,
      _ => CloudExportResult.failed,
    };
  } on CloudManifestUnavailable {
    return current()
        ? CloudExportResult.manifestUnavailable
        : CloudExportResult.cancelled;
  } on CloudFileIntegrityFailure {
    return current()
        ? CloudExportResult.integrityFailed
        : CloudExportResult.cancelled;
  } on CloudServiceClosed {
    return CloudExportResult.cancelled;
  } on FileSystemException catch (error) {
    if (!current()) return CloudExportResult.cancelled;
    return fileSystemAccessDenied(error)
        ? CloudExportResult.permissionDenied
        : CloudExportResult.failed;
  } catch (_) {
    return current() ? CloudExportResult.failed : CloudExportResult.cancelled;
  } finally {
    await closing.cancel();
  }
}

/// A cloud item's name is whatever somebody typed, so it may carry separators
/// that would place the export somewhere else entirely.
///
/// Delegates. This was a third copy of the rule and the weakest of them: it
/// handled `/`, `\` and NUL, and let through `.` and `..` (which as a leaf
/// name the directory itself), every other control character, a bidi override
/// that reorders the extension a person reads, and a name of any length at
/// all.
String safeCloudExportName(String value) => safeFileLeaf(value);

String formatCloudBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
}

bool _canPreview(String name, int size) {
  const maxEncodedBytes = 32 * 1024 * 1024;
  const extensions = ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp'];
  return size > 0 &&
      size <= maxEncodedBytes &&
      extensions.any(name.toLowerCase().endsWith);
}

/// A small preview of an imported picture, or null when there is nothing to
/// preview. Decoding lives here rather than in the service: the state layer
/// stays free of image codecs and testable without a Flutter binding.
///
/// Failure is never fatal — a file that claims to be a picture and is not, or a
/// format this platform cannot decode, simply gets no preview.
Future<Uint8List?> _previewOf(Uint8List source) async {
  const previewEdge = 96;
  const maxDecodedPixels = 40000000;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(source);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0 || width * height > maxDecodedPixels) {
      return null;
    }
    final scale = min(1.0, previewEdge / max(width, height));
    codec = await descriptor.instantiateCodec(
      targetWidth: (width * scale).round().clamp(1, previewEdge),
      targetHeight: (height * scale).round().clamp(1, previewEdge),
    );
    image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null || data.lengthInBytes > CloudService.maxThumbnailBytes) {
      return null;
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// A RandomAccessFile has one mutable cursor. [ContentManifest.fromReader]
/// prefetches the next range, so serialize cursor moves without buffering the
/// whole source in memory.
class _RangeFileReader {
  _RangeFileReader(this._file);

  final RandomAccessFile _file;
  Future<void> _gate = Future.value();

  Future<Uint8List> read(int offset, int length) {
    final result = _gate.then((_) async {
      await _file.setPosition(offset);
      return _file.read(length);
    });
    _gate = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<void> close() => _gate.then((_) => _file.close());
}
