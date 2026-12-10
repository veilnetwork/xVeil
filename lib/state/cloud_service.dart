import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/async_read_scope.dart';
import '../core/elapsed_clock.dart';
import '../core/error_journal.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/storage/file_store.dart'
    show
        StoredContentManifestReads,
        StoredFileRepair,
        StoredFileRepairResult,
        VerifiedFilePieceWrites,
        kMaxStoredFileBytes;
import '../data/storage/materialized_view.dart';
import '../data/storage/storage.dart';
import '../domain/chat.dart';
import '../domain/cloud.dart';
import '../domain/cloud_capability.dart';
import '../domain/data_transfer.dart' show ArchiveCloud;
import '../domain/content_manifest.dart';
import '../domain/device_sync.dart';
import '../domain/group_message.dart';
import 'application_clock_provider.dart';
import 'device_sync_deferred_replay.dart';
import 'group_service_providers.dart';
import 'messaging.dart';
import 'providers.dart';

class CloudEditConflict implements Exception {
  const CloudEditConflict(this.current);

  final CloudItem current;
}

/// Transport/persistence edge used by [CloudService]. Keeping it narrow makes
/// the index and integrity logic testable without a Flutter engine or network.
abstract class CloudSyncPort {
  NodeId get selfId;
  Stream<void> get changes;
  Future<List<DeviceSyncRecord>> records();
  Future<bool> postItem(CloudItem item);
  Future<bool> postFolder(CloudFolder folder);
  Future<bool> postClaim(CloudReplicaClaim claim);
  Future<List<NodeId>> members();

  /// Whether [fetch] already tries the authorized roster in one request.
  bool get fetchesFromRoster;

  /// Whether the requested pull was accepted. The bytes may still be arriving.
  Future<bool> fetch(String contentId, NodeId holder);
  Future<void> close();

  /// Declare content this layer's own rows point at but no attachment names.
  /// A preview is stored under its own hash, so nothing in the device log
  /// references it and neither device would authorize the pull. Concrete and
  /// empty by default: a port that has no such content simply ignores it.
  void vouchForContent(Future<Set<String>> Function() ids) {}
}

/// Device-group adapter: signed LWW rows are the replicated index, and a
/// cloud item's attachment ref is what authorizes member-only content pulls.
/// Optional clock-deferral metadata from the validated journal. No deferred
/// row or prior authorization result is passed to the cloud index.
abstract interface class ClockDeferredCloudSyncPort {
  Future<List<DeviceSyncRecord>> recordsWithDeferred(
    void Function(DeviceSyncKind kind, int timestamp) onDeferred,
  );
}

class GroupCloudSyncPort implements CloudSyncPort, ClockDeferredCloudSyncPort {
  GroupCloudSyncPort(this._group) {
    _listener = () {
      if (!_changes.isClosed) _changes.add(null);
    };
    _group.changes.addListener(_listener);
  }

  final GroupService _group;
  final StreamController<void> _changes = StreamController.broadcast();
  late final VoidCallback _listener;

  @override
  NodeId get selfId => _group.selfId;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<List<DeviceSyncRecord>> records() => _group.deviceSyncRecords();

  @override
  Future<List<DeviceSyncRecord>> recordsWithDeferred(
    void Function(DeviceSyncKind kind, int timestamp) onDeferred,
  ) => _group.deviceSyncRecords(onDeferred: onDeferred);

  @override
  Future<bool> postItem(CloudItem item) => _group.postDeviceEvent(
    item.toEvent(),
    attachment: item.deleted || item.contentId == null
        ? null
        : MediaObject(
            kind: 'cloud',
            dataB64: 'AA==',
            w: 1,
            h: 1,
            cid: item.contentId,
          ),
  );

  @override
  Future<bool> postFolder(CloudFolder folder) =>
      _group.postDeviceEvent(folder.toEvent());

  @override
  Future<bool> postClaim(CloudReplicaClaim claim) =>
      _group.postDeviceEvent(claim.toEvent());

  @override
  Future<List<NodeId>> members() => _group.deviceMembers();

  @override
  bool get fetchesFromRoster => _group.startContentPullFromAny != null;

  @override
  Future<bool> fetch(String contentId, NodeId holder) async {
    final gid = await _group.deviceGroupIdHex();
    if (gid == null) return false;
    return _group.fetchGroupContent(NodeId.fromHex(gid), contentId, holder);
  }

  /// Answers only for THIS device group. The same GroupService also holds
  /// chats and Spaces, and a cloud row has no standing to widen what their
  /// members may pull from each other.
  @override
  void vouchForContent(Future<Set<String>> Function() ids) {
    _group.vouchedContent = (groupId) async {
      final gid = await _group.deviceGroupIdHex();
      if (gid == null || gid != groupId.hex) return const <String>{};
      return ids();
    };
  }

  @override
  Future<void> close() async {
    _group.changes.removeListener(_listener);
    unawaited(_changes.close());
  }
}

/// Publish [value] as the new authoritative copy of the view at [key].
///
/// Two alternating slots make replacement crash-safe: every page of the
/// INACTIVE slot is written first, then its page count, and only then does the
/// tiny `key.active` pointer flip. That order IS the commit protocol — a crash
/// before the count leaves a slot the reader cannot open, and a crash before
/// the flip leaves the previous slot authoritative. Neither can produce a slot
/// that reads SHORT, which is the one outcome that would look like data rather
/// than damage.
///
/// Throws [StateError] past [kMaterializedViewMaxBytes].
Future<void> writeMaterializedView(Storage storage, String key, String value) =>
    writeMaterializedViewWith(
      key: key,
      value: value,
      getSetting: storage.getSetting,
      putSetting: storage.putSetting,
      storeFile: (fileId, bytes) =>
          storage.storeFile(fileId, bytes, name: 'cloud-materialized-index'),
      hasFile: storage.hasFile,
    );

/// Raised when a change is asked of a [CloudService] that has been closed.
///
/// Closing is what an identity switch does to the service it leaves. A screen
/// that captured the old one keeps working — a picker, an editor, an export
/// sheet — and this is what it gets instead of a write into the store of an
/// identity the user has left (report21 X21-H2).
class CloudServiceClosed implements Exception {
  const CloudServiceClosed();
  @override
  String toString() =>
      'this identity is no longer active: the change was not made';
}

/// A normal concurrent inventory read owns the lane; retry at the next poll.
class _CloudDeferredInventoryBusy implements Exception {
  const _CloudDeferredInventoryBusy();
}

/// Local bytes exist but the metadata needed to verify them is unavailable.
class CloudManifestUnavailable implements Exception {
  const CloudManifestUnavailable();

  @override
  String toString() => 'The local file manifest is missing or invalid';
}

class CloudFileIntegrityFailure implements Exception {
  const CloudFileIntegrityFailure();

  @override
  String toString() => 'The local file does not match the cloud item';
}

class _CloudFileDownload {
  final result = Completer<bool>();
  Completer<void>? _attempt;
  Timer? _idle;
  double _highestProgress = 0;

  Future<void> beginAttempt() {
    _finishAttempt();
    final attempt = _attempt = Completer<void>();
    _resetTimeout();
    return attempt.future;
  }

  void endAttempt() => _finishAttempt();

  void _resetTimeout() {
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 30), _finishAttempt);
  }

  void _finishAttempt() {
    _idle?.cancel();
    _idle = null;
    final attempt = _attempt;
    _attempt = null;
    attempt?.complete();
  }

  void onProgress(int done, int total) {
    if (_attempt == null || total <= 0 || done <= 0) return;
    final fraction = done / total;
    if (fraction <= _highestProgress) return;
    _highestProgress = fraction;
    _resetTimeout();
  }

  void onFailure() {
    _finishAttempt();
  }

  void finish(bool stored) {
    _finishAttempt();
    if (!result.isCompleted) result.complete(stored);
  }

  void finishWithError(Object error, StackTrace stack) {
    _finishAttempt();
    if (!result.isCompleted) result.completeError(error, stack);
  }
}

class CloudService implements ArchiveCloud {
  CloudService(
    this._storage,
    this._sync, {
    required this.contentReceived,
    this._contentProgress,
    this._contentFailed,
    this._contentCancelled,
    DateTime Function()? now,
    DateTime Function()? retryNow,
    String Function()? newId,
    Duration deferredReplayPollInterval = const Duration(seconds: 30),
    this.integrityChecks = true,
    this.shareStoredContent,
  }) : _now = now ?? DateTime.now,
       _retryNow = retryNow ?? now ?? startElapsedClock(),
       // Keep the test seam's named argument public, the field private.
       // ignore: prefer_initializing_formals
       _deferredReplayPollInterval = deferredReplayPollInterval,
       _newId = newId ?? const Uuid().v4;

  static const _indexSetting = 'cloud.index.v1';
  static const _claimsSetting = 'cloud.claims.v1';
  static const _profileSetting = 'cloud.profile.v1';
  static const _lastVerifySetting = 'cloud.last_verify.v1';
  static const _seenSetting = 'cloud.seen.v1';
  static const _manifestPrefix = kContentManifestFilePrefix;
  static const _wireChunkBytes = 4096;
  // Bound pre-read memory and the shared content write hold. Large adaptive
  // pieces may exceed this budget individually, just as in the single-piece
  // path, but never queue a second piece beside them.
  static const _ingestBatchBytes = 2 * 1024 * 1024;
  static const maxTextNoteBytes = 1024 * 1024;

  /// Ceiling for an import-time preview. Small enough that a row's preview
  /// never competes with the file, generous enough for a legible thumbnail.
  static const maxThumbnailBytes = 32 * 1024;

  final Storage _storage;
  final CloudSyncPort _sync;
  final Stream<String> contentReceived;
  final Stream<({String contentId, int done, int total})>? _contentProgress;
  final Stream<String>? _contentFailed;
  final Stream<String>? _contentCancelled;
  final DateTime Function() _now;
  final DateTime Function() _retryNow;
  final Duration _deferredReplayPollInterval;
  late final _clockDeferred = DeviceSyncDeferredReplay(
    reload: _reloadClockDeferred,
    nowMs: () => _now().millisecondsSinceEpoch,
    tracksKind: claimsSyncKind,
    pollInterval: _deferredReplayPollInterval,
    onError: (error) {
      if (error is! _CloudDeferredInventoryBusy) {
        _recordSyncFailure(error, StackTrace.current);
      }
    },
  );
  final String Function() _newId;
  final bool integrityChecks;
  final Future<bool> Function(NodeId peer, String contentId)?
  shareStoredContent;

  Map<String, CloudItem> _items = {};
  Map<String, List<CloudItem>> _noteHeads = {};
  Map<String, CloudItem> _tombstones = {};
  Map<String, CloudFolder> _folders = {};

  /// Deleted rows still holding their bytes, keyed by item id. Local to this
  /// device and bounded: the trash is an undo buffer, not a second index, and
  /// an unbounded one would quietly become the reason the store never shrinks.
  Map<String, CloudTrashEntry> _trash = {};
  static const _maxTrashEntries = 256;
  final Map<String, CloudReplicaClaim> _claims = {};
  // Local verification still informs this device when the write fails.
  // Other devices get the claim after the saved view catches up.
  final Set<String> _uncommittedClaims = {};

  /// Item id -> the revision this device last acknowledged, either by writing
  /// it or by the user opening it. Purely local: what someone has looked at is
  /// their business and nobody else's, so it never leaves this device.
  final Map<String, int> _seen = {};
  final StreamController<void> _changes = StreamController.broadcast();
  final Map<String, _CloudFileDownload> _fileDownloads = {};
  final Map<String, _CloudFileDownload> _thumbnailDownloads = {};
  final Map<String, DateTime> _thumbnailRetryAfter = {};
  CloudReplicationProfile _profile = const CloudReplicationProfile();
  StreamSubscription<void>? _syncSub;
  StreamSubscription<String>? _contentSub;
  final _downloadSubscriptions = <StreamSubscription<dynamic>>[];
  Timer? _reconcileTimer;
  bool _reconcilePending = false;
  Future<void>? _reconcileWork;
  Future<List<DeviceSyncRecord>>? _recordsRead;
  final _readScope = AsyncReadScope();
  final _closingEvents = StreamController<void>.broadcast(sync: true);
  Timer? _integrityTimer;
  Future<void>? _started, _closing, _localLoaded;
  Future<void> _mutationChain = Future.value();
  final _importReads = <Completer<Uint8List>>{};
  final _importWork = <Future<void>>{};
  bool _closed = false;

  CloudReplicationProfile get profile => _profile;

  Future<void> start() {
    if (_closed) return Future.error(CloudServiceClosed());
    return _started ??= _start().then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        // Share a running attempt, but let the next caller retry a failed one.
        _started = null;
        _localLoaded = null;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  Future<void> _start() async {
    final timing = devLogEnabled ? (Stopwatch()..start()) : null;
    await _ensureLocalLoaded();
    devLog(
      () =>
          'xVeil[cloud-start]: local index ready ${timing!.elapsedMilliseconds}ms',
    );
    // `close` sweeps once and sets the flag; everything below it is installed
    // AFTER awaits. A close that lands in one of those windows cancelled
    // subscriptions that did not exist yet, and this then went on to install
    // them on a closed service: a sync feed and a content feed still calling
    // into it, still scheduling reconciles, still writing (report9 X-15). The
    // provider does exactly this — `unawaited(service.start())` with a
    // `close()` on dispose — so an identity switch is the ordinary way in.
    if (_closed) return;
    _sync.vouchForContent(thumbnailContentIds);
    List<DeviceSyncRecord>? remote;
    try {
      remote = await _readReconcileRecords();
    } catch (error, stack) {
      // Local index is readable; an unavailable remote inventory does not
      // prevent using it. An actual index write failure still propagates.
      _recordSyncFailure(error, stack);
    }
    devLog(
      () =>
          'xVeil[cloud-start]: inventory settled ${timing!.elapsedMilliseconds}ms available=${remote != null}',
    );
    if (_closed) return;
    if (remote != null) await _reconcile(remote);
    devLog(
      () =>
          'xVeil[cloud-start]: reconcile settled ${timing!.elapsedMilliseconds}ms',
    );
    if (_closed) return;
    // No await between the check and the two `listen` calls, so the check is
    // exact rather than hopeful.
    _syncSub = _sync.changes.listen((_) => _scheduleReconcile());
    _contentSub = contentReceived.listen((cid) {
      unawaited(_onContentReceived(cid));
    });
    if (_contentProgress case final progress?) {
      _downloadSubscriptions.add(
        progress.listen((event) {
          _fileDownloads[event.contentId]?.onProgress(event.done, event.total);
          _thumbnailDownloads[event.contentId]?.onProgress(
            event.done,
            event.total,
          );
        }),
      );
    }
    if (_contentFailed case final failed?) {
      _downloadSubscriptions.add(
        failed.listen((cid) {
          _fileDownloads[cid]?.onFailure();
          _thumbnailDownloads[cid]?.onFailure();
        }),
      );
    }
    if (_contentCancelled case final cancelled?) {
      _downloadSubscriptions.add(
        cancelled.listen((cid) {
          _fileDownloads[cid]?.finish(false);
          _thumbnailDownloads[cid]?.finish(false);
        }),
      );
    }
    _autoReplicate();
    if (_reconcilePending) _scheduleReconcile();
    if (integrityChecks) await _scheduleIntegrityCheck();
    devLog(() => 'xVeil[cloud-start]: ready ${timing!.elapsedMilliseconds}ms');
  }

  Stream<List<CloudItem>> watchItems() async* {
    await start();
    yield _visibleItems();
    await for (final _ in _changes.stream) {
      yield _visibleItems();
    }
  }

  Future<List<CloudItem>> listItems({bool includeDeleted = false}) async {
    await start();
    final values = includeDeleted ? _items.values.toList() : _visibleItems();
    values.sort((a, b) => b.modifiedAtMs.compareTo(a.modifiedAtMs));
    return values;
  }

  /// What the cloud is using, here and across the identity's devices.
  ///
  /// Folded entirely from state already present: the index gives the logical
  /// size, the replica claims give per-device holdings (a claim carries the
  /// size of what it claims), and the local store answers what is actually on
  /// this disk. No device is asked anything.
  ///
  /// The local total is measured against the STORE rather than trusted from our
  /// own claim — a claim can outlive the bytes it describes, and a number that
  /// tells someone how much disk they are using should come from the disk.
  Future<CloudUsage> usage() async {
    await start();
    final items = _visibleItems();
    var logicalBytes = 0;
    var localItems = 0;
    var localBytes = 0;
    for (final item in items) {
      logicalBytes += item.size;
      if (await isLocal(item)) {
        localItems++;
        localBytes += item.size;
      }
    }
    // One row per device, counting each item once: a device may claim several
    // heads of the same note, and holding two branches is not holding two notes.
    final perDevice = <String, ({NodeId id, Set<String> items, int bytes})>{};
    final counted = <String>{};
    for (final claim in _claims.values) {
      if (!claim.present) continue;
      final row = perDevice.putIfAbsent(
        claim.deviceId.hex,
        () => (id: claim.deviceId, items: <String>{}, bytes: 0),
      );
      final seen = '${claim.deviceId.hex}|${claim.itemId}';
      if (!counted.add(seen)) continue;
      row.items.add(claim.itemId);
      perDevice[claim.deviceId.hex] = (
        id: row.id,
        items: row.items,
        bytes: row.bytes + claim.size,
      );
    }
    final selfHex = _sync.selfId.hex;
    final devices = [
      for (final entry in perDevice.entries)
        CloudDeviceUsage(
          deviceId: entry.value.id,
          isSelf: entry.key == selfHex,
          items: entry.value.items.length,
          bytes: entry.value.bytes,
        ),
    ]..sort((a, b) => b.bytes.compareTo(a.bytes));
    return CloudUsage(
      logicalItems: items.length,
      logicalBytes: logicalBytes,
      localItems: localItems,
      localBytes: localBytes,
      indexOnlyItems: items.length - localItems,
      devices: devices,
    );
  }

  List<CloudItem> _visibleItems() {
    final values = [
      for (final item in _items.values)
        if (!item.deleted) item,
    ];
    values.sort((a, b) => b.modifiedAtMs.compareTo(a.modifiedAtMs));
    return values;
  }

  // Separate durable local initialization from network reconciliation. Export
  // does not subscribe, fetch remote inventory, host content, or wait for it.
  Future<void> _ensureLocalLoaded() => _localLoaded ??= _loadLocal().then<void>(
    (_) {},
    onError: (Object error, StackTrace stack) {
      _localLoaded = null;
      Error.throwWithStackTrace(error, stack);
    },
  );

  /// Read the published index when no cloud service/signer can be created.
  static Future<List<DeviceSyncEvent>> readLocalArchiveEvents(
    Storage storage,
  ) async {
    final raw = await readMaterializedView(
      key: _indexSetting,
      getSetting: storage.getSetting,
      loadFile: storage.loadFile,
      requirePublishedContents: true,
      accept: (decoded) {
        try {
          return jsonDecode(decoded) is List;
        } catch (_) {
          return false;
        }
      },
    );
    return raw == null ? const [] : _decodeIndex(raw);
  }

  Future<void> _loadLocal() async {
    final timing = devLogEnabled ? (Stopwatch()..start()) : null;
    final profile = CloudReplicationProfile.decode(
      await _storage.getSetting(_profileSetting),
    );
    devLog(
      () =>
          'xVeil[cloud-start]: profile loaded ${timing!.elapsedMilliseconds}ms',
    );
    final indexRaw = await _loadMaterialized(
      _indexSetting,
      requirePublishedContents: true,
    );
    devLog(
      () => 'xVeil[cloud-start]: index loaded ${timing!.elapsedMilliseconds}ms',
    );
    final events = indexRaw == null
        ? const <DeviceSyncEvent>[]
        : _decodeIndex(indexRaw);
    final claimsRaw = await _loadMaterialized(_claimsSetting);
    devLog(
      () => 'xVeil[cloud-start]: claims loaded ${timing!.elapsedMilliseconds}ms',
    );
    final seenRaw = await _loadMaterialized(_seenSetting, object: true);
    devLog(
      () => 'xVeil[cloud-start]: seen loaded ${timing!.elapsedMilliseconds}ms',
    );

    // A previous attempt may have loaded an earlier generation before failing
    // to reconcile. Start each attempt from the current durable snapshot.
    _profile = profile;
    _items = foldCloudItems(events);
    _noteHeads = foldCloudNoteHeads(events);
    _tombstones = foldCloudTombstones(events);
    _folders = foldCloudFolders(events);
    _trash = foldCloudTrash(events);
    _claims.clear();
    _uncommittedClaims.clear();
    _seen.clear();
    if (claimsRaw != null) {
      try {
        final rows = jsonDecode(claimsRaw);
        if (rows is List) {
          _claims.addAll(
            foldCloudReplicaClaims([
              for (final row in rows)
                if (row is Map &&
                    row['body'] is String &&
                    row['author'] is String)
                  if (DeviceSyncEvent.fromBody(row['body'] as String)
                      case final event?)
                    (
                      event: event,
                      author: NodeId.fromHex(row['author'] as String),
                    ),
            ]),
          );
        }
      } catch (_) {}
    }
    if (seenRaw != null) {
      try {
        final rows = jsonDecode(seenRaw);
        if (rows is Map) {
          for (final entry in rows.entries) {
            final revision = entry.value;
            if (entry.key is String && revision is int) {
              _seen[entry.key as String] = revision;
            }
          }
        }
      } catch (_) {}
    }
  }

  static List<DeviceSyncEvent> _decodeIndex(String raw) {
    final rows = jsonDecode(raw) as List;
    final events = <DeviceSyncEvent>[];
    for (final row in rows) {
      final event = row is String
          ? DeviceSyncEvent.fromBody(row, requireV1: true)
          : null;
      if (event == null) throw const MaterializedViewUnreadable();
      final readable = switch (event.kind) {
        DeviceSyncKind.cloudEntry =>
          CloudItem.fromEvent(event) != null ||
              CloudTrashEntry.recognizesEvent(event),
        DeviceSyncKind.cloudFolder => CloudFolder.fromEvent(event) != null,
        _ => false,
      };
      // A newer build may have written these rows. Skipping them and
      // reconciling would replace the index without their content roots.
      if (!readable) throw const MaterializedViewUnreadable();
      events.add(event);
    }
    return events;
  }

  /// Record that this device has caught up with [item] as it stands now, so a
  /// later change made somewhere else is what stands out.
  Future<void> markSeen(CloudItem item) async {
    await start();
    await _serialized(() async {
      if (await _commitSeen(item)) _emit();
    });
  }

  Future<bool> _commitSeen(CloudItem item) async {
    final previous = _seen[item.id];
    if (previous != null && previous >= item.revision) return false;
    final updated = {..._seen, item.id: item.revision};
    await _saveMaterialized(_seenSetting, jsonEncode(updated));
    _seen[item.id] = item.revision;
    return true;
  }

  /// Whether [item] moved on after this device last acknowledged it.
  ///
  /// An item never acknowledged is NOT reported: it is new, not changed, and
  /// flagging everything on first sight would say nothing. Our own writes go
  /// through [_postLocalItem], which acknowledges as it posts, so what is
  /// left is exactly the changes that arrived from somewhere else.
  bool changedElsewhere(CloudItem item) {
    final seen = _seen[item.id];
    return seen != null && item.revision > seen;
  }

  /// A materialized view, or null if neither slot holds a usable one.
  ///
  /// The shape check is what makes a half-written or malformed slot fall
  /// through to its predecessor, so it has to accept the shape the WRITER
  /// produced. The index and the claims are JSON arrays; `_seen` is a JSON
  /// OBJECT, and the check used to demand a List — so the seen-revision map
  /// was written on every change and discarded on every load. Nothing failed
  /// visibly: the app just forgot, on each restart, everything it had already
  /// caught up with, and `changedElsewhere` answered false for items that had
  /// in fact changed elsewhere.
  Future<String?> _loadMaterialized(
    String key, {
    bool object = false,
    bool requirePublishedContents = false,
  }) => readMaterializedView(
    key: key,
    getSetting: _storage.getSetting,
    loadFile: _storage.loadFile,
    requirePublishedContents: requirePublishedContents,
    accept: (decoded) {
      try {
        final parsed = jsonDecode(decoded);
        return object ? parsed is Map : parsed is List;
      } catch (_) {
        return false;
      }
    },
  );

  /// Cloud indexes are unbounded materialized views, not preferences. A single
  /// hidden-volume setting has a ~4 KiB record cap; once enough historical
  /// items/claims accumulated, every cloud operation failed with
  /// `PayloadTooLarge`. Store the view in the same chunked file-store used by
  /// group bundles. Two alternating slots make replacement crash-safe: fully
  /// publish the inactive blob, then atomically flip a tiny settings pointer.
  /// The previous slot remains a valid fallback if the active blob is missing.
  Future<void> _saveMaterialized(String key, String value) =>
      writeMaterializedView(_storage, key, value);

  /// Publish one generation before changing any of the views that read it.
  Future<void> _commitIndex({
    Map<String, CloudItem>? items,
    Map<String, List<CloudItem>>? noteHeads,
    Map<String, CloudItem>? tombstones,
    Map<String, CloudFolder>? folders,
    Map<String, CloudTrashEntry>? trash,
  }) async {
    final nextItems = items ?? _items;
    final nextHeads = noteHeads ?? _noteHeads;
    final nextTombstones = tombstones ?? _tombstones;
    final nextFolders = folders ?? _folders;
    final nextTrash = trash ?? _trash;
    await _saveMaterialized(
      _indexSetting,
      jsonEncode([
        for (final item in _indexRowsFrom(nextItems, nextHeads, nextTombstones))
          item.toEvent().toBody(),
        for (final folder in nextFolders.values) folder.toEvent().toBody(),
        // Trash rows are local. Only _indexRows is used to republish items.
        for (final entry in nextTrash.values)
          for (final event in entry.toEvents()) event.toBody(),
      ]),
    );
    _items = nextItems;
    _noteHeads = nextHeads;
    _tombstones = nextTombstones;
    _folders = nextFolders;
    _trash = nextTrash;
  }

  Future<void> _commitItem(
    CloudItem item, {
    List<CloudItem>? heads,
    Map<String, CloudTrashEntry>? trash,
  }) {
    Map<String, List<CloudItem>>? noteHeads;
    if (item.deleted) {
      noteHeads = Map.of(_noteHeads)..remove(item.id);
    } else if (heads != null) {
      noteHeads = {..._noteHeads, item.id: heads};
    }
    return _commitIndex(
      items: {..._items, item.id: item},
      noteHeads: noteHeads,
      tombstones: item.deleted ? {..._tombstones, item.id: item} : null,
      trash: trash,
    );
  }

  Future<void> _commitFolder(CloudFolder folder) async {
    await _commitIndex(folders: {..._folders, folder.id: folder});
    _postFolderBestEffort(folder);
    _emit();
  }

  Iterable<CloudItem> _indexRows() =>
      _indexRowsFrom(_items, _noteHeads, _tombstones);

  Iterable<CloudItem> _indexRowsFrom(
    Map<String, CloudItem> items,
    Map<String, List<CloudItem>> noteHeads,
    Map<String, CloudItem> tombstones,
  ) sync* {
    for (final item in items.values) {
      yield item;
      final tombstone = tombstones[item.id];
      if (tombstone != null &&
          (!item.deleted || item.revision != tombstone.revision)) {
        yield tombstone;
      }
      final currentCid = item.contentId;
      for (final head in noteHeads[item.id] ?? const <CloudItem>[]) {
        if (head.contentId != currentCid) yield head;
      }
    }
  }

  Future<void> _saveClaims() async {
    await _saveMaterialized(
      _claimsSetting,
      jsonEncode([
        for (final claim in _claims.values)
          {'body': claim.toEvent().toBody(), 'author': claim.deviceId.hex},
      ]),
    );
    _uncommittedClaims.clear();
  }

  // ── The archive's half (report27 X08) ──────────────────────────────────

  @override
  bool claimsSyncKind(DeviceSyncKind kind) =>
      kind == DeviceSyncKind.cloudEntry ||
      kind == DeviceSyncKind.cloudFolder ||
      kind == DeviceSyncKind.cloudReplica;

  /// This device's cloud rows, exactly as the index persists them.
  ///
  /// The same list [_saveIndex] writes, and for the same reason: it is the
  /// whole of what this layer knows, in the one shape every other path already
  /// merges. Note heads are in it via [_indexRows], so an edited note travels
  /// with its history rather than only its winner.
  @override
  Future<List<DeviceSyncEvent>> archivableCloudEvents() async {
    if (_closed) throw CloudServiceClosed();
    await _readScope.read(
      'archive-local-index',
      _ensureLocalLoaded,
      _downloadProbeTimeout,
      onClosed: () => throw CloudServiceClosed(),
    );
    if (_closed) throw CloudServiceClosed();
    return [
      for (final item in _indexRows()) item.toEvent(),
      for (final folder in _folders.values) folder.toEvent(),
      for (final entry in _trash.values) ...entry.toEvents(),
    ];
  }

  /// Take cloud rows out of an archive.
  ///
  /// Folded into the LOCAL index rather than posted to the device group,
  /// because an import happens on a device that may not have one yet — a
  /// restore onto a fresh install is the case this is for. The reconcile
  /// backfill republishes local rows once a device group appears, so nothing is
  /// stranded; and the fold is the same LWW every other path runs, so a row
  /// this device already has a newer version of loses here exactly as it would
  /// on the wire.
  @override
  Future<int> adoptArchivedCloudEvents(List<DeviceSyncEvent> events) async {
    if (events.isEmpty) return 0;
    await start();
    return _serialized(() async {
      final previousRows = _indexRows().toList();
      final previousTrash = [
        for (final entry in _trash.values) ...entry.toEvents(),
      ];
      final before =
          previousRows.length + _folders.length + previousTrash.length;
      final merged = <DeviceSyncEvent>[
        for (final item in previousRows) item.toEvent(),
        for (final folder in _folders.values) folder.toEvent(),
        ...previousTrash,
        ...events,
      ];
      final items = foldCloudItems(merged);
      final noteHeads = foldCloudNoteHeads(merged);
      final folders = foldCloudFolders(merged);
      final trash = foldCloudTrash(merged);
      await _commitIndex(
        items: items,
        noteHeads: noteHeads,
        tombstones: foldCloudTombstones(merged),
        folders: folders,
        trash: trash,
      );
      _emit();
      return _indexRows().length +
          folders.length +
          trash.values.fold<int>(
            0,
            (count, entry) => count + 1 + entry.alternateHeads.length,
          ) -
          before;
    });
  }

  void _scheduleReconcile() {
    if (_closed) return;
    _reconcilePending = true;
    _reconcileTimer?.cancel();
    _reconcileTimer = Timer(const Duration(milliseconds: 250), _startReconcile);
  }

  void _startReconcile() {
    if (_closed ||
        _reconcileWork != null ||
        _recordsRead != null ||
        !_reconcilePending) {
      return;
    }
    _reconcilePending = false;
    late final Future<void> work;
    work = _readReconcileRecords()
        .then<void>((remote) async {
          if (!_closed && remote != null) {
            await _serialized(() => _reconcile(remote));
          }
        })
        .then<void>((_) {}, onError: _recordSyncFailure)
        .whenComplete(() {
          if (identical(_reconcileWork, work)) _reconcileWork = null;
          if (_reconcilePending) _startReconcile();
        });
    _reconcileWork = work;
    unawaited(work);
  }

  // Slow inventory is read before taking the local mutation lane. Keep a
  // single actual read until it settles even if its logical deadline expires.
  Future<List<DeviceSyncRecord>?> _readReconcileRecords() async {
    final existing = _recordsRead;
    if (existing != null) return null;
    late final Future<List<DeviceSyncRecord>> read;
    read = Future<List<DeviceSyncRecord>>.sync(() {
      final sync = _sync;
      if (sync is ClockDeferredCloudSyncPort) {
        return (sync as ClockDeferredCloudSyncPort).recordsWithDeferred(
          _clockDeferred.noteTimestamp,
        );
      }
      return sync.records();
    }).whenComplete(() {
      if (identical(_recordsRead, read)) _recordsRead = null;
      if (_reconcilePending) _startReconcile();
    });
    _recordsRead = read;
    try {
      return await _readScope.wait<List<DeviceSyncRecord>?>(
        read,
        _downloadProbeTimeout,
        onClosed: () => null,
      );
    } on TimeoutException {
      _reconcilePending = true;
      rethrow;
    }
  }

  Future<void> _reloadClockDeferred() async {
    if (_closed) return;
    await start();
    if (_closed) return;
    if (_reconcileWork != null || _recordsRead != null) {
      throw const _CloudDeferredInventoryBusy();
    }
    final remote = await _readReconcileRecords();
    if (_closed) return;
    if (remote == null) throw const _CloudDeferredInventoryBusy();
    await _serialized(() => _reconcile(remote));
  }

  void _recordSyncFailure(Object error, StackTrace stack) {
    if (error is CloudServiceClosed) return;
    errorJournal.record(
      kind: 'cloud-reconcile',
      error: error,
      stack: stack,
      atMs: _now().millisecondsSinceEpoch,
    );
  }

  Future<void> _reconcile(List<DeviceSyncRecord> remote) async {
    if (_closed) return;
    final beforeRows = _indexRows().toList();
    final beforeFolders = _folders.values.toList();

    final mergedEvents = [
      for (final item in beforeRows) item.toEvent(),
      for (final folder in beforeFolders) folder.toEvent(),
      for (final row in remote) row.event,
    ];
    final mergedItems = foldCloudItems(mergedEvents);
    final mergedHeads = foldCloudNoteHeads(mergedEvents);
    final mergedFolders = foldCloudFolders(mergedEvents);
    // A metadata-only rewrite (folder move) can win the LWW row while a
    // concurrent edit advanced the note DAG past the rewritten cid. When no
    // head carries the winner's cid anymore, promote the top head — keeping
    // the winner's folder choice — so displayed content never regresses
    // behind the DAG. One round converges: the promoted row then IS a head.
    for (final entry in mergedHeads.entries) {
      final winner = mergedItems[entry.key];
      final heads = entry.value;
      if (winner == null ||
          winner.deleted ||
          winner.kind != CloudItemKind.note ||
          heads.isEmpty ||
          heads.any((head) => head.contentId == winner.contentId)) {
        continue;
      }
      mergedItems[entry.key] = heads.first.movedToFolder(
        winner.folderId,
        _nextTimestamp(),
      );
    }
    await _commitIndex(
      items: mergedItems,
      noteHeads: mergedHeads,
      tombstones: foldCloudTombstones(mergedEvents),
      folders: mergedFolders,
    );
    if (_closed) return;

    final mergedClaims = foldCloudReplicaClaims([
      for (final claim in _claims.values)
        (event: claim.toEvent(), author: claim.deviceId),
      ...remote,
    ]);
    _claims
      ..clear()
      ..addAll(mergedClaims);
    // Retire claims about content no surviving revision references. The cid is
    // part of the claim key, so a new revision mints a new key and the old
    // claim wins its own key forever — the device log grew to thousands of
    // rows for a handful of objects. The backfill below re-posts anything
    // still held here, so pruning the signed log alone would achieve nothing.
    // Fail-closed on an item this device has never seen a revision for — a
    // claim can arrive before the row that explains it.
    _claims.removeWhere(
      (_, claim) =>
          _items.containsKey(claim.itemId) &&
          !_cloudReferencesContent(claim.contentId),
    );
    _uncommittedClaims.removeWhere((key) => !_claims.containsKey(key));
    try {
      await _saveClaims();
    } catch (error, stack) {
      // The index is already durable. Claims can be repaired separately.
      _recordSyncFailure(error, stack);
    }
    if (_closed) return;

    // Keep claims for unresolved note heads. Withdraw the claim for a prior
    // revision once the merged DAG no longer references it.
    for (final previous in beforeRows) {
      if (!previous.deleted && !_cloudReferencesContent(previous.contentId)) {
        await _retireLocalClaimBestEffort(previous);
      }
    }

    // Backfill rows created while this was a solo device. A row already in the
    // signed group log is not posted again, so group change notifications do
    // not create an emit loop.
    final remoteBodies = {for (final row in remote) row.event.toBody()};
    for (final item in _indexRows()) {
      if (!remoteBodies.contains(item.toEvent().toBody())) {
        _postItemBestEffort(item);
      }
    }
    for (final folder in _folders.values) {
      if (!remoteBodies.contains(folder.toEvent().toBody())) {
        _postFolderBestEffort(folder);
      }
    }
    for (final claim in _claims.values) {
      if (claim.deviceId == _sync.selfId &&
          !_uncommittedClaims.contains(claim.key) &&
          !remoteBodies.contains(claim.toEvent().toBody())) {
        _postClaimBestEffort(claim);
      }
    }
    _emit();
    _autoReplicate();
  }

  /// A requested target folder, degraded to the root when it is not (or no
  /// longer) alive: a create/import must not fail because another device
  /// deleted the folder a moment ago.
  String? _liveFolderOrNull(String? folderId) {
    if (folderId == null) return null;
    final folder = _folders[folderId];
    return folder != null && !folder.deleted ? folderId : null;
  }

  /// Store one content blob and its optional preview, then return their
  /// identities so the caller can attach them to a row.
  ///
  /// Shared by [importContent], which mints a new row, and [replaceContent],
  /// which advances an existing one. Keeping the two endings apart matters:
  /// minting a fresh item for every edit would break the replica claims, the
  /// version history and any share link pointing at the file.
  Future<T> _ingestBlob<T>({
    required Future<T> Function(ContentManifest, String?) publish,
    required String name,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readRange,
    Uint8List? thumbnail,
    String? expectedContentId,
    int? pieceSize,
    void Function()? onRepairProgress,
  }) async {
    // The source is owned by the caller and may stall independently of the
    // vault. A late result must never resume a write after close.
    Future<Uint8List> readSource(int offset, int length) async {
      if (_closed) throw const CloudServiceClosed();
      final pending = Completer<Uint8List>();
      _importReads.add(pending);
      unawaited(
        Future.sync(() => readRange(offset, length)).then<void>(
          (bytes) {
            if (!pending.isCompleted) pending.complete(bytes);
          },
          onError: (Object error, StackTrace stack) {
            if (!pending.isCompleted) pending.completeError(error, stack);
          },
        ),
      );
      try {
        final bytes = await pending.future.timeout(const Duration(seconds: 30));
        if (_closed) throw const CloudServiceClosed();
        return bytes;
      } finally {
        _importReads.remove(pending);
      }
    }

    final manifest = await ContentManifest.fromReader(
      name: name,
      size: size,
      readRange: readSource,
      pieceSize: pieceSize ?? ContentManifest.adaptivePieceSize(size),
      chunkBytes: _wireChunkBytes,
    );
    if (_closed) throw const CloudServiceClosed();
    if (expectedContentId != null && manifest.contentId != expectedContentId) {
      throw const CloudFileIntegrityFailure();
    }
    final preview =
        thumbnail != null &&
            thumbnail.isNotEmpty &&
            thumbnail.length <= maxThumbnailBytes
        ? ContentManifest.fromBytes('thumb', thumbnail)
        : null;
    return withSharedContentPin(_storage, manifest.contentId, () async {
      final cid = manifest.contentId;
      final restoring = expectedContentId != null;
      if (restoring && manifest.pieceCount > 0) {
        // A small incomplete file may already have a streamed layout on
        // either tier. Repair the existing pieces, not a competing whole
        // file record. The full source was authenticated above; reread only
        // the pieces actually needed to repair the stored copy.
        await _restoreVerifiedContent(manifest, readSource, onRepairProgress);
      } else if (!await withSharedContentWrite(
        _storage,
        cid,
        () => _storage.hasFile(cid),
      )) {
        // Keep the small-file index compact and large-file memory bounded.
        // Read outside the write lane, with the content pinned for collection.
        if (size <= kMaxStoredFileBytes) {
          final bytes = await readSource(0, size);
          if (!manifest.verifyWhole(bytes)) {
            throw StateError('source changed while importing');
          }
          await withSharedContentWrite(_storage, cid, () async {
            if (_closed) throw const CloudServiceClosed();
            if (!await _storage.hasFile(cid)) {
              await _storage.storeFile(cid, bytes, name: name);
            }
          });
        } else {
          var piece = 0;
          while (piece < manifest.pieceCount) {
            final batch = <(int, Uint8List)>[];
            var batchBytes = 0;
            while (piece < manifest.pieceCount) {
              final length = manifest.pieceLength(piece);
              if (batch.isNotEmpty && batchBytes + length > _ingestBatchBytes) {
                break;
              }
              // Freeze each verified piece before asking the source for
              // another range: a RangeSource may reuse its read buffer.
              final bytes = Uint8List.fromList(
                await readSource(piece * manifest.pieceSize, length),
              );
              if (!manifest.verifyPiece(piece, bytes)) {
                throw StateError('source changed while importing piece $piece');
              }
              batch.add((piece, bytes));
              batchBytes += length;
              piece++;
            }
            await withSharedContentWrite(_storage, cid, () async {
              if (_closed) throw const CloudServiceClosed();
              // For an on-disk blob, hasFile enumerates the piece directory.
              // Once per piece gave large imports a quadratic scan cost.
              // Keep the existing complete-blob protection under the same
              // shared gate, but do it once for this bounded batch. Source
              // reads remain outside the gate, so a stuck reader cannot
              // prevent another import of the same content.
              if (!await _storage.hasFile(cid)) {
                for (final (index, bytes) in batch) {
                  if (_closed) throw const CloudServiceClosed();
                  await _storage.storeFilePiece(
                    cid,
                    index,
                    manifest.pieceCount,
                    manifest.pieceSize,
                    manifest.size,
                    bytes,
                    name: name,
                  );
                }
              }
            });
          }
        }
      }
      return withSharedContentWrite(_storage, cid, () async {
        if (_closed) throw const CloudServiceClosed();
        if (!await _storage.hasFile(cid)) {
          throw StateError('cloud content is incomplete before publication');
        }
        if (!restoring ||
            await _cloudProbe((
                  'manifest',
                  cid,
                  size,
                ), () => _matchingManifest(cid, size)) ==
                null) {
          final manifestId = '$_manifestPrefix$cid';
          await _storage.storeFile(
            manifestId,
            Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
            name: 'cloud-manifest',
          );
        }
        // Stored as its own content object, addressed by its own hash: two
        // imports of the same picture then share one preview, and it travels
        // by the same path as any other content instead of needing one of its
        // own. Oversized input is dropped rather than stored — a "preview"
        // that rivals the file it previews is not one.
        if (preview != null && thumbnail != null) {
          if (!await _storage.hasFile(preview.contentId)) {
            await _storage.storeFile(
              preview.contentId,
              thumbnail,
              name: 'cloud-thumb',
            );
          }
          // Serving the preview after a restart also requires its manifest.
          await _storage.storeFile(
            '$_manifestPrefix${preview.contentId}',
            Uint8List.fromList(utf8.encode(jsonEncode(preview.toJson()))),
            name: 'cloud-manifest',
          );
        }
        return publish(manifest, preview?.contentId);
      }, previewId: preview?.contentId);
    });
  }

  /// Authenticate existing pieces in bounded batches, then read only the
  /// missing or damaged ones from the already authenticated mirror. Reading
  /// the mirror outside the write lane lets other producers of the same CID
  /// continue even if the selected filesystem source stalls.
  Future<void> _restoreVerifiedContent(
    ContentManifest manifest,
    Future<Uint8List> Function(int offset, int length) readSource,
    void Function()? onProgress,
  ) async {
    final cid = manifest.contentId;
    var first = 0;
    while (first < manifest.pieceCount) {
      var end = first;
      var batchBytes = 0;
      while (end < manifest.pieceCount) {
        final length = manifest.pieceLength(end);
        if (end > first && batchBytes + length > _ingestBatchBytes) break;
        batchBytes += length;
        end++;
      }
      final start = first * manifest.pieceSize;
      final missing = await withSharedContentWrite(_storage, cid, () async {
        if (_closed) throw const CloudServiceClosed();
        final stored = await _probeRange(cid, start, batchBytes);
        final whole = stored != null && stored.length == batchBytes
            ? stored
            : null;
        final bad = <int>[];
        for (var index = first; index < end; index++) {
          if (_closed) throw const CloudServiceClosed();
          final offset = index * manifest.pieceSize;
          final length = manifest.pieceLength(index);
          final existing = whole != null
              ? Uint8List.sublistView(
                  whole,
                  offset - start,
                  offset - start + length,
                )
              : (end == first + 1
                    ? stored
                    : await _probeRange(cid, offset, length));
          if (existing == null || !manifest.verifyPiece(index, existing)) {
            bad.add(index);
          }
        }
        return bad;
      });
      // This is actual verified work, including batches which needed no
      // reads from the mirror. It prevents an idle deadline from expiring
      // during a long healthy prefix while still bounding a stalled read.
      onProgress?.call();
      final repairs = <(int, Uint8List)>[];
      for (final index in missing) {
        final bytes = Uint8List.fromList(
          await readSource(
            index * manifest.pieceSize,
            manifest.pieceLength(index),
          ),
        );
        if (!manifest.verifyPiece(index, bytes)) {
          throw const CloudFileIntegrityFailure();
        }
        repairs.add((index, bytes));
      }
      if (repairs.isNotEmpty) {
        await withSharedContentWrite(_storage, cid, () async {
          for (final (index, bytes) in repairs) {
            if (_closed) throw const CloudServiceClosed();
            final offset = index * manifest.pieceSize;
            // Another producer may have completed the piece while the mirror
            // was read. Preserve it if it now authenticates.
            final existing = await _probeRange(cid, offset, bytes.length);
            if (existing != null && manifest.verifyPiece(index, existing)) {
              continue;
            }
            if (_closed) throw const CloudServiceClosed();
            // The ordinary streamed in-volume writer treats an existing
            // pointer as complete; the verified path can replace it.
            await _storage.storeVerifiedFilePiece(manifest, index, bytes);
            final repaired = await _probeRange(cid, offset, bytes.length);
            if (repaired == null || !manifest.verifyPiece(index, repaired)) {
              throw const CloudFileIntegrityFailure();
            }
          }
        });
        onProgress?.call();
      }
      first = end;
    }
  }

  Future<CloudItem> importContent({
    required String name,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readRange,
    String? mime,
    String? folderId,
    Uint8List? thumbnail,
    void Function()? beforePublish,
  }) async {
    await start();
    if (name.isEmpty || name.length > 512 || size < 0 || size > (1 << 50)) {
      throw ArgumentError('invalid cloud object name/size');
    }
    return _trackImport(
      _ingestBlob(
        name: name,
        size: size,
        readRange: readRange,
        thumbnail: thumbnail,
        publish: (manifest, thumbId) => _serialized(() async {
          beforePublish?.call();
          final now = _nextTimestamp();
          final item = CloudItem(
            id: _newId().replaceAll(RegExp('[^A-Za-z0-9_-]'), '_'),
            kind: CloudItemKind.file,
            name: name,
            contentId: manifest.contentId,
            size: size,
            mime: mime,
            createdAtMs: now,
            modifiedAtMs: now,
            revision: 1,
            deleted: false,
            folderId: _liveFolderOrNull(folderId),
            thumbContentId: thumbId,
          );
          // Only shared GC may release the ingested content if publication fails.
          // A chat or group may already own the same bytes and manifest.
          await _commitItem(item);
          await _postLocalItem(item);
          await _claimLocalContentBestEffort(item);
          _emit();
          return item;
        }),
      ),
    );
  }

  /// Replace the CONTENT of an existing file, keeping the row.
  ///
  /// The distinction from [importContent] is the whole point: a folder mirror
  /// re-uploads a file every time someone edits it, and minting a fresh item
  /// each time would break the replica claims that say who holds it, the
  /// version history, and any share link already handed out. So the id, the
  /// creation time and the folder survive; the content id, size and revision
  /// advance.
  ///
  /// Refuses on a non-file row: notes carry a DAG and go through
  /// [saveTextNote], which preserves their branches.
  Future<CloudItem> replaceContent({
    required String itemId,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readRange,
    String? mime,
    Uint8List? thumbnail,
    void Function()? beforePublish,
  }) async {
    await start();
    if (size < 0 || size > (1 << 50)) {
      throw ArgumentError('invalid cloud object size');
    }
    CloudItem currentFile() {
      final current = _items[itemId];
      if (current == null || current.deleted) {
        throw StateError('no such cloud item: $itemId');
      }
      if (current.kind != CloudItemKind.file) {
        throw StateError('replaceContent is for files; use saveTextNote');
      }
      return current;
    }

    final original = currentFile();
    return _trackImport(
      _ingestBlob(
        name: original.name,
        size: size,
        readRange: readRange,
        thumbnail: thumbnail,
        publish: (manifest, thumbId) => _serialized(() async {
          final current = currentFile();
          if (current.contentId != original.contentId &&
              current.contentId != manifest.contentId) {
            throw CloudEditConflict(current);
          }
          beforePublish?.call();
          final now = _nextTimestamp();
          final updated = CloudItem(
            id: current.id,
            kind: CloudItemKind.file,
            name: current.name,
            contentId: manifest.contentId,
            size: size,
            mime: mime ?? current.mime,
            createdAtMs: current.createdAtMs,
            modifiedAtMs: now,
            revision: current.revision + 1,
            deleted: false,
            folderId: current.folderId,
            thumbContentId: thumbId ?? current.thumbContentId,
          );
          await _commitItem(updated);
          await _postLocalItem(updated);
          await _claimLocalContentBestEffort(updated);
          // Withdraw this item's claim for the superseded revision. Its bytes may
          // still be shared with another item or a chat.
          if (current.contentId != manifest.contentId) {
            await _retireLocalClaimBestEffort(current);
          }
          _emit();
          return updated;
        }),
      ),
    );
  }

  /// Create or replace one private text note. The body is an immutable
  /// content-addressed blob; the logical row advances with optimistic
  /// revision checking so an editor cannot silently overwrite a newer device
  /// update. Callers may retry against [CloudEditConflict.current] after an
  /// explicit merge choice.
  Future<CloudItem> saveTextNote({
    String? itemId,
    required String title,
    required String body,
    int? expectedRevision,
    String? expectedContentId,
    Iterable<String>? mergeParentContentIds,
    String? folderId,
  }) async {
    await start();
    final normalizedTitle = title.trim();
    final bytes = Uint8List.fromList(utf8.encode(body));
    if (normalizedTitle.isEmpty || normalizedTitle.length > 512) {
      throw ArgumentError('invalid note title');
    }
    if (bytes.length > maxTextNoteBytes) {
      throw ArgumentError('note body is too large');
    }
    return _serialized(() async {
      CloudItem? previous;
      var previousHeads = const <CloudItem>[];
      if (itemId != null) {
        previous = _items[itemId];
        if (previous == null || previous.deleted) {
          throw StateError('note no longer exists');
        }
        if (previous.kind != CloudItemKind.note) {
          throw StateError('cloud item is not a note');
        }
        if (expectedRevision == null ||
            expectedContentId == null ||
            previous.revision != expectedRevision ||
            previous.contentId != expectedContentId) {
          throw CloudEditConflict(previous);
        }
        previousHeads = noteHeads(previous);
      } else if (expectedRevision != null || expectedContentId != null) {
        throw ArgumentError('new note cannot have an expected version');
      } else if (mergeParentContentIds != null) {
        throw ArgumentError('new note cannot merge existing parents');
      }

      final manifest = ContentManifest.fromBytes(normalizedTitle, bytes);
      final availableParents = {
        for (final head in previousHeads) head.contentId!: head,
      };
      final requestedParents = mergeParentContentIds == null
          ? [if (previous?.contentId != null) previous!.contentId!]
          : mergeParentContentIds.toSet().toList();
      if (requestedParents.length > CloudItem.maxNoteParents ||
          requestedParents.any((cid) => !availableParents.containsKey(cid)) ||
          (previous != null &&
              !requestedParents.contains(previous.contentId))) {
        throw CloudEditConflict(previous!);
      }
      final encodedParents = [
        for (final cid in requestedParents)
          if (cid != manifest.contentId) cid,
      ]..sort();
      final manifestId = '$_manifestPrefix${manifest.contentId}';
      final id = itemId ?? _newId().replaceAll(RegExp('[^A-Za-z0-9_-]'), '_');
      final now = _nextTimestamp();
      final parentRevision = availableParents.values.fold<int>(
        previous?.revision ?? 0,
        (highest, item) => item.revision > highest ? item.revision : highest,
      );
      final note = CloudItem(
        id: id,
        kind: CloudItemKind.note,
        name: normalizedTitle,
        contentId: manifest.contentId,
        size: bytes.length,
        mime: 'text/plain; charset=utf-8',
        createdAtMs: previous?.createdAtMs ?? now,
        modifiedAtMs: now,
        revision: parentRevision + 1,
        deleted: false,
        // An edit must keep the note where it lives; only a brand-new note
        // takes the caller's (still-live) target folder.
        folderId: previous != null
            ? previous.folderId
            : _liveFolderOrNull(folderId),
        parentContentIds: List.unmodifiable(encodedParents),
      );
      if (!await _storage.hasFile(manifest.contentId)) {
        await _storage.storeFile(
          manifest.contentId,
          bytes,
          name: normalizedTitle,
        );
      }
      if (!await _storage.hasFile(manifestId)) {
        await _storage.storeFile(
          manifestId,
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
          name: 'cloud-manifest',
        );
      }
      await _commitItem(note, heads: _updatedNoteHeads(note, previousHeads));

      await _postLocalItem(note);
      for (final old in previousHeads) {
        if (!_cloudReferencesContent(old.contentId)) {
          await _retireLocalClaimBestEffort(old);
        }
      }
      await _claimLocalContentBestEffort(note);
      _emit();
      return note;
    });
  }

  List<CloudItem> noteHeads(CloudItem item) {
    if (item.kind != CloudItemKind.note || item.deleted) return const [];
    final heads = _noteHeads[item.id];
    if (heads == null || heads.isEmpty) return [item];
    return List.unmodifiable(heads);
  }

  List<CloudItem> _updatedNoteHeads(CloudItem note, List<CloudItem> previous) =>
      foldCloudNoteHeads([
        for (final head in previous) head.toEvent(),
        note.toEvent(),
      ])[note.id] ??
      [note];

  Future<CloudItem?> localNoteHead(CloudItem item) async {
    if (item.kind != CloudItemKind.note || item.deleted) return null;
    for (final head in noteHeads(item)) {
      if (head.contentId != null && await _storage.hasFile(head.contentId!)) {
        return head;
      }
    }
    return null;
  }

  Future<String> loadTextNote(CloudItem item) async {
    await start();
    if (item.deleted || item.kind != CloudItemKind.note) {
      throw StateError('cloud item is not a live note');
    }
    if (item.contentId == null || item.size > maxTextNoteBytes) {
      throw StateError('invalid note content');
    }
    if (!await ensureLocal(item)) {
      throw StateError('note content is unavailable');
    }
    final bytes = await _storage.loadFile(item.contentId!);
    if (bytes == null || bytes.length != item.size) {
      throw StateError('note content is unavailable');
    }
    final manifest = ContentManifest.fromBytes(item.name, bytes);
    if (manifest.contentId != item.contentId) {
      await _serialized(() async {
        if (_isReplicaTarget(item)) await _setLocalClaim(item, present: false);
      });
      throw StateError('note content failed integrity verification');
    }
    return utf8.decode(bytes, allowMalformed: false);
  }

  int _lastTimestamp = 0;
  int _nextTimestamp() {
    final now = _now().millisecondsSinceEpoch;
    _lastTimestamp = now > _lastTimestamp ? now : _lastTimestamp + 1;
    return _lastTimestamp;
  }

  /// Delete [itemId] into the trash.
  ///
  /// The tombstone is written exactly as before, so the row leaves every
  /// listing, share and public link at once and every other device sees the
  /// deletion immediately. Only the physical scrub is deferred: the bytes stay
  /// reachable through the trash entry until [purgeItem] or [emptyTrash]
  /// releases them, which is what makes [restoreItem] possible.
  Future<void> deleteItem(
    String itemId, {
    void Function()? beforeMutation,
  }) async {
    await start();
    await _serialized(() async {
      beforeMutation?.call();
      final current = _items[itemId];
      if (current == null || current.deleted) return;
      final heads = noteHeads(current);
      var newestKnownRevision = _tombstones[itemId]?.revision ?? 0;
      for (final head in heads) {
        if (head.revision > newestKnownRevision) {
          newestKnownRevision = head.revision;
        }
      }
      final tombstone = current.tombstone(
        _nextTimestamp(),
        newestKnownRevision: newestKnownRevision,
      );
      final trash = Map.of(_trash);
      // Only rows that actually own bytes go to the trash. A row with no
      // content id has nothing to preserve, and writing one would put a
      // `cid: null` row into the materialized index -- which the storage
      // content collector reads fail-closed, disabling the sweep outright.
      if (current.contentId != null) {
        trash[itemId] = CloudTrashEntry(
          item: current,
          trashedAtMs: _nextTimestamp(),
          alternateHeads: [
            for (final head in heads)
              if (head.contentId != current.contentId) head,
          ],
        );
      }
      final overflowing = _trimTrash(trash);
      await _commitItem(tombstone, trash: trash);
      await _postLocalItem(tombstone);
      for (final entry in overflowing) {
        await _retireTrashClaims(entry);
      }
      _emit();
    });
  }

  /// Rows deleted on this device and not yet released, newest first.
  Future<List<CloudTrashEntry>> trashedItems() async {
    await start();
    final entries = _trash.values.toList()
      ..sort((left, right) => right.trashedAtMs.compareTo(left.trashedAtMs));
    return List.unmodifiable(entries);
  }

  /// Undo the deletion of [itemId]; false when the trash no longer holds it.
  Future<bool> restoreItem(String itemId) async {
    await start();
    return _serialized(() async {
      final entry = _trash[itemId];
      if (entry == null) return false;
      final current = _items[itemId];
      final otherHeads = {
        for (final head in entry.alternateHeads) head.contentId!: head,
        if (entry.item.kind == CloudItemKind.note && current != null)
          for (final head in noteHeads(current))
            if (head.contentId != entry.item.contentId) head.contentId!: head,
      };
      var floor = _tombstones[itemId]?.revision ?? 0;
      if (current != null && current.revision > floor) floor = current.revision;
      if (entry.item.revision > floor) floor = entry.item.revision;
      for (final version in otherHeads.values) {
        if (version.revision > floor) floor = version.revision;
      }
      // All branches start above the tombstone at the same revision. The
      // displayed branch gets the last timestamp so it stays the winner.
      if (current != null && current.modifiedAtMs > _lastTimestamp) {
        _lastTimestamp = current.modifiedAtMs;
      }
      final tombstone = _tombstones[itemId];
      if (tombstone != null && tombstone.modifiedAtMs > _lastTimestamp) {
        _lastTimestamp = tombstone.modifiedAtMs;
      }
      final alternates = [
        for (final head in otherHeads.values)
          head.restoredAs(floor + 1, _nextTimestamp()),
      ];
      final restored = entry.item.restoredAs(floor + 1, _nextTimestamp());
      await _commitItem(
        restored,
        heads: restored.kind == CloudItemKind.note
            ? [restored, ...alternates]
            : null,
        trash: Map.of(_trash)..remove(itemId),
      );
      for (final head in alternates) {
        _postItemBestEffort(head);
      }
      await _postLocalItem(restored);
      _emit();
      return true;
    });
  }

  /// Release [itemId] from the trash for good, scrubbing bytes nothing else
  /// references. False when the trash no longer holds it.
  Future<bool> purgeItem(String itemId) async {
    await start();
    return _serialized(() async {
      final entry = _trash[itemId];
      if (entry == null) return false;
      // The persisted index must release the trash entry before shared GC can
      // collect its bytes.
      await _commitIndex(trash: Map.of(_trash)..remove(itemId));
      await _retireTrashClaims(entry);
      _emit();
      return true;
    });
  }

  /// Release everything in the trash. Returns how many rows were released.
  Future<int> emptyTrash() async {
    await start();
    return _serialized(() async {
      if (_trash.isEmpty) return 0;
      final released = _trash.values.toList();
      await _commitIndex(trash: {});
      for (final entry in released) {
        await _retireTrashClaims(entry);
      }
      _emit();
      return released.length;
    });
  }

  Future<void> _retireTrashClaims(CloudTrashEntry entry) async {
    for (final version in entry.preservedVersions) {
      if (!_isReplicaTarget(version)) {
        await _retireLocalClaimBestEffort(version);
      }
    }
  }

  /// Oldest entries beyond [_maxTrashEntries], removed from the map and
  /// returned so the caller can scrub them after the index has been saved.
  List<CloudTrashEntry> _trimTrash(Map<String, CloudTrashEntry> trash) {
    if (trash.length <= _maxTrashEntries) return const [];
    final ordered = trash.values.toList()
      ..sort((left, right) => left.trashedAtMs.compareTo(right.trashedAtMs));
    final overflow = ordered.take(trash.length - _maxTrashEntries).toList();
    for (final entry in overflow) {
      trash.remove(entry.item.id);
    }
    return overflow;
  }

  static const _maxLiveFolders = 512;

  /// Live folders, name-sorted. Folders are flat in v1 (a deliberate
  /// low-regret scope choice; the event vocabulary can grow a parent later).
  List<CloudFolder> listFolders() {
    final folders = [
      for (final folder in _folders.values)
        if (!folder.deleted) folder,
    ];
    folders.sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.id.compareTo(b.id);
    });
    return folders;
  }

  Stream<List<CloudFolder>> watchFolders() async* {
    await start();
    yield listFolders();
    await for (final _ in _changes.stream) {
      yield listFolders();
    }
  }

  /// Nearest LIVE folder on the parent chain starting at [startId] (which
  /// may itself be live), or null for the root. Dead folders are walked
  /// through, so deleting a folder lifts its contents to the closest living
  /// ancestor; a dangling id, an over-deep chain or a revisit lands at the
  /// root. Pure view-time resolution — no rows are ever rewritten.
  String? _nearestLiveAncestor(String? startId) {
    var current = startId;
    final visited = <String>{};
    while (current != null) {
      if (!visited.add(current) || visited.length > 128) return null;
      final folder = _folders[current];
      if (folder == null) return null;
      if (!folder.deleted) return current;
      current = folder.parentId;
    }
    return null;
  }

  /// Where the item renders: the nearest live ancestor of its folder chain
  /// (the folder itself while alive), otherwise the root. Resolution lives
  /// here instead of rewriting item rows on folder delete, so a delete can
  /// never LWW-clobber a concurrent edit.
  String? effectiveFolderId(CloudItem item) =>
      _nearestLiveAncestor(item.folderId);

  /// The effective display parent of every LIVE folder: its nearest live
  /// ancestor, with one deterministic exception — a cross-device merge can
  /// weave live folders into a parent CYCLE, unreachable from the root.
  /// Each such cycle is broken by promoting its smallest folder id to the
  /// root, so every device renders the same tree and no subtree can vanish.
  Map<String, String?> effectiveFolderParents() {
    final parents = <String, String?>{
      for (final folder in _folders.values)
        if (!folder.deleted) folder.id: _nearestLiveAncestor(folder.parentId),
    };
    Set<String> reachable() {
      final childrenOf = <String?, List<String>>{};
      parents.forEach(
        (id, parent) => childrenOf.putIfAbsent(parent, () => []).add(id),
      );
      final seen = <String>{};
      final queue = <String?>[null];
      while (queue.isNotEmpty) {
        for (final child in childrenOf[queue.removeLast()] ?? const []) {
          if (seen.add(child)) queue.add(child);
        }
      }
      return seen;
    }

    for (var guard = 0; guard <= parents.length; guard++) {
      final unreachable = parents.keys.toSet()..removeAll(reachable());
      if (unreachable.isEmpty) break;
      // An unreachable region contains exactly one cycle: every node in it
      // has a non-null effective parent that is itself unreachable, so a
      // walk from any member must revisit. Promote the cycle's smallest id.
      var cursor = unreachable.first;
      final trail = <String>[];
      final seen = <String>{};
      while (seen.add(cursor)) {
        trail.add(cursor);
        cursor = parents[cursor]!;
      }
      final cycle = trail.sublist(trail.indexOf(cursor));
      final promoted = cycle.reduce((a, b) => a.compareTo(b) < 0 ? a : b);
      parents[promoted] = null;
    }
    return parents;
  }

  /// Live folders rendered directly under [parentId] (null = root),
  /// name-sorted. Uses [effectiveFolderParents], so children of deleted
  /// folders and cycle members surface deterministically.
  List<CloudFolder> childFolders(String? parentId) =>
      folderChildrenIndex()[parentId] ?? const [];

  /// The whole resolved tree in one pass: effective parent → name-sorted
  /// children. Tree walks (pickers, breadcrumb building) should use this
  /// instead of calling [childFolders] per node, which would recompute the
  /// cycle-broken parent map once per visited folder.
  Map<String?, List<CloudFolder>> folderChildrenIndex() {
    final parents = effectiveFolderParents();
    final index = <String?, List<CloudFolder>>{};
    for (final folder in _folders.values) {
      if (folder.deleted) continue;
      index.putIfAbsent(parents[folder.id], () => []).add(folder);
    }
    for (final children in index.values) {
      children.sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName != 0 ? byName : a.id.compareTo(b.id);
      });
    }
    return index;
  }

  /// Breadcrumb chain from the root down to [folderId] (inclusive); empty
  /// when the folder is not alive.
  List<CloudFolder> folderPath(String folderId) {
    final folder = _folders[folderId];
    if (folder == null || folder.deleted) return const [];
    final parents = effectiveFolderParents();
    final path = <CloudFolder>[];
    String? current = folderId;
    while (current != null && path.length <= _folders.length) {
      final node = _folders[current];
      if (node == null || node.deleted) break;
      path.add(node);
      current = parents[current];
    }
    return path.reversed.toList();
  }

  Future<CloudFolder> createFolder(
    String name, {
    String? parentId,
    void Function()? beforeMutation,
  }) async {
    await start();
    final normalized = name.trim();
    if (normalized.isEmpty || normalized.length > 512) {
      throw ArgumentError('invalid folder name');
    }
    return _serialized(() async {
      beforeMutation?.call();
      if (listFolders().length >= _maxLiveFolders) {
        throw StateError('too many folders');
      }
      final now = _nextTimestamp();
      final folder = CloudFolder(
        id: _newId().replaceAll(RegExp('[^A-Za-z0-9_-]'), '_'),
        name: normalized,
        createdAtMs: now,
        modifiedAtMs: now,
        revision: 1,
        deleted: false,
        // A parent that died between pick and write degrades to the root:
        // creation must not fail on a remote race.
        parentId: _liveFolderOrNull(parentId),
      );
      await _commitFolder(folder);
      return folder;
    });
  }

  Future<CloudFolder> renameFolder(String folderId, String name) async {
    await start();
    final normalized = name.trim();
    if (normalized.isEmpty || normalized.length > 512) {
      throw ArgumentError('invalid folder name');
    }
    return _serialized(() async {
      final current = _folders[folderId];
      if (current == null || current.deleted) {
        throw StateError('folder no longer exists');
      }
      final renamed = CloudFolder(
        id: current.id,
        name: normalized,
        createdAtMs: current.createdAtMs,
        modifiedAtMs: _nextTimestamp(),
        revision: current.revision + 1,
        deleted: false,
        // A rename must keep the folder where it lives.
        parentId: current.parentId,
      );
      await _commitFolder(renamed);
      return renamed;
    });
  }

  /// Move a folder under [parentId] (null = root). Refused into itself or
  /// its own subtree — the LOCAL guard; a cycle formed by a concurrent
  /// remote move is broken deterministically by [effectiveFolderParents].
  Future<CloudFolder> moveFolder(String folderId, String? parentId) async {
    await start();
    return _serialized(() async {
      final current = _folders[folderId];
      if (current == null || current.deleted) {
        throw StateError('folder no longer exists');
      }
      if (parentId != null) {
        final target = _folders[parentId];
        if (target == null || target.deleted) {
          throw StateError('target folder no longer exists');
        }
        if (parentId == folderId) {
          throw ArgumentError('cannot move a folder into itself');
        }
        final parents = effectiveFolderParents();
        for (
          String? cursor = parentId;
          cursor != null;
          cursor = parents[cursor]
        ) {
          if (cursor == folderId) {
            throw ArgumentError('cannot move a folder into its own subtree');
          }
        }
      }
      if (current.parentId == parentId) return current;
      final moved = CloudFolder(
        id: current.id,
        name: current.name,
        createdAtMs: current.createdAtMs,
        modifiedAtMs: _nextTimestamp(),
        revision: current.revision + 1,
        deleted: false,
        parentId: parentId,
      );
      await _commitFolder(moved);
      return moved;
    });
  }

  /// Tombstone the folder only. Contained items keep their rows untouched and
  /// surface in the root via [effectiveFolderId] — nothing is deleted or
  /// rewritten, so this cannot race a concurrent edit of any document.
  Future<void> deleteFolder(String folderId) async {
    await start();
    await _serialized(() async {
      final current = _folders[folderId];
      if (current == null || current.deleted) return;
      final tombstone = current.tombstone(_nextTimestamp());
      await _commitFolder(tombstone);
    });
  }

  /// Move one document into [folderId] (null = root). Metadata-only LWW
  /// rewrite: revision and content stay untouched.
  Future<CloudItem> moveItemToFolder(
    String itemId,
    String? folderId, {
    void Function()? beforeMutation,
  }) async {
    await start();
    return _serialized(() async {
      beforeMutation?.call();
      final current = _items[itemId];
      if (current == null || current.deleted) {
        throw StateError('cloud item no longer exists');
      }
      if (folderId != null) {
        final folder = _folders[folderId];
        if (folder == null || folder.deleted) {
          throw StateError('folder no longer exists');
        }
      }
      if (current.folderId == folderId) return current;
      final moved = current.movedToFolder(folderId, _nextTimestamp());
      await _commitItem(
        moved,
        heads: moved.kind == CloudItemKind.note
            ? _updatedNoteHeads(moved, noteHeads(current))
            : null,
      );
      await _postLocalItem(moved);
      _emit();
      return moved;
    });
  }

  /// Rename one FILE row. Notes are renamed through the note editor (their
  /// title is part of the content-addressed body), so this refuses every
  /// non-file kind. Like [moveItemToFolder] this is a metadata-only LWW
  /// rewrite: revision and content stay untouched, so an open viewer keeps
  /// its optimistic check and a concurrent edit can never be clobbered.
  Future<CloudItem> renameItem(
    String itemId,
    String newName, {
    void Function()? beforeMutation,
  }) async {
    await start();
    final normalized = newName.trim();
    if (normalized.isEmpty || normalized.length > 512) {
      throw ArgumentError('invalid cloud item name');
    }
    return _serialized(() async {
      beforeMutation?.call();
      final current = _items[itemId];
      if (current == null || current.deleted) {
        throw StateError('cloud item no longer exists');
      }
      if (current.kind != CloudItemKind.file) {
        throw StateError('only files can be renamed');
      }
      if (current.name == normalized) return current;
      final renamed = CloudItem(
        id: current.id,
        kind: current.kind,
        name: normalized,
        contentId: current.contentId,
        size: current.size,
        mime: current.mime,
        createdAtMs: current.createdAtMs,
        modifiedAtMs: _nextTimestamp(),
        revision: current.revision,
        deleted: false,
        // A rename must keep the file where it lives — and looking the same.
        folderId: current.folderId,
        thumbContentId: current.thumbContentId,
        parentContentIds: current.parentContentIds,
      );
      await _commitItem(renamed);
      await _postLocalItem(renamed);
      _emit();
      return renamed;
    });
  }

  /// Build the current listing tree of a folder for a bearer share: its live
  /// subfolders recurse, and every locally-present file under it (its manifest
  /// read from the content store) becomes a servable entry. Notes and files
  /// whose bytes are not on this device are skipped — a bearer host can only
  /// serve what it physically holds. Returns null if the folder is not alive.
  /// The stored ContentManifest JSON for a locally-present file, validated
  /// against [contentId]. Used to inline piece hashes into shared-folder
  /// metadata rows so members can verify a member-path download.
  Future<String?> manifestJsonFor(String contentId) async {
    await start();
    if (!await _storage.hasFile(contentId)) return null;
    final raw = await _storage.loadFile('$_manifestPrefix$contentId');
    if (raw == null) return null;
    try {
      final text = utf8.decode(raw);
      final json = jsonDecode(text);
      if (json is! Map) return null;
      final manifest = ContentManifest.fromJson(
        Map<String, dynamic>.from(json),
      );
      if (manifest == null || manifest.contentId != contentId) return null;
      return text;
    } catch (_) {
      return null;
    }
  }

  Future<List<CloudFolderListingEntry>?> buildFolderListingEntries(
    String folderId,
  ) async {
    await start();
    final folder = _folders[folderId];
    if (folder == null || folder.deleted) return null;
    return _folderEntries(folderId, 0);
  }

  Future<List<CloudFolderListingEntry>> _folderEntries(
    String? parentId,
    int depth,
  ) async {
    if (depth > CloudFolderListing.maxDepth) return const [];
    final entries = <CloudFolderListingEntry>[];
    for (final child in childFolders(parentId)) {
      entries.add(
        CloudFolderListingEntry.folder(
          name: child.name,
          entries: await _folderEntries(child.id, depth + 1),
        ),
      );
    }
    for (final item in _items.values) {
      if (item.deleted ||
          item.kind == CloudItemKind.note ||
          item.contentId == null ||
          effectiveFolderId(item) != parentId) {
        continue;
      }
      if (!await _storage.hasFile(item.contentId!)) continue;
      final raw = await _storage.loadFile('$_manifestPrefix${item.contentId}');
      if (raw == null) continue;
      ContentManifest? manifest;
      try {
        final json = jsonDecode(utf8.decode(raw));
        if (json is Map) {
          manifest = ContentManifest.fromJson(Map<String, dynamic>.from(json));
        }
      } catch (_) {}
      if (manifest == null || manifest.contentId != item.contentId) continue;
      entries.add(
        CloudFolderListingEntry.file(
          name: item.name,
          manifest: manifest,
          mime: item.mime,
        ),
      );
    }
    return entries;
  }

  final _publicationFlights = <Object, DeviceSyncEvent>{};
  final _nextPublication =
      <Object, (DeviceSyncEvent, Future<bool> Function())>{};

  void _postOnce(
    DeviceSyncEvent event,
    Future<bool> Function() post, {
    Object? rowKey,
  }) {
    if (_closed) return;
    final key = rowKey ?? (event.kind, event.key);
    final active = _publicationFlights[key];
    if (active != null) {
      final latest = _nextPublication[key]?.$1 ?? active;
      if (isNewerDeviceSync(event, latest)) {
        _nextPublication[key] = (event, post);
      }
      return;
    }
    _publicationFlights[key] = event;
    unawaited(
      Future<bool>.sync(post)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            _publicationFlights.remove(key);
            final next = _nextPublication.remove(key);
            if (!_closed && next != null) {
              _postOnce(next.$1, next.$2, rowKey: key);
            }
          }),
    );
  }

  void _postFolderBestEffort(CloudFolder folder) =>
      _postOnce(folder.toEvent(), () => _sync.postFolder(folder));

  Future<void> _claimLocalContentBestEffort(CloudItem item) async {
    try {
      await _setLocalClaim(item, present: true);
    } catch (error, stack) {
      // Reconcile can repair the claim. The item's row and bytes are durable.
      errorJournal.record(
        kind: 'cloud-claim-write',
        error: error,
        stack: stack,
        atMs: _now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _retireLocalClaimBestEffort(CloudItem previous) async {
    if (previous.contentId == null) return;
    // The index change is already durable. Keep the claim in memory if its
    // separate write fails so reconciliation can publish it later. Shared GC
    // checks references from chat, cloud and groups before removing bytes.
    try {
      await _setLocalClaim(previous, present: false);
    } catch (error, stack) {
      errorJournal.record(
        kind: 'cloud-claim-retire',
        error: error,
        stack: stack,
        atMs: _now().millisecondsSinceEpoch,
      );
    }
  }

  bool _cloudReferencesContent(String? contentId) {
    if (contentId == null) return false;
    if (_items.values.any(
      (item) => !item.deleted && item.contentId == contentId,
    )) {
      return true;
    }
    // A trashed row is a root too, or the bytes restore is supposed to bring
    // back would be scrubbed by the very tombstone that put it in the trash.
    if (_trash.values.any(
      (entry) => entry.preservedVersions.any(
        (version) => version.contentId == contentId,
      ),
    )) {
      return true;
    }
    return _noteHeads.values
        .expand((heads) => heads)
        .any((head) => !head.deleted && head.contentId == contentId);
  }

  Future<void> setProfile(CloudReplicationProfile profile) {
    final snapshot = CloudReplicationProfile(
      mode: profile.mode,
      selectedItemIds: Set.unmodifiable(profile.selectedItemIds),
    );
    return _updateReplicationProfile((_) => snapshot);
  }

  Future<void> setReplicationMode(CloudReplicationMode mode) =>
      _updateReplicationProfile(
        (current) => CloudReplicationProfile(
          mode: mode,
          selectedItemIds: current.selectedItemIds,
        ),
      );

  Future<void> setItemSelectedForReplication(
    String itemId, {
    required bool selected,
  }) => _updateReplicationProfile((current) {
    final items = {...current.selectedItemIds};
    if (selected) {
      items.add(itemId);
    } else {
      items.remove(itemId);
    }
    return CloudReplicationProfile(
      mode: current.mode,
      selectedItemIds: Set.unmodifiable(items),
    );
  });

  Future<void> _updateReplicationProfile(
    CloudReplicationProfile Function(CloudReplicationProfile) update,
  ) async {
    await start();
    await _serialized(() async {
      final next = update(_profile);
      await _storage.putSetting(_profileSetting, next.encode());
      _profile = next;
      _emit();
      _autoReplicate();
    });
  }

  Future<List<Contact>> acceptedContacts() async {
    await start();
    final byId = <String, Contact>{};
    for (final conversation in await _storage.loadConversations()) {
      final contact = conversation.peer;
      if (contact.canMessage && contact.nodeId != _sync.selfId) {
        byId[contact.nodeId.hex] = contact;
      }
    }
    final contacts = byId.values.toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return contacts;
  }

  /// Share one existing cid as a fresh consent-gated filePost. No blob bytes
  /// cross into this method and no second local copy is created.
  Future<bool> shareWithContact(CloudItem item, NodeId peer) async {
    await start();
    final share = shareStoredContent;
    if (share == null || item.deleted || item.contentId == null) return false;
    if (!await _storage.hasFile(item.contentId!)) return false;
    return share(peer, item.contentId!);
  }

  /// Materialize a successfully downloaded public capability in the cloud
  /// index without copying its already verified content bytes.
  Future<CloudItem> adoptCapability(CloudCapability capability) async {
    await start();
    return _serialized(() async {
      final manifest = capability.manifest;
      if (!manifest.isSelfConsistent ||
          !await _storage.hasFile(manifest.contentId) ||
          !await _storage.hasFile('$_manifestPrefix${manifest.contentId}')) {
        throw StateError('capability content is not verified locally');
      }
      for (final existing in _items.values) {
        if (!existing.deleted && existing.contentId == manifest.contentId) {
          return existing;
        }
      }
      final now = _nextTimestamp();
      final item = CloudItem(
        id: _newId().replaceAll(RegExp('[^A-Za-z0-9_-]'), '_'),
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: manifest.size,
        mime: capability.mime,
        createdAtMs: now,
        modifiedAtMs: now,
        revision: capability.revision,
        deleted: false,
      );
      await _commitItem(item);
      await _postLocalItem(item);
      await _claimLocalContentBestEffort(item);
      _emit();
      return item;
    });
  }

  int replicaCount(CloudItem item) => _claims.values
      .where(
        (claim) =>
            claim.itemId == item.id &&
            claim.contentId == item.contentId &&
            claim.present,
      )
      .map((claim) => claim.deviceId.hex)
      .toSet()
      .length;

  /// The item's preview bytes, if this device holds them.
  ///
  /// Null is the ordinary answer, not a failure: an item may predate previews,
  /// not be an image, or simply not have had its preview pulled here yet.
  Future<Uint8List?> loadThumbnail(CloudItem item) async {
    final id = item.thumbContentId;
    if (id == null) return null;
    return _storage.loadFile(id);
  }

  Future<bool> isLocal(CloudItem item) async =>
      item.contentId != null && await _storage.hasFile(item.contentId!);

  CloudItem? _repairTarget(
    String itemId,
    String cid,
    int size,
    int modifiedAtMs,
  ) {
    final item = _items[itemId];
    return item != null &&
            !item.deleted &&
            item.kind == CloudItemKind.file &&
            item.contentId == cid &&
            item.size == size &&
            item.modifiedAtMs == modifiedAtMs
        ? item
        : null;
  }

  /// An absent blob may be deliberately remote-only. Repair only a staged,
  /// incomplete local blob, and only from bytes matching its existing ID.
  Future<bool> needsIncompleteFileRepair({
    required String itemId,
    required String contentId,
    required int size,
    required int modifiedAtMs,
  }) async {
    await start();
    if (_repairTarget(itemId, contentId, size, modifiedAtMs) == null) {
      return false;
    }
    return !await _probeHasFile(contentId) &&
        await _probeFileSize(contentId) == size;
  }

  Future<CloudItem?> restoreIncompleteFile({
    required String itemId,
    required String contentId,
    required int size,
    required int modifiedAtMs,
    required Future<Uint8List> Function(int offset, int length) readRange,
    void Function()? beforePublish,
    void Function()? onProgress,
  }) async {
    await start();
    final original = _repairTarget(itemId, contentId, size, modifiedAtMs);
    if (original == null ||
        !await needsIncompleteFileRepair(
          itemId: itemId,
          contentId: contentId,
          size: size,
          modifiedAtMs: modifiedAtMs,
        )) {
      return null;
    }
    // The original name and piece geometry are part of the content ID; a
    // renamed cloud entry must not mint a different blob during repair.
    final manifest = await _cloudProbe((
      'manifest',
      contentId,
      size,
    ), () => _matchingManifest(contentId, size));
    return _trackImport(
      _ingestBlob(
        name: manifest?.name ?? original.name,
        size: size,
        pieceSize: manifest?.pieceSize,
        expectedContentId: contentId,
        readRange: readRange,
        onRepairProgress: onProgress,
        publish: (_, _) => _serialized(() async {
          final current = _repairTarget(itemId, contentId, size, modifiedAtMs);
          if (current == null ||
              current.revision != original.revision ||
              current.folderId != original.folderId ||
              current.name != original.name) {
            return null;
          }
          beforePublish?.call();
          // Restore only the content and claim. Do not replace the cloud row,
          // advance its revision or republish an old version over a newer one.
          await _claimLocalContentBestEffort(current);
          _emit();
          return current;
        }),
      ),
    );
  }

  /// Local-only retained manifest for an already tracked mirror version.
  /// This does not fetch remote bytes or authorize publication.
  Future<ContentManifest?> retainedFolderSyncManifest(String cid, int size) async {
    if (_closed || !RegExp(r'^[a-f0-9]{64}$').hasMatch(cid) || size < 0) {
      return null;
    }
    final manifest = await _matchingManifest(cid, size);
    return _closed ? null : manifest;
  }

  Future<ContentManifest?> _matchingManifest(String cid, int size) async {
    try {
      final manifest = await _storage.loadStoredContentManifest(
        cid,
        checkOwner: () {
          if (_closed) throw const CloudServiceClosed();
        },
      );
      return manifest?.size == size ? manifest : null;
    } on FormatException {
      return null;
    } on CloudServiceClosed {
      return null;
    }
  }

  Future<bool> verifyItem(CloudItem item, {bool repair = false}) async {
    final cid = item.contentId;
    if (_closed || item.deleted || cid == null) return false;
    await start();
    if (_closed) return false;
    final manifest = await _cloudProbe((
      'manifest',
      cid,
      item.size,
    ), () => _matchingManifest(cid, item.size));
    if (_closed) return false;
    final storedSize = manifest == null ? null : await _probeFileSize(cid);
    var valid = false;
    var incompatibleSize = false;
    final failedPieces = <int>[];
    if (manifest == null) {
      if (await _probeHasFile(cid)) {
        throw const CloudManifestUnavailable();
      }
    } else if (storedSize == null) {
      incompatibleSize = await _probeHasFile(cid);
    } else if (storedSize != manifest.size) {
      incompatibleSize = true;
    } else {
      valid = true;
      if (manifest.pieceCount == 0) {
        valid = await _probeHasFile(cid);
      } else {
        for (var piece = 0; piece < manifest.pieceCount; piece++) {
          if (_closed) return false;
          final bytes = await _probeRange(
            cid,
            piece * manifest.pieceSize,
            manifest.pieceLength(piece),
          );
          if (bytes == null || !manifest.verifyPiece(piece, bytes)) {
            valid = false;
            failedPieces.add(piece);
            if (!repair) break;
          }
        }
      }
      if (valid && await _probeFileSize(cid) != manifest.size) {
        valid = false;
        incompatibleSize = true;
      }
    }
    if (_closed) return false;
    // Hashing can run alongside other work. Publish only one claim snapshot
    // at a time, and check the item again once the writer admits this result.
    final storage = _storage;
    final action = await _serialized(() async {
      if (!_isReplicaTarget(item)) return null;
      await _setLocalClaim(item, present: valid);
      _emit();
      if (valid || !repair) return null;
      if ((incompatibleSize || failedPieces.isNotEmpty) &&
          manifest != null &&
          storage is StoredFileRepair) {
        return (storage as StoredFileRepair).prepareFileRepair(
          manifest,
          failedPieces,
        );
      }
      return incompatibleSize
          ? StoredFileRepairResult.incompatibleLayout
          : StoredFileRepairResult.resume;
    });
    if (action == StoredFileRepairResult.recheck) return verifyItem(item);
    if (action == StoredFileRepairResult.incompatibleLayout) {
      throw const CloudFileIntegrityFailure();
    }
    if (action != null && !_closed && _isReplicaTarget(item)) {
      if (action == StoredFileRepairResult.discarded) {
        await _storage.scrubDeleted();
      }
      if (!_closed &&
          _isReplicaTarget(item) &&
          await ensureLocal(item) &&
          !_closed) {
        // Download completion can observe the presence count first. Publish
        // a new replica claim only after reading all repaired bytes.
        await verifyItem(item);
      }
    }
    return valid;
  }

  Future<Map<String, bool>> verifyAll({bool repair = false}) =>
      _verifyAll(repair: repair);

  Future<Map<String, bool>> _verifyAll({
    required bool repair,
    bool scheduled = false,
  }) async {
    await start();
    final result = <String, bool>{};
    (Object, StackTrace)? firstFailure;
    for (final item in _visibleItems()) {
      final candidates = item.kind == CloudItemKind.note
          ? noteHeads(item)
          : [item];
      for (final candidate in candidates) {
        if (_closed) return result;
        final cid = candidate.contentId;
        if (cid == null) continue;
        final key = candidate.contentId == item.contentId
            ? item.id
            : '${item.id}:${candidate.contentId}';
        try {
          final localClaimKey = CloudReplicaClaim.keyFor(
            candidate.id,
            _sync.selfId,
            cid,
          );
          // A previous local claim survives a failed repair, even if the
          // damaged payload had to be removed before its replacement arrived.
          if (!_claims.containsKey(localClaimKey) &&
              !await _probeHasFile(cid) &&
              (!repair || await _probeFileSize(cid) == null)) {
            continue;
          }
          result[key] = await verifyItem(candidate, repair: repair);
        } catch (error, stack) {
          if (scheduled && error is CloudFileIntegrityFailure) {
            // A stable layout mismatch will not resolve on the fast retry
            // used for I/O errors. Keep the ordinary daily cadence.
            _recordVerificationFailure(error, stack);
            result[key] = false;
            continue;
          }
          firstFailure ??= (error, stack);
        }
      }
    }
    if (firstFailure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    return result;
  }

  /// A low-frequency scrub while the app is alive. It is deliberately kept
  /// off the unlock path: overdue/new stores wait one minute, then persist the
  /// completion timestamp and schedule the next daily pass.
  static const _integrityInterval = Duration(hours: 24);
  static const _integrityRetryDelay = Duration(minutes: 1);

  Future<void> _scheduleIntegrityCheck() async {
    // Only startup needs a wall-clock estimate of the last completed pass.
    // A checkpoint in the future provides no reliable age after a correction;
    // recheck soon instead of postponing repair for years.
    var delay = _integrityRetryDelay;
    try {
      final raw = await _storage.getSetting(_lastVerifySetting);
      final last = int.tryParse(raw ?? '') ?? 0;
      final now = _now().millisecondsSinceEpoch;
      final dueAt = last + _integrityInterval.inMilliseconds;
      if (last > 0 && last <= now && dueAt > now) {
        delay = Duration(milliseconds: dueAt - now);
      }
    } catch (error, stack) {
      _recordVerificationFailure(error, stack);
    }
    _armIntegrityCheck(delay);
  }

  void _armIntegrityCheck(Duration delay) {
    if (_closed) return;
    _integrityTimer?.cancel();
    _integrityTimer = Timer(delay, () => unawaited(_runIntegrityCheck()));
  }

  Future<void> _runIntegrityCheck() async {
    if (_closed) return;
    var delay = _integrityRetryDelay;
    try {
      await _verifyAll(repair: true, scheduled: true);
      if (_closed) return;
      await _storage.putSetting(
        _lastVerifySetting,
        _now().millisecondsSinceEpoch.toString(),
      );
      delay = _integrityInterval;
    } catch (error, stack) {
      _recordVerificationFailure(error, stack);
    } finally {
      // The pass has just completed in this process. A wall-clock reread
      // cannot tell us its age more accurately than the elapsed timer.
      _armIntegrityCheck(delay);
    }
  }

  void _recordVerificationFailure(Object error, StackTrace stack) {
    errorJournal.record(
      kind: 'cloud-verification',
      error: error,
      stack: stack,
      atMs: _now().millisecondsSinceEpoch,
    );
  }

  /// Wait until the content is readable in this identity's local store.
  /// Several callers waiting for the same content share one pull and outcome.
  Future<bool> ensureLocal(CloudItem item) async {
    final cid = item.contentId;
    if (_closed || item.deleted || cid == null) return false;
    await start();
    if (_closed) return false;
    return _ensureContent(item, cid);
  }

  Future<bool> _ensureContent(
    CloudItem item,
    String cid, {
    bool thumbnail = false,
  }) async {
    if (_closed) return false;
    final downloads = thumbnail ? _thumbnailDownloads : _fileDownloads;
    final active = downloads[cid];
    if (active != null) return await active.result.future && !_closed;
    final download = _CloudFileDownload();
    downloads[cid] = download;
    unawaited(_loadOrRequest(item, cid, download, thumbnail: thumbnail));
    try {
      return await download.result.future && !_closed;
    } finally {
      if (identical(downloads[cid], download)) downloads.remove(cid);
    }
  }

  /// Wait for the bytes and bind the export to the item's immutable content.
  /// The writer must still verify each piece as it reads it.
  Future<ContentManifest?> prepareFileExport(CloudItem item) async {
    final cid = item.contentId;
    if (cid == null || !await ensureLocal(item) || _closed) return null;
    final manifest = await _readScope.read(
      ('manifest', cid, item.size),
      () => _matchingManifest(cid, item.size),
      _downloadProbeTimeout,
      onClosed: () => null,
    );
    if (_closed) return null;
    if (manifest == null) throw const CloudManifestUnavailable();
    final storedSize = await _readScope.read(
      ('size', cid),
      () => _storage.fileSize(cid),
      _downloadProbeTimeout,
      onClosed: () => null,
    );
    if (_closed) return null;
    if (storedSize != manifest.size) throw const CloudFileIntegrityFailure();
    return manifest;
  }

  Future<T> _cloudProbe<T>(Object key, Future<T> Function() action) =>
      _readScope.read(
        key,
        action,
        _downloadProbeTimeout,
        onClosed: () => throw const CloudServiceClosed(),
      );

  Future<bool> _probeHasFile(String cid) =>
      _cloudProbe(('has', cid), () => _storage.hasFile(cid));

  Future<int?> _probeFileSize(String cid) =>
      _cloudProbe(('size', cid), () => _storage.fileSize(cid));

  Future<Uint8List?> _probeRange(String cid, int offset, int length) =>
      _cloudProbe((
        'range',
        cid,
        offset,
        length,
      ), () => _storage.readFileRange(cid, offset, length));

  static const _downloadProbeTimeout = Duration(seconds: 20);

  Future<void> _loadOrRequest(
    CloudItem item,
    String cid,
    _CloudFileDownload download, {
    required bool thumbnail,
  }) async {
    bool current() => !_closed && !download.result.isCompleted;
    Future<bool> hasFile(String id) => _probeHasFile(id);
    try {
      final localFile = await hasFile(cid);
      if (!current()) return;
      if (localFile) {
        final ownClaim =
            _claims[CloudReplicaClaim.keyFor(item.id, _sync.selfId, cid)];
        final valid = ownClaim?.present == true && ownClaim?.size == item.size;
        // Verify the claim with bounded waiting; closing/retiring the request
        // must not leave its callers behind a stalled storage read.
        final verified = thumbnail || valid || await verifyItem(item);
        if (current()) download.finish(verified);
        return;
      }
      final candidates = await _holdersFor(item);
      Object? lastError;
      StackTrace? lastStack;
      for (final holder in candidates) {
        if (!current()) return;
        final attempt = download.beginAttempt();
        try {
          final requested = await _readScope.read<bool?>(
            ('fetch', cid, holder.hex),
            () => _sync.fetch(cid, holder),
            null,
            cancelWhen: attempt,
            onClosed: () => null,
          );
          if (!current()) return;
          // A pull is not a successful preview until its bytes are present.
          final present = await hasFile(cid);
          if (!current()) return;
          if (present &&
              (thumbnail ||
                  requested == false ||
                  await hasFile('$_manifestPrefix$cid'))) {
            if (current()) download.finish(true);
            return;
          }
          if (!current()) return;
          if (requested != false) {
            await attempt;
            if (!current()) return;
            if (await hasFile(cid)) {
              if (current()) download.finish(true);
              return;
            }
          }
        } catch (error, stack) {
          // A failed holder is not evidence that the other replicas failed.
          lastError = error;
          lastStack = stack;
        } finally {
          download.endAttempt();
        }
      }
      if (!current()) return;
      if (lastError != null && !thumbnail) {
        download.finishWithError(lastError, lastStack!);
      } else {
        download.finish(false);
      }
    } catch (error, stack) {
      if (current()) {
        if (thumbnail) {
          download.finish(false);
        } else {
          download.finishWithError(error, stack);
        }
      }
    }
  }

  /// One range of an item's content, for callers writing it back out of the
  /// volume — saving a file to disk, say.
  ///
  /// Ranged rather than whole-file on purpose: a multi-GB item must never sit
  /// in memory just to be copied somewhere. Returns null when the bytes are
  /// not on this device. Call [ensureLocal] first to wait for remote bytes.
  Future<Uint8List?> readContentRange(
    CloudItem item,
    int offset,
    int length,
  ) async {
    // See [ensureLocal]: this is the call that hands the plaintext out, one
    // range at a time, and a copy already running must stop at the switch
    // rather than finish it.
    final contentId = item.contentId;
    if (_closed || item.deleted || contentId == null) return null;
    await start();
    if (_closed) return null;
    final bytes = await _readScope.read(
      ('range', contentId, offset, length),
      () => _storage.readFileRange(contentId, offset, length),
      _downloadProbeTimeout,
      onClosed: () => null,
    );
    return _closed ? null : bytes;
  }

  /// Every preview the index currently points at.
  ///
  /// Read fresh on each ask rather than cached: an item imported a second ago
  /// must be previewable now, and a deleted row's preview must stop being
  /// vouched for the moment its tombstone lands. Bounded by the index, and a
  /// preview id is only ever a hash the index itself wrote.
  ///
  /// Deliberately does NOT await [start]: it is registered from inside the
  /// startup it would be waiting on, and the group layer can ask during the
  /// very first reconcile. The index it reads is already loaded by then.
  Future<Set<String>> thumbnailContentIds() async {
    return {
      for (final item in _indexRows())
        if (!item.deleted && item.thumbContentId != null) item.thumbContentId!,
    };
  }

  /// Devices worth asking for [item]'s bytes: the ones that claim to hold them
  /// first, then the rest of the group. A claim is a hint, not a guarantee, so
  /// the others stay in the list behind it.
  Future<Iterable<NodeId>> _holdersFor(CloudItem item) async {
    final members = await _cloudProbe('members', _sync.members);
    final claimed = _claims.values
        .where(
          (claim) =>
              claim.itemId == item.id &&
              claim.contentId == item.contentId &&
              claim.present &&
              claim.deviceId != _sync.selfId,
        )
        .map((claim) => claim.deviceId)
        .toList();
    final candidates = <NodeId>[
      ...claimed,
      for (final member in members)
        if (member != _sync.selfId && !claimed.contains(member)) member,
    ];
    // The device-group adapter needs only the preference. It will authorize
    // and try its full roster inside this one request.
    return _sync.fetchesFromRoster ? candidates.take(1) : candidates;
  }

  /// Pull an item's preview if this device does not have it.
  ///
  /// Deliberately ignores the replication profile. A device on "index only"
  /// asked to be spared the CONTENT; a preview is a few kilobytes and exists
  /// precisely so that such a device can show what it is not storing. Refusing
  /// to fetch it there would leave previews visible only where they were made,
  /// which is the one place they are least needed.
  ///
  /// Crossing to another device takes one more thing: a preview is stored
  /// under its own hash, so no attachment in the device log names it and
  /// BOTH devices would refuse — the asking one before sending, the holding
  /// one before serving. [thumbnailContentIds] is what the group layer asks
  /// to close that gap; see [CloudSyncPort.vouchForContent].
  Future<bool> ensureThumbnail(CloudItem item) async {
    final thumbId = item.thumbContentId;
    if (_closed || item.deleted || thumbId == null) return false;
    await start();
    if (_closed) return false;
    final retryAfter = _thumbnailRetryAfter[thumbId];
    if (retryAfter != null && _retryNow().isBefore(retryAfter)) {
      // Automatic preview refreshes must not spray failed requests.
      // A suppressed retry is not a successful download.
      try {
        return await _probeHasFile(thumbId) && !_closed;
      } catch (_) {
        return false;
      }
    }
    final result = await _ensureContent(item, thumbId, thumbnail: true);
    if (!result && !_closed) {
      if (_thumbnailRetryAfter.length >= 256) {
        _thumbnailRetryAfter.remove(_thumbnailRetryAfter.keys.first);
      }
      _thumbnailRetryAfter[thumbId] = _retryNow().add(
        const Duration(seconds: 30),
      );
    }
    return result;
  }

  Future<void> _onContentReceived(String cid) async {
    if (_closed) return;
    _thumbnailRetryAfter.remove(cid);
    final downloads = [_fileDownloads[cid], _thumbnailDownloads[cid]];
    if (downloads.any((download) => download != null)) {
      try {
        final present = await _probeHasFile(cid);
        if (!_closed && present) {
          for (final download in downloads) {
            download?.finish(true);
          }
        }
      } catch (error, stack) {
        downloads.first?.finishWithError(error, stack);
        downloads.last?.finish(false);
      }
    }
    final items = _indexRows()
        .where((item) => !item.deleted && item.contentId == cid)
        .toList();
    for (final item in items) {
      try {
        await verifyItem(item);
      } catch (error, stack) {
        _recordVerificationFailure(error, stack);
      }
    }
    _emit();
  }

  bool _isReplicaTarget(CloudItem item) {
    bool matches(CloudItem? row) =>
        row != null &&
        !row.deleted &&
        row.contentId == item.contentId &&
        row.size == item.size;
    return matches(_items[item.id]) ||
        (_trash[item.id]?.preservedVersions.any(matches) ?? false) ||
        (_noteHeads[item.id]?.any(matches) ?? false);
  }

  Future<void> _setLocalClaim(CloudItem item, {required bool present}) async {
    final claim = CloudReplicaClaim(
      itemId: item.id,
      deviceId: _sync.selfId,
      contentId: item.contentId!,
      present: present,
      verifiedAtMs: _nextTimestamp(),
      size: item.size,
    );
    _claims[claim.key] = claim;
    _uncommittedClaims.add(claim.key);
    await _saveClaims();
    _postClaimBestEffort(claim);
  }

  /// Acknowledge local edits. Backfill calls [_postItemBestEffort] without
  /// acknowledging because it also posts rows written on another device.
  Future<void> _postLocalItem(CloudItem item) async {
    _postItemBestEffort(item);
    try {
      await _commitSeen(item);
    } catch (error, stack) {
      // The edit itself is already durable.
      errorJournal.record(
        kind: 'cloud-seen',
        error: error,
        stack: stack,
        atMs: _now().millisecondsSinceEpoch,
      );
    }
  }

  void _postItemBestEffort(CloudItem item) => _postOnce(
    item.toEvent(),
    () => _sync.postItem(item),
    rowKey: item.kind == CloudItemKind.note && !item.deleted
        ? (DeviceSyncKind.cloudEntry, item.id, item.contentId)
        : (DeviceSyncKind.cloudEntry, item.id),
  );

  void _postClaimBestEffort(CloudReplicaClaim claim) =>
      _postOnce(claim.toEvent(), () => _sync.postClaim(claim));

  static const _autoReplicationLanes = 3;
  final _autoReplicationActive = <String>{};
  final _autoReplicationQueue = Queue<CloudItem>();

  void _autoReplicate({bool freshPass = true}) {
    if (_closed) return;
    if (freshPass) {
      final wanted = <String, CloudItem>{};
      for (final item in _items.values) {
        if (!_profile.wants(item) || item.deleted) continue;
        final candidates = item.kind == CloudItemKind.note
            ? noteHeads(item)
            : [item];
        for (final candidate in candidates) {
          final cid = candidate.contentId;
          if (cid != null && !_autoReplicationActive.contains(cid)) {
            wanted[cid] = candidate;
          }
        }
      }
      final retained = <CloudItem>[];
      for (final old in _autoReplicationQueue) {
        final current = wanted.remove(old.contentId);
        if (current != null) retained.add(current);
      }
      _autoReplicationQueue
        ..clear()
        ..addAll(retained)
        ..addAll(wanted.values);
    }
    while (_autoReplicationActive.length < _autoReplicationLanes &&
        _autoReplicationQueue.isNotEmpty) {
      final item = _autoReplicationQueue.removeFirst();
      final cid = item.contentId!;
      if (_autoReplicationActive.contains(cid)) continue;
      _autoReplicationActive.add(cid);
      unawaited(
        ensureLocal(item)
            .then<void>((_) {}, onError: _recordVerificationFailure)
            .whenComplete(() {
              _autoReplicationActive.remove(cid);
              _autoReplicate(freshPass: false);
            }),
      );
    }
  }

  void _emit() {
    if (!_closed) _changes.add(null);
  }

  /// Whether this service has been closed and no longer accepts changes.
  bool get isClosed => _closed;

  /// Revokes external observations as soon as close begins, not after the
  /// service's storage and synchronization shutdown has finished.
  Stream<void> get closing => _closingEvents.stream;

  Future<T> _trackImport<T>(Future<T> import) {
    final settled = import.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _importWork.add(settled);
    unawaited(
      settled.whenComplete(() {
        _importWork.remove(settled);
      }),
    );
    return import;
  }

  Future<T> _serialized<T>(Future<T> Function() body) {
    // FAIL CLOSED. `close()` is what an identity switch does to the service it
    // is leaving, and a screen that captured this object BEFORE the switch —
    // a file picker still open, a note editor, an export sheet — calls back
    // into it afterwards. Every one of those writes went into the store of the
    // identity the user had already left, while the interface of the identity
    // they were now looking at reported success (report21 X21-H2).
    //
    // `start()` has guarded this since report9 X-15, for the subscriptions;
    // the mutations were the half that was left. Checked TWICE: once on the
    // way in, and once when the queue reaches this work, because the close can
    // land while an earlier mutation is still running.
    if (_closed) return Future.error(CloudServiceClosed());
    final result = _mutationChain.then((_) {
      if (_closed) throw CloudServiceClosed();
      return body();
    });
    _mutationChain = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _closingEvents.add(null);
      unawaited(_closingEvents.close());
    }
    _readScope.close();
    _clockDeferred.close();
    _autoReplicationQueue.clear();
    _nextPublication.clear();
    for (final pending in _importReads) {
      if (!pending.isCompleted) {
        pending.completeError(const CloudServiceClosed());
      }
    }
    for (final download in [
      ..._fileDownloads.values,
      ..._thumbnailDownloads.values,
    ]) {
      download.finish(false);
    }
    return _closing ??= _close();
  }

  Future<void> _close() async {
    // Provider disposal cannot await, but the messaging owner can. Keep its
    // storage alive through local initialization AND its initial index/claim
    // publication. GroupCloudSyncPort.records reads the local device journal;
    // background replica fetches/posts are not awaited by start. Failures remain
    // the start caller's result, and cleanup still runs.
    await _started?.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _reconcileTimer?.cancel();
    _integrityTimer?.cancel();
    await _syncSub?.cancel();
    await _contentSub?.cancel();
    for (final subscription in _downloadSubscriptions) {
      await subscription.cancel();
    }
    // Queued mutations decline on entry. Work already writing owns the vault
    // until it settles. Import source reads are interrupted by close().
    await _mutationChain;
    await Future.wait(_importWork);
    await _sync.close();
    // A Riverpod StreamProvider may briefly keep its broadcast subscription
    // paused while its own container is being disposed. Awaiting close here
    // would deadlock provider teardown; no further events can be emitted once
    // [_closed] is set, so initiate completion without waiting on consumers.
    unawaited(_changes.close());
  }
}

final cloudServiceProvider = Provider<CloudService?>((ref) {
  final group = ref.watch(groupServiceProvider);
  if (group == null) return null;
  final messaging = ref.read(messagingServiceProvider);
  final service = CloudService(
    ref.read(storageProvider),
    GroupCloudSyncPort(group),
    now: ref.watch(applicationWallClockProvider),
    retryNow: startElapsedClock(),
    contentReceived: messaging.contentReceived
        .where((event) => event.savedToPath == null)
        .map((event) => event.contentId),
    contentProgress: messaging.contentProgress,
    contentFailed: messaging.contentDownloadFailed,
    contentCancelled: messaging.contentDownloadCancelled,
    shareStoredContent: messaging.shareStoredContent,
  );
  final close = messaging.registerShutdownTask(service.close);
  unawaited(
    service.start().then<void>((_) {}, onError: service._recordSyncFailure),
  );
  ref.onDispose(() => unawaited(close()));
  return service;
});

final cloudItemsProvider = StreamProvider<List<CloudItem>>((ref) {
  final service = ref.watch(cloudServiceProvider);
  return service?.watchItems() ?? Stream.value(const []);
});

final cloudFoldersProvider = StreamProvider<List<CloudFolder>>((ref) {
  final service = ref.watch(cloudServiceProvider);
  return service?.watchFolders() ?? Stream.value(const []);
});
