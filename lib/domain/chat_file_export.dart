import 'dart:typed_data';

import '../core/document_export.dart';
import '../data/storage/file_store.dart' show StoredContentManifestReads;
import '../data/storage/storage.dart';
import 'content_manifest.dart';
import 'file_names.dart';

/// Read a held attachment from its owning storage session and use its recorded
/// layout, including the original piece hashes when they are available.
Future<bool> exportStoredChatFile({
  required Storage storage,
  required String fileId,
  String? contentId,
  String? name,
  required bool Function() stillOurs,
  ExportDocumentPicker pick = openExportDocument,
}) async {
  void checkOwner() {
    if (!stillOurs()) throw const DocumentExportException('owner');
  }

  checkOwner();
  final size = await storage.fileSize(fileId);
  checkOwner();
  if (size == null) throw const DocumentExportException('read');
  final ContentManifest? manifest;
  try {
    manifest = await storage.loadStoredContentManifest(
      contentId ?? fileId,
      checkOwner: checkOwner,
    );
  } on FormatException {
    throw const DocumentExportException('source-integrity');
  }
  return exportChatFile(
    name: safeFileLeaf(name ?? manifest?.name),
    size: size,
    read: (offset, want) => storage.readFileRange(fileId, offset, want),
    manifest: manifest,
    stillOurs: stillOurs,
    pick: pick,
  );
}

/// Export the held attachment to a destination explicitly chosen by its owner.
/// Keep provider I/O bounded even for multi-GB attachments. An interrupted read
/// or refused close never counts as saved. No app-private plaintext staging.
Future<bool> exportChatFile({
  required String name,
  required int size,
  required Future<List<int>?> Function(int offset, int want) read,
  required bool Function() stillOurs,
  ContentManifest? manifest,
  ExportDocumentPicker pick = openExportDocument,
}) async {
  void checkOwner() {
    if (!stillOurs()) throw const DocumentExportException('owner');
  }

  checkOwner();
  if (size < 0) throw const DocumentExportException('size');
  final chunkSize = manifest?.pieceSize ?? 4 * 1024 * 1024;
  if (manifest != null &&
      (manifest.size != size ||
          chunkSize <= 0 ||
          chunkSize > ContentManifest.maxPieceBytes)) {
    throw const DocumentExportException('source-integrity');
  }
  final document = await pick(name);
  if (document == null) return false;
  try {
    checkOwner();
    var offset = 0;
    while (offset < size) {
      final want = (size - offset).clamp(0, chunkSize);
      final bytes = await read(offset, want);
      checkOwner();
      if (bytes == null || bytes.isEmpty || bytes.length > want) {
        throw DocumentExportException(
          manifest == null ? 'read' : 'source-integrity',
        );
      }
      if (manifest != null &&
          !manifest.verifyPiece(
            offset ~/ chunkSize,
            bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
          )) {
        throw const DocumentExportException('source-integrity');
      }
      await document.write(bytes);
      checkOwner();
      offset += bytes.length;
    }
    await document.finish();
    checkOwner();
    return true;
  } catch (error, stack) {
    Error.throwWithStackTrace(
      await abortFailedDocument(document, error),
      stack,
    );
  }
}
