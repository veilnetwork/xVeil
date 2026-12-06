import 'dart:async';
import 'dart:typed_data';

import '../core/document_export.dart';
import '../data/storage/file_store.dart' show StoredContentManifestReads;
import '../data/storage/storage.dart';
import 'content_manifest.dart';
import 'file_names.dart';
import 'range_source.dart';

/// One save operation. Cancellation must reach the open destination even if
/// storage never answers the next read or a platform chooser is still open.
class ChatFileExportCancellation {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  ExportDocument? _document;
  Future<void>? _aborting;
  RangeSource? _source;
  Future<void>? _closingSource;

  /// A file opened by the caller before entering the export (plain download).
  /// The caller also joins [closeSource] from its finally block, including
  /// when the picker never produces a document.
  void ownSource(RangeSource source) => _source = source;

  Future<void> closeSource() {
    final source = _source;
    if (source == null) return Future.value();
    return _closingSource ??= Future<void>.sync(source.dispose);
  }

  Future<void> _abortDocument() {
    final document = _document;
    if (document == null) return Future.value();
    return _aborting ??= Future<void>.sync(document.abort);
  }

  Future<void> cancel() async {
    _cancelled = true;
    await Future.wait([closeSource(), _abortDocument()]);
  }
}

/// Read a held attachment from its owning storage session and use its recorded
/// layout, including the original piece hashes when they are available.
Future<bool> exportStoredChatFile({
  required Storage storage,
  required String fileId,
  String? contentId,
  String? name,
  required bool Function() stillOurs,
  ExportDocumentPicker pick = openExportDocument,
  ChatFileExportCancellation? cancellation,
}) async {
  void checkOwner() {
    if (cancellation?.cancelled == true || !stillOurs()) {
      throw const DocumentExportException('owner');
    }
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
    cancellation: cancellation,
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
  ChatFileExportCancellation? cancellation,
}) async {
  final owner = cancellation ?? ChatFileExportCancellation();
  void checkOwner() {
    if (owner.cancelled || !stillOurs()) {
      throw const DocumentExportException('owner');
    }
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
  if (document == null) {
    checkOwner();
    return false;
  }
  owner._document = document;
  try {
    checkOwner();
    var offset = 0;
    while (offset < size) {
      final want = (size - offset).clamp(0, chunkSize);
      final part = await read(offset, want);
      checkOwner();
      final bytes = manifest == null
          ? part
          : requireVerifiedExportPiece(manifest, offset, part);
      if (bytes == null || bytes.isEmpty || bytes.length > want) {
        throw const DocumentExportException('read');
      }
      await document.write(bytes);
      checkOwner();
      offset += bytes.length;
    }
    await document.finish();
    checkOwner();
    return true;
  } catch (error, stack) {
    // Closing an owned source does not depend on the destination replying.
    // The caller's finally block joins the same source close.
    unawaited(owner.closeSource().catchError((Object _) {}));
    Error.throwWithStackTrace(
      await abortFailedDocument(
        document,
        error,
        pendingAbort: owner._abortDocument(),
      ),
      stack,
    );
  } finally {
    owner._document = null;
    owner._aborting = null;
  }
}

/// Check a complete, aligned piece and pass the same bytes to the writer.
Uint8List requireVerifiedExportPiece(
  ContentManifest manifest,
  int offset,
  List<int>? part,
) {
  final pieceSize = manifest.pieceSize;
  if (part != null && pieceSize > 0 && offset >= 0 && offset % pieceSize == 0) {
    final bytes = part is Uint8List ? part : Uint8List.fromList(part);
    if (manifest.verifyPiece(offset ~/ pieceSize, bytes)) return bytes;
  }
  throw const DocumentExportException('source-integrity');
}
