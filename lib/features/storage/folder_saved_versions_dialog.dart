import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/document_export.dart';
import '../common/document_export_review.dart';
import '../../core/diagnostic_journal.dart';
import '../../core/format.dart';
import '../../data/folder_saved_versions.dart';
import '../../data/folder_publication.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/folder_saved_export.dart';
import '../../state/identity_guard.dart';
import '../common/help_label.dart';

final folderSavedVersionAccessProvider = Provider<FolderSavedVersionAccess>(
  (ref) => const NativeFolderSavedVersions(),
);
final folderSavedExportPickerProvider = Provider<ExportDocumentPicker>(
  (ref) => openExportDocument,
);

class FolderSavedVersionsDialog extends ConsumerStatefulWidget {
  const FolderSavedVersionsDialog({
    super.key,
    required this.root,
    this.rootRefusal,
    this.reviewRoot,
    this.canReviewRoot,
  });
  final String root;
  final FutureOr<String?> Function()? rootRefusal;
  final Future<void> Function(BuildContext)? reviewRoot;
  final bool Function()? canReviewRoot;

  @override
  ConsumerState<FolderSavedVersionsDialog> createState() =>
      _FolderSavedVersionsDialogState();
}

class _SavedRootRefused implements Exception {
  const _SavedRootRefused(this.message);
  final String message;
}

class _FolderSavedVersionsDialogState
    extends ConsumerState<FolderSavedVersionsDialog> {
  late final IdentityLease _lease;
  late final String _root;
  late final FolderSavedVersionAccess _access;
  FolderSavedVersionPage? _page;
  bool _loading = true;
  bool _failed = false;
  bool _accessDenied = false;
  String? _rootRefusal;
  String? _exporting;
  FolderSavedExportCancellation? _cancellation;

  bool _current() =>
      mounted && widget.root == _root && ref.holdsIdentity(_lease);

  Future<void> _verifyRoot() async {
    final refusal = await widget.rootRefusal?.call();
    if (!_current()) throw const FolderSavedOperationCancelled();
    if (refusal case final String message) {
      throw _SavedRootRefused(message);
    }
  }

  void _showRootRefusal(_SavedRootRefused refusal) {
    if (!_current()) return;
    setState(() {
      _rootRefusal = refusal.message;
      _page = null;
    });
  }

  void _cancelExport() {
    final cancellation = _cancellation;
    if (cancellation != null) {
      unawaited(cancellation.cancel().catchError((_) {}));
    }
  }

  void _recordError(Object error, FolderSavedDiagnosticAction action) {
    if (_current()) {
      diagnosticJournal.recordFolderSavedFailure(
        action: action,
        failure: folderSavedFailureCode(error),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _root = widget.root;
    _lease = ref.leaseIdentity();
    _access = ref.read(folderSavedVersionAccessProvider);
    ref.listenManual(appControllerProvider, (_, next) {
      if (!_current()) {
        _cancelExport();
        if (mounted) setState(() => _page = null);
      }
    });
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant FolderSavedVersionsDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_current()) {
      _cancelExport();
      _page = null;
    }
  }

  @override
  void dispose() {
    _cancelExport();
    super.dispose();
  }

  Future<void> _load({String? after}) async {
    if (!_current()) return;
    setState(() {
      _loading = true;
      _failed = false;
      _accessDenied = false;
      _rootRefusal = null;
    });
    try {
      await _verifyRoot();
      final page = await _access.list(
        widget.root,
        after: after,
        stillCurrent: _current,
        verifyRoot: _verifyRoot,
      );
      if (_current()) setState(() => _page = page);
    } on _SavedRootRefused catch (error) {
      _showRootRefusal(error);
    } on FolderSavedOperationCancelled {
      // A locked/switched identity cannot populate the old modal.
    } catch (error) {
      _recordError(error, FolderSavedDiagnosticAction.listing);
      if (_current()) {
        setState(() {
          _failed = true;
          _accessDenied = error is FolderFsFailure && error.accessDenied;
          _page = null;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _export(FolderSavedVersion version) async {
    if (!_current() || _exporting != null || !version.readable) return;
    final l = AppL10n.of(context);
    final picker = ref.read(folderSavedExportPickerProvider);
    final cancellation = FolderSavedExportCancellation();
    _cancellation = cancellation;
    setState(() => _exporting = version.relativePath);
    String? message;
    try {
      await _verifyRoot();
      final saved = await exportFolderSavedVersion(
        access: _access,
        root: widget.root,
        version: version,
        stillCurrent: _current,
        verifyRoot: _verifyRoot,
        cancellation: cancellation,
        pick: identical(picker, openExportDocument)
            ? (name) => openReviewedExportDocument(
                context,
                name,
                stillCurrent: _current,
              )
            : picker,
      );
      if (saved) message = l.chatFileSavedToChosenFolder;
    } on _SavedRootRefused catch (error) {
      _showRootRefusal(error);
    } on FolderSavedOperationCancelled {
      // No success/failure notice leaks into the replacement identity.
    } on FolderSavedVersionChanged catch (error) {
      _recordError(error, FolderSavedDiagnosticAction.exporting);
      message = l.folderSyncSavedChanged;
    } on DocumentExportException catch (error) {
      _recordError(error, FolderSavedDiagnosticAction.exporting);
      if (mounted &&
          _current() &&
          !await showDocumentExportAccessFailure(context, error)) {
        message = documentExportFailureText(l, error, l.chatFileSaveFailed);
      }
    } catch (error) {
      _recordError(error, FolderSavedDiagnosticAction.exporting);
      message = error is FolderFsFailure && error.accessDenied
          ? l.folderSyncReadAccessDenied(version.relativePath)
          : l.chatFileSaveFailed;
    } finally {
      _cancellation = null;
      if (mounted) setState(() => _exporting = null);
    }
    if (mounted && _current() && message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _discard(FolderSavedVersion version) async {
    if (!_current() || _exporting != null || !version.readable) return;
    final l = AppL10n.of(context);
    setState(() => _exporting = version.relativePath);
    String? message;
    try {
      await _verifyRoot();
      final removed = await _access.discard(
        _root,
        version,
        stillCurrent: _current,
        verifyRoot: _verifyRoot,
        confirm: () async {
          if (!_current()) return false;
          return await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: Text(l.folderSyncSavedRemove),
                  content: Text(l.folderSyncSavedRemoveConfirm),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(l.actionCancel),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(l.actionRemove),
                    ),
                  ],
                ),
              ) ??
              false;
        },
      );
      if (removed) message = l.folderSyncSavedRemoved;
    } on _SavedRootRefused catch (error) {
      _showRootRefusal(error);
      return;
    } on FolderSavedOperationCancelled {
      // The old operation has no authority in the replacement identity.
    } on FolderSavedVersionChanged catch (error) {
      _recordError(error, FolderSavedDiagnosticAction.discarding);
      message = l.folderSyncSavedChanged;
    } catch (error) {
      _recordError(error, FolderSavedDiagnosticAction.discarding);
      message = error is FolderFsFailure && error.accessDenied
          ? l.folderSyncWriteAccessDenied(version.relativePath)
          : l.folderSyncSavedRemoveFailed;
    } finally {
      if (mounted) setState(() => _exporting = null);
    }
    // Refusal can retain a capture under another protocol name. Refresh after
    // either result; never hide retained bytes behind the old page inventory.
    if (_current()) await _load();
    if (mounted && _current() && message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final current = _current();
    final enabled = current && !_loading && _exporting == null;
    return AlertDialog(
      title: HelpLabel(
        title: l.folderSyncSavedTitle,
        help: l.folderSyncSavedHint,
      ),
      content: SizedBox(
        width: 640,
        height: min(420, MediaQuery.sizeOf(context).height * 0.55),
        child: !current
            ? Text(l.folderSyncSavedSessionChanged)
            : _loading
            ? const Center(child: CircularProgressIndicator())
            : _rootRefusal != null
            ? Text(_rootRefusal!)
            : _failed
            ? Text(
                _accessDenied
                    ? l.folderSyncScanAccessDenied
                    : l.folderSyncSavedLoadFailed,
              )
            : (_page?.entries.isEmpty ?? true)
            ? Text(l.folderSyncSavedEmpty)
            : ListView.builder(
                itemCount: _page!.entries.length,
                itemBuilder: (context, index) {
                  final version = _page!.entries[index];
                  final stamp = version.version;
                  final details = <String>[
                    version.previous
                        ? l.folderSyncSavedPrevious
                        : l.folderSyncSavedIncoming,
                    if (!version.readable) l.folderSyncSavedUnreadable,
                    if (stamp != null) formatBytes(stamp.size),
                    if (stamp != null &&
                        stamp.modifiedAtMs.abs() <= 8640000000000000)
                      formatDateTime(
                        DateTime.fromMillisecondsSinceEpoch(stamp.modifiedAtMs),
                      ),
                  ];
                  return ListTile(
                    leading: Icon(
                      version.previous
                          ? Icons.history
                          : Icons.move_to_inbox_outlined,
                    ),
                    title: Text(
                      version.originalPath ?? l.folderSyncSavedUnknown,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(details.join(' · ')),
                    trailing: _exporting == version.relativePath
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(),
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: l.chatFileSaveAs,
                                icon: const Icon(Icons.save_alt),
                                onPressed: enabled && version.readable
                                    ? () => _export(version)
                                    : null,
                              ),
                              IconButton(
                                tooltip: l.folderSyncSavedRemove,
                                icon: const Icon(Icons.delete_outline),
                                onPressed: enabled && version.readable
                                    ? () => _discard(version)
                                    : null,
                              ),
                            ],
                          ),
                  );
                },
              ),
      ),
      actions: [
        if (enabled &&
            _rootRefusal != null &&
            widget.canReviewRoot?.call() == true)
          TextButton(
            onPressed: () async {
              await widget.reviewRoot?.call(context);
              if (_current()) await _load();
            },
            child: Text(l.folderSyncAclReview),
          ),
        IconButton(
          tooltip: l.folderSyncSavedRefresh,
          icon: const Icon(Icons.refresh),
          onPressed: enabled ? () => _load() : null,
        ),
        if (_page?.nextAfter case final String after)
          TextButton(
            onPressed: enabled ? () => _load(after: after) : null,
            child: Text(l.folderSyncSavedNext),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionDone),
        ),
      ],
    );
  }
}
