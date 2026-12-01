import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../l10n/app_localizations.dart';
import '../../core/document_export.dart';
import '../../core/filesystem_errors.dart';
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
  destinationType,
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
      CloudExportResult.destinationType => l.exportDestinationNotFile,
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

/// Copy one item's content out of the volume and into an ordinary file.
///
/// [CloudService.ensureLocal] brings bytes onto this device but leaves them
/// encrypted and reachable only through the app; this is the other half — the
/// one that makes the storage usable from the rest of the machine.
Future<CloudExportResult> exportCloudItem(
  CloudService service,
  CloudItem item, {
  ExportDocumentPicker pick = openExportDocument,
  Future<bool> Function(Object)? onExportFailure,
}) async {
  if (item.contentId == null || item.deleted) return CloudExportResult.failed;
  if (service.isClosed) return CloudExportResult.failed;
  try {
    // The bytes may live only on another device. Waiting for them is the whole
    // point of the action, so unlike a preview this one blocks.
    if (!await service.ensureLocal(item)) return CloudExportResult.failed;
    final name = safeCloudExportName(item.name);
    Future<List<int>?> read(int offset, int want) => service.isClosed
        ? Future.value(null)
        : service.readContentRange(item, offset, want);
    if (Platform.isAndroid || Platform.isIOS) {
      final directory = (await getApplicationDocumentsDirectory()).path;
      File chooseDestination() => File(uncontestedPath(directory, name));
      final destination = chooseDestination();
      if (service.isClosed) return CloudExportResult.failed;
      final complete = await writeStreamedFile(
        file: destination,
        size: item.size,
        read: read,
        replaceExisting: false,
        onDestinationOccupied: chooseDestination,
        stillOurs: () => !service.isClosed,
      );
      return complete ? CloudExportResult.done : CloudExportResult.failed;
    }
    final saved = await exportChatFile(
      name: name,
      size: item.size,
      stillOurs: () => !service.isClosed,
      read: read,
      pick: pick,
    );
    return saved ? CloudExportResult.done : CloudExportResult.cancelled;
  } on DocumentExportException catch (error) {
    if (await onExportFailure?.call(error) == true) {
      return CloudExportResult.cancelled;
    }
    return switch ((
      error.permissionDenied,
      error.partialMayRemain,
      error.stage,
    )) {
      (true, true, _) => CloudExportResult.permissionDeniedWithPartial,
      (true, false, _) => CloudExportResult.permissionDenied,
      (false, true, _) => CloudExportResult.partial,
      (_, _, 'access-policy') => CloudExportResult.accessPolicy,
      (_, _, 'destination-changed') => CloudExportResult.destinationChanged,
      (_, _, 'destination-type') => CloudExportResult.destinationType,
      _ => CloudExportResult.failed,
    };
  } on FileSystemException catch (error) {
    return fileSystemAccessDenied(error)
        ? CloudExportResult.permissionDenied
        : CloudExportResult.failed;
  } catch (_) {
    return CloudExportResult.failed;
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
