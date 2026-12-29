part of 'folder_sync_engine.dart';

extension _SyncIO on FolderSyncEngine {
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
}
