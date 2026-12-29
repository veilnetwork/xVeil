part of 'folder_sync_engine.dart';

extension _ConflictResolutions on FolderSyncEngine {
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

  Future<void> _recordResolution(
    String pairId,
    String path,
    bool keepLocal,
  ) async {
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
