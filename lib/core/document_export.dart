import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../domain/file_names.dart';
import '../data/serve_source.dart' show PrivateExportFile;
import '../data/storage/managed_fs_platform.dart';
import '../data/storage/profile_preferences_file.dart'
    show FileReplacementAccess;
import '../l10n/app_localizations.dart';
import 'filesystem_errors.dart';

const documentExportChannel = MethodChannel('xveil/document_export');
const kDocumentExportChunkBytes = 256 * 1024;

/// A user-selected destination, never an app-private plaintext staging file.
/// Each write awaits actual I/O; calls must be sequential. Success is reported
/// only after [finish], including the provider's close/flush, has completed.
abstract interface class ExportDocument {
  Future<void> write(List<int> bytes);
  Future<void> finish();
  Future<void> abort();
}

typedef ExportDocumentPicker = Future<ExportDocument?> Function(String name);

/// Native provider errors contain only stable codes. Managed filesystem
/// evidence is available to local UI and never included in the log text.
class DocumentExportException implements Exception {
  const DocumentExportException(
    this.stage, {
    this.permissionDenied = false,
    this.partialMayRemain = false,
    this.filesystemFailure,
  });

  factory DocumentExportException.filesystem(String stage, Object error) =>
      _failure(stage, error);

  final String stage;
  final bool permissionDenied;
  final bool partialMayRemain;
  final ManagedFsFailure? filesystemFailure;

  DocumentExportException withCleanupFailure(Object cleanup) =>
      DocumentExportException(
        stage,
        permissionDenied: permissionDenied,
        partialMayRemain: true,
        filesystemFailure:
            filesystemFailure ?? _failure('abort', cleanup).filesystemFailure,
      );

  @override
  String toString() => 'Document export failed ($stage)';
}

String documentExportFailureText(AppL10n l, Object error, String fallback) {
  if (error is! DocumentExportException) return fallback;
  final message = error.permissionDenied
      ? l.chatFileSavePermissionDenied
      : switch (error.stage) {
          'access-policy' => l.exportAccessPolicyCannotBePreserved,
          'destination-changed' => l.exportDestinationChanged,
          'destination-type' => l.exportDestinationNotFile,
          'source-integrity' => l.chatFileIntegrityFailed,
          'archive-identity' => l.transferExportIdentityUnavailable,
          _ => fallback,
        };
  return error.partialMayRemain
      ? '$message ${l.exportPartialMayRemain}'
      : message;
}

/// Preserve the original failure and add the provider cleanup outcome.
Future<Object> abortFailedDocument(
  ExportDocument? document,
  Object error, {
  Future<void>? pendingAbort,
}) async {
  try {
    await (pendingAbort ?? document?.abort());
    return error;
  } catch (cleanup) {
    return _failure('abort', error).withCleanupFailure(cleanup);
  }
}

/// Provider messages stay redacted. A known desktop destination is only used
/// as local filesystem evidence.
DocumentExportException _failure(
  String stage,
  Object error, {
  String? destinationPath,
  String? stagingPath,
}) {
  if (error is DocumentExportException) return error;
  final platform = error is PlatformException ? error : null;
  final filesystem = switch (error) {
    ManagedFsFailure()
        when destinationPath != null &&
            stagingPath != null &&
            error.path == stagingPath =>
      ManagedFsFailure(
        error.kind,
        unsafeReason: error.unsafeReason,
        path: destinationPath,
        posixError: error.posixError,
        osError: error.osError,
        aclWarnings: error.aclWarnings,
      ),
    ManagedFsFailure() => error,
    FileSystemException()
        when (destinationPath ?? error.path) != null && error.osError != null =>
      managedFilesystemFailure(
        FileSystemException('', destinationPath ?? error.path, error.osError),
      ),
    _ => null,
  };
  final reportedStage = switch ((platform?.code, filesystem)) {
    ('document_export_destination-changed', _) => 'destination-changed',
    (_, ManagedFsFailure(accessDenied: true)) => stage,
    (_, ManagedFsFailure(kind: ManagedFsFailureKind.changed)) =>
      'destination-changed',
    (_, ManagedFsFailure(:final aclWarnings)) when aclWarnings.isNotEmpty =>
      'access-policy',
    _ => stage,
  };
  return DocumentExportException(
    reportedStage,
    permissionDenied:
        platform?.code == 'document_export_permission' ||
        filesystem?.accessDenied == true ||
        error is FileSystemException && fileSystemAccessDenied(error),
    partialMayRemain: platform?.details == 'partial_may_remain',
    filesystemFailure: filesystem,
  );
}

Future<ExportDocument?> openExportDocument(
  String name, {
  Future<bool> Function(ManagedFsFailure)? reviewAccess,
  bool Function()? stillCurrent,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS) {
    try {
      final result = await documentExportChannel
          .invokeMapMethod<String, dynamic>('open', {
            'name': name,
            'mime': 'application/octet-stream',
          });
      if (result == null) return null;
      final id = result['id'];
      if (id is! String || id.isEmpty) {
        throw const DocumentExportException('open');
      }
      return _NativeExportDocument(id);
    } catch (error) {
      throw _failure('open', error);
    }
  }
  try {
    final path = await FilePicker.saveFile(fileName: name);
    if (path == null) return null;
    try {
      return await _FileExportDocument.open(
        File(path),
        reviewAccess: reviewAccess,
        stillCurrent: stillCurrent,
      );
    } on Object catch (error) {
      if (!Platform.isMacOS || !_failure('open', error).permissionDenied) {
        rethrow;
      }
      // The save panel may grant access to the selected file only. Ask for a
      // directory grant so the export can still be published in one step.
      final directory = await FilePicker.getDirectoryPath(
        initialDirectory: p.dirname(path),
      );
      if (directory == null) return null;
      return await _FileExportDocument.open(
        File(uncontestedPath(directory, p.basename(path))),
        replaceExisting: false,
        reviewAccess: reviewAccess,
        stillCurrent: stillCurrent,
      );
    }
  } catch (error) {
    throw _failure('open', error);
  }
}

enum _DocumentState { open, finishing, finished, failed, aborted }

abstract class _SequentialDocument implements ExportDocument {
  _DocumentState state = _DocumentState.open;
  bool writing = false;
  Future<void>? activeWrite;
  Future<void>? aborting;

  @override
  Future<void> write(List<int> bytes) async {
    if (state != _DocumentState.open || writing) {
      throw const DocumentExportException('write-state');
    }
    writing = true;
    final drained = Completer<void>();
    activeWrite = drained.future;
    try {
      for (var offset = 0; offset < bytes.length;) {
        final end = min(offset + kDocumentExportChunkBytes, bytes.length);
        final part = bytes is Uint8List
            ? Uint8List.sublistView(bytes, offset, end)
            : Uint8List.fromList(bytes.sublist(offset, end));
        await writeChunk(part);
        if (state != _DocumentState.open) {
          throw const DocumentExportException('write-state');
        }
        offset = end;
      }
    } catch (error) {
      if (state == _DocumentState.open) state = _DocumentState.failed;
      throw _failure('write', error);
    } finally {
      writing = false;
      drained.complete();
      activeWrite = null;
    }
  }

  Future<void> writeChunk(Uint8List bytes);

  @override
  Future<void> abort() => aborting ??= abortOnce();

  Future<void> abortOnce();

  void beginFinish() {
    if (state != _DocumentState.open || writing) {
      throw const DocumentExportException('finish-state');
    }
    state = _DocumentState.finishing;
  }
}

class _NativeExportDocument extends _SequentialDocument {
  _NativeExportDocument(this.id);
  final String id;

  @override
  Future<void> writeChunk(Uint8List bytes) => documentExportChannel
      .invokeMethod<void>('write', {'id': id, 'bytes': bytes});

  @override
  Future<void> finish() async {
    beginFinish();
    try {
      await documentExportChannel.invokeMethod<void>('finish', {'id': id});
      if (state != _DocumentState.finishing) {
        throw const DocumentExportException('finish-state');
      }
      state = _DocumentState.finished;
    } catch (error) {
      throw _failure('finish', error);
    }
  }

  @override
  Future<void> abortOnce() async {
    if (state == _DocumentState.finished || state == _DocumentState.aborted) {
      return;
    }
    state = _DocumentState.aborted;
    await activeWrite;
    try {
      await documentExportChannel.invokeMethod<void>('abort', {'id': id});
    } catch (error) {
      throw _failure('abort', error);
    }
  }
}

class _FileExportDocument extends _SequentialDocument {
  _FileExportDocument(
    this.target,
    this.staging,
    this.access,
    this.parentAccess,
    this.originalTarget,
    this.stillCurrent,
  );
  final File target;
  final PrivateExportFile staging;
  final FileReplacementAccess? access;
  final ManagedDirectoryAccess parentAccess;
  final FileStat? originalTarget;
  final bool Function()? stillCurrent;

  static Future<_FileExportDocument?> open(
    File target, {
    bool replaceExisting = true,
    Future<bool> Function(ManagedFsFailure)? reviewAccess,
    bool Function()? stillCurrent,
  }) async {
    final parentAccess = ManagedDirectoryAccess.capture(target.parent.path);
    final parentWarnings = parentAccess.warnings.toList();
    if (parentWarnings.isNotEmpty) {
      final failure = ManagedFsFailure(
        ManagedFsFailureKind.unsafe,
        path: parentWarnings.first.path,
        aclWarnings: parentWarnings,
      );
      if (reviewAccess == null) throw failure;
      if (!await reviewAccess(failure)) return null;
      parentAccess.verify();
    }
    target = File(p.join(parentAccess.canonicalPath, p.basename(target.path)));
    final type = FileSystemEntity.typeSync(target.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const DocumentExportException('destination-type');
    }
    final random = Random.secure();
    final suffix = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final sibling = File(
      '${target.parent.path}${Platform.pathSeparator}.xveil-part-$suffix',
    );
    final FileReplacementAccess? access;
    try {
      access = replaceExisting ? FileReplacementAccess.capture(target) : null;
    } on ManagedFsFailure catch (error) {
      if (error.accessDenied || error.osError != null) rethrow;
      throw DocumentExportException(
        'access-policy',
        filesystemFailure: _destinationAccessFailure(target, error),
      );
    }
    final originalTarget = access?.witness == null ? null : target.statSync();
    if (originalTarget != null &&
        originalTarget.type != FileSystemEntityType.file) {
      throw ManagedFsFailure(ManagedFsFailureKind.changed, path: target.path);
    }
    if (access?.witness case final witness?
        when reviewAccess != null && witness.aclWarning != null) {
      final failure = ManagedFsFailure(
        ManagedFsFailureKind.unsafe,
        path: target.path,
        aclWarnings: [witness.aclWarning!.withPolicy(canContinue: true)],
      );
      if (!await reviewAccess(failure)) return null;
      access!.checkDestination(target);
    }
    parentAccess.verify();
    PrivateExportFile? staging;
    try {
      staging = await PrivateExportFile.open(sibling.path);
      staging.verifyVersion();
      parentAccess.verify();
      return _FileExportDocument(
        target,
        staging,
        access,
        parentAccess,
        originalTarget,
        stillCurrent,
      );
    } catch (error) {
      final failure = error is ManagedFsFailure && error.aclWarnings.isNotEmpty
          ? DocumentExportException(
              'access-policy',
              filesystemFailure: _destinationAccessFailure(target, error),
            )
          : _failure(
              'open',
              error,
              destinationPath: target.parent.path,
              stagingPath: sibling.path,
            );
      throw await abortFailedDocument(
        staging == null
            ? null
            : _FileExportDocument(
                target,
                staging,
                access,
                parentAccess,
                originalTarget,
                stillCurrent,
              ),
        failure,
      );
    }
  }

  static ManagedFsFailure _destinationAccessFailure(
    File target,
    ManagedFsFailure error,
  ) => ManagedFsFailure(
    error.kind,
    unsafeReason: error.unsafeReason,
    path: target.path,
    posixError: error.posixError,
    osError: error.osError,
    aclWarnings: [
      for (final warning in error.aclWarnings)
        ManagedStorageAclWarning(
          path: target.path,
          fingerprint: warning.fingerprint,
          grants: warning.grants,
          inheritedGrants: warning.inheritedGrants,
          inheritedScopes: warning.inheritedScopes,
          directory: false,
          owner: warning.owner,
          extendedAcl: warning.extendedAcl,
          canContinue: false,
          grantsArePotential: warning.grantsArePotential,
        ),
    ],
  );

  @override
  Future<void> writeChunk(Uint8List bytes) async {
    try {
      await staging.write(bytes);
    } catch (error) {
      throw _failure(
        'write',
        error,
        destinationPath: target.path,
        stagingPath: staging.path,
      );
    }
  }

  @override
  Future<void> finish() async {
    beginFinish();
    try {
      await staging.flush();
      await staging.close();
      if (state != _DocumentState.finishing) {
        throw const DocumentExportException('finish-state');
      }
      if (stillCurrent?.call() == false) {
        throw const DocumentExportException('owner');
      }
      final writingFile = File(staging.path);
      parentAccess.verify();
      staging.verifyVersion();
      if (!const ManagedFsPlatform()
          .requirePrivateFile(writingFile.path)
          .sameObject(staging.witness)) {
        throw const DocumentExportException('destination-changed');
      }
      final replacing = access?.witness != null;
      if (replacing) {
        try {
          staging.applyAccessPolicy(() {
            access!.prepareReplacement(
              target,
              writingFile,
              expectedStagingIdentity: staging.witness.identity,
            );
          });
          access!.checkDestination(target);
        } on ManagedFsFailure catch (error) {
          if (error.accessDenied ||
              error.osError != null ||
              error.kind == ManagedFsFailureKind.changed) {
            rethrow;
          }
          throw DocumentExportException(
            'access-policy',
            filesystemFailure: _destinationAccessFailure(target, error),
          );
        }
      }
      staging.verifyVersion();
      if (replacing) {
        final original = originalTarget!;
        final current = target.statSync();
        if (current.type != original.type ||
            current.size != original.size ||
            current.modified != original.modified ||
            current.changed != original.changed) {
          throw ManagedFsFailure(
            ManagedFsFailureKind.changed,
            path: target.path,
          );
        }
        writingFile.renameSync(target.path);
      } else if (!const ManagedFsPlatform().publishFileNoReplace(
        writingFile.path,
        target.path,
      )) {
        throw const DocumentExportException('destination-changed');
      }
      state = _DocumentState.finished;
    } catch (error) {
      throw _failure(
        'finish',
        error,
        destinationPath: target.path,
        stagingPath: staging.path,
      );
    }
  }

  @override
  Future<void> abortOnce() async {
    if (state == _DocumentState.finished || state == _DocumentState.aborted) {
      return;
    }
    state = _DocumentState.aborted;
    await activeWrite;
    try {
      await staging.close();
    } catch (_) {
      // Discard still checks whether this export's output can be removed.
    }
    try {
      staging.discard();
    } catch (error) {
      throw const DocumentExportException('abort').withCleanupFailure(
        _failure(
          'abort',
          error,
          destinationPath: target.parent.path,
          stagingPath: staging.path,
        ),
      );
    }
  }
}
