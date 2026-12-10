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

typedef _FolderClockSample = ({
  int wallMs,
  int elapsedMs,
  String localPath,
  String? rootIdentity,
  String? cloudFolderId,
});
typedef _FolderAuditResult = ({
  Map<String, bool> verified,
  Set<String> deferred,
  FolderSyncFileIssue? issue,
  bool fullAudit,
  bool moreChecks,
});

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
  static const _clockDiscontinuityMs = 2000;
  static const _auditIntervalMs = 24 * 60 * 60 * 1000;
  static const _auditFilesPerPass = 512;
  static const _auditBytesPerPass = 512 * 1024 * 1024;

  Set<String> _pendingAuditPaths(String pairId) {
    final packed = _auditDeferred[pairId];
    if (packed == null) return const {};
    try {
      final paths = <String>{};
      var cursor = 0;
      while (cursor < packed.length) {
        if (packed.length - cursor < 2) throw const FormatException();
        final length = packed[cursor++] * 65536 + packed[cursor++];
        if (length > packed.length - cursor) throw const FormatException();
        paths.add(String.fromCharCodes(packed, cursor, cursor + length));
        cursor += length;
      }
      return paths;
    } catch (_) {
      // A lost process-local hint is never proof of unchanged content.
      _forgetAudit(pairId);
      return const {};
    }
  }

  void _forgetAudit(String pairId) {
    _auditAnchors.remove(pairId);
    final old = _auditDeferred.remove(pairId);
    if (old != null) _auditDeferredBytes -= old.lengthInBytes;
  }

  _FolderClockSample _clockSample(FolderSyncPair pair) => (
    wallMs: _now(),
    elapsedMs: _elapsed().inMilliseconds,
    localPath: pair.localPath,
    rootIdentity: pair.rootIdentity,
    cloudFolderId: pair.cloudFolderId,
  );

  bool _needsClockAudit(String pairId, _FolderClockSample now) {
    final previous = _auditAnchors[pairId];
    if (previous == null ||
        previous.localPath != now.localPath ||
        previous.rootIdentity != now.rootIdentity ||
        previous.cloudFolderId != now.cloudFolderId) {
      return true;
    }
    final elapsed = now.elapsedMs - previous.elapsedMs;
    final wall = now.wallMs - previous.wallMs;
    return elapsed < 0 ||
        elapsed >= _auditIntervalMs ||
        (wall - elapsed).abs() > _clockDiscontinuityMs;
  }

  Future<bool?> _matchesRetainedContent(
    FolderSyncContentProofCloud cloud,
    FolderSyncDisk disk,
    FolderSyncPair pair,
    LocalFile scan,
    SyncedFile base,
  ) async {
    final manifest = await cloud.retainedManifest(base).timeout(fileIdleTimeout);
    if (manifest == null ||
        manifest.contentId != base.contentId ||
        manifest.size != base.size ||
        !manifest.isSelfConsistent) {
      return null;
    }
    final before = await disk
        .stat(pair.localPath, scan.path)
        .timeout(fileIdleTimeout);
    if (!sameFolderSyncVersion(scan, before)) return null;
    final source = await _openSource(disk.openRead(pair.localPath, scan.path));
    if (source == null) return null;
    try {
      if (source.size != scan.size) return null;
      var matches = true;
      for (var i = 0; i < manifest.pieceCount; i++) {
        final length = manifest.pieceLength(i);
        final bytes = await source
            .read(i * manifest.pieceSize, length)
            .timeout(fileIdleTimeout);
        if (bytes == null || bytes.length != length) return null;
        if (!manifest.verifyPiece(i, bytes)) {
          matches = false;
          break;
        }
      }
      final after = await disk
          .stat(pair.localPath, scan.path)
          .timeout(fileIdleTimeout);
      return sameFolderSyncVersion(scan, after) ? matches : null;
    } finally {
      _closeSource(source);
    }
  }

  Future<_FolderAuditResult> _auditLocalVersions(
    FolderSyncDisk disk,
    FolderSyncPair pair,
    FolderSyncState state,
    List<LocalFile> local,
    List<RemoteFile> remote,
    _FolderClockSample sample,
  ) async {
    final cloud = _cloud;
    if (cloud is! FolderSyncContentProofCloud) {
      return (
        verified: <String, bool>{},
        deferred: <String>{},
        issue: null,
        fullAudit: false,
        moreChecks: false,
      );
    }
    final proofCloud = cloud as FolderSyncContentProofCloud;
    final retry = _pendingAuditPaths(pair.id);
    final fullAudit = _needsClockAudit(pair.id, sample);
    final localByPath = {for (final f in local) f.path: f};
    final remoteByPath = <String, RemoteFile>{};
    final ambiguous = <String>{};
    for (final file in remote) {
      if (remoteByPath.containsKey(file.path)) ambiguous.add(file.path);
      remoteByPath[file.path] = file;
    }
    final verified = <String, bool>{};
    final failedProof = <String>{};
    final budgetDeferred = <String>{};
    FolderSyncFileIssue? issue;
    var checkedFiles = 0;
    var checkedBytes = 0;
    // Remote changes are latency-sensitive. Within each priority keep the
    // previous deferred order so a failed read cannot starve later entries.
    final retryOrder = {for (final (index, path) in retry.indexed) path: index};
    // A quiet scan usually has no candidates at all. Do not copy and sort
    // the entire base just to discard it again.
    final candidates = <SyncedFile>[];
    for (final base in state.base) {
      final path = base.path;
      final here = localByPath[path];
      if (here == null ||
          here.size != base.size ||
          state.pendingConflicts.contains(path) ||
          state.resolutions.containsKey(path) ||
          ambiguous.contains(path) ||
          folderMirrorSkipsPath(path)) {
        continue;
      }
      final remoteChanged = remoteByPath[path]?.contentId != base.contentId;
      if (fullAudit || retry.contains(path) || remoteChanged) {
        candidates.add(base);
      }
    }
    candidates.sort((a, b) {
      int priority(SyncedFile f) =>
          remoteByPath[f.path]?.contentId == f.contentId ? 1 : 0;
      final byPriority = priority(a).compareTo(priority(b));
      if (byPriority != 0) return byPriority;
      final byQueue = (retryOrder[a.path] ?? retry.length).compareTo(
        retryOrder[b.path] ?? retry.length,
      );
      return byQueue != 0 ? byQueue : a.path.compareTo(b.path);
    });
    for (final base in candidates) {
      final path = base.path;
      final here = localByPath[path]!;
      // Bound extra disk and manifest work per pass. One larger file can
      // always progress, with bounded range reads and the existing idle limit.
      if (checkedFiles > 0 &&
          (checkedFiles >= _auditFilesPerPass ||
              checkedBytes + base.size > _auditBytesPerPass)) {
        budgetDeferred.add(path);
        continue;
      }
      checkedFiles++;
      checkedBytes += base.size;
      try {
        final matches = await _matchesRetainedContent(
          proofCloud,
          disk,
          pair,
          here,
          base,
        );
        if (matches != null) {
          verified[path] = matches;
          continue;
        }
      } on FolderSyncReadFailure catch (error) {
        issue ??= (path: path, reason: error.reason);
      } catch (_) {
        // A missing or failed proof is not evidence of unchanged content.
      }
      failedProof.add(path);
      issue ??= (path: path, reason: FolderSyncAccessRefusal.cannotVerify);
    }
    return (
      verified: verified,
      deferred: {...budgetDeferred, ...failedProof},
      issue: issue,
      fullAudit: fullAudit,
      moreChecks: budgetDeferred.isNotEmpty && verified.isNotEmpty,
    );
  }

  void _recordAudit(
    String pairId,
    _FolderClockSample sample,
    _FolderAuditResult audit,
  ) {
    if (_cloud is! FolderSyncContentProofCloud) return;
    final previous = _auditAnchors.remove(pairId);
    if (!audit.fullAudit && previous == null) {
      // Another pair may have evicted this anchor while an incremental
      // verification was awaiting I/O. That pass cannot recreate a complete
      // audit anchor from a partial check.
      _forgetAudit(pairId);
      return;
    }
    _auditAnchors[pairId] = audit.fullAudit ? sample : previous!;
    final old = _auditDeferred.remove(pairId);
    if (old != null) _auditDeferredBytes -= old.lengthInBytes;
    if (audit.deferred.isNotEmpty) {
      // Exact ordered UTF-16 paths in one allocation. No per-path retained
      // strings or hash buckets, no large JSON/compression scratch buffers.
      try {
        var units = 0;
        for (final path in audit.deferred) {
          units += 2 + path.length;
        }
        final packed = Uint16List(units);
        var cursor = 0;
        for (final path in audit.deferred) {
          packed[cursor++] = path.length ~/ 65536;
          packed[cursor++] = path.length % 65536;
          for (var i = 0; i < path.length; i++) {
            packed[cursor++] = path.codeUnitAt(i);
          }
        }
        _auditDeferred[pairId] = packed;
        _auditDeferredBytes += packed.lengthInBytes;
      } catch (_) {
        // Failure to retain a retry hint must not fail a completed pass or
        // turn missing evidence into an unchanged-file verdict.
        _forgetAudit(pairId);
        return;
      }
    }
    // Forget the oldest inactive anchor together with its retry hint. Its
    // next pass will start a cautious full audit. Keep the current pair even
    // if its single packed queue exceeds the cache budget, to let it finish.
    while (_auditAnchors.length > 256 ||
        (_auditDeferredBytes > _auditCacheBytes && _auditAnchors.length > 1)) {
      _forgetAudit(_auditAnchors.keys.first);
    }
  }

  Future<FolderScan> _scan(FolderSyncDisk disk, String root) async {
    if (!_scanningRoots.add(root)) {
      throw const FolderFsFailure(FolderFsFailureKind.busy);
    }
    // The native operation owns its folder admission until it actually exits.
    // A timed-out pass must not start another worker on the same stuck root.
    return Future<FolderScan>.sync(() => disk.scan(root))
        .whenComplete(() {
          _scanningRoots.remove(root);
        })
        .timeout(
          scanTimeout,
          onTimeout: () =>
              throw const FolderFsFailure(FolderFsFailureKind.busy),
        );
  }

  /// Bound preparation, retaining ownership once an irreversible write starts.
  Future<void> _mutation(Future<void> Function(void Function()) operation) {
    final result = Completer<void>();
    final timeout = TimeoutException(
      'Sync mutation preparation timed out',
      fileIdleTimeout,
    );
    final timer = Timer(fileIdleTimeout, () => result.completeError(timeout));
    void admit() {
      if (result.isCompleted) throw timeout;
      timer.cancel();
    }

    unawaited(
      Future<void>.sync(() => operation(admit))
          .then<void>(
            (_) {
              if (!result.isCompleted) result.complete();
            },
            onError: (Object error, StackTrace stack) {
              if (!result.isCompleted) result.completeError(error, stack);
            },
          )
          .whenComplete(timer.cancel),
    );
    return result.future;
  }

  void _closeSource(RangeSource source) {
    unawaited(Future<void>.sync(source.dispose).catchError((Object _) {}));
  }

  Future<RangeSource?> _openSource(Future<RangeSource?> opening) {
    var expired = false;
    return opening
        .then((source) {
          if (expired && source != null) _closeSource(source);
          return expired ? null : source;
        })
        .timeout(
          fileIdleTimeout,
          onTimeout: () {
            expired = true;
            throw TimeoutException(
              'Sync file could not be opened',
              fileIdleTimeout,
            );
          },
        );
  }

  Future<RemoteFile?> _upload(
    FolderSyncPair pair,
    SyncAction action,
    RangeSource source,
    String? existingItemId, {
    RemoteFile? repair,
  }) {
    final result = Completer<RemoteFile?>();
    final stalled = TimeoutException(
      'No progress preparing ${action.path}',
      fileIdleTimeout,
    );
    Timer? idle;
    void armDeadline() {
      idle?.cancel();
      idle = Timer(fileIdleTimeout, () => result.completeError(stalled));
    }

    void checkCurrent() {
      if (result.isCompleted) throw stalled;
    }

    void beforePublish() {
      checkCurrent();
      // An admitted publication must return its actual result.
      idle?.cancel();
    }

    Future<Uint8List> readRange(int offset, int length) async {
      checkCurrent();
      final chunk = await source.read(offset, length);
      checkCurrent();
      if (chunk == null) {
        throw StateError('local file became unreadable mid-upload');
      }
      armDeadline();
      return chunk;
    }

    armDeadline();
    unawaited(
      Future<RemoteFile?>.sync(
            () => repair != null
                ? (_cloud as FolderSyncRepairCloud).repair(
                    expected: repair,
                    readRange: readRange,
                    beforePublish: beforePublish,
                    onProgress: () {
                      checkCurrent();
                      armDeadline();
                    },
                  )
                : _cloud.upload(
                    path: action.path,
                    folderId: pair.cloudFolderId,
                    existingItemId: existingItemId,
                    size: source.size,
                    checkCurrent: checkCurrent,
                    beforePublish: beforePublish,
                    readRange: readRange,
                  ),
          )
          .then<void>(
            (row) {
              if (!result.isCompleted) result.complete(row);
            },
            onError: (Object error, StackTrace stack) {
              if (!result.isCompleted) result.completeError(error, stack);
            },
          )
          .whenComplete(() {
            idle?.cancel();
            _closeSource(source);
          }),
    );
    return result.future;
  }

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
      if (previous == null || here == null ||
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

  Future<FolderSyncState> _finishPass(
    String pairId,
    FolderSyncState initial,
    FolderSyncState result, {
    bool consumeAnswers = true,
    Set<String> keepAnswers = const {},
  }) => _store.updateState(pairId, (current) {
    final kept = <String, bool>{
      for (final answer in current.resolutions.entries)
        if (!consumeAnswers ||
            keepAnswers.contains(answer.key) ||
            initial.resolutions[answer.key] != answer.value ||
            (initial.resolutionRevisions[answer.key] ?? 0) !=
                (current.resolutionRevisions[answer.key] ?? 0))
          answer.key: answer.value,
    };
    return FolderSyncState(
      base: result.base,
      pendingConflicts: {...result.pendingConflicts}..removeAll(kept.keys),
      resolutions: kept,
      resolutionSerial: current.resolutionSerial,
      resolutionRevisions: {
        for (final key in kept.keys) key: ?current.resolutionRevisions[key],
      },
      lastPassAtMs: result.lastPassAtMs,
      lastRefusal: result.lastRefusal,
      readIssue: result.readIssue,
      writeIssue: result.writeIssue,
    );
  });

  /// Record which side the user chose. Acting on it waits for the next pass,
  /// which is the only place both sides are known as they are now.
  Future<void> resolveConflict(
    String pairId,
    String path, {
    required bool keepLocal,
  }) async {
    await _store.updateState(pairId, (state) {
      if (!state.pendingConflicts.contains(path)) return state;
      final version = state.resolutionSerial + 1;
      return FolderSyncState(
        base: state.base,
        pendingConflicts: {...state.pendingConflicts}..remove(path),
        resolutions: {...state.resolutions, path: keepLocal},
        resolutionSerial: version,
        resolutionRevisions: {...state.resolutionRevisions, path: version},
        lastPassAtMs: state.lastPassAtMs,
        lastRefusal: state.lastRefusal,
        readIssue: state.readIssue,
        writeIssue: state.writeIssue,
      );
    });
  }
}
