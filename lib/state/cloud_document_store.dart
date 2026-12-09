import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../core/ids.dart';
import '../core/boot_session_clock.dart';
import '../core/error_journal.dart';
import '../data/storage/storage.dart';
import '../domain/cloud_document.dart';
import '../domain/cloud_document_envelope.dart';
import '../domain/cloud_document_replication.dart';
import '../domain/cloud_document_payload.dart';

const int _maxDocumentControls = 4096;
const int _maxDocumentOperations = 100000;
const int _maxDocumentEpochs = 1024;

class CloudDocumentStoredBundle {
  CloudDocumentStoredBundle({
    required this.root,
    required List<CloudDocumentControlEntry> controls,
    required List<CloudDocumentOperation> operations,
    required List<CloudDocumentEpochEnvelopeBundle> envelopes,
    required Map<int, Uint8List> localEpochKeys,
    List<CloudDocumentEncryptedPayload> payloads = const [],
    Map<String, CloudDocumentFrameKind> pendingPublications = const {},
    Map<String, String> pendingRevocations = const {},
    this.ownerFanoutState,
    this.recovered = false,
    this.storageRevision,
  }) : controls = List.unmodifiable(controls),
       operations = List.unmodifiable(operations),
       envelopes = List.unmodifiable(envelopes),
       localEpochKeys = Map.unmodifiable(localEpochKeys),
       payloads = List.unmodifiable(payloads),
       pendingPublications = Map.unmodifiable(pendingPublications),
       pendingRevocations = Map.unmodifiable(pendingRevocations);

  final CloudDocumentRoot root;
  final List<CloudDocumentControlEntry> controls;
  final List<CloudDocumentOperation> operations;
  final List<CloudDocumentEpochEnvelopeBundle> envelopes;
  final List<CloudDocumentEncryptedPayload> payloads;

  /// Local-only intent to admit the current signed state to the outbox.
  /// Never encoded in a network frame.
  final Map<String, CloudDocumentFrameKind> pendingPublications;

  /// Peer -> digest of the exact archived snapshot at revocation. Unlike
  /// current-member publications, these must never follow later edits.
  final Map<String, String> pendingRevocations;

  /// Local owner watermark for the exact signed state whose fanout intent
  /// was committed. A legacy/unmarked state gets one repair on a member re-drive.
  final String? ownerFanoutState;

  List<String> get publicationPeers =>
      [...pendingPublications.keys, ...pendingRevocations.keys]..sort();

  CloudDocumentStoredBundle withPendingPublications(
    Map<String, CloudDocumentFrameKind> pending, {
    Map<String, String>? revocations,
    String? ownerFanoutState,
  }) => CloudDocumentStoredBundle(
    root: root,
    controls: controls,
    operations: operations,
    envelopes: envelopes,
    localEpochKeys: localEpochKeys,
    payloads: payloads,
    pendingPublications: pending,
    pendingRevocations: revocations ?? pendingRevocations,
    ownerFanoutState: ownerFanoutState ?? this.ownerFanoutState,
    recovered: recovered,
    storageRevision: storageRevision,
  );

  /// Read-only recovery from a prior valid A/B generation.
  final bool recovered;

  /// Fingerprint of the exact saved bytes that produced this snapshot.
  /// It is local optimistic-concurrency metadata, never part of the wire.
  final String? storageRevision;

  /// Decrypted keys live only inside the deniable hidden-volume file. Callers
  /// receive fresh byte copies on load and must not write them to ordinary disk.
  final Map<int, Uint8List> localEpochKeys;

  void wipeLocalEpochKeys() {
    for (final key in localEpochKeys.values) {
      key.fillRange(0, key.length, 0);
    }
  }

  Map<String, dynamic> toJson() => {
    'v': 2,
    'root': root.toJson(),
    'controls': controls.map((entry) => entry.toJson()).toList(),
    'operations': operations.map((entry) => entry.toJson()).toList(),
    'envelopes': envelopes.map((entry) => entry.toJson()).toList(),
    'payloads': payloads.map((entry) => entry.toJson()).toList(),
    if (pendingPublications.isNotEmpty)
      'publications': {
        for (final peer in pendingPublications.keys.toList()..sort())
          peer: pendingPublications[peer]!.name,
      },
    if (pendingRevocations.isNotEmpty)
      'revocations': {
        for (final peer in pendingRevocations.keys.toList()..sort())
          peer: pendingRevocations[peer]!,
      },
    if (ownerFanoutState != null) 'ownerFanoutState': ownerFanoutState,
    'keys': {
      for (final epoch in (localEpochKeys.keys.toList()..sort()))
        '$epoch': base64Encode(localEpochKeys[epoch]!),
    },
  };

  bool get isStructurallyValid {
    if (CloudDocumentRoot.fromJson(root.toJson()) == null ||
        controls.length > _maxDocumentControls ||
        operations.length > _maxDocumentOperations ||
        envelopes.length > _maxDocumentEpochs ||
        payloads.length > _maxDocumentOperations ||
        localEpochKeys.length > _maxDocumentEpochs ||
        (ownerFanoutState != null &&
            !_digestPattern.hasMatch(ownerFanoutState!)) ||
        pendingPublications.length > 256 ||
        pendingRevocations.length > _maxDocumentControls ||
        pendingRevocations.entries.any(
          (entry) =>
              !_validPeer(entry.key) ||
              !_digestPattern.hasMatch(entry.value) ||
              pendingPublications.containsKey(entry.key),
        ) ||
        pendingPublications.entries.any(
          (entry) => !_validPublication(entry.key, entry.value),
        ) ||
        controls.any(
          (entry) =>
              entry.documentId != root.documentId ||
              CloudDocumentControlEntry.fromJson(entry.toJson()) == null,
        ) ||
        operations.any(
          (entry) =>
              entry.documentId != root.documentId ||
              CloudDocumentOperation.fromJson(entry.toJson()) == null,
        ) ||
        envelopes.any(
          (entry) =>
              entry.documentId != root.documentId ||
              CloudDocumentEpochEnvelopeBundle.fromJson(entry.toJson()) == null,
        ) ||
        payloads.any(
          (entry) =>
              entry.documentId != root.documentId || !entry.isStructurallyValid,
        )) {
      return false;
    }
    final payloadByOperation = <String, CloudDocumentEncryptedPayload>{};
    for (final payload in payloads) {
      if (payloadByOperation.containsKey(payload.operationId)) return false;
      payloadByOperation[payload.operationId] = payload;
    }
    if (payloadByOperation.length != operations.length) return false;
    for (final operation in operations) {
      final payload = payloadByOperation[operation.operationId];
      if (payload == null ||
          payload.membershipEpoch != operation.membershipEpoch ||
          payload.payloadHash != operation.payloadHash) {
        return false;
      }
    }
    final expected = <int, Set<(String, String)>>{
      root.baseEpoch: {(root.epochKeyCommitment, root.epochEnvelopeHash)},
    };
    for (final control in controls) {
      expected.putIfAbsent(control.nextEpoch, () => {}).add((
        control.epochKeyCommitment,
        control.epochEnvelopeHash,
      ));
    }
    final envelopeEpochs = <int>{};
    for (final envelope in envelopes) {
      if (!envelopeEpochs.add(envelope.epoch) ||
          !(expected[envelope.epoch]?.contains((
                envelope.keyCommitment,
                envelope.bundleHash,
              )) ??
              false)) {
        return false;
      }
    }
    for (final entry in localEpochKeys.entries) {
      if (entry.key < 0 || entry.value.length != 32) return false;
      final commitment = cloudDocumentEpochKeyCommitment(
        documentId: root.documentId,
        epoch: entry.key,
        key: entry.value,
      );
      if (!(expected[entry.key]?.any(
            (candidate) => candidate.$1 == commitment,
          ) ??
          false)) {
        return false;
      }
    }
    return true;
  }

  static bool _validPublication(String peer, CloudDocumentFrameKind kind) {
    if (kind != CloudDocumentFrameKind.invite &&
        kind != CloudDocumentFrameKind.snapshot &&
        kind != CloudDocumentFrameKind.delta) {
      return false;
    }
    return _validPeer(peer);
  }

  static final _digestPattern = RegExp(r'^[0-9a-f]{64}$');

  static bool _validPeer(String peer) {
    try {
      return NodeId.fromHex(peer).hex == peer;
    } catch (_) {
      return false;
    }
  }

  static CloudDocumentStoredBundle? fromJson(Object? value) {
    if (value is! Map || (value['v'] != 1 && value['v'] != 2)) return null;
    final root = CloudDocumentRoot.fromJson(value['root']);
    final rawControls = value['controls'];
    final rawOperations = value['operations'];
    final rawEnvelopes = value['envelopes'];
    final rawKeys = value['keys'];
    final rawPayloads = value['v'] == 2 ? value['payloads'] : const [];
    if (root == null ||
        rawControls is! List ||
        rawControls.length > _maxDocumentControls ||
        rawOperations is! List ||
        rawOperations.length > _maxDocumentOperations ||
        rawEnvelopes is! List ||
        rawEnvelopes.length > _maxDocumentEpochs ||
        rawKeys is! Map ||
        rawKeys.length > _maxDocumentEpochs ||
        rawPayloads is! List ||
        rawPayloads.length > _maxDocumentOperations) {
      return null;
    }
    final controls = rawControls
        .map(CloudDocumentControlEntry.fromJson)
        .whereType<CloudDocumentControlEntry>()
        .toList();
    final operations = rawOperations
        .map(CloudDocumentOperation.fromJson)
        .whereType<CloudDocumentOperation>()
        .toList();
    final envelopes = rawEnvelopes
        .map(CloudDocumentEpochEnvelopeBundle.fromJson)
        .whereType<CloudDocumentEpochEnvelopeBundle>()
        .toList();
    final payloads = rawPayloads
        .map(CloudDocumentEncryptedPayload.fromJson)
        .whereType<CloudDocumentEncryptedPayload>()
        .toList();
    if (controls.length != rawControls.length ||
        operations.length != rawOperations.length ||
        envelopes.length != rawEnvelopes.length ||
        payloads.length != rawPayloads.length) {
      return null;
    }
    final publications = <String, CloudDocumentFrameKind>{};
    if (value.containsKey('publications')) {
      final raw = value['publications'];
      if (raw is! Map || raw.length > 256) return null;
      for (final entry in raw.entries) {
        if (entry.key is! String || entry.value is! String) return null;
        final kind = CloudDocumentFrameKind.fromName(entry.value as String);
        final peer = entry.key as String;
        if (kind == null || !_validPublication(peer, kind)) return null;
        publications[peer] = kind;
      }
    }
    final revocations = <String, String>{};
    if (value.containsKey('revocations')) {
      final raw = value['revocations'];
      if (raw is! Map || raw.length > _maxDocumentControls) return null;
      for (final entry in raw.entries) {
        if (entry.key is! String ||
            entry.value is! String ||
            !_validPeer(entry.key as String) ||
            !_digestPattern.hasMatch(entry.value as String) ||
            publications.containsKey(entry.key)) {
          return null;
        }
        revocations[entry.key as String] = entry.value as String;
      }
    }
    final ownerFanout = value['ownerFanoutState'];
    if (value.containsKey('ownerFanoutState') &&
        (ownerFanout is! String || !_digestPattern.hasMatch(ownerFanout))) {
      return null;
    }
    final keys = <int, Uint8List>{};
    CloudDocumentStoredBundle? reject([Uint8List? extra]) {
      extra?.fillRange(0, extra.length, 0);
      for (final key in keys.values) {
        key.fillRange(0, key.length, 0);
      }
      return null;
    }

    try {
      for (final entry in rawKeys.entries) {
        if (entry.key is! String || entry.value is! String) return reject();
        final epoch = int.tryParse(entry.key as String);
        final key = Uint8List.fromList(base64Decode(entry.value as String));
        if (epoch == null ||
            epoch < 0 ||
            key.length != 32 ||
            entry.key != '$epoch' ||
            keys.containsKey(epoch)) {
          return reject(key);
        }
        keys[epoch] = key;
      }
    } catch (_) {
      return reject();
    }
    final bundle = CloudDocumentStoredBundle(
      root: root,
      controls: controls,
      operations: operations,
      envelopes: envelopes,
      localEpochKeys: keys,
      payloads: payloads,
      pendingPublications: publications,
      pendingRevocations: revocations,
      ownerFanoutState: ownerFanout as String?,
    );
    if (!bundle.isStructurallyValid) {
      return reject();
    }
    return bundle;
  }
}

/// Deniable, bounded local prepare marker. It contains no document content or
/// epoch key; persistence only keeps a restarted editor from writing across a
/// convergence cut it already acknowledged.
class CloudDocumentQuiescenceFreezeRecord {
  const CloudDocumentQuiescenceFreezeRecord({
    required this.documentId,
    required this.rootHash,
    required this.stateHash,
    required this.roundId,
    required this.expiresAtMs,
    this.bootDeadline,
  });

  final String documentId;
  final String rootHash;
  final String stateHash;
  final String roundId;
  final int expiresAtMs;

  /// Optional local same-boot elapsed witness. Never part of a signed frame.
  final BootRelativeDeadline? bootDeadline;

  Map<String, dynamic> toJson() => {
    'v': 1,
    'did': documentId,
    'root': rootHash,
    'state': stateHash,
    'round': roundId,
    'expiresAt': expiresAtMs,
    if (bootDeadline != null) 'bootDuration': bootDeadline!.toJson(),
  };

  static CloudDocumentQuiescenceFreezeRecord? fromJson(Object? value) {
    if (value is! Map || value['v'] != 1) return null;
    final documentId = value['did'];
    final rootHash = value['root'];
    final stateHash = value['state'];
    final roundId = value['round'];
    final expiresAt = value['expiresAt'];
    final rawDeadline = value['bootDuration'];
    final bootDeadline = BootRelativeDeadline.parse(rawDeadline);
    bool hash(String? candidate) =>
        candidate != null &&
        candidate.length == 64 &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(candidate);
    if (documentId is! String ||
        !hash(documentId) ||
        rootHash is! String ||
        !hash(rootHash) ||
        stateHash is! String ||
        !hash(stateHash) ||
        roundId is! String ||
        !hash(roundId) ||
        expiresAt is! int ||
        expiresAt < 0 ||
        (rawDeadline != null &&
            (bootDeadline == null ||
                bootDeadline.calendarExpiryMs != expiresAt))) {
      return null;
    }
    return CloudDocumentQuiescenceFreezeRecord(
      documentId: documentId,
      rootHash: rootHash,
      stateHash: stateHash,
      roundId: roundId,
      expiresAtMs: expiresAt,
      bootDeadline: bootDeadline,
    );
  }
}

class CloudDocumentMetadataUnreadable implements Exception {
  const CloudDocumentMetadataUnreadable();

  @override
  String toString() => 'Saved cloud document metadata is unreadable';
}

class CloudDocumentRevisionChanged implements Exception {
  const CloudDocumentRevisionChanged();

  @override
  String toString() => 'Saved document changed before this edit committed';
}

typedef _AtomicRead<T> = ({
  T value,
  String slot,
  bool recovered,
  String revision,
});

class CloudDocumentStore {
  CloudDocumentStore(this._storage);

  final Storage _storage;
  static final _writeTails = Expando<Future<void>>();

  static const String _indexKey = 'cloud.documents.index.v1';
  static const String _pendingKey = 'cloud.documents.pending.v1';
  static const String _inviteIndexKey = 'cloud.document.invites.index.v1';
  static const String _invitePendingKey = 'cloud.document.invites.pending.v1';

  String _documentKey(String documentId) => 'cloud.document.v1.$documentId';
  String _inviteKey(String documentId) =>
      'cloud.document.invite.v1.$documentId';
  String _quiescenceKey(String documentId) =>
      'cloud.document.quiescence.v1.$documentId';

  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _writeTails[_storage] ?? Future<void>.value();
    final result = previous.then((_) => action());
    _writeTails[_storage] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<String?> _readSetting(String key) async {
    try {
      return await _storage.getSetting(key);
    } catch (_, stack) {
      Error.throwWithStackTrace(const CloudDocumentMetadataUnreadable(), stack);
    }
  }

  Future<_AtomicRead<T>?> _readAtomic<T>(
    String key,
    T? Function(Object? decoded) decode, {
    bool requireCurrent = false,
    bool allowRemoved = false,
  }) async {
    final active = await _readSetting('$key.active');
    if (active == '' && allowRemoved) return null;
    if (active != null && active != 'a' && active != 'b') {
      throw const CloudDocumentMetadataUnreadable();
    }
    final slots = active == null
        ? const ['a', 'b']
        : [active, if (!requireCurrent) active == 'a' ? 'b' : 'a'];
    var known = active != null;
    for (final slot in slots) {
      final file = '$key.$slot';
      T? value;
      try {
        final bytes = await _storage.loadFile(file);
        if (bytes == null) {
          known =
              known ||
              await _storage.fileSize(file) != null ||
              await _storage.hasFile(file);
          continue;
        }
        known = true;
        value = decode(jsonDecode(utf8.decode(bytes)));
        if (value == null) continue;
        var recovered = active != null && active != slot;
        // If the first publish was interrupted before saving its pointer,
        // a single fully written slot can still be recovered. Two slots
        // without a pointer have no authoritative ordering.
        if (active == null) {
          final other = '$key.${slot == 'a' ? 'b' : 'a'}';
          try {
            recovered =
                await _storage.fileSize(other) != null ||
                await _storage.hasFile(other);
          } catch (_) {
            recovered = true;
          }
          if (requireCurrent && recovered) {
            throw const CloudDocumentMetadataUnreadable();
          }
        }
        return (
          value: value,
          slot: slot,
          recovered: recovered,
          revision: crypto.sha256.convert(bytes).toString(),
        );
      } catch (_) {
        if (value is CloudDocumentStoredBundle) value.wipeLocalEpochKeys();
        // A refused read is uncertainty, not absence. The read-only path
        // can still display a valid predecessor.
        known = true;
      }
    }
    if (known) throw const CloudDocumentMetadataUnreadable();
    return null;
  }

  Future<T?> _loadAtomic<T>(
    String key,
    T? Function(Object? decoded) decode, {
    bool requireCurrent = false,
    bool allowRemoved = false,
  }) async => (await _readAtomic(
    key,
    decode,
    requireCurrent: requireCurrent,
    allowRemoved: allowRemoved,
  ))?.value;

  Future<String> _nextSlot<T>(
    String key,
    T? Function(Object?) decode, {
    bool allowRemoved = false,
  }) async {
    final current = await _readAtomic(
      key,
      decode,
      requireCurrent: true,
      allowRemoved: allowRemoved,
    );
    if (current?.value case final CloudDocumentStoredBundle bundle) {
      bundle.wipeLocalEpochKeys();
    }
    return current?.slot == 'a' ? 'b' : 'a';
  }

  Future<void> _commitSetting(String key, String value) async {
    try {
      await _storage.putSetting(key, value);
    } catch (error, stack) {
      try {
        if (await _storage.getSetting(key) == value) return;
      } catch (_) {}
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> _saveAtomicTo(String key, String slot, String value) async {
    final file = '$key.$slot';
    final bytes = Uint8List.fromList(utf8.encode(value));
    await _writeFileConfirmed(file, bytes, name: 'cloud-document-log');
    await _commitSetting('$key.active', slot);
  }

  Future<void> _writeFileConfirmed(
    String file,
    Uint8List bytes, {
    required String name,
  }) async {
    try {
      await _storage.storeFile(file, bytes, name: name);
    } catch (error, stack) {
      // A lost write acknowledgement does not by itself mean the new slot
      // is incomplete. Confirm exact bytes before advancing its pointer.
      try {
        final saved = await _storage.loadFile(file);
        if (saved == null ||
            saved.length != bytes.length ||
            !Iterable<int>.generate(
              bytes.length,
            ).every((i) => saved[i] == bytes[i])) {
          Error.throwWithStackTrace(error, stack);
        }
      } catch (_) {
        Error.throwWithStackTrace(error, stack);
      }
    }
  }

  CloudDocumentStoredBundle? _decodeDocument(String id, Object? decoded) {
    final bundle = CloudDocumentStoredBundle.fromJson(decoded);
    if (bundle != null && bundle.root.documentId.hex != id) {
      bundle.wipeLocalEpochKeys();
      return null;
    }
    return bundle;
  }

  Future<CloudDocumentStoredBundle?> load(
    String documentId, {
    bool requireCurrent = false,
  }) async {
    final read = await _readAtomic(
      _documentKey(documentId),
      (decoded) => _decodeDocument(documentId, decoded),
      requireCurrent: requireCurrent,
    );
    if (read == null) return null;
    final bundle = read.value;
    final published = read.recovered
        ? const <String>{}
        : await _published(documentId, read);
    return CloudDocumentStoredBundle(
      root: bundle.root,
      controls: bundle.controls,
      operations: bundle.operations,
      envelopes: bundle.envelopes,
      localEpochKeys: bundle.localEpochKeys,
      payloads: bundle.payloads,
      pendingPublications: read.recovered
          ? const {}
          : (Map.of(bundle.pendingPublications)
              ..removeWhere((peer, _) => published.contains(peer))),
      pendingRevocations: read.recovered
          ? const {}
          : (Map.of(bundle.pendingRevocations)
              ..removeWhere((peer, _) => published.contains(peer))),
      ownerFanoutState: bundle.ownerFanoutState,
      recovered: read.recovered,
      storageRevision: read.revision,
    );
  }

  String _publicationReceiptKey(String id) => '${_documentKey(id)}.published';

  /// A bounded receipt for one exact bundle revision. Invalid/unreadable
  /// receipts cannot suppress a publication. Re-delivery is idempotent.
  Future<Set<String>> _published(
    String id,
    _AtomicRead<CloudDocumentStoredBundle> read,
  ) async {
    final peers = read.value.publicationPeers;
    if (peers.isEmpty) return {};
    try {
      final raw = await _storage.getSetting(_publicationReceiptKey(id));
      if (raw == null || !raw.startsWith('${read.revision}:')) return {};
      final bits = raw.substring(read.revision.length + 1);
      if (bits.startsWith('b')) {
        // Compact bitset for many historical withdrawals. Old ASCII receipts
        // remain readable; malformed lengths or padding are never accepted.
        final mask = base64Decode(bits.substring(1));
        if (mask.length != (peers.length + 7) ~/ 8 ||
            (peers.length % 8 != 0 && mask.last >> (peers.length % 8) != 0)) {
          return {};
        }
        return {
          for (var i = 0; i < peers.length; i++)
            if (mask[i ~/ 8] & (1 << (i % 8)) != 0) peers[i],
        };
      }
      if (bits.length != peers.length || !RegExp(r'^[01]+$').hasMatch(bits)) {
        return {};
      }
      return {
        for (var i = 0; i < peers.length; i++)
          if (bits[i] == '1') peers[i],
      };
    } catch (_) {
      return {};
    }
  }

  /// Retire only admissions belonging to the exact committed generation.
  /// Receipt updates do not consume the previous recovery slot. If another
  /// edit won the race, it retains its pending intent and may re-drive it.
  Future<void> markPublicationsQueued(
    CloudDocumentStoredBundle bundle,
    Set<String> peers,
  ) => _serialized(() async {
    if (peers.isEmpty) return;
    final id = bundle.root.documentId.hex;
    final revision =
        bundle.storageRevision ??
        crypto.sha256
            .convert(utf8.encode(jsonEncode(bundle.toJson())))
            .toString();
    final read = await _readAtomic(
      _documentKey(id),
      (decoded) => _decodeDocument(id, decoded),
      requireCurrent: true,
    );
    if (read == null) throw const CloudDocumentRevisionChanged();
    try {
      if (read.revision != revision) throw const CloudDocumentRevisionChanged();
      final published = await _published(id, read);
      published.addAll(peers);
      final ordered = read.value.publicationPeers;
      if (read.value.pendingRevocations.isEmpty) {
        final bits = ordered
            .map((peer) => published.contains(peer) ? '1' : '0')
            .join();
        await _commitSetting(_publicationReceiptKey(id), '$revision:$bits');
        return;
      }
      final mask = Uint8List((ordered.length + 7) ~/ 8);
      for (var i = 0; i < ordered.length; i++) {
        if (published.contains(ordered[i])) mask[i ~/ 8] |= 1 << (i % 8);
      }
      await _commitSetting(
        _publicationReceiptKey(id),
        '$revision:b${base64Encode(mask)}',
      );
    } finally {
      read.value.wipeLocalEpochKeys();
    }
  });

  static List<String>? _decodeIndex(Object? decoded) {
    if (decoded is! Map || decoded['v'] != 1 || decoded['ids'] is! List) {
      return null;
    }
    final raw = decoded['ids'] as List;
    final ids = raw.whereType<String>().toList();
    if (ids.length != raw.length ||
        ids.length > 100000 ||
        ids.toSet().length != ids.length) {
      return null;
    }
    try {
      for (final id in ids) {
        if (NodeId.fromHex(id).hex != id) return null;
      }
    } catch (_) {
      return null;
    }
    return ids..sort();
  }

  static void _checkPending(String id) {
    try {
      if (NodeId.fromHex(id).hex == id) return;
    } catch (_) {}
    throw const CloudDocumentMetadataUnreadable();
  }

  Future<({List<String> ids, bool recovered})> documentIndexSnapshot({
    bool requireCurrent = false,
  }) async {
    final result = await _readAtomic(
      _indexKey,
      _decodeIndex,
      requireCurrent: requireCurrent,
    );
    final ids = (result?.value ?? const <String>[]).toSet();
    var recovered = result?.recovered ?? false;
    final pending = await _readSetting(_pendingKey);
    if (pending != null && pending.isNotEmpty) {
      _checkPending(pending);
      final bundle = await load(pending, requireCurrent: requireCurrent);
      if (bundle != null) {
        ids.add(pending);
        recovered = recovered || bundle.recovered;
        bundle.wipeLocalEpochKeys();
      }
    }
    return (ids: ids.toList()..sort(), recovered: recovered);
  }

  Future<List<String>> listDocumentIds({bool requireCurrent = false}) async =>
      (await documentIndexSnapshot(requireCurrent: requireCurrent)).ids;

  Future<bool> currentDocumentIndexReadable() async {
    try {
      await documentIndexSnapshot(requireCurrent: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  CloudDocumentPendingInvite? _decodeInvite(String id, Object? decoded) {
    final invite = CloudDocumentPendingInvite.fromJson(decoded);
    return invite?.frame.root.documentId.hex == id ? invite : null;
  }

  Future<_AtomicRead<CloudDocumentPendingInvite>?> _readInvite(
    String id, {
    required bool requireCurrent,
  }) => _readAtomic(
    _inviteKey(id),
    (decoded) => _decodeInvite(id, decoded),
    requireCurrent: requireCurrent,
    allowRemoved: true,
  );

  Future<CloudDocumentPendingInvite?> loadPendingInvite(
    String documentId, {
    bool requireCurrent = false,
  }) async {
    final read = await _readInvite(documentId, requireCurrent: requireCurrent);
    if (read == null) return null;
    final invite = read.value;
    return CloudDocumentPendingInvite(
      sender: invite.sender,
      receivedAtMs: invite.receivedAtMs,
      frame: invite.frame,
      withdrawn: invite.withdrawn,
      awaitingInvite: invite.awaitingInvite,
      storageRevision: read.revision,
      recovered: read.recovered,
    );
  }

  CloudDocumentQuiescenceFreezeRecord? _decodeFreeze(
    String id,
    Object? decoded,
  ) {
    final freeze = CloudDocumentQuiescenceFreezeRecord.fromJson(decoded);
    return freeze?.documentId == id ? freeze : null;
  }

  Future<CloudDocumentQuiescenceFreezeRecord?> loadQuiescenceFreeze(
    String documentId,
  ) => _loadAtomic(
    _quiescenceKey(documentId),
    (decoded) => _decodeFreeze(documentId, decoded),
    requireCurrent: true,
    allowRemoved: true,
  );

  Future<void> saveQuiescenceFreeze(
    CloudDocumentQuiescenceFreezeRecord freeze,
  ) => _serialized(() async {
    if (CloudDocumentQuiescenceFreezeRecord.fromJson(freeze.toJson()) == null) {
      throw ArgumentError('invalid cloud document quiescence freeze');
    }
    final key = _quiescenceKey(freeze.documentId);
    final slot = await _nextSlot(
      key,
      (decoded) => _decodeFreeze(freeze.documentId, decoded),
      allowRemoved: true,
    );
    await _saveAtomicTo(key, slot, jsonEncode(freeze.toJson()));
  });

  Future<void> _retireSlots(String key) async {
    for (final slot in ['a', 'b']) {
      try {
        await _storage.deleteStoredFile('$key.$slot');
      } catch (error, stack) {
        errorJournal.record(
          kind: 'cloud-document-retire',
          error: error,
          stack: stack,
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
    }
  }

  Future<void> removeQuiescenceFreeze(String documentId) =>
      _serialized(() async {
        final key = _quiescenceKey(documentId);
        // Confirm absence before deleting either predecessor. A refused
        // cleanup must not cause a retired freeze to be loaded again.
        await _commitSetting('$key.active', '');
        await _retireSlots(key);
      });

  Future<List<String>> listPendingInviteIds({
    bool requireCurrent = false,
  }) async {
    final result = await _loadAtomic(
      _inviteIndexKey,
      _decodeIndex,
      requireCurrent: requireCurrent,
    );
    final ids = (result ?? const <String>[]).toSet();
    final pending = await _readSetting(_invitePendingKey);
    if (pending != null && pending.isNotEmpty) {
      _checkPending(pending);
      if (await loadPendingInvite(pending, requireCurrent: requireCurrent) !=
          null) {
        ids.add(pending);
      }
    }
    return ids.toList()..sort();
  }

  /// Before reusing the one-slot discovery journal for a different document,
  /// fold the previous committed orphan into the durable index. A second
  /// interrupted write must not make the first committed object unreachable.
  Future<void> _protectPendingIndex(
    String id,
    Set<String> discovered, {
    required String pendingKey,
    required String indexKey,
  }) async {
    final pending = await _readSetting(pendingKey);
    if (pending == null ||
        pending.isEmpty ||
        pending == id ||
        !discovered.contains(pending)) {
      return;
    }
    final index = await _readAtomic(
      indexKey,
      _decodeIndex,
      requireCurrent: true,
    );
    if (index?.value.contains(pending) == true) return;
    await _saveAtomicTo(
      indexKey,
      index?.slot == 'a' ? 'b' : 'a',
      jsonEncode({'v': 1, 'ids': (discovered.toList()..sort())}),
    );
  }

  Future<void> savePendingInvite(CloudDocumentPendingInvite invite) =>
      _saveInvite(invite, compareRevision: false);

  Future<void> savePendingInviteReplacing(
    CloudDocumentPendingInvite invite, {
    required CloudDocumentPendingInvite? previous,
  }) {
    if (previous != null &&
        (previous.recovered ||
            previous.storageRevision == null ||
            previous.frame.root.documentId != invite.frame.root.documentId)) {
      return Future.error(const CloudDocumentRevisionChanged());
    }
    return _saveInvite(
      invite,
      compareRevision: true,
      expectedRevision: previous?.storageRevision,
    );
  }

  Future<void> _saveInvite(
    CloudDocumentPendingInvite invite, {
    required bool compareRevision,
    String? expectedRevision,
  }) => _serialized(() async {
    final id = invite.frame.root.documentId.hex;
    if (invite.recovered ||
        invite.sender != invite.frame.root.owner ||
        CloudDocumentPendingInvite.fromJson(invite.toJson()) == null) {
      throw ArgumentError('invalid cloud document invite');
    }
    final current = await _readInvite(id, requireCurrent: true);
    if (compareRevision && current?.revision != expectedRevision) {
      throw const CloudDocumentRevisionChanged();
    }
    final ids = (await listPendingInviteIds(requireCurrent: true)).toSet();
    await _protectPendingIndex(
      id,
      ids,
      pendingKey: _invitePendingKey,
      indexKey: _inviteIndexKey,
    );
    ids.add(id);
    final key = _inviteKey(id);
    final slot = current?.slot == 'a' ? 'b' : 'a';
    final indexSlot = await _nextSlot(_inviteIndexKey, _decodeIndex);
    await _commitSetting(_invitePendingKey, id);
    await _saveAtomicTo(key, slot, jsonEncode(invite.toJson()));
    await _saveAtomicTo(
      _inviteIndexKey,
      indexSlot,
      jsonEncode({'v': 1, 'ids': (ids.toList()..sort())}),
    );
    await _commitSetting(_invitePendingKey, '');
  });

  Future<void> removePendingInvite(String documentId) =>
      _removeInvite(documentId, compareRevision: false);

  Future<void> removePendingInviteReplacing(
    CloudDocumentPendingInvite previous,
  ) {
    if (previous.recovered || previous.storageRevision == null) {
      return Future.error(const CloudDocumentRevisionChanged());
    }
    return _removeInvite(
      previous.frame.root.documentId.hex,
      compareRevision: true,
      expectedRevision: previous.storageRevision,
    );
  }

  Future<void> _removeInvite(
    String documentId, {
    required bool compareRevision,
    String? expectedRevision,
  }) => _serialized(() async {
    if (compareRevision) {
      final current = await _readInvite(documentId, requireCurrent: true);
      if (current?.revision != expectedRevision) {
        throw const CloudDocumentRevisionChanged();
      }
    }
    final ids = (await listPendingInviteIds(requireCurrent: true)).toSet()
      ..remove(documentId);
    final indexSlot = await _nextSlot(_inviteIndexKey, _decodeIndex);
    final key = _inviteKey(documentId);
    await _commitSetting('$key.active', '');
    if (await _storage.getSetting(_invitePendingKey) == documentId) {
      await _commitSetting(_invitePendingKey, '');
    }
    await _saveAtomicTo(
      _inviteIndexKey,
      indexSlot,
      jsonEncode({'v': 1, 'ids': (ids.toList()..sort())}),
    );
    await _retireSlots(key);
  });

  Future<void> save(CloudDocumentStoredBundle bundle) =>
      _save(bundle, compareRevision: false);

  /// Commit only against the exact generation the caller read. A newly
  /// created document supplies null, which means it must not already exist.
  /// This comparison runs inside the shared storage write lane, not before it.
  Future<void> saveReplacing(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle? previous,
  }) {
    if (previous != null &&
        (previous.recovered ||
            previous.storageRevision == null ||
            previous.root.documentId != bundle.root.documentId)) {
      return Future.error(const CloudDocumentRevisionChanged());
    }
    return _save(
      bundle,
      compareRevision: true,
      expectedRevision: previous?.storageRevision,
    );
  }

  /// An edit by a non-owner depends on both the committed document and the
  /// pending owner state. A concurrently recorded interruption must win over
  /// a stale editor's write, even if the historical document did not change.
  Future<void> saveMemberEdit(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle previous,
    required String? pendingRevision,
  }) {
    if (previous.recovered ||
        previous.storageRevision == null ||
        previous.root.documentId != bundle.root.documentId) {
      return Future.error(const CloudDocumentRevisionChanged());
    }
    return _save(
      bundle,
      compareRevision: true,
      expectedRevision: previous.storageRevision,
      checkPendingRevision: true,
      pendingRevision: pendingRevision,
    );
  }

  static String revocationDigest(String encoded) =>
      crypto.sha256.convert(utf8.encode(encoded)).toString();

  String _revocationFile(String id, String peer) =>
      'cloud.document.revocation.v1.${revocationDigest('$id:$peer')}';

  Future<String> loadRevocationNotice(
    CloudDocumentStoredBundle bundle,
    String peer,
  ) async {
    final expected = bundle.pendingRevocations[peer];
    if (bundle.recovered || expected == null) {
      throw const CloudDocumentMetadataUnreadable();
    }
    final bytes = await _storage.loadFile(
      _revocationFile(bundle.root.documentId.hex, peer),
      maxBytes: maxCloudDocumentFrameEncodedChars,
    );
    if (bytes == null || crypto.sha256.convert(bytes).toString() != expected) {
      throw const CloudDocumentMetadataUnreadable();
    }
    return utf8.decode(bytes);
  }

  /// Archive only the immutable cut being committed. Its stable name can be
  /// reused after a failed attempt, but never while a current bundle refers
  /// to another cut for this peer. The document pointer commits the intent.
  Future<void> saveRevoking(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle previous,
    required String peer,
    required String encoded,
  }) {
    if (previous.recovered ||
        previous.storageRevision == null ||
        previous.root.documentId != bundle.root.documentId ||
        bundle.pendingRevocations[peer] != revocationDigest(encoded)) {
      return Future.error(const CloudDocumentRevisionChanged());
    }
    return _save(
      bundle,
      compareRevision: true,
      expectedRevision: previous.storageRevision,
      revocation: (peer: peer, encoded: encoded),
    );
  }

  Future<void> _retireRevocation(String id, String peer) async {
    try {
      await _storage.deleteStoredFile(_revocationFile(id, peer));
    } catch (error, stack) {
      errorJournal.record(
        kind: 'cloud-document-revocation-retire',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  /// Check the exact pending invitation in the same storage lane as the
  /// document commit, after opening keys but before publishing local state.
  Future<void> saveAdopting(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle? previous,
    required CloudDocumentPendingInvite invite,
  }) {
    if (invite.recovered ||
        !invite.actionable ||
        invite.storageRevision == null ||
        invite.frame.root.documentId != bundle.root.documentId ||
        (previous != null &&
            (previous.recovered ||
                previous.storageRevision == null ||
                previous.root.documentId != bundle.root.documentId))) {
      return Future.error(const CloudDocumentRevisionChanged());
    }
    return _save(
      bundle,
      compareRevision: true,
      expectedRevision: previous?.storageRevision,
      expectedInviteRevision: invite.storageRevision,
    );
  }

  Future<void> _save(
    CloudDocumentStoredBundle bundle, {
    required bool compareRevision,
    String? expectedRevision,
    String? expectedInviteRevision,
    bool checkPendingRevision = false,
    String? pendingRevision,
    ({String peer, String encoded})? revocation,
  }) => _serialized(() async {
    if (!bundle.isStructurallyValid || bundle.recovered) {
      throw ArgumentError('invalid or recovered cloud document bundle');
    }
    final id = bundle.root.documentId.hex;
    if (checkPendingRevision) {
      final pending = await _readInvite(id, requireCurrent: true);
      if (pending?.revision != pendingRevision) {
        throw const CloudDocumentRevisionChanged();
      }
    }
    if (expectedInviteRevision != null) {
      final invite = await _readInvite(id, requireCurrent: true);
      if (invite == null ||
          invite.revision != expectedInviteRevision ||
          !invite.value.actionable) {
        throw const CloudDocumentRevisionChanged();
      }
    }
    // Prove that both editable snapshots are current before replacing the
    // pending marker or writing either slot. Never overwrite the only good
    // predecessor after the active slot has become unreadable.
    final ids = (await listDocumentIds(requireCurrent: true)).toSet();
    final key = _documentKey(id);
    final current = await _readAtomic(
      key,
      (decoded) => _decodeDocument(id, decoded),
      requireCurrent: true,
    );
    current?.value.wipeLocalEpochKeys();
    if (compareRevision && current?.revision != expectedRevision) {
      throw const CloudDocumentRevisionChanged();
    }
    final priorRevocations =
        current?.value.pendingRevocations ?? const <String, String>{};
    for (final entry in bundle.pendingRevocations.entries) {
      if (entry.key == revocation?.peer) {
        if (priorRevocations.containsKey(entry.key) &&
            priorRevocations[entry.key] != entry.value) {
          throw const CloudDocumentRevisionChanged();
        }
      } else if (priorRevocations[entry.key] != entry.value) {
        throw const CloudDocumentRevisionChanged();
      }
    }
    await _protectPendingIndex(
      id,
      ids,
      pendingKey: _pendingKey,
      indexKey: _indexKey,
    );
    ids.add(id);
    final slot = current?.slot == 'a' ? 'b' : 'a';
    final indexSlot = await _nextSlot(_indexKey, _decodeIndex);
    final encodedBundle = jsonEncode(bundle.toJson());
    try {
      if (revocation != null) {
        await _writeFileConfirmed(
          _revocationFile(id, revocation.peer),
          Uint8List.fromList(utf8.encode(revocation.encoded)),
          name: 'cloud-document-revocation',
        );
      }
      await _commitSetting(_pendingKey, id);
      await _saveAtomicTo(key, slot, encodedBundle);
      await _saveAtomicTo(
        _indexKey,
        indexSlot,
        jsonEncode({'v': 1, 'ids': (ids.toList()..sort())}),
      );
      await _commitSetting(_pendingKey, '');
    } catch (error, stack) {
      // Index publication happens after the document pointer. A failed reply
      // is not proof that the ACL/edit didn't commit. The pending marker can
      // make the exact committed generation discoverable despite that error.
      var committed = false;
      var noticeUnreferenced = false;
      try {
        final after = await _readAtomic(
          key,
          (decoded) => _decodeDocument(id, decoded),
          requireCurrent: true,
        );
        try {
          noticeUnreferenced =
              revocation != null &&
              after != null &&
              !after.value.pendingRevocations.containsKey(revocation.peer);
          committed =
              after?.revision == revocationDigest(encodedBundle) &&
              (await listDocumentIds(requireCurrent: true)).contains(id);
        } finally {
          after?.value.wipeLocalEpochKeys();
        }
      } catch (_) {
        // Uncertain state retains any staged notice for recovery.
      }
      if (!committed) {
        if (revocation != null &&
            noticeUnreferenced &&
            !priorRevocations.containsKey(revocation.peer)) {
          await _retireRevocation(id, revocation.peer);
        }
        Error.throwWithStackTrace(error, stack);
      }
      errorJournal.record(
        kind: 'cloud-document-index-publish',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
    for (final peer in priorRevocations.keys) {
      if (!bundle.pendingRevocations.containsKey(peer)) {
        await _retireRevocation(id, peer);
      }
    }
  });
}
