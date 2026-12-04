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
  ) => _serialized(pairId, () async {
    final current = await state(pairId);
    final next = change(current);
    if (!identical(next, current)) await _saveState(pairId, next);
    return next;
  });

  static const _pairsKey = 'foldersync.pairs.v1';
  static String _stateKey(String pairId) => 'foldersync.state.v1:$pairId';

  Future<List<FolderSyncPair>> pairs() async {
    final raw = await _read(_pairsKey);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (row is Map) ?_pairFromJson(row),
      ];
    } catch (_) {
      // A corrupt record must not brick the feature: an empty list means "no
      // folders configured", which syncs nothing and destroys nothing.
      return const [];
    }
  }

  Future<void> updatePairs(
    FutureOr<List<FolderSyncPair>?> Function(List<FolderSyncPair>) update, {
    bool Function()? canCommit,
  }) => _serialized(_pairsKey, () async {
    final pending = update(await pairs());
    final next = pending is Future<List<FolderSyncPair>?> ? await pending : pending;
    if (next != null && canCommit?.call() != false) await savePairs(next);
  });

  Future<void> savePairs(List<FolderSyncPair> pairs) => _write(
    _pairsKey,
    jsonEncode([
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
    ]),
  );

  /// The remembered state of [pairId].
  ///
  /// An unreadable record degrades to [FolderSyncState.empty] rather than
  /// throwing. Losing the base is not dangerous in the safe direction: with no
  /// base every file reads as new, so the next pass uploads and downloads but
  /// can never infer a deletion.
  Future<FolderSyncState> state(String pairId) async {
    final raw = await _read(_stateKey(pairId));
    if (raw == null) return FolderSyncState.empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return FolderSyncState.empty;
      final rows = decoded['base'];
      return FolderSyncState(
        base: [
          if (rows is List)
            for (final row in rows)
              if (row is Map) ?_syncedFromJson(row),
        ],
        pendingConflicts: {
          for (final path in (decoded['conflicts'] as List? ?? const []))
            if (path is String) path,
        },
        resolutions: {
          for (final entry in (decoded['resolved'] as Map? ?? const {}).entries)
            if (entry.key is String && entry.value is bool)
              entry.key as String: entry.value as bool,
        },
        resolutionSerial: decoded['answerSerial'] is int
            ? decoded['answerSerial'] as int
            : 0,
        resolutionRevisions: {
          for (final entry
              in (decoded['answerRevisions'] as Map? ?? const {}).entries)
            if (entry.key is String && entry.value is int)
              entry.key as String: entry.value as int,
        },
        readIssue: _fileIssue(decoded, 'read'),
        writeIssue: _fileIssue(decoded, 'write'),
        lastPassAtMs: decoded['at'] is int ? decoded['at'] as int : null,
        lastRefusal: decoded['refused'] is String
            ? decoded['refused'] as String
            : null,
      );
    } catch (_) {
      return FolderSyncState.empty;
    }
  }

  static FolderSyncFileIssue? _fileIssue(Map decoded, String direction) {
    final path = decoded['${direction}IssuePath'];
    final reason = FolderSyncAccessRefusal.values
        .where((reason) => reason.name == decoded['${direction}IssueReason'])
        .firstOrNull;
    return path is String && reason != null
        ? (path: path, reason: reason)
        : null;
  }

  Future<void> saveState(String pairId, FolderSyncState state) =>
      _serialized(pairId, () => _saveState(pairId, state));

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

  Future<void> forget(String pairId) =>
      _serialized(pairId, () => _write(_stateKey(pairId), ''));

  Future<String?> _read(String key) async {
    final bytes = await _storage.loadFile(key);
    if (bytes == null || bytes.isEmpty) return null;
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String key, String value) =>
      _storage.storeFile(key, Uint8List.fromList(utf8.encode(value)));

  static FolderSyncPair? _pairFromJson(Map row) {
    final id = row['id'];
    final local = row['local'];
    if (id is! String || id.isEmpty || local is! String || local.isEmpty) {
      return null;
    }
    final folder = row['folder'];
    final identity = row['rootIdentity'];
    final fingerprint = row['rootAcl'];
    final approval = identity is String && fingerprint is String
        ? (
            identity: identity,
            fingerprint: fingerprint,
            writeAccess: row['rootAclWrite'] != false,
          )
        : null;
    return FolderSyncPair(
      id: id,
      localPath: local,
      cloudFolderId: folder is String && folder.isNotEmpty ? folder : null,
      deletePropagates: row['del'] != false,
      rootIdentity: identity is String && identity.isNotEmpty ? identity : null,
      rootApproval: approval,
    );
  }

  static SyncedFile? _syncedFromJson(Map row) {
    final path = row['p'];
    final cid = row['c'];
    final size = row['s'];
    final mtime = row['m'];
    if (path is! String || path.isEmpty) return null;
    if (cid is! String || size is! int || mtime is! int) return null;
    return SyncedFile(
      path: path,
      contentId: cid,
      size: size,
      localModifiedAtMs: mtime,
    );
  }
}
