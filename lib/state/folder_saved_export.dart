import 'dart:async';
import 'dart:io';

import '../core/document_export.dart';
import '../core/diagnostic_journal.dart';
import '../data/folder_publication.dart';
import '../data/folder_saved_versions.dart';
import '../domain/range_source.dart';

/// Classification compares source-owned categories only. Never stringify an
/// exception, retain it in a report, or serialize a provider stage verbatim.
FolderSavedDiagnosticFailure folderSavedFailureCode(
  Object error,
) => switch (error) {
  FolderFsFailure(:final kind) => switch (kind) {
    FolderFsFailureKind.unavailable => FolderSavedDiagnosticFailure.unavailable,
    FolderFsFailureKind.busy => FolderSavedDiagnosticFailure.busy,
    FolderFsFailureKind.rootChanged => FolderSavedDiagnosticFailure.rootChanged,
    FolderFsFailureKind.recovery => FolderSavedDiagnosticFailure.recovery,
    FolderFsFailureKind.preparation => FolderSavedDiagnosticFailure.preparation,
    FolderFsFailureKind.reading => FolderSavedDiagnosticFailure.reading,
    FolderFsFailureKind.publication => FolderSavedDiagnosticFailure.publication,
    FolderFsFailureKind.cleanup => FolderSavedDiagnosticFailure.cleanup,
  },
  FolderSavedVersionChanged() => FolderSavedDiagnosticFailure.changed,
  FileSystemException() => FolderSavedDiagnosticFailure.reading,
  RangeSourceUnreadable() => FolderSavedDiagnosticFailure.reading,
  DocumentExportException(permissionDenied: true) =>
    FolderSavedDiagnosticFailure.destinationPermission,
  DocumentExportException(:final stage) => switch (stage) {
    'open' => FolderSavedDiagnosticFailure.destinationOpen,
    'write' => FolderSavedDiagnosticFailure.destinationWrite,
    'finish' => FolderSavedDiagnosticFailure.destinationFinish,
    _ => FolderSavedDiagnosticFailure.other,
  },
  _ => FolderSavedDiagnosticFailure.other,
};

class FolderSavedExportCancellation {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  ExportDocument? _document;
  RangeSource? _source;
  Future<void>? _sourceClose;
  Future<void>? _documentAbort;

  // A pending picker or write may never answer. Retire the already opened
  // descriptor independently, and join its actual close from the export.
  Future<void> _closeSource() {
    final source = _source;
    if (source == null) return Future.value();
    return _sourceClose ??= Future<void>.sync(source.dispose);
  }

  Future<void> _abortDocument() {
    final document = _document;
    if (document == null) return Future.value();
    return _documentAbort ??= Future<void>.sync(document.abort);
  }

  Future<void> cancel() async {
    _cancelled = true;
    await Future.wait([_closeSource(), _abortDocument()]);
  }
}

/// A read-only copy to a user-chosen destination. No current mirror target,
/// sync base or recovery copy is rewritten. The root admission is released by
/// access.open before the picker; the source remains pinned by descriptor.
Future<bool> exportFolderSavedVersion({
  required FolderSavedVersionAccess access,
  required String root,
  required FolderSavedVersion version,
  required bool Function() stillCurrent,
  FutureOr<void> Function()? verifyRoot,
  ExportDocumentPicker pick = openExportDocument,
  FolderSavedExportCancellation? cancellation,
}) async {
  final owner = cancellation ?? FolderSavedExportCancellation();
  void check() {
    if (owner.cancelled || !stillCurrent()) {
      throw const FolderSavedOperationCancelled();
    }
  }

  check();
  final file = await access.open(root, version, verifyRoot: verifyRoot);
  owner._source = file.source;
  ExportDocument? document;
  try {
    check();
    document = await pick(version.exportName);
    owner._document = document;
    check();
    if (document == null) return false;
    await verifyRoot?.call();
    check();
    await for (final chunk in rangeChunks(file.source, 0, file.source.size)) {
      check();
      await document.write(chunk);
      check();
    }
    check();
    await verifyRoot?.call();
    check();
    if (!file.unchanged()) throw const FolderSavedVersionChanged();
    await document.finish();
    return true;
  } catch (error, stack) {
    // Attach an error observer now; finally joins the same close and reports
    // its failure. The provider abort must not keep the source alive.
    unawaited(owner._closeSource().catchError((Object _) {}));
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
    try {
      await owner._closeSource();
    } finally {
      owner._source = null;
      owner._sourceClose = null;
      owner._documentAbort = null;
    }
  }
}
