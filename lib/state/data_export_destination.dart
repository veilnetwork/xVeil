import '../core/document_export.dart';
import 'data_export.dart';

class DataExportCancelled implements Exception {
  const DataExportCancelled();
}

/// A route can disappear while source storage is still being read. Closing
/// the destination must not wait for that read (or for the next output chunk).
class DataExportCancellation {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  ExportDocument? _document;
  Future<void>? _aborting;

  Future<void> _abortDocument() {
    final document = _document;
    if (document == null) return Future.value();
    return _aborting ??= Future<void>.sync(document.abort);
  }

  Future<void> cancel() {
    _cancelled = true;
    return _abortDocument();
  }

  void attach(ExportDocument document) {
    _document = document;
  }

  void detach() {
    _document = null;
    _aborting = null;
  }
}

/// Own the destination for the entire export, including a failed provider
/// close. Sources must already belong to the captured identity. The caller's
/// lease is checked after the picker and around every awaited output block.
Future<DataExportReport?> exportDataArchive({
  required DataExporter exporter,
  required String name,
  required bool Function() stillOurs,
  required bool includeIdentity,
  required bool includeFiles,
  String? password,
  void Function(int done, int total)? onProgress,
  ExportDocumentPicker pick = openExportDocument,
  DataExportCancellation? cancellation,
}) async {
  final owner = cancellation ?? DataExportCancellation();
  void checkOwner() {
    if (owner.cancelled || !stillOurs()) {
      throw const DataExportCancelled();
    }
  }

  checkOwner();
  final document = await pick(name);
  if (document == null) {
    checkOwner();
    return null;
  }
  owner.attach(document);
  try {
    checkOwner();
    final report = await exporter.run(
      sink: (bytes) async {
        checkOwner();
        await document.write(bytes);
        checkOwner();
      },
      password: password,
      includeIdentity: includeIdentity,
      includeFiles: includeFiles,
      onProgress: onProgress,
      checkCurrent: checkOwner,
    );
    checkOwner();
    await document.finish();
    checkOwner();
    return report;
  } catch (error, stack) {
    Error.throwWithStackTrace(
      await abortFailedDocument(
        document,
        error,
        pendingAbort: owner._abortDocument(),
      ),
      stack,
    );
  } finally {
    owner.detach();
  }
}
