import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../core/filesystem_errors.dart';
import '../core/continuous_elapsed_clock.dart';
import '../data/folder_publication.dart';
import '../data/folder_scan.dart';
import '../data/storage/folder_sync_store.dart';
import '../domain/folder_sync.dart';
import '../domain/content_manifest.dart';
import '../domain/range_source.dart';

// Re-exported so the ports and their implementers speak one type without every
// adapter reaching into domain/ for it.
export '../domain/range_source.dart' show RangeSource;

part 'folder_sync_audit.dart';
part 'folder_sync_io.dart';
part 'folder_sync_resolutions.dart';

/// What one sync pass needs from the cloud, and nothing more.
///
/// A narrow port rather than CloudService itself: the engine's job is the
/// order of operations and what happens when one fails, and both are far
/// easier to pin against five methods than against a service with a hundred.
/// Both ports carry a [RangeSource] rather than `Uint8List`.
///
/// They used to move whole byte arrays, so a folder pass held every synced
/// file entirely in RAM — twice for a round trip — for no reason: the cloud
/// service underneath already spoke ranges (`importContent(readRange:)`,
/// `readContentRange`) and the adapters were materialising a file only to
/// range over the copy. Syncing a folder of ordinary large files was enough to
/// kill the app; no attacker required.
abstract class FolderSyncCloud {
  /// Every file under the pair's cloud folder, keyed by path RELATIVE to it.
  Future<List<RemoteFile>> list(String? folderId);

  /// Create or replace the cloud copy of [path], returning the row the cloud
  /// now holds.
  ///
  /// It returns the ROW, not just an id, because the engine has to record the
  /// resulting CONTENT id: writing anything else into the base makes every
  /// later pass believe the cloud changed under it, which turns a quiet folder
  /// into an endless argument between the two sides.
  ///
  /// [existingItemId] is the item this path already maps to. Replacing its
  /// content in place matters: minting a fresh item on every edit would break
  /// the replica claims, the version history and any share link pointing at
  /// it.
  Future<RemoteFile> upload({
    required String path,
    required String? folderId,
    required String? existingItemId,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readRange,
    void Function()? checkCurrent,
    void Function()? beforePublish,
  });

  /// Open the cloud copy for reading in ranges, or null when the content is
  /// not here yet. The caller disposes it.
  Future<RangeSource?> openDownload(String itemId);

  Future<void> delete(String itemId, {void Function()? beforeMutation});

  /// Move/rename an existing item to [path] within the pair's folder.
  Future<void> rename(
    String itemId,
    String path, {
    void Function()? beforeMutation,
  });
}

/// Optional capability to repair an incomplete immutable blob from a mirror.
abstract interface class FolderSyncRepairCloud {
  Future<bool> needsRepair(RemoteFile expected);
  Future<RemoteFile?> repair({
    required RemoteFile expected,
    required Future<Uint8List> Function(int offset, int length) readRange,
    void Function()? beforePublish,
    void Function()? onProgress,
  });
}

/// Optional local-only access to the immutable bytes' retained manifest.
/// This is a version comparison, never a cloud mutation or a grant.
abstract interface class FolderSyncContentProofCloud {
  Future<ContentManifest?> retainedManifest(SyncedFile base);
}

/// What one sync pass needs from the local folder.
abstract class FolderSyncDisk {
  Future<FolderScan> scan(String root);

  /// Open a local file for reading in ranges, or null if it vanished. The
  /// caller disposes it.
  Future<RangeSource?> openRead(String root, String path);

  /// Write a local file by pulling [source] in ranges. Publication must be
  /// recoverable: never expose a partial file, preserve the displaced version,
  /// and recover unfinished namespace changes before accepting another scan.
  /// Write [source] to [path] under [root]. True ONLY when the bytes were
  /// published under the real name.
  ///
  /// It used to return `void`, and the caller inferred success from a size
  /// check against the file on disk — which the OLD file passes whenever the
  /// new version happens to be the same length. The download then silently did
  /// nothing while base recorded the new content id, so the next pass saw
  /// nothing to do and the two copies stayed apart for good (report24
  /// XV24-02). The writer knows whether it renamed; now it says so.
  Future<bool> writeFrom(String root, String path, RangeSource source);

  /// Download against the version captured by the scan, including absence.
  /// Returns the incoming version's stamp from BEFORE publication, never a
  /// later stat of a file the user could already have edited. Null refuses
  /// publication; [FolderSyncLocalChanged] preserves a detected local edit.
  Future<LocalFile?> writeChecked(
    String root,
    String path,
    RangeSource source, {
    required LocalFile? expected,
  });

  Future<void> remove(
    String root,
    String path, {
    void Function()? beforeMutation,
  });

  /// Current size and mtime. Upload captures this BEFORE opening its source:
  /// a stamp taken after a network await could certify an unuploaded edit.
  Future<LocalFile?> stat(String root, String path);
}

abstract interface class FolderSyncRootBoundDisk {
  FolderSyncDisk bindRoot(FutureOr<void> Function() verifyRoot);
}

/// The outcome of one pass, for the UI and the logs.
class FolderSyncReport {
  const FolderSyncReport({
    required this.applied,
    required this.failed,
    required this.conflicts,
    this.ambiguous = const {},
    this.refusedReason,
    this.moreLocalVersionChecks = false,
  });

  /// A bounded local verification slice made progress and has more work.
  /// Automatic scheduling can continue it without a busy loop on failures.
  final bool moreLocalVersionChecks;

  final List<SyncAction> applied;

  /// Actions that threw. Their paths are deliberately NOT written into the
  /// base: a failed upload recorded as synced would look, next pass, like the
  /// cloud had deleted it.
  final List<(SyncAction, Object)> failed;

  /// Paths now waiting for the user to choose a side.
  final Set<String> conflicts;

  /// Paths more than one cloud item claims. Skipped, and named here so the
  /// folder does not simply appear to ignore them.
  final Set<String> ambiguous;

  final String? refusedReason;

  bool get isRefused => refusedReason != null;
}

/// Runs one reconciliation pass for one pair.
class FolderSyncEngine {
  /// Positional because Dart forbids a private NAMED parameter, and these
  /// fields are internal: (cloud, disk, store, clock).
  FolderSyncEngine(
    this._cloud,
    this._disk,
    this._store,
    this._now, {
    this.fileIdleTimeout = const Duration(seconds: 15),
    this.scanTimeout = const Duration(minutes: 2),
    Duration Function()? elapsedClock,
    int auditCacheBytes = 8 * 1024 * 1024,
  }) : assert(auditCacheBytes > 0),
       _auditCacheBytes = auditCacheBytes,
       _elapsed = elapsedClock ?? startContinuousElapsedClock();

  final FolderSyncCloud _cloud;
  final FolderSyncDisk _disk;
  final FolderSyncStore _store;
  final int Function() _now;
  final Duration fileIdleTimeout;
  final Duration scanTimeout;
  final Duration Function() _elapsed;
  final _scanningRoots = <String>{};
  // Process-local evidence only. A reopened engine has no assumed continuity:
  // it rechecks retained content before trusting old calendar metadata.
  final _auditAnchors = <String, _FolderClockSample>{};
  // Retain exact retry order compactly, not every path string and hash-set
  // allocation for every configured folder. Only an active pass expands it.
  final _auditDeferred = <String, Uint16List>{};
  final int _auditCacheBytes;
  int _auditDeferredBytes = 0;

  Future<FolderSyncReport> runOnce(
    FolderSyncPair pair, {
    FutureOr<void> Function()? verifyRoot,
  }) async {
    final disk = switch (_disk) {
      FolderSyncRootBoundDisk bound when verifyRoot != null => bound.bindRoot(
        verifyRoot,
      ),
      _ => _disk,
    };
    final state = await _store.state(pair.id);
    final clockSample = _clockSample(pair);
    final FolderScan scan;
    try {
      await Future<void>.sync(() async => await verifyRoot?.call()).timeout(
        fileIdleTimeout,
        onTimeout: () => throw const FolderFsFailure(FolderFsFailureKind.busy),
      );
      scan = await _scan(disk, pair.localPath);
    } on FolderFsFailure catch (error) {
      final refusal = switch (error) {
        FolderFsFailure(accessDenied: true) =>
          FolderSyncScanRefusal.accessDenied,
        FolderFsFailure(kind: FolderFsFailureKind.busy) =>
          FolderSyncScanRefusal.busy,
        FolderFsFailure(kind: FolderFsFailureKind.rootChanged) =>
          FolderSyncScanRefusal.rootChanged,
        _ => FolderSyncScanRefusal.unavailable,
      };
      final finished = await _finishPass(
        pair.id,
        state,
        FolderSyncState(
          base: state.base,
          pendingConflicts: state.pendingConflicts,
          resolutions: state.resolutions,
          lastPassAtMs: state.lastPassAtMs,
          lastRefusal: refusal.name,
        ),
        consumeAnswers: false,
      );
      return FolderSyncReport(
        applied: const [],
        failed: const [],
        conflicts: finished.pendingConflicts,
        refusedReason: refusal.name,
      );
    }

    // A scan that could not see everything must never let the differ conclude
    // that the unseen files were deleted. Both of these look identical to a
    // real deletion from the differ's side, so the decision is taken here,
    // where the difference is still known.
    // A root that is not there at all is refused outright rather than merely
    // held back from deleting: below the brake's floor a three-file folder on
    // an unmounted drive would otherwise be mirrored away entirely.
    if (scan.rootMissing && state.base.isNotEmpty) {
      const reason = 'the folder is not there — refusing to treat it as empty';
      final finished = await _finishPass(
        pair.id,
        state,
        FolderSyncState(
          base: state.base,
          pendingConflicts: state.pendingConflicts,
          resolutions: state.resolutions,
          lastPassAtMs: _now(),
          lastRefusal: reason,
        ),
        consumeAnswers: false,
      );
      return FolderSyncReport(
        applied: const [],
        failed: const [],
        conflicts: finished.pendingConflicts,
        refusedReason: reason,
      );
    }
    final trustworthy = !scan.truncated && scan.unreadable.isEmpty;
    final List<RemoteFile> remote;
    try {
      remote = await _cloud.list(pair.cloudFolderId).timeout(fileIdleTimeout);
    } on TimeoutException {
      const reason = 'cloud listing did not respond';
      final finished = await _finishPass(
        pair.id,
        state,
        FolderSyncState(
          base: state.base,
          pendingConflicts: state.pendingConflicts,
          resolutions: state.resolutions,
          lastPassAtMs: state.lastPassAtMs,
          lastRefusal: reason,
        ),
        consumeAnswers: false,
      );
      return FolderSyncReport(
        applied: const [],
        failed: const [],
        conflicts: finished.pendingConflicts,
        refusedReason: reason,
      );
    }

    final audit = await _auditLocalVersions(
      disk,
      pair,
      state,
      scan.files,
      remote,
      clockSample,
    );

    // An explicit answer must not depend on a synthetic old calendar date.
    // Keep the original base until the chosen operation actually succeeds.
    final hereForAnswer = {for (final file in scan.files) file.path};
    final thereForAnswer = {for (final file in remote) file.path};
    final baseForAnswer = {for (final file in state.base) file.path};
    final answerPaths = {
      for (final path in state.resolutions.keys)
        if (hereForAnswer.contains(path) &&
            thereForAnswer.contains(path) &&
            baseForAnswer.contains(path))
          path,
    };
    final plan = planFolderSync(
      base: state.base,
      local: scan.files,
      remote: remote,
      // Removing a local file currently uses a path. A shared writer could
      // exchange an intermediate directory during that operation.
      deletePropagates:
          pair.deletePropagates &&
          pair.rootApproval?.writeAccess != true &&
          trustworthy,
      pendingConflicts: {...state.pendingConflicts, ...audit.deferred},
      verifiedLocalMatchesBase: audit.verified,
      answers: state.resolutions,
    );

    if (plan.isRefused) {
      final finished = await _finishPass(
        pair.id,
        state,
        FolderSyncState(
          base: state.base,
          pendingConflicts: state.pendingConflicts,
          // Carry the answers over, exactly as the rootMissing branch above
          // does. `resolveConflict` has already moved the path OUT of
          // pendingConflicts and INTO resolutions, so dropping this field left
          // the path in neither: the user's answer was erased and the next
          // pass asked again — the nagging this design explicitly rejects.
          resolutions: state.resolutions,
          lastPassAtMs: _now(),
          lastRefusal: plan.refusedReason,
        ),
        consumeAnswers: false,
      );
      return FolderSyncReport(
        applied: const [],
        failed: const [],
        conflicts: finished.pendingConflicts,
        ambiguous: plan.ambiguous,
        refusedReason: plan.refusedReason,
      );
    }

    final base = {for (final file in state.base) file.path: file};
    final localByPath = {for (final file in scan.files) file.path: file};
    final remoteByPath = {for (final file in remote) file.path: file};
    // A verified unchanged file can carry a new local modification date. Do
    // not make the next ordinary scan upload identical bytes merely because
    // its old base date survived a correction.
    for (final entry in audit.verified.entries) {
      if (!entry.value) continue;
      final previous = base[entry.key];
      final here = localByPath[entry.key];
      if (previous == null ||
          here == null ||
          remoteByPath[entry.key]?.contentId != previous.contentId) {
        continue;
      }
      base[entry.key] = SyncedFile(
        path: entry.key,
        contentId: previous.contentId,
        size: here.size,
        localModifiedAtMs: here.modifiedAtMs,
      );
    }
    final applied = <SyncAction>[];
    final failed = <(SyncAction, Object)>[];
    final conflicts = {...state.pendingConflicts};
    final unreadable =
        scan.accessDenied.firstOrNull ?? scan.unreadable.firstOrNull;
    FolderSyncFileIssue? readIssue = unreadable == null
        ? null
        : (
            path: unreadable.isEmpty ? pair.localPath : unreadable,
            reason: scan.accessDenied.isEmpty
                ? FolderSyncAccessRefusal.cannotVerify
                : FolderSyncAccessRefusal.accessDenied,
          );

    readIssue ??= audit.issue;
    FolderSyncFileIssue? writeIssue;
    String? rootRefusal;
    final repairCloud = _cloud is FolderSyncRepairCloud
        ? _cloud as FolderSyncRepairCloud
        : null;
    final plannedPaths = {
      for (final action in plan.actions) ...[action.path, action.fromPath],
    };
    final actions = [...plan.actions];
    if (trustworthy && repairCloud != null) {
      for (final previous in state.base) {
        final path = previous.path;
        final here = localByPath[path];
        final there = remoteByPath[path];
        if (plannedPaths.contains(path) ||
            plan.ambiguous.contains(path) ||
            state.pendingConflicts.contains(path) ||
            state.resolutions.containsKey(path) ||
            audit.deferred.contains(path) ||
            audit.verified[path] == false ||
            here == null ||
            there == null ||
            here.size != previous.size ||
            here.modifiedAtMs != previous.localModifiedAtMs ||
            there.contentId != previous.contentId ||
            there.size != previous.size) {
          continue;
        }
        actions.add(
          SyncAction(SyncActionKind.repair, path, itemId: there.itemId),
        );
      }
    }
    for (final action in actions) {
      try {
        if (action.kind == SyncActionKind.repair &&
            !await repairCloud!
                .needsRepair(remoteByPath[action.path]!)
                .timeout(fileIdleTimeout)) {
          continue;
        }
        await Future<void>.sync(() async => await verifyRoot?.call()).timeout(
          fileIdleTimeout,
          onTimeout: () =>
              throw const FolderFsFailure(FolderFsFailureKind.busy),
        );
        switch (action.kind) {
          case SyncActionKind.conflict:
            // Recorded, never resolved here. The user picks a side; until then
            // the differ leaves this path alone.
            conflicts.add(action.path);
          case SyncActionKind.repair:
            final expected = remoteByPath[action.path]!;
            final version = await disk
                .stat(pair.localPath, action.path)
                .timeout(fileIdleTimeout);
            if (!sameFolderSyncVersion(localByPath[action.path], version)) {
              continue;
            }
            final source = await _openSource(
              disk.openRead(pair.localPath, action.path),
            );
            if (source == null) continue;
            if (source.size != expected.size) {
              _closeSource(source);
              continue;
            }
            final restored = await _upload(
              pair,
              action,
              source,
              expected.itemId,
              repair: expected,
            );
            if (restored != null) applied.add(action);
          case SyncActionKind.upload:
            final version = await disk
                .stat(pair.localPath, action.path)
                .timeout(fileIdleTimeout);
            if (version == null) continue;
            final source = await _openSource(
              disk.openRead(pair.localPath, action.path),
            );
            if (source == null) continue;
            final stored = await _upload(
              pair,
              action,
              source,
              action.itemId ?? remoteByPath[action.path]?.itemId,
            );
            if (stored == null) continue;
            // Never certify a later local edit with the content id of bytes
            // read earlier. If the file changed during upload (or between
            // this pre-read stamp and open), it stays dirty for the next pass.
            base[action.path] = SyncedFile(
              path: action.path,
              contentId: stored.contentId,
              size: version.size,
              localModifiedAtMs: version.modifiedAtMs,
            );
            applied.add(action);
          case SyncActionKind.download:
            final id = action.itemId;
            if (id == null) continue;
            final source = await _openSource(_cloud.openDownload(id));
            if (source == null) continue; // content not here yet; try next pass
            LocalFile? published;
            try {
              published = await disk.writeChecked(
                pair.localPath,
                action.path,
                RangeSource(
                  size: source.size,
                  read: (offset, length) =>
                      source.read(offset, length).timeout(fileIdleTimeout),
                ),
                expected: localByPath[action.path],
              );
            } finally {
              _closeSource(source);
            }
            // The writer's own verdict comes first: a refusal or a dead remote
            // copy leaves the old file in place, and an old file of the same
            // size satisfies every check that only looks at the size.
            if (published == null) {
              writeIssue ??= (
                path: action.path,
                reason: FolderSyncAccessRefusal.cannotVerify,
              );
              continue;
            }
            // CONFIRMED, not assumed (audit XV-12). `writeFrom` returns
            // silently when it refuses a path or the remote copy stops being
            // readable — both deliberate, both indistinguishable from success
            // here. The state was then recorded with `source.size` and
            // `_now()`, so the mirror believed it held a file that was never
            // written: the next pass saw nothing to do, and the file never
            // arrived. Absent or short means not applied — leave base alone and
            // let the next pass retry.
            if (published.path != action.path ||
                published.size != source.size) {
              continue;
            }
            base[action.path] = SyncedFile(
              path: action.path,
              contentId: remoteByPath[action.path]?.contentId ?? '',
              size: published.size,
              localModifiedAtMs: published.modifiedAtMs,
            );
            applied.add(action);
          case SyncActionKind.deleteLocal:
            await _mutation(
              (admit) => disk.remove(
                pair.localPath,
                action.path,
                beforeMutation: admit,
              ),
            );
            base.remove(action.path);
            applied.add(action);
          case SyncActionKind.deleteRemote:
            final id = action.itemId ?? remoteByPath[action.path]?.itemId;
            if (id != null) {
              await _mutation(
                (admit) => _cloud.delete(id, beforeMutation: admit),
              );
            }
            base.remove(action.path);
            applied.add(action);
          case SyncActionKind.renameRemote:
            final id = action.itemId;
            if (id == null) continue;
            await _mutation(
              (admit) => _cloud.rename(id, action.path, beforeMutation: admit),
            );
            final from = action.fromPath;
            final was = from == null ? null : base.remove(from);
            final stat = localByPath[action.path];
            base[action.path] = SyncedFile(
              path: action.path,
              contentId: was?.contentId ?? '',
              size: stat?.size ?? was?.size ?? 0,
              localModifiedAtMs:
                  stat?.modifiedAtMs ??
                  localByPath[action.path]?.modifiedAtMs ??
                  _now(),
            );
            applied.add(action);
        }
      } on FolderSyncLocalChanged {
        conflicts.add(action.path);
      } on FolderSyncReadFailure catch (error) {
        if (readIssue == null ||
            error.reason == FolderSyncAccessRefusal.accessDenied &&
                readIssue.reason != FolderSyncAccessRefusal.accessDenied) {
          readIssue = (path: action.path, reason: error.reason);
        }
        failed.add((action, error));
      } catch (error) {
        // One file's failure is not the pass's failure. Its base row is left
        // exactly as it was, so nothing later reads the failure as a deletion.
        failed.add((action, error));
        if (error is FolderFsFailure &&
            error.kind == FolderFsFailureKind.rootChanged) {
          rootRefusal = FolderSyncScanRefusal.rootChanged.name;
          break;
        }
        if (action.kind == SyncActionKind.download ||
            action.kind == SyncActionKind.deleteLocal) {
          final denied =
              error is FolderFsFailure && error.accessDenied ||
              error is FileSystemException && fileSystemAccessDenied(error);
          if (writeIssue == null ||
              denied &&
                  writeIssue.reason != FolderSyncAccessRefusal.accessDenied) {
            writeIssue = (
              path: action.path,
              reason: denied
                  ? FolderSyncAccessRefusal.accessDenied
                  : FolderSyncAccessRefusal.cannotVerify,
            );
          }
        }
      }
    }

    final appliedPaths = {for (final action in applied) action.path};
    final finished = await _finishPass(
      pair.id,
      state,
      FolderSyncState(
        base: base.values.toList(),
        pendingConflicts: conflicts,
        // Answers are consumed by the pass that acted on them; keeping one
        // would re-apply it against a base that has since moved on.
        lastPassAtMs: _now(),
        readIssue: readIssue,
        writeIssue: writeIssue,
        lastRefusal: rootRefusal,
      ),
      consumeAnswers: rootRefusal == null,
      keepAnswers: answerPaths.difference(appliedPaths),
    );
    if (trustworthy && rootRefusal == null) {
      _recordAudit(pair.id, clockSample, (
        verified: audit.verified,
        deferred: {
          ...audit.deferred,
          for (final entry in audit.verified.entries)
            if (!entry.value &&
                !appliedPaths.contains(entry.key) &&
                !conflicts.contains(entry.key))
              entry.key,
        },
        issue: audit.issue,
        fullAudit: audit.fullAudit,
        moreChecks: audit.moreChecks,
      ));
    }
    return FolderSyncReport(
      applied: applied,
      refusedReason: rootRefusal,
      moreLocalVersionChecks:
          trustworthy && rootRefusal == null && audit.moreChecks,
      failed: failed,
      conflicts: finished.pendingConflicts,
      ambiguous: plan.ambiguous,
    );
  }

  /// Record which side the user chose. Acting on it waits for the next pass,
  /// which is the only place both sides are known as they are now.
  Future<void> resolveConflict(
    String pairId,
    String path, {
    required bool keepLocal,
  }) => _recordResolution(pairId, path, keepLocal);
}
