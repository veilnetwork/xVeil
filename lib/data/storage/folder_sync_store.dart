import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../domain/folder_sync.dart';
import 'storage.dart';

/// Everything a folder-sync pair needs to remember between passes.
class FolderSyncState {
  const FolderSyncState({
    required this.base,
    required this.pendingConflicts,
    this.resolutions = const {},
    this.resolutionSerial = 0,
    this.resolutionRevisions = const {},
    this.lastPassAtMs,
    this.lastRefusal,
    this.readIssue,
    this.writeIssue,
  });

  static const empty = FolderSyncState(base: [], pendingConflicts: {});

  /// What the last successful pass left behind, per path.
  final List<SyncedFile> base;

  /// Paths whose conflict the user has not answered yet.
  final Set<String> pendingConflicts;

  /// Answers not yet acted on: path -> keep the local copy.
  ///
  /// Held rather than applied on the spot because acting needs both sides as
  /// they are NOW, which only a pass has. Simply un-marking the conflict would
  /// lose the answer: the two copies still differ, so the next pass would ask
  /// again, forever.
  final Map<String, bool> resolutions;

  /// Receipt versions distinguish a newer answer, even to the same path and
  /// with the same choice, from the answer an earlier pass consumed.
  final int resolutionSerial;
  final Map<String, int> resolutionRevisions;

  final int? lastPassAtMs;

  /// Why the last pass refused, if it did — kept so the reason can be shown
  /// instead of the folder just appearing to do nothing.
  final String? lastRefusal;
  final FolderSyncFileIssue? readIssue;
  final FolderSyncFileIssue? writeIssue;
}

/// A saved record was present but could not be read as a complete snapshot.
class FolderSyncMetadataUnreadable implements Exception {
  const FolderSyncMetadataUnreadable();

  @override
  String toString() => 'Saved folder sync metadata is unreadable';
}

/// Persists sync pairs and their state inside the encrypted container.
///
/// The base picture is written to the CHUNKED FILE STORE, not to a setting.
/// A folder with a few thousand files produces a record far past the ~2-3 KiB
/// a single setting record holds, and this project has already been bitten
/// three times by that limit — each time as a deferred PayloadTooLarge that
/// closed-loop tests never saw, because the in-memory fake enforces no cap.
class FolderSyncStore {
  FolderSyncStore(this._storage);

  final Storage _storage;
  static final _updates = Expando<Map<String, Future<void>>>();

  Future<T> _serialized<T>(String pairId, Future<T> Function() run) async {
    final lanes = _updates[_storage] ??= {};
    final previous = lanes[pairId];
    final done = Completer<void>();
    lanes[pairId] = done.future;
    try {
      await previous;
      return await run();
    } finally {
      done.complete();
      if (identical(lanes[pairId], done.future)) lanes.remove(pairId);
    }
  }

  /// Only the small read/merge/write transaction is serialized. A sync pass
  /// must not hold this lane while it waits on disk or network transfers.
  Future<FolderSyncState> updateState(
    String pairId,
    FolderSyncState Function(FolderSyncState current) change,
  ) => _serialized(_stateKey(pairId), () async {
    final current = await state(pairId);
    final next = change(current);
    if (!identical(next, current)) await _saveState(pairId, next);
    return next;
  });

  static const _pairsKey = 'foldersync.pairs.v1';
  static String _stateKey(String pairId) => 'foldersync.state.v1:$pairId';

  Future<List<FolderSyncPair>> pairs() async {
    try {
      final raw = await _read(_pairsKey);
      if (raw == null) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) throw const FolderSyncMetadataUnreadable();
      final result = <FolderSyncPair>[];
      final ids = <String>{};
      for (final row in decoded) {
        final pair = row is Map ? _pairFromJson(row) : null;
        if (pair == null || !ids.add(pair.id)) {
          throw const FolderSyncMetadataUnreadable();
        }
        result.add(pair);
      }
      return result;
    } catch (_, stack) {
      Error.throwWithStackTrace(const FolderSyncMetadataUnreadable(), stack);
    }
  }

  Future<void> updatePairs(
    FutureOr<List<FolderSyncPair>?> Function(List<FolderSyncPair>) update, {
    bool Function()? canCommit,
  }) => _serialized(_pairsKey, () async {
    final pending = update(await pairs());
    final next = pending is Future<List<FolderSyncPair>?>
        ? await pending
        : pending;
    if (next != null && canCommit?.call() != false) await savePairs(next);
  });

  Future<void> savePairs(List<FolderSyncPair> pairs) async {
    final rows = [
      for (final pair in pairs)
        {
          'id': pair.id,
          'local': pair.localPath,
          if (pair.cloudFolderId != null) 'folder': pair.cloudFolderId,
          'del': pair.deletePropagates,
          'rootIdentity': ?(pair.rootIdentity ?? pair.rootApproval?.identity),
          if (pair.rootApproval case final approval?) ...{
            'rootAcl': approval.fingerprint,
            'rootAclWrite': approval.writeAccess,
          },
        },
    ];
    final ids = <String>{};
    for (final row in rows) {
      final pair = _pairFromJson(row);
      if (pair == null || !ids.add(pair.id)) {
        throw ArgumentError('invalid folder sync pair list');
      }
    }
    await _write(_pairsKey, jsonEncode(rows));
  }

  /// Only an absent or explicitly forgotten record denotes an empty base.
  /// A partial history cannot be used for reconciliation or rewritten.
  Future<FolderSyncState> state(String pairId) async {
    try {
      final raw = await _read(_stateKey(pairId), allowEmpty: true);
      if (raw == null) return FolderSyncState.empty;
      final decoded = jsonDecode(raw);
      if (decoded is! Map ||
          decoded.keys.any(
            (key) => !const {
              'base',
              'conflicts',
              'resolved',
              'answerSerial',
              'answerRevisions',
              'at',
              'refused',
              'readIssuePath',
              'readIssueReason',
              'writeIssuePath',
              'writeIssueReason',
            }.contains(key),
          )) {
        throw const FolderSyncMetadataUnreadable();
      }
      final rows = decoded['base'];
      final conflicts = decoded.containsKey('conflicts')
          ? decoded['conflicts']
          : const [];
      final resolutions = decoded.containsKey('resolved')
          ? decoded['resolved']
          : const {};
      final revisions = decoded.containsKey('answerRevisions')
          ? decoded['answerRevisions']
          : const {};
      final serial = decoded.containsKey('answerSerial')
          ? decoded['answerSerial']
          : 0;
      final at = decoded['at'];
      final refusal = decoded['refused'];
      if (rows is! List ||
          conflicts is! List ||
          conflicts.any((path) => path is! String || path.isEmpty) ||
          resolutions is! Map ||
          resolutions.entries.any(
            (entry) =>
                entry.key is! String ||
                (entry.key as String).isEmpty ||
                entry.value is! bool,
          ) ||
          serial is! int ||
          serial < 0 ||
          revisions is! Map ||
          revisions.entries.any(
            (entry) =>
                entry.key is! String ||
                !resolutions.containsKey(entry.key) ||
                entry.value is! int ||
                (entry.value as int) < 1 ||
                (entry.value as int) > serial,
          ) ||
          (at != null &&
              (at is! int ||
                  at < -8640000000000000 ||
                  at > 8640000000000000)) ||
          (refusal != null && refusal is! String)) {
        throw const FolderSyncMetadataUnreadable();
      }
      final base = <SyncedFile>[];
      final paths = <String>{};
      for (final row in rows) {
        final file = row is Map ? _syncedFromJson(row) : null;
        if (file == null || !paths.add(file.path)) {
          throw const FolderSyncMetadataUnreadable();
        }
        base.add(file);
      }
      return FolderSyncState(
        base: base,
        pendingConflicts: conflicts.cast<String>().toSet(),
        resolutions: Map<String, bool>.from(resolutions),
        resolutionSerial: serial,
        resolutionRevisions: Map<String, int>.from(revisions),
        readIssue: _fileIssue(decoded, 'read'),
        writeIssue: _fileIssue(decoded, 'write'),
        lastPassAtMs: at as int?,
        lastRefusal: refusal as String?,
      );
    } catch (_, stack) {
      Error.throwWithStackTrace(const FolderSyncMetadataUnreadable(), stack);
    }
  }

  static FolderSyncFileIssue? _fileIssue(Map decoded, String direction) {
    final path = decoded['${direction}IssuePath'];
    final rawReason = decoded['${direction}IssueReason'];
    if (path == null && rawReason == null) return null;
    final reason = FolderSyncAccessRefusal.values
        .where((reason) => reason.name == rawReason)
        .firstOrNull;
    if (path is! String || path.isEmpty || reason == null) {
      throw const FolderSyncMetadataUnreadable();
    }
    return (path: path, reason: reason);
  }

  Future<void> saveState(String pairId, FolderSyncState state) =>
      _serialized(_stateKey(pairId), () => _saveState(pairId, state));

  Future<void> _saveState(String pairId, FolderSyncState state) => _write(
    _stateKey(pairId),
    jsonEncode({
      'base': [
        for (final file in state.base)
          {
            'p': file.path,
            'c': file.contentId,
            's': file.size,
            'm': file.localModifiedAtMs,
          },
      ],
      'conflicts': state.pendingConflicts.toList()..sort(),
      if (state.resolutions.isNotEmpty) 'resolved': state.resolutions,
      if (state.resolutionSerial != 0) 'answerSerial': state.resolutionSerial,
      if (state.resolutionRevisions.isNotEmpty)
        'answerRevisions': state.resolutionRevisions,
      if (state.lastPassAtMs != null) 'at': state.lastPassAtMs,
      if (state.lastRefusal != null) 'refused': state.lastRefusal,
      if (state.readIssue case final issue?) ...{
        'readIssuePath': issue.path,
        'readIssueReason': issue.reason.name,
      },
      if (state.writeIssue case final issue?) ...{
        'writeIssuePath': issue.path,
        'writeIssueReason': issue.reason.name,
      },
    }),
  );

  Future<void> forget(String pairId) => _serialized(
    _stateKey(pairId),
    () => _saveState(pairId, FolderSyncState.empty),
  );

  /// Prepare a fresh mapping or retire readable history. An unreadable
  /// record must survive rather than being silently erased. Use the same
  /// history lane as conflict answers and completed passes.
  Future<void> resetReadableHistory(
    String pairId, {
    bool Function()? canCommit,
  }) => _serialized(_stateKey(pairId), () async {
    await state(pairId);
    if (canCommit?.call() == false) return;
    await _saveState(pairId, FolderSyncState.empty);
  });

  Future<String?> _read(String key, {bool allowEmpty = false}) async {
    final bytes = await _storage.loadFile(key);
    if (bytes == null) {
      // Storage also returns null for a file with missing chunks. Its
      // recorded geometry is not evidence of an empty registry or history.
      if (await _storage.fileSize(key) != null || await _storage.hasFile(key)) {
        throw const FolderSyncMetadataUnreadable();
      }
      return null;
    }
    if (bytes.isEmpty && allowEmpty) return null;
    return utf8.decode(bytes);
  }

  Future<void> _write(String key, String value) =>
      _storage.storeFile(key, Uint8List.fromList(utf8.encode(value)));

  static FolderSyncPair? _pairFromJson(Map row) {
    if (row.keys.any(
      (key) => !const {
        'id',
        'local',
        'folder',
        'del',
        'rootIdentity',
        'rootAcl',
        'rootAclWrite',
      }.contains(key),
    )) {
      return null;
    }
    final id = row['id'];
    final local = row['local'];
    final folder = row['folder'];
    final identity = row['rootIdentity'];
    final fingerprint = row['rootAcl'];
    final write = row['rootAclWrite'];
    final del = row['del'];
    if (id is! String ||
        id.isEmpty ||
        local is! String ||
        local.isEmpty ||
        (folder != null && (folder is! String || folder.isEmpty)) ||
        (identity != null && (identity is! String || identity.isEmpty)) ||
        (row.containsKey('del') && del is! bool) ||
        (fingerprint != null &&
            (fingerprint is! String ||
                fingerprint.isEmpty ||
                identity == null)) ||
        (row.containsKey('rootAclWrite') &&
            (write is! bool || fingerprint == null))) {
      return null;
    }
    final approval = fingerprint is String && identity is String
        ? (
            identity: identity,
            fingerprint: fingerprint,
            writeAccess: write != false,
          )
        : null;
    return FolderSyncPair(
      id: id,
      localPath: local,
      cloudFolderId: folder as String?,
      deletePropagates: del != false,
      rootIdentity: identity as String?,
      rootApproval: approval,
    );
  }

  static SyncedFile? _syncedFromJson(Map row) {
    final path = row['p'];
    final cid = row['c'];
    final size = row['s'];
    final mtime = row['m'];
    if (path is! String || path.isEmpty) return null;
    if (cid is! String ||
        cid.isEmpty ||
        size is! int ||
        size < 0 ||
        mtime is! int ||
        row.keys.any((key) => !const {'p', 'c', 's', 'm'}.contains(key))) {
      return null;
    }
    return SyncedFile(
      path: path,
      contentId: cid,
      size: size,
      localModifiedAtMs: mtime,
    );
  }
}
