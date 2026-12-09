// Walking everything this identity holds into an archive.
//
// The shape of the walk is not new: it emits the SAME events the multi-device
// sync emits when two devices are online together — contact upserts, message
// mirrors, read marks, call-journal rows, settings. Offline transfer is
// therefore the same merge as online sync, carried by a file instead of by the
// device group, and the rules for what beats what live in exactly one place
// (`foldDeviceSync` and `DeviceSyncApplyGate`). A second vocabulary here would
// mean two answers to "which of these two devices is right".
//
// What travels OUTSIDE that vocabulary, and why:
//
//  * the node identity — it is not mergeable, it is the thing being moved.
//    Included only when the person asked for it; an archive with it in is the
//    identity, and the interface says so before it is written.
//  * the owner's profile — one record, last-writer-wins is meaningless for it
//    offline because there is no clock either side trusts.
//  * settings that the device-group sync does NOT carry. Its allowlist is
//    deliberately narrow (three keys), because a preference like a window size
//    or a file path is local to a machine. But the container also holds
//    identity-level settings under the same namespace — a claimed nickname,
//    for instance — and dropping those would silently lose them. They travel
//    as their own record kind, and the importer FILLS A GAP with them rather
//    than overwriting: an archive must not decide that this device's nickname
//    was the wrong one.
//  * stored files, as their bytes.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/document_export.dart' show DocumentExportException;
import '../data/node/sovereign_identity_material.dart'
    show hasSovereignCredentialEnvelope, readSovereignCredential;
import '../data/storage/file_store.dart' show kMaxStoredFileBytes;
import '../data/storage/storage.dart';
import '../domain/chat.dart';
import '../domain/chat_file_export.dart' show requireVerifiedExportPiece;
import '../domain/content_manifest.dart';
import '../domain/data_transfer.dart';
import '../domain/device_sync.dart';
import 'device_history_backfill.dart' show deviceMirrorOf;
import 'transferable_settings.dart';
import 'transferable_files.dart';
import '../domain/contact_preferences.dart';

/// Files above this archive-format compatibility limit keep their manifest
/// but omit their payload. Both export and large-file import stream pieces.
const int kExportFileByteCeiling = 64 * 1024 * 1024;

typedef _ArchiveManifest = ({
  Uint8List? bytes,
  ContentManifest? manifest,
  bool recorded,
});

/// What an export would contain — answered before it runs, so the person can
/// be asked about the files with the two sizes in front of them.
class DataExportPlan {
  const DataExportPlan({
    required this.contacts,
    required this.messages,
    required this.settings,
    required this.callLogEntries,
    required this.files,
    required this.fileBytes,
    required this.oversizeFiles,
    this.groups = 0,
    this.groupBytes = 0,
    this.cloudRows = 0,
    this.unavailableSections = false,
  });

  final int contacts;
  final int messages;
  final int settings;
  final int callLogEntries;

  /// Stored payloads with a usable layout, before checking their bytes.
  final int files;
  final int fileBytes;

  /// Files past [kExportFileByteCeiling] — counted so the person is told, not
  /// discovered afterwards.
  final int oversizeFiles;

  /// Groups and Spaces that would travel, counted together: the person is
  /// being told what comes back, and both come back the same way.
  final int groups;

  /// Roughly what those groups add. A group's history dominates the size of an
  /// archive that has one.
  final int groupBytes;

  /// Cloud rows — items, folders, note history, trash, share grants.
  final int cloudRows;
  final bool unavailableSections;

  /// A rough size for the archive WITHOUT files.
  ///
  /// Rough on purpose and named so: it is a count-based estimate, and the real
  /// figure depends on how long the messages are. It exists to answer "is this
  /// megabytes or gigabytes", which is the question the file prompt is really
  /// asking.
  int get estimatedBytesWithoutFiles =>
      (contacts * 320) +
      (messages * 512) +
      (settings * 256) +
      (callLogEntries * 192) +
      (cloudRows * 512) +
      groupBytes +
      4096;

  int get estimatedBytesWithFiles => estimatedBytesWithoutFiles + fileBytes;
}

/// What an export actually did.
class DataExportReport {
  const DataExportReport({
    required this.records,
    required this.files,
    required this.skippedFiles,
    required this.bytes,
    this.groups = 0,
    this.skippedGroups = const [],
    this.cloudRows = 0,
    this.contentManifests = 0,
    this.unavailableSections = false,
  });

  final int records;
  final int files;

  /// Files whose bytes were left out, by id, so the report can name them.
  final List<String> skippedFiles;
  final int bytes;

  /// Groups and Spaces carried, as whole snapshots.
  final int groups;

  /// Groups that did NOT fit, by id. A snapshot past
  /// [kTransferMaxRecordBytes] is a record no importer would accept, so it is
  /// left out and named rather than written and refused on the other side.
  final List<String> skippedGroups;

  /// Cloud rows carried — items, folders, note heads, trash, share grants.
  final int cloudRows;

  /// Content manifests carried. They travel even when the bytes do not.
  final int contentManifests;
  final bool unavailableSections;
}

/// Seal each awaited source read to the captured operation. In particular a
/// sealed archive can buffer many records before its next output callback.
class _ExportReadFence {
  const _ExportReadFence(this.checkCurrent);
  final void Function()? checkCurrent;

  void check() => checkCurrent?.call();

  Future<T> read<T>(Future<T> Function() load) async {
    check();
    final value = await load();
    check();
    return value;
  }
}

/// Reads an open space and writes it as an archive.
class DataExporter {
  DataExporter({
    required Storage storage,
    required String nodeIdHex,
    String? localDeviceNodeIdHex,
    required Set<String> syncedSettingKeys,
    ArchiveGroups? groups,
    List<ArchiveCloudReader> cloud = const [],
    bool optionalSectionsUnavailable = false,
    Duration? optionalReadTimeout,
    int Function()? nowMs,
    int fileCeiling = kExportFileByteCeiling,
  }) : this._(
         storage,
         nodeIdHex,
         localDeviceNodeIdHex,
         syncedSettingKeys,
         groups,
         cloud,
         optionalSectionsUnavailable,
         optionalReadTimeout,
         nowMs ?? _wallClock,
         fileCeiling,
       );

  // Positional, because a named parameter cannot carry a private field's name
  // and the analyzer asks for initializing formals either way.
  DataExporter._(
    this._storage,
    this._nodeIdHex,
    this._localDeviceNodeIdHex,
    this._syncedSettingKeys,
    this._groups,
    this._cloud,
    this._optionalSectionsUnavailable,
    this._optionalReadTimeout,
    this._now,
    this._fileCeiling,
  );

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  final Storage _storage;

  /// The group layer, or `null` where there is none to ask.
  ///
  /// Nullable rather than required because an export can run in places that
  /// have no group service — the headless paths and the transfer tests. What it
  /// must NOT do is pretend: an export without this carries no groups, and the
  /// report says `groups: 0` rather than leaving the person to assume.
  final ArchiveGroups? _groups;

  /// The layers whose state travels as device-sync rows — the cloud index and
  /// the share registry. Empty where there are none to ask, and an export then
  /// carries no cloud tree and says `cloudRows: 0`.
  final List<ArchiveCloudReader> _cloud;
  final bool _optionalSectionsUnavailable;
  final Duration? _optionalReadTimeout;

  // Offline recovery must not wait forever for an optional service whose
  // initialization depends on a credential that cannot currently be used.
  Future<T> _readOptional<T>(
    _ExportReadFence fence,
    Future<T> Function() read,
  ) => fence.read(() {
    final operation = read();
    final timeout = _optionalReadTimeout;
    return timeout == null ? operation : operation.timeout(timeout);
  });

  final String _nodeIdHex;
  final String? _localDeviceNodeIdHex;

  /// The settings the device-group sync carries, asked of the hub rather than
  /// copied from it — see [DeviceSettingsSyncHub.syncedKeys].
  final Set<String> _syncedSettingKeys;
  final int Function() _now;
  final int _fileCeiling;

  /// settingsKeys enumerates the raw namespace, including file metadata and
  /// cursors. getSetting and the transfer allowlists take the logical name
  /// beneath exactly one set: prefix instead.
  Future<List<String>> _storedSettingNames(_ExportReadFence fence) async => [
    for (final key in await fence.read(_storage.settingsKeys))
      if (key.startsWith('set:')) key.substring('set:'.length),
  ];

  /// Count what is there without reading attachment payloads.
  Future<DataExportPlan> plan({void Function()? checkCurrent}) async {
    final fence = _ExportReadFence(checkCurrent);
    final conversations = await fence.read(_storage.loadConversations);
    var messages = 0;
    final attachments = <String>{};
    for (final c in conversations) {
      final rows = await fence.read(() => _storage.loadMessages(c.id));
      messages += rows.length;
      for (final row in rows) {
        attachments.addAll(_attachmentIds(row));
      }
    }
    // Only what will actually travel. Counting every key in the namespace made
    // the preview promise settings the export then dropped in silence — and a
    // count is exactly what a person checks the archive against afterwards
    // (report24 CH-W1).
    final settings = (await _storedSettingNames(fence))
        .where(
          (k) => _syncedSettingKeys.contains(k) || isTransferableSetting(k),
        )
        .toList();
    final calls = await fence.read(_storage.callLogEntries);

    var files = 0;
    var oversize = 0;
    var fileBytes = 0;
    final snapshot = await fence.read(_storage.sharedContentReferenceSnapshot);
    for (final id in {
      ...snapshot.storedContentIds,
      ...attachments,
    }.where(isTransferableFileId)) {
      final size = await fence.read(() => _storage.fileSize(id));
      if (size == null || !await fence.read(() => _storage.hasFile(id))) {
        continue;
      }
      if (size > _fileCeiling) {
        oversize++;
        continue;
      }
      if (!_canExportPayload(size, await _readManifest(id, fence))) continue;
      files++;
      fileBytes += size;
    }

    final groups = _groups;
    var groupCount = 0;
    var groupBytes = 0;
    var unavailableSections = _optionalSectionsUnavailable;
    if (groups != null) {
      try {
        groupCount = (await _readOptional(
          fence,
          groups.archivableGroupIds,
        )).length;
        groupBytes = await _readOptional(fence, groups.archivableGroupBytes);
      } catch (_) {
        fence.check();
        unavailableSections = true;
      }
    }
    var cloudRows = 0;
    for (final layer in _cloud) {
      try {
        cloudRows += (await _readOptional(
          fence,
          layer.archivableCloudEvents,
        )).length;
      } catch (_) {
        fence.check();
        unavailableSections = true;
      }
    }

    return DataExportPlan(
      contacts: conversations.length,
      messages: messages,
      settings: settings.length,
      callLogEntries: calls.length,
      files: files,
      fileBytes: fileBytes,
      oversizeFiles: oversize,
      groups: groupCount,
      groupBytes: groupBytes,
      cloudRows: cloudRows,
      unavailableSections: unavailableSections,
    );
  }

  /// Write the archive through [sink].
  ///
  /// [password] seals it; null writes it open. [includeIdentity] decides
  /// whether the archive can make a fresh install into this device — the
  /// caller is the one that must have said so out loud.
  Future<DataExportReport> run({
    required Future<void> Function(List<int> bytes) sink,
    String? password,
    bool includeIdentity = false,
    bool includeFiles = true,
    String? label,
    void Function(int done, int total)? onProgress,
    TransferSeal? cost,
    void Function()? checkCurrent,
  }) async {
    final fence = _ExportReadFence(checkCurrent);
    fence.check();
    final identity = includeIdentity ? await _readIdentity(fence) : null;
    final counted = await plan(checkCurrent: checkCurrent);
    var written = 0;
    var total =
        counted.contacts * 2 +
        counted.messages +
        counted.settings +
        counted.callLogEntries +
        (includeFiles ? counted.files : 0) +
        2;
    if (total <= 0) total = 1;
    var bytes = 0;

    final writer = await DataTransferWriter.open(
      sink: (b) async {
        fence.check();
        bytes += b.length;
        await sink(b);
        fence.check();
      },
      header: TransferHeader(
        createdMs: _now(),
        nodeIdHex: _nodeIdHex,
        label: label,
        includesIdentity: includeIdentity,
        includesFiles: includeFiles,
        counts: {
          'contacts': counted.contacts,
          'messages': counted.messages,
          'settings': counted.settings,
          'calls': counted.callLogEntries,
          'files': includeFiles ? counted.files : 0,
        },
        fileBytes: includeFiles ? counted.fileBytes : 0,
      ),
      password: password,
      cost: cost,
    );

    var records = 0;
    void step() {
      fence.check();
      written++;
      onProgress?.call(written, total);
    }

    // THE ARCHIVE'S EVENTS ARE OLDER THAN ANYTHING A LIVE DEVICE KNOWS.
    //
    // They used to be stamped `now` — the moment of EXPORT — so importing an
    // archive taken from a device that had been offline for a month made every
    // stale value the newest one the fold had ever seen: an `accepted` contact
    // could be put back to `blocked`, a setting could be rolled back, and
    // nothing said so (report27 X05). Nothing in the container records when a
    // contact's status was actually decided, so there is no honest "when" to
    // carry.
    //
    // A counter instead: relative order INSIDE the archive is preserved, and
    // against any real event (milliseconds since 1970) every one of these
    // loses. That makes an archive what it can honestly be — a way to fill
    // what a device does not have, never a way to overwrite what it does.
    // Restoring onto a fresh device is unaffected: there is nothing to lose to.
    var archiveOrder = 0;
    int nextArchiveStamp() => ++archiveOrder;

    Future<void> emit(DeviceSyncEvent e) async {
      fence.check();
      await writer.add(
        TransferRecord(kind: TransferRecordKind.sync, meta: {'b': e.toBody()}),
      );
      records++;
    }

    // 1. Who this is.
    final profile = await fence.read(_storage.loadProfile);
    if (profile != null) {
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.profile,
          meta: {
            'displayName': profile.displayName,
            'username': profile.username,
          },
        ),
      );
      records++;
    }
    step();

    // 2. The identity itself, if asked for.
    if (identity != null) {
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.identity,
          payload: utf8.encode(identity.config),
        ),
      );
      records++;
      // AND THE CREDENTIAL, which is the part that is actually the identity.
      //
      // The node config above is the transport key. The address a person's
      // contacts hold comes from the hybrid master in here, and its Falcon
      // half is reproducible from nothing at all — not from the phrase, not
      // from the config, not from the network. An archive without it restores
      // a device that talks on the right wire key and answers where nobody
      // writes; reported as "восстановилась другая личность (другой node_id)".
      //
      // It travels ENCRYPTED, byte for byte as the container holds it. The
      // archive carries a locked box: an XVSB still needs the 24 words and an
      // XVRC still needs its code, so an archive alone is not the identity
      // even when it is not sealed.
      if (identity.credential case final bundle?) {
        await writer.add(
          TransferRecord(kind: TransferRecordKind.credential, payload: bundle),
        );
        records++;
      }
    }
    step();

    // 3. Settings. Keys registered with device-group sync travel as events, so
    //    they merge by the same rule online sync uses; the rest travel raw.
    for (final key in await _storedSettingNames(fence)) {
      final value = await fence.read(() => _storage.getSetting(key));
      if (value == null) continue;
      if (_syncedSettingKeys.contains(key)) {
        await emit(
          DeviceSyncEvent(
            kind: DeviceSyncKind.settingSet,
            key: key,
            tsMs: nextArchiveStamp(),
            payload: {'v': value},
          ),
        );
      } else if (isTransferableSetting(key)) {
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.setting,
            meta: {'key': key, 'v': value},
          ),
        );
        records++;
      }
      // Everything else stays: the settings namespace also holds credentials
      // and machine-local state, and an archive is not how either of those
      // moves. See transferable_settings.dart for what travels and why.
      step();
    }

    // Attachment reachability is wider than the GC's CID-only inventory:
    // legacy message files use UUIDs. Keep GC policy out of backup policy.
    final attachments = <String>{};
    // 4. Conversations: the contact, where it was read to, and the messages.
    for (final conversation in await fence.read(_storage.loadConversations)) {
      final contact = conversation.peer;
      final peerHex = contact.nodeId.hex;
      {
        // Materialize a missing contact before its field projections. Unlike
        // live sync, archive rows are not already present in the group fold
        // for a later status event to replay.
        await emit(
          DeviceSyncEvent(
            kind: DeviceSyncKind.contactUp,
            key: 's:$peerHex',
            tsMs: nextArchiveStamp(),
            payload: {'status': contact.status.name},
          ),
        );
        await emit(
          DeviceSyncEvent(
            kind: DeviceSyncKind.contactUp,
            key: peerHex,
            tsMs: nextArchiveStamp(),
            payload: contactPrefsPayload(contact),
          ),
        );
        final policy = contactPolicyEvent(
          contact.nodeId,
          contactPrefsPayload(contact),
        );
        if (policy != null) {
          await emit(policy);
        }
      }
      step();

      final logicalRead = await fence.read(
        () => _storage.readPositions(conversation.id),
      );
      for (final event in deviceReadPositionEvents(
        conversation.id, logicalRead, nextArchiveStamp,
      )) {
        await emit(event);
      }
      final readAt = await fence.read(
        () => _storage.readMarker(conversation.id),
      );
      if (readAt > 0) {
        await emit(
          DeviceSyncEvent(
            kind: DeviceSyncKind.readMark,
            key: conversation.id,
            // The watermark IS the timestamp, as in the live emit: two devices
            // that read independently converge on the later one.
            tsMs: readAt,
            payload: const {},
          ),
        );
      }
      step();

      for (final message in await fence.read(
        () => _storage.loadMessages(conversation.id),
      )) {
        attachments.addAll(_attachmentIds(message));
        await emit(_mirrorOf(peerHex, message));
        step();
      }
    }

    // 5. The call journal.
    for (final entry in await fence.read(_storage.callLogEntries)) {
      await emit(
        DeviceSyncEvent(
          kind: DeviceSyncKind.callLog,
          key: entry.id,
          tsMs: entry.atMs,
          payload: entry.toJson(),
        ),
      );
      step();
    }

    // 6. Groups and Spaces, one snapshot each: the manifest, the signed
    //    control log, the epoch keys and the history.
    //
    //    Whole snapshots rather than rows, because that is the unit the group
    //    layer already knows how to write and to read — the same one a device
    //    seed sends a sibling. Rows would mean a second merge, written here,
    //    disagreeing with the one on the wire.
    var groupsCarried = 0;
    final skippedGroups = <String>[];
    final groups = _groups;
    var unavailableSections = counted.unavailableSections;
    if (groups != null) {
      List<String> ids = const [];
      try {
        ids = await _readOptional(fence, groups.archivableGroupIds);
      } catch (_) {
        fence.check();
        unavailableSections = true;
      }
      for (final gid in ids) {
        String? snapshot;
        try {
          snapshot = await _readOptional(
            fence,
            () => groups.archiveSnapshot(gid),
          );
        } catch (_) {
          fence.check();
          unavailableSections = true;
        }
        if (snapshot == null) {
          skippedGroups.add(gid);
          continue;
        }
        final payload = Uint8List.fromList(utf8.encode(snapshot));
        if (payload.length > kTransferMaxRecordBytes) {
          // Named, not silently dropped: the same discipline as an oversize
          // file. A record this long is one the importer refuses outright, so
          // writing it would lose the whole archive rather than one group.
          skippedGroups.add(gid);
          continue;
        }
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.group,
            meta: {'gid': gid},
            payload: payload,
          ),
        );
        records++;
        groupsCarried++;
        step();
      }
    }

    // 7. The cloud tree: items, folders, note heads, trash and the share
    //    registry, as the LWW rows they already are.
    //
    //    Rows rather than a snapshot, because unlike a group there is no
    //    snapshot to take — the cloud state IS a fold over these events, and
    //    they ride the same `sync` record every conversation does.
    var cloudRows = 0;
    for (final layer in _cloud) {
      final List<DeviceSyncEvent> events;
      try {
        events = await _readOptional(fence, layer.archivableCloudEvents);
      } catch (_) {
        fence.check();
        unavailableSections = true;
        continue;
      }
      for (final event in events) {
        await emit(event);
        cloudRows++;
        step();
      }
    }

    // 8. The files, streamed — a phone must be able to export a gigabyte
    //    without holding a gigabyte — and the content MANIFESTS beside them.
    //
    //    A manifest (`mf:<cid>`) is how a piecewise-stored blob is read back
    //    and how a device knows a piece of content exists. A valid manifest
    //    travels even in an archive without file bytes, so the restored device
    //    can still fetch those files from a peer.
    //    `storedContentIds` holds bare cids — a cid is in it when it has a
    //    payload OR a manifest — so the manifest is asked for by name.
    final skipped = <String>[];
    var files = 0;
    var manifests = 0;
    final snapshot = await fence.read(_storage.sharedContentReferenceSnapshot);
    for (final id in {
      ...snapshot.storedContentIds,
      ...attachments,
    }.where(isTransferableFileId)) {
      final descriptor = await _readManifest(id, fence);
      if (descriptor.bytes case final bytes?) {
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.file,
            meta: {'id': '$kContentManifestFilePrefix$id'},
            payload: bytes,
          ),
        );
        records++;
        manifests++;
      }
      if (!includeFiles) {
        step();
        continue;
      }
      final size = await fence.read(() => _storage.fileSize(id));
      if (size == null ||
          size > _fileCeiling ||
          !await fence.read(() => _storage.hasFile(id)) ||
          !_canExportPayload(size, descriptor)) {
        skipped.add(id);
        continue;
      }
      await writer.addStreamed(
        kind: TransferRecordKind.file,
        meta: {'id': id},
        length: size,
        payload: _fileChunks(id, size, descriptor.manifest, fence),
      );
      records++;
      files++;
      step();
    }

    fence.check();
    await writer.close();
    fence.check();
    return DataExportReport(
      records: records,
      files: files,
      skippedFiles: skipped,
      bytes: bytes,
      groups: groupsCarried,
      skippedGroups: skippedGroups,
      cloudRows: cloudRows,
      contentManifests: manifests,
      unavailableSections: unavailableSections || skippedGroups.isNotEmpty,
    );
  }

  /// The message mirror the live path emits, from a stored message.
  ///
  /// Deliberately the same field names: an importer reading this cannot tell
  /// whether the event arrived over the device group or out of a file, and
  /// that is the property that keeps one merge rule instead of two. Which is
  /// why it is now the SAME BUILDER rather than a second copy of the same
  /// field list — the copy had already drifted, dropping the inline custom
  /// emoji the live emit carries, so an archive round trip lost them.
  ///
  /// [withFileBytes] is false because an archive carries a file's bytes as its
  /// own record; the reference that authorizes a PULL only means something
  /// between two live devices.
  DeviceSyncEvent _mirrorOf(String peerHex, Message message) =>
      deviceMirrorOf(peerHex, message, withFileBytes: false).event;

  static final _attachmentFileId = RegExp(
    r'^(?:[a-fA-F0-9]{64}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12})$',
  );

  // Message metadata is untrusted. Widen the CID-only inventory to actual
  // attachment UUIDs, never to arbitrary internal files named by a message.
  static Iterable<String> _attachmentIds(Message message) => {
    ?message.fileId,
    ?message.fileContentId,
  }.where((id) => _attachmentFileId.hasMatch(id));

  Future<({String config, Uint8List? credential})> _readIdentity(
    _ExportReadFence fence,
  ) async {
    final config = await fence.read(_storage.loadNodeConfig);
    if (config == null || config.trim().isEmpty) {
      throw const DocumentExportException('archive-identity');
    }
    final credential = await fence.read(
      () => readSovereignCredential(_storage),
    );
    final bundle = credential.bundle;
    // A linked device's transport config cannot recreate its public identity.
    final deviceId = _localDeviceNodeIdHex;
    final linked = deviceId != null && _nodeIdHex != deviceId;
    if (credential.corrupt ||
        (bundle == null ? linked : !hasSovereignCredentialEnvelope(bundle))) {
      throw const DocumentExportException('archive-identity');
    }
    return (config: config, credential: bundle);
  }

  Future<_ArchiveManifest> _readManifest(
    String id,
    _ExportReadFence fence,
  ) async {
    final key = '$kContentManifestFilePrefix$id';
    final bytes = await fence.read(
      () => _storage.loadFile(key, maxBytes: kMaxStoredFileBytes),
    );
    final manifest = archivedFileManifest(id, bytes);
    final recorded =
        bytes != null ||
        await fence.read(() => _storage.fileSize(key)) != null ||
        await fence.read(() => _storage.hasFile(key));
    return (
      bytes: manifest == null ? null : bytes,
      manifest: manifest,
      recorded: recorded,
    );
  }

  // Only short legacy attachments can be restored without a known layout.
  bool _canExportPayload(int size, _ArchiveManifest descriptor) {
    if (descriptor.manifest case final manifest?) return manifest.size == size;
    return !descriptor.recorded && size <= kMaxStoredFileBytes;
  }

  Stream<List<int>> _fileChunks(
    String id,
    int size,
    ContentManifest? manifest,
    _ExportReadFence fence,
  ) async* {
    const window = 1 << 20;
    var offset = 0;
    final blockSize = manifest?.pieceSize ?? window;
    while (offset < size) {
      final want = (size - offset).clamp(0, blockSize);
      final chunk = await fence.read(
        () => _storage.readFileRange(id, offset, want),
      );
      if (chunk == null || chunk.length != want) {
        throw const DocumentExportException('source-integrity');
      }
      yield manifest == null
          ? chunk
          : requireVerifiedExportPiece(manifest, offset, chunk);
      offset += want;
    }
  }
}
