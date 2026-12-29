part of 'folder_sync_engine.dart';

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

extension _VersionAudit on FolderSyncEngine {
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
    final manifest = await cloud
        .retainedManifest(base)
        .timeout(fileIdleTimeout);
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
}
