import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart' as crypto;

import '../core/async_tasks.dart';
import '../core/async_read_scope.dart';
import '../core/boot_session_clock.dart';
import '../core/continuous_elapsed_clock.dart';
import '../core/ids.dart';
import '../core/error_journal.dart';
import '../core/log.dart';
import '../crypto/blake3.dart';
import '../domain/cloud_capability.dart';
import '../domain/cloud_collection_crdt.dart';
import '../domain/cloud_document.dart';
import '../domain/cloud_document_envelope.dart';
import '../domain/cloud_document_replication.dart';
import '../domain/cloud_document_payload.dart';
import '../domain/cloud_rich_text_crdt.dart';
import '../domain/content_manifest.dart';
import 'cloud_capability_service.dart'
    show
        CloudCapabilityEndpointPort,
        CloudCapabilityNetworkPort,
        CloudCapabilityReturnEndpoints;
import 'cloud_document_crypto.dart';
import 'cloud_document_envelope_service.dart';
import 'cloud_document_store.dart';
import 'cloud_folder_share.dart' show CloudFolderShareStorage;
import 'cloud_member_content.dart';

typedef CloudDocumentFrameSender =
    Future<void> Function(NodeId peer, String documentId, String frameJson);
typedef CloudDocumentAcceptedContact = Future<bool> Function(NodeId peer);

/// Storage surface the member content coordinator needs: range reads to
/// serve chunks, presence checks to compute the servable set, and whole-file
/// writes to adopt a downloaded file.
abstract interface class CloudMemberFolderStoragePort
    implements CloudFolderShareStorage {
  Future<bool> hasFile(String contentId);
  Future<void> storeFile(String contentId, Uint8List bytes, {String? name});

  /// Persist a verified piece. [hasFile] turns true once every piece has landed.
  Future<void> storeVerifiedFilePiece(
    ContentManifest manifest,
    int pieceIndex,
    Uint8List bytes, {
    String? name,
  });
}

const int defaultCloudDocumentAutoCompactionEntries = 256;
const int maxCloudDocumentQuiescenceRounds = 128;

class CloudDocumentQuiescenceStatus {
  const CloudDocumentQuiescenceStatus({
    required this.stateHash,
    required this.requiredEditors,
    required this.acknowledgedEditors,
  });

  final String stateHash;
  final Set<String> requiredEditors;
  final Set<String> acknowledgedEditors;

  bool get complete => requiredEditors.difference(acknowledgedEditors).isEmpty;
}

class _OwnerQuiescenceRound {
  _OwnerQuiescenceRound({
    required this.rootHash,
    required this.generation,
    required this.stateHash,
    required this.roundId,
    required this.startedAt,
    required this.requiredEditors,
  });

  final String rootHash;
  final int generation;
  final String stateHash;
  final String roundId;
  final Duration startedAt;
  final Set<String> requiredEditors;
  final Map<String, CloudDocumentQuiescenceAck> acknowledgements = {};
}

class _MemberQuiescenceFreeze {
  const _MemberQuiescenceFreeze({
    required this.rootHash,
    required this.stateHash,
    required this.roundId,
    required this.deadline,
  });

  final String rootHash;
  final String stateHash;
  final String roundId;
  final Duration deadline;
}

class _QuiescenceDispatch {
  const _QuiescenceDispatch({
    required this.documentId,
    required this.frameJson,
    required this.recipients,
    required this.roundId,
  });

  final String documentId;
  final String roundId;
  final String frameJson;
  final List<NodeId> recipients;
}

class CloudDocumentView {
  const CloudDocumentView({
    required this.root,
    required this.currentEpoch,
    required this.members,
    required this.localRole,
    this.recovered = false,
  });

  final CloudDocumentRoot root;
  final int currentEpoch;
  final Map<String, CloudDocumentRole> members;
  final CloudDocumentRole? localRole;
  final bool recovered;
}

/// Explicit consent is bound to both versions. A newer edit or offer must
/// never inherit permission to discard an earlier local branch.
class CloudDocumentAdoptionConflict implements Exception {
  const CloudDocumentAdoptionConflict(
    this.documentId,
    this.localRevision,
    this.inviteRevision,
  );
  final String documentId;
  final String localRevision;
  final String inviteRevision;
}

class CloudDocumentMutationResult {
  const CloudDocumentMutationResult({
    required this.documentId,
    this.failedRecipients = const [],
  });

  final String documentId;
  final List<NodeId> failedRecipients;
  bool get fullyQueued => failedRecipients.isEmpty;
}

class CloudDocumentCompactionResult extends CloudDocumentMutationResult {
  const CloudDocumentCompactionResult({
    required super.documentId,
    required this.generation,
    required this.controlsBefore,
    required this.operationsBefore,
    required this.envelopesBefore,
    required this.payloadsBefore,
    required this.operationsAfter,
    super.failedRecipients,
  });

  final int generation;
  final int controlsBefore;
  final int operationsBefore;
  final int envelopesBefore;
  final int payloadsBefore;
  final int operationsAfter;
}

class CloudRichTextDocumentState {
  const CloudRichTextDocumentState({
    required this.snapshot,
    required this.currentEpoch,
    required this.localRole,
    this.recovered = false,
  });

  final CloudRichTextSnapshot snapshot;
  final int currentEpoch;
  final CloudDocumentRole? localRole;
  final bool recovered;

  bool get canEdit =>
      !recovered &&
      (localRole == CloudDocumentRole.owner ||
          localRole == CloudDocumentRole.editor);
}

class CloudCollectionDocumentState {
  const CloudCollectionDocumentState({
    required this.kind,
    required this.snapshot,
    required this.currentEpoch,
    required this.localRole,
    this.recovered = false,
  });

  final CloudDocumentKind kind;
  final CloudCollectionSnapshot snapshot;
  final int currentEpoch;
  final CloudDocumentRole? localRole;
  final bool recovered;

  bool get canEdit =>
      !recovered &&
      (localRole == CloudDocumentRole.owner ||
          localRole == CloudDocumentRole.editor);

  List<CloudTask> get tasks {
    if (kind != CloudDocumentKind.taskList) return const [];
    return snapshot.rows.map(CloudTask.fromRow).nonNulls.toList();
  }

  List<CloudCalendarEvent> get events {
    if (kind != CloudDocumentKind.calendar) return const [];
    return snapshot.rows.map(CloudCalendarEvent.fromRow).nonNulls.toList();
  }

  List<CloudFileEntry> get files {
    if (kind != CloudDocumentKind.fileCollection) return const [];
    return snapshot.rows.map(CloudFileEntry.fromRow).nonNulls.toList();
  }
}

typedef _MemberGrantFence = ({
  bool blocked,
  bool unreadable,
  String? pendingRevision,
});

/// Replicates signed document logs without borrowing group authorization.
/// Transport admission is accepted-contact-only; this layer independently
/// checks document signatures, membership epochs and recipient envelopes.
class CloudDocumentReplicationService {
  factory CloudDocumentReplicationService({
    required NodeId localNodeId,
    required int ourCertVersion,
    required CloudDocumentStore store,
    required CloudDocumentEnvelopeService envelopes,
    required CloudDocumentFrameSender sendFrame,
    CloudDocumentSigner? signer,
    CloudDocumentAcceptedContact? acceptedContact,
    bool Function(CloudDocumentRoot root)? verifyRoot,
    bool Function(CloudDocumentControlEntry entry)? verifyControl,
    bool Function(CloudDocumentOperation operation)? verifyOperation,
    bool Function(CloudDocumentQuiescenceAck ack)? verifyQuiescenceAck,
    DateTime Function()? now,
    Duration Function()? elapsed,
    Future<BootSessionClock?> Function()? bootClock,
    Random? random,
    int automaticCompactionEntries = defaultCloudDocumentAutoCompactionEntries,
    Duration automaticQuiescenceDelay = const Duration(seconds: 2),
    Duration quiescenceAckMaxAge = const Duration(minutes: 2),
    Duration quiescenceFreezeDuration = const Duration(minutes: 10),
    CloudCapabilityNetworkPort? memberContentNetwork,
    CloudMemberFolderStoragePort? memberContentStorage,
    Future<int?> Function()? memberProviderSlot,
    int memberHostLimit = 3,
    Duration memberFetchTimeout = const Duration(seconds: 30),
    Duration memberHostLifetime = const Duration(days: 30),
  }) => CloudDocumentReplicationService._(
    localNodeId: localNodeId,
    ourCertVersion: ourCertVersion,
    store: store,
    envelopes: envelopes,
    sendFrame: sendFrame,
    signer: signer,
    acceptedContact: acceptedContact ?? (_) async => true,
    verifyRoot: verifyRoot ?? verifyCloudDocumentRoot,
    verifyControl: verifyControl ?? verifyCloudDocumentControl,
    verifyOperation: verifyOperation ?? verifyCloudDocumentOperation,
    verifyQuiescenceAck:
        verifyQuiescenceAck ?? verifyCloudDocumentQuiescenceAck,
    now: now ?? DateTime.now,
    elapsed: elapsed ?? startContinuousElapsedClock(),
    bootClockReader: bootClock ?? discoverBootSessionClock,
    random: random ?? Random.secure(),
    automaticCompactionEntries: automaticCompactionEntries,
    automaticQuiescenceDelay: automaticQuiescenceDelay,
    quiescenceAckMaxAge: quiescenceAckMaxAge,
    quiescenceFreezeDuration: quiescenceFreezeDuration,
    memberContentNetwork: memberContentNetwork,
    memberContentStorage: memberContentStorage,
    memberProviderSlot: memberProviderSlot,
    memberHostLimit: memberHostLimit,
    memberFetchTimeout: memberFetchTimeout,
    memberHostLifetime: memberHostLifetime,
  );

  CloudDocumentReplicationService._({
    required this.localNodeId,
    required this.ourCertVersion,
    required this._store,
    required this._envelopes,
    required this._sendFrame,
    required this._signer,
    required this._acceptedContact,
    required this._verifyRoot,
    required this._verifyControl,
    required this._verifyOperation,
    required this._verifyQuiescenceAck,
    required this._now,
    required this._elapsed,
    required this._bootClockReader,
    required this._random,
    required this._automaticCompactionEntries,
    required this._automaticQuiescenceDelay,
    required this._quiescenceAckMaxAge,
    required this._quiescenceFreezeDuration,
    required CloudCapabilityNetworkPort? memberContentNetwork,
    required CloudMemberFolderStoragePort? memberContentStorage,
    required Future<int?> Function()? memberProviderSlot,
    required int memberHostLimit,
    required Duration memberFetchTimeout,
    required this._memberHostLifetime,
  }) : _memberNetwork = memberContentNetwork,
       _memberStorage = memberContentStorage,
       // ignore: prefer_initializing_formals
       memberProviderSlot = memberProviderSlot,
       _memberHostLimit = memberHostLimit,
       // ignore: prefer_initializing_formals
       _memberFetchTimeout = memberFetchTimeout,
       assert(memberHostLimit >= 0),
       assert(_memberHostLifetime > Duration.zero),
       assert(_automaticCompactionEntries >= 0),
       assert(!_automaticQuiescenceDelay.isNegative),
       assert(_quiescenceAckMaxAge > Duration.zero),
       assert(_quiescenceFreezeDuration >= _quiescenceAckMaxAge);

  final NodeId localNodeId;
  final int ourCertVersion;
  final CloudDocumentStore _store;
  final CloudDocumentEnvelopeService _envelopes;
  final CloudDocumentFrameSender _sendFrame;
  final CloudDocumentSigner? _signer;
  final CloudDocumentAcceptedContact _acceptedContact;
  final bool Function(CloudDocumentRoot root) _verifyRoot;
  final bool Function(CloudDocumentControlEntry entry) _verifyControl;
  final bool Function(CloudDocumentOperation operation) _verifyOperation;
  final bool Function(CloudDocumentQuiescenceAck ack) _verifyQuiescenceAck;
  final DateTime Function() _now;
  final Duration Function() _elapsed;
  final Future<BootSessionClock?> Function() _bootClockReader;
  Future<BootSessionClock?>? _bootClockFuture;
  final Random _random;
  final int _automaticCompactionEntries;
  final Duration _automaticQuiescenceDelay;
  final Duration _quiescenceAckMaxAge;
  final Duration _quiescenceFreezeDuration;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  Future<void> _writeTail = Future.value();
  final _localWrites = AsyncTasks();
  final _waitingActions = <Completer<void>>{};
  final _pendingSends = <Completer<void>>{};
  final _pendingPublicationDocuments = <String>{};
  Timer? _publicationRetryTimer;
  Timer? _publicationSoonTimer;
  bool _publicationRetryAgain = false;
  bool _publicationDiscoveryNeeded = true;
  bool _publicationRetryRunning = false;
  final LinkedHashMap<String, _OwnerQuiescenceRound> _ownerRounds =
      LinkedHashMap();
  final Map<String, _MemberQuiescenceFreeze> _memberFreezes = {};
  final Map<String, Timer> _automaticQuiescenceTimers = {};
  final Set<String> _scheduledQuiescentCompactions = {};

  // ── Member content hosting (shared ACL folders) ──────────────────────────
  // The epoch key never leaves this service: hosts are created and re-keyed
  // here, and the derived rendezvous identity means only current members can
  // even locate the endpoint. All ports are optional — without them the
  // metadata path works as before and no bytes are served.
  final CloudCapabilityNetworkPort? _memberNetwork;
  final CloudMemberFolderStoragePort? _memberStorage;

  /// Resolves this device's provider slot for member content hosting.
  ///
  /// Settable because the device list lives in GroupService, which keeps THIS
  /// service alive and so cannot be read from the provider that builds it
  /// without closing a dependency cycle. GroupService installs the real
  /// resolver once built; until then the constructor's default applies, which
  /// is correct for a single-device identity.
  ///
  /// Resolved per host rather than captured: devices join and leave the group
  /// while this service is alive, and the slot is an index into that group.
  /// Which of this identity's devices this one is, among those hosting.
  ///
  /// NULL means "not knowable right now", and it is not the same as 0. Every
  /// device of an identity derives the same member host seed and alias, so the
  /// slot is the only thing that keeps two of them from registering as one
  /// provider — and a guessed slot is the collision it exists to stop. When
  /// the answer is unknown this device does not host at all (report20
  /// XV20-M9).
  Future<int?> Function()? memberProviderSlot;

  Future<void> Function(NodeId, Uint8List, Uint8List, Uint8List, Uint8List)?
  learnEditorDocument;
  final int _memberHostLimit;
  final Duration _memberFetchTimeout;
  final Duration _memberHostLifetime;
  final Map<String, _MemberFolderHostState> _memberHosts = {};
  final Map<String, Future<void>> _retiringMemberHosts = {};
  final _memberDownloads = AsyncTasks();
  final _memberReads = AsyncReadScope();
  static const _memberProbeTimeout = Duration(seconds: 20);
  final _memberReturnEndpoints = CloudCapabilityReturnEndpoints();

  /// How many times each document's host has been torn down for a rotation.
  ///
  /// The fence for the race that made instant revocation not instant: a
  /// reconcile reads epoch N, and while it is inside `network.host` — an onion
  /// registration, seconds — a revoke rotates to N+1, tears the host down
  /// (finding nothing, because the new one is not in the map yet) and returns.
  /// The reconcile then installs its host under the OLD epoch key, and the
  /// member that was just revoked can keep pulling bytes until the debounced
  /// reconcile catches up — 300ms at best, and longer whenever ongoing edits
  /// keep resetting that debounce.
  ///
  /// Counted per document rather than globally so a rotation in one folder
  /// does not throw away hosting work for another.
  final Map<String, int> _memberHostRevocations = {};
  Timer? _memberHostTimer;
  Timer? _memberLeaseTimer;
  Future<void> _memberHostTail = Future.value();
  bool _memberHostsClosed = false;
  Future<void>? _closing;

  Stream<void> get changes => _changes.stream;

  bool get canMutate => !_memberHostsClosed && _signer?.selfId == localNodeId;

  /// Opaque row id generated by the same cryptographically secure source as
  /// signed document operation ids. It carries no document or author data.
  String newCollectionEntityId() => _randomHex32();

  Future<T> _serialized<T>(Future<T> Function() action) {
    if (_memberHostsClosed) {
      return Future.error(StateError('document service closed'));
    }
    final gate = Completer<void>();
    _waitingActions.add(gate);
    final previous = _writeTail;
    final result = gate.future.then((_) {
      if (_memberHostsClosed) throw StateError('document service closed');
      return action();
    });
    _writeTail = result.then<void>((_) {}, onError: (_) {});
    unawaited(
      previous.then<void>((_) {
        if (!_waitingActions.remove(gate)) return;
        if (_memberHostsClosed) {
          gate.completeError(StateError('document service closed'));
        } else {
          gate.complete();
        }
      }),
    );
    return result;
  }

  /// Include local delivery intent in the same A/B generation as the edit.
  /// A subsequent edit coalesces unpublished state without losing a pending
  /// invitation or a root-transition snapshot. Inbound state preserves the
  /// outstanding intent but never creates new recipients.
  Future<CloudDocumentStoredBundle> _saveDocument(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle? previous,
    Map<String, CloudDocumentFrameKind> publish = const {},
    CloudDocumentPendingInvite? adopting,
    _MemberGrantFence? membershipGuard,
    ({String peer, String encoded})? revocation,
  }) async {
    final revocations = Map<String, String>.of(
      previous?.pendingRevocations ?? const {},
    );
    if (revocation != null) {
      revocations[revocation.peer] = CloudDocumentStore.revocationDigest(
        revocation.encoded,
      );
    }
    final pending = Map<String, CloudDocumentFrameKind>.of(
      adopting == null ? previous?.pendingPublications ?? const {} : const {},
    );
    for (final entry in publish.entries) {
      final prior = pending[entry.key];
      pending[entry.key] = prior == CloudDocumentFrameKind.invite
          ? prior!
          : prior == CloudDocumentFrameKind.snapshot &&
                entry.value == CloudDocumentFrameKind.delta
          ? prior!
          : entry.value;
    }
    final owner = bundle.root.owner == localNodeId;
    String? fanoutState;
    if (pending.isNotEmpty || revocations.isNotEmpty || owner) {
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) {
        throw StateError('document publication state rejected');
      }
      final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final members = fold.epochs[latest]!.members;
      if (owner) fanoutState = _replicationStateHash(frame, fold);
      pending.removeWhere(
        (peer, kind) =>
            peer == localNodeId.hex ||
            !members.containsKey(peer) ||
            !members.containsKey(localNodeId.hex) ||
            (kind == CloudDocumentFrameKind.invite &&
                bundle.root.owner != localNodeId),
      );
      // A later grant supersedes a not-yet-admitted withdrawal. Never
      // replay a historical cut to somebody who is a current member again.
      revocations.removeWhere(
        (peer, _) =>
            bundle.root.owner != localNodeId || members.containsKey(peer),
      );
    }
    final saved = bundle.withPendingPublications(
      pending,
      revocations: revocations,
      ownerFanoutState: fanoutState,
    );
    // Track before the write: the write may commit its document generation
    // even if index publication subsequently fails.
    final id = bundle.root.documentId.hex;
    if (saved.publicationPeers.isNotEmpty) _pendingPublicationDocuments.add(id);
    await _localWrites.runRequired(() {
      if (revocation != null) {
        return _store.saveRevoking(
          saved,
          previous: previous!,
          peer: revocation.peer,
          encoded: revocation.encoded,
        );
      }
      if (adopting != null) {
        return _store.saveAdopting(saved, previous: previous, invite: adopting);
      }
      if (membershipGuard != null) {
        return _store.saveMemberEdit(
          saved,
          previous: previous!,
          pendingRevision: membershipGuard.pendingRevision,
        );
      }
      return _store.saveReplacing(saved, previous: previous);
    });
    if (saved.publicationPeers.isEmpty) _pendingPublicationDocuments.remove(id);
    return saved;
  }

  Map<String, CloudDocumentFrameKind> _publishToMembers(
    Iterable<String> members,
    CloudDocumentFrameKind kind,
  ) => {
    for (final peer in members)
      if (peer != localNodeId.hex) peer: kind,
  };

  /// Members need not add every other document participant as a contact.
  /// Preserve direct sync wherever possible, and always queue their owner
  /// route (the owner durably fans the merged state out to its members).
  Future<Map<String, CloudDocumentFrameKind>> _publishLocalEdits(
    CloudDocumentRoot root,
    Iterable<String> members,
  ) async {
    if (root.owner == localNodeId) {
      return _publishToMembers(members, CloudDocumentFrameKind.delta);
    }
    final targets = <String, CloudDocumentFrameKind>{};
    for (final id in members) {
      if (id == localNodeId.hex) continue;
      if (id == root.owner.hex) {
        targets[id] = CloudDocumentFrameKind.delta;
      } else {
        try {
          if (await _acceptedContact(NodeId.fromHex(id))) {
            targets[id] = CloudDocumentFrameKind.delta;
          }
        } catch (_) {
          // Optional direct route. The required owner intent remains durable.
        }
      }
    }
    return targets;
  }

  Future<List<NodeId>> _dispatchPublications(
    CloudDocumentStoredBundle bundle, {
    Set<String> recoveryInvites = const {},
  }) async {
    final id = bundle.root.documentId.hex;
    if (bundle.root.owner != localNodeId &&
        bundle.pendingPublications.isNotEmpty) {
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold) ||
          (await _memberGrantFence(bundle, fold)).blocked) {
        return bundle.pendingPublications.keys.map(NodeId.fromHex).toList();
      }
    }
    final failed = <NodeId>[];
    final queued = <String>{};
    final viaOwner = <String>{};
    for (final entry in bundle.pendingPublications.entries) {
      final peer = NodeId.fromHex(entry.key);
      try {
        if (!await _acceptedContact(peer)) {
          if (bundle.root.owner != localNodeId && peer != bundle.root.owner) {
            // A direct contact may have been removed since the local edit,
            // or this intent may predate owner relay. Resolve through the
            // owner below only after confirmed durable admission.
            viaOwner.add(entry.key);
            continue;
          }
          throw StateError('document recipient not accepted');
        }
        await _send(
          peer,
          entry.value,
          bundle,
          requireOwner: entry.value == CloudDocumentFrameKind.invite,
        );
        if (entry.value == CloudDocumentFrameKind.invite &&
            recoveryInvites.contains(entry.key)) {
          // The invite might already have been adopted before its admission
          // receipt was lost. Existing members ignore same-epoch invitations;
          // the accompanying snapshot merges updates into an adopted replica.
          await sendSnapshot(peer, bundle);
        }
        queued.add(entry.key);
      } catch (_) {
        failed.add(peer);
      }
    }
    if (viaOwner.isNotEmpty) {
      try {
        final owner = bundle.root.owner;
        if (!queued.contains(owner.hex)) {
          if (!await _acceptedContact(owner)) {
            throw StateError('document owner not accepted');
          }
          await sendDelta(owner, bundle);
          queued.add(owner.hex);
          failed.removeWhere((peer) => peer == owner);
        }
        // These are settled delivery routes, not direct recipient ACKs.
        queued.addAll(viaOwner);
      } catch (_) {
        failed.addAll(viaOwner.map(NodeId.fromHex));
      }
    }
    for (final peerHex in bundle.pendingRevocations.keys) {
      final peer = NodeId.fromHex(peerHex);
      try {
        if (!await _acceptedContact(peer)) {
          throw StateError('document withdrawal recipient not accepted');
        }
        await _sendArchivedRevocation(bundle, peer);
        queued.add(peerHex);
      } catch (error, stack) {
        failed.add(peer);
        if (!_memberHostsClosed) {
          errorJournal.record(
            kind: 'cloud-document-withdrawal-admission',
            error: error,
            stack: stack,
            atMs: _now().millisecondsSinceEpoch,
          );
        }
      }
    }
    if (queued.isNotEmpty) {
      try {
        await _localWrites.runRequired(
          () => _store.markPublicationsQueued(bundle, queued),
        );
      } catch (error, stack) {
        // Delivery was admitted but its local receipt was not confirmed.
        // Keep the intent for a safe, idempotent retry.
        errorJournal.record(
          kind: 'cloud-document-publication-receipt',
          error: error,
          stack: stack,
          atMs: _now().millisecondsSinceEpoch,
        );
        return [...failed, for (final peer in queued) NodeId.fromHex(peer)];
      }
    }
    if (failed.isEmpty) _pendingPublicationDocuments.remove(id);
    return failed;
  }

  Future<void> _sendArchivedRevocation(
    CloudDocumentStoredBundle bundle,
    NodeId peer,
  ) async {
    final current = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
    final currentFold = _fold(current);
    if (bundle.root.owner != localNodeId ||
        !_completeAndValid(current, currentFold)) {
      throw StateError('document withdrawal has no current owner state');
    }
    final epoch = currentFold.epochs.keys.reduce((a, b) => a > b ? a : b);
    if (currentFold.epochs[epoch]!.members.containsKey(peer.hex)) {
      throw StateError('document withdrawal superseded by membership');
    }
    final encoded = await _store.loadRevocationNotice(bundle, peer.hex);
    final frame = CloudDocumentFrame.decode(encoded);
    if (frame == null ||
        frame.kind != CloudDocumentFrameKind.snapshot ||
        frame.root.owner != localNodeId ||
        frame.root.documentId != bundle.root.documentId) {
      throw StateError('document withdrawal frame rejected');
    }
    final fold = _fold(frame);
    if (!_completeAndValid(frame, fold) || fold.acceptedControls.isEmpty) {
      throw StateError('document withdrawal frame rejected');
    }
    final revoke = fold.acceptedControls.last;
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    // The archived cut must end at the exact signed removal. No post-removal
    // payloads or later epoch material may be carried by this retry.
    if (revoke.op != CloudDocumentControlOp.revoke ||
        revoke.target != peer ||
        revoke.nextEpoch != latest ||
        fold.epochs[latest]!.members.containsKey(peer.hex) ||
        fold.epochs[revoke.membershipEpoch]?.members.containsKey(peer.hex) !=
            true ||
        frame.operations.any((entry) => entry.membershipEpoch >= latest)) {
      throw StateError('document withdrawal cut rejected');
    }
    await _sendWhileOpen(peer, frame.root.documentId.hex, encoded);
  }

  /// Only hosted application services schedule periodic recovery. Tests and
  /// other callers may explicitly run a pass. No new full-state fanout is
  /// generated for documents with no outstanding admission intent.
  void startPublicationRetry() {
    if (_memberHostsClosed || _publicationRetryTimer != null) return;
    _publicationRetryTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(retryPendingPublications());
    });
    unawaited(retryPendingPublications());
  }

  void _schedulePublicationSoon() {
    if (_memberHostsClosed || _publicationRetryTimer == null) return;
    if (_publicationRetryRunning) {
      _publicationRetryAgain = true;
      return;
    }
    _publicationSoonTimer ??= Timer(Duration.zero, () {
      _publicationSoonTimer = null;
      unawaited(retryPendingPublications());
    });
  }

  Future<void> retryPendingPublications() async {
    if (_memberHostsClosed || _publicationRetryRunning) return;
    _publicationRetryRunning = true;
    try {
      if (_publicationDiscoveryNeeded) {
        _pendingPublicationDocuments.addAll(
          await _store.listDocumentIds(requireCurrent: true),
        );
        _publicationDiscoveryNeeded = false;
      }
      for (final id in _pendingPublicationDocuments.toList()) {
        if (_memberHostsClosed) break;
        try {
          await _serialized(() async {
            final bundle = await _store.load(id, requireCurrent: true);
            if (bundle == null) {
              _pendingPublicationDocuments.remove(id);
              return;
            }
            try {
              final failed = await _dispatchPublications(
                bundle,
                recoveryInvites: bundle.pendingPublications.keys.toSet(),
              );
              // Discovery also runs at startup for documents with no pending
              // publication. A crash after an edit but before its debounce
              // elapsed must not permanently drop the compaction candidate.
              if (bundle.root.owner == localNodeId && failed.isEmpty) {
                _scheduleAutomaticQuiescence(
                  id,
                  entryCount: bundle.controls.length + bundle.operations.length,
                );
              }
            } finally {
              bundle.wipeLocalEpochKeys();
            }
          });
        } catch (error, stack) {
          if (!_memberHostsClosed) {
            errorJournal.record(
              kind: 'cloud-document-publication-retry',
              error: error,
              stack: stack,
              atMs: _now().millisecondsSinceEpoch,
            );
          }
        }
      }
    } catch (error, stack) {
      if (!_memberHostsClosed) {
        errorJournal.record(
          kind: 'cloud-document-publication-discovery',
          error: error,
          stack: stack,
          atMs: _now().millisecondsSinceEpoch,
        );
      }
    } finally {
      _publicationRetryRunning = false;
      if (_publicationRetryAgain) {
        _publicationRetryAgain = false;
        _schedulePublicationSoon();
      }
    }
  }

  Future<void> _retireInvite(CloudDocumentPendingInvite invite) => _localWrites
      .runRequired(() => _store.removePendingInviteReplacing(invite));

  Future<void> _retireFreeze(String id) =>
      _localWrites.runRequired(() => _store.removeQuiescenceFreeze(id));

  Future<void> _sendWhileOpen(NodeId peer, String id, String frame) async {
    if (_memberHostsClosed) throw StateError('document service closed');
    final cancellation = Completer<void>();
    _pendingSends.add(cancellation);
    try {
      // The transport retains ownership of an admitted outbox operation.
      // A retired editor must not wait for its network acknowledgement.
      await Future.any<void>([
        Future<void>.sync(() => _sendFrame(peer, id, frame)),
        cancellation.future,
      ]);
    } finally {
      _pendingSends.remove(cancellation);
    }
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(null);
    // Every visible state change funnels through here, which makes it the
    // single reconcile trigger for member content hosting: epoch rotations
    // re-key, file add/remove updates the servable set, revocation of our own
    // membership tears the host down.
    _scheduleMemberHostReconcile();
  }

  Future<void> close() {
    if (_closing case final closing?) {
      return closing.timeout(CloudCapabilityReturnEndpoints.retirementTimeout);
    }
    _memberHostsClosed = true;
    for (final gate in _waitingActions.toList()) {
      gate.completeError(StateError('document service closed'));
    }
    _waitingActions.clear();
    for (final cancellation in _pendingSends.toList()) {
      cancellation.completeError(StateError('document service closed'));
    }
    _pendingSends.clear();
    _memberReads.close();
    _memberReturnEndpoints.stopReceiving();
    _memberHostTimer?.cancel();
    _memberLeaseTimer?.cancel();
    _publicationRetryTimer?.cancel();
    _publicationSoonTimer?.cancel();
    for (final id in _memberHosts.keys.toList()) {
      unawaited(_retireMemberHost(id));
    }
    for (final timer in _automaticQuiescenceTimers.values) {
      timer.cancel();
    }
    _automaticQuiescenceTimers.clear();
    _ownerRounds.clear();
    _memberFreezes.clear();
    // Riverpod/widget listeners can still be paused while their container is
    // being torn down. No producer runs after provider disposal, so initiate
    // completion without waiting for those listeners to cancel.
    unawaited(_changes.close());
    _closing = Future.wait([
      // Only accepted local persistence is joined here. The serial action
      // may still be waiting for a network ACK, which is not storage work.
      _localWrites.close().then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) => errorJournal.record(
          kind: 'cloud-document-close-write',
          error: error,
          stack: stack,
          atMs: _now().millisecondsSinceEpoch,
        ),
      ),
      ..._retiringMemberHosts.values,
      _memberDownloads.close().then<void>(
        (_) => _memberReturnEndpoints.drain(),
        onError: (Object _, StackTrace _) => _memberReturnEndpoints.drain(),
      ),
    ]).then<void>((_) {});
    return _closing!.timeout(CloudCapabilityReturnEndpoints.retirementTimeout);
  }

  CloudDocumentFoldResult _fold(CloudDocumentFrame frame) =>
      foldCloudDocumentLog(
        root: frame.root,
        controls: frame.controls,
        operations: frame.operations,
        verifyRoot: _verifyRoot,
        verifyControl: _verifyControl,
        verifyOperation: _verifyOperation,
      );

  bool _completeAndValid(
    CloudDocumentFrame frame,
    CloudDocumentFoldResult fold,
  ) {
    if (!fold.rootValid ||
        fold.rejectedControls.isNotEmpty ||
        fold.rejectedOperations.isNotEmpty ||
        fold.withheldOperations.isNotEmpty ||
        fold.incompleteEpochs.isNotEmpty) {
      return false;
    }
    final payloads = <String, CloudDocumentEncryptedPayload>{};
    for (final payload in frame.payloads) {
      if (payloads.containsKey(payload.operationId)) return false;
      payloads[payload.operationId] = payload;
    }
    if (payloads.length != fold.acceptedOperations.length) return false;
    for (final operation in fold.acceptedOperations) {
      final payload = payloads[operation.operationId];
      if (payload == null ||
          payload.documentId != operation.documentId ||
          payload.membershipEpoch != operation.membershipEpoch ||
          payload.payloadHash != operation.payloadHash) {
        return false;
      }
    }
    final byEpoch = <int, String>{};
    for (final envelope in frame.envelopes) {
      if (byEpoch.putIfAbsent(envelope.epoch, () => envelope.bundleHash) !=
          envelope.bundleHash) {
        return false;
      }
      final epoch = fold.epochs[envelope.epoch];
      if (epoch == null ||
          epoch.epochKeyCommitment != envelope.keyCommitment ||
          epoch.epochEnvelopeHash != envelope.bundleHash) {
        return false;
      }
    }
    final current = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    CloudDocumentEpochEnvelopeBundle? currentEnvelope;
    for (final envelope in frame.envelopes) {
      if (envelope.epoch == current) currentEnvelope = envelope;
    }
    return currentEnvelope != null;
  }

  /// A verified newer owner state may close the old grant while its local
  /// data still needs to remain readable (e.g. an unsent branch). The fence
  /// lives in the pending record so it survives restart and is independent of
  /// whether the user accepts the next offer.
  Future<_MemberGrantFence> _memberGrantFence(
    CloudDocumentStoredBundle stored,
    CloudDocumentFoldResult fold,
  ) async {
    if (stored.root.owner == localNodeId) {
      return (blocked: false, unreadable: false, pendingRevision: null);
    }
    try {
      final pending = await _store.loadPendingInvite(
        stored.root.documentId.hex,
        requireCurrent: true,
      );
      if (pending == null) {
        return (blocked: false, unreadable: false, pendingRevision: null);
      }
      final frame = pending.frame;
      final next = _fold(frame);
      if (pending.sender != stored.root.owner ||
          frame.root.owner != stored.root.owner ||
          !_completeAndValid(frame, next)) {
        throw const CloudDocumentMetadataUnreadable();
      }
      final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final nextEpoch = next.epochs.keys.reduce((a, b) => a > b ? a : b);
      var blocked = false;
      if (nextEpoch > epoch &&
          frame.root.generation >= stored.root.generation) {
        final current = _frameFromStored(
          CloudDocumentFrameKind.snapshot,
          stored,
        );
        if (frame.root.recordHash == current.root.recordHash) {
          if (!_extendsPendingControlPrefix(current, frame)) {
            throw const CloudDocumentMetadataUnreadable();
          }
          blocked = !_continuousLocalMembership(next, epoch);
        } else if (frame.root.generation > stored.root.generation) {
          // A fresh offer on a newer root cannot prove continuity of an old
          // grant whose intervening history has been compacted away.
          blocked = !_continuousLocalMembership(next, epoch);
        }
      }
      return (
        blocked: blocked,
        unreadable: false,
        pendingRevision: pending.storageRevision,
      );
    } on CloudDocumentMetadataUnreadable {
      return (blocked: true, unreadable: true, pendingRevision: null);
    }
  }

  Future<List<CloudDocumentView>> listDocuments() async {
    if (_memberHostsClosed) throw StateError('document service closed');
    final result = <CloudDocumentView>[];
    final index = await _store.documentIndexSnapshot();
    if (_memberHostsClosed) throw StateError('document service closed');
    if (index.recovered && index.ids.isEmpty) {
      throw const CloudDocumentMetadataUnreadable();
    }
    for (final id in index.ids) {
      final stored = await _store.load(id);
      if (_memberHostsClosed) {
        stored?.wipeLocalEpochKeys();
        throw StateError('document service closed');
      }
      if (stored == null) continue;
      try {
        final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
        final fold = _fold(frame);
        if (!_completeAndValid(frame, fold)) continue;
        final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
        final members = fold.epochs[epoch]!.members;
        final grant = await _memberGrantFence(stored, fold);
        if (_memberHostsClosed) throw StateError('document service closed');
        result.add(
          CloudDocumentView(
            root: stored.root,
            currentEpoch: epoch,
            members: Map.unmodifiable(members),
            localRole: grant.blocked ? null : members[localNodeId.hex],
            recovered: stored.recovered || index.recovered || grant.unreadable,
          ),
        );
      } finally {
        stored.wipeLocalEpochKeys();
      }
    }
    result.sort((left, right) {
      final byTime = right.root.createdAtMs.compareTo(left.root.createdAtMs);
      return byTime != 0
          ? byTime
          : left.root.documentId.hex.compareTo(right.root.documentId.hex);
    });
    return result;
  }

  Future<CloudRichTextDocumentState?> loadRichText(String documentId) async {
    if (_memberHostsClosed) return null;
    final stored = await _store.load(documentId);
    if (_memberHostsClosed ||
        stored == null ||
        stored.root.kind != CloudDocumentKind.note ||
        stored.root.codec != cloudRichTextCodecV1) {
      stored?.wipeLocalEpochKeys();
      return null;
    }
    try {
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) return null;
      final snapshot = await _materializeRichText(stored, fold);
      if (snapshot == null) return null;
      final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final grant = await _memberGrantFence(stored, fold);
      final recovered =
          stored.recovered ||
          grant.unreadable ||
          !await _store.currentDocumentIndexReadable();
      if (_memberHostsClosed) return null;
      return CloudRichTextDocumentState(
        snapshot: snapshot,
        currentEpoch: epoch,
        localRole: grant.blocked
            ? null
            : fold.epochs[epoch]!.members[localNodeId.hex],
        recovered: recovered,
      );
    } finally {
      stored.wipeLocalEpochKeys();
    }
  }

  Future<CloudCollectionDocumentState?> loadCollection(
    String documentId,
  ) async {
    if (_memberHostsClosed) return null;
    final stored = await _store.load(documentId);
    final expectedCodec = stored == null
        ? null
        : cloudCollectionCodec(stored.root.kind);
    if (_memberHostsClosed ||
        stored == null ||
        expectedCodec == null ||
        stored.root.codec != expectedCodec) {
      stored?.wipeLocalEpochKeys();
      return null;
    }
    try {
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) return null;
      final snapshot = await _materializeCollection(stored, fold);
      if (snapshot == null) return null;
      final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final grant = await _memberGrantFence(stored, fold);
      final recovered =
          stored.recovered ||
          grant.unreadable ||
          !await _store.currentDocumentIndexReadable();
      if (_memberHostsClosed) return null;
      return CloudCollectionDocumentState(
        kind: stored.root.kind,
        snapshot: snapshot,
        currentEpoch: epoch,
        localRole: grant.blocked
            ? null
            : fold.epochs[epoch]!.members[localNodeId.hex],
        recovered: recovered,
      );
    } finally {
      stored.wipeLocalEpochKeys();
    }
  }

  /// Appends already-planned rich-text operations against an explicit causal
  /// view. Passing the heads shown by an editor is what keeps a remote edit
  /// that arrived later concurrent instead of silently overwriting it.
  Future<CloudDocumentMutationResult?> appendRichTextEdits(
    String documentId,
    List<CloudRichTextEdit> edits, {
    List<String>? parentOperationIds,
  }) => _serialized(() async {
    if (edits.isEmpty) return null;
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return null;
    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null ||
        stored.root.kind != CloudDocumentKind.note ||
        stored.root.codec != cloudRichTextCodecV1) {
      stored?.wipeLocalEpochKeys();
      return null;
    }
    final newCleartexts = <String, Uint8List>{};
    try {
      if (stored.root.owner != localNodeId &&
          await _hasActiveMemberFreeze(documentId, stored.root.recordHash)) {
        return null;
      }
      final oldFrame = _frameFromStored(
        CloudDocumentFrameKind.snapshot,
        stored,
      );
      final oldFold = _fold(oldFrame);
      if (!_completeAndValid(oldFrame, oldFold)) return null;
      final grant = await _memberGrantFence(stored, oldFold);
      if (grant.blocked) return null;
      final epoch = oldFold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final state = oldFold.epochs[epoch]!;
      final role = state.members[localNodeId.hex];
      if (role != CloudDocumentRole.owner && role != CloudDocumentRole.editor) {
        return null;
      }
      final epochKey = stored.localEpochKeys[epoch];
      if (epochKey == null) return null;
      final knownIds = oldFold.acceptedOperations
          .map((operation) => operation.operationId)
          .toSet();
      var heads =
          parentOperationIds == null
                ? _operationHeads(oldFold.acceptedOperations)
                : parentOperationIds.toSet().toList()
            ..sort();
      if (heads.length != heads.toSet().length ||
          heads.any((id) => !knownIds.contains(id))) {
        return null;
      }

      final operations = [...oldFold.acceptedOperations];
      final payloads = [...stored.payloads];
      final authorHead = _latestAuthorHead(
        stored.root,
        operations,
        localNodeId,
      );
      var nextSeq = (authorHead?.seq ?? -1) + 1;
      var previousAuthorHash = authorHead?.hash ?? '';

      Future<CloudDocumentOperation> appendOne(
        CloudRichTextEdit edit,
        List<String> parents,
      ) async {
        if (parents.length > 32) {
          throw StateError('too many document operation parents');
        }
        final clear = edit.encode();
        final unsigned = CloudDocumentOperation(
          documentId: stored.root.documentId,
          membershipEpoch: epoch,
          author: localNodeId,
          seq: nextSeq,
          prevAuthorHash: previousAuthorHash,
          operationId: _randomHex32(),
          parentOperationIds: [...parents]..sort(),
          opType: cloudRichTextOperationType,
          // The payload hash is not part of AEAD AAD; encryption computes the
          // final value and withPayloadHash replaces this valid placeholder.
          payloadHash: _randomHex32(),
          createdAtMs: _now().millisecondsSinceEpoch,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        );
        try {
          final encrypted = await encryptCloudDocumentPayload(
            operation: unsigned,
            clearText: clear,
            epochKey: epochKey,
            random: _random,
          );
          final signed = signer.signOperation(
            unsigned.withPayloadHash(encrypted.payloadHash),
          );
          operations.add(signed);
          payloads.add(encrypted);
          newCleartexts[signed.operationId] = Uint8List.fromList(clear);
          nextSeq++;
          previousAuthorHash = signed.recordHash;
          return signed;
        } finally {
          clear.fillRange(0, clear.length, 0);
        }
      }

      // The signed wire permits 32 parents. Fold a pathological set of
      // concurrent heads through authenticated no-op merge records instead of
      // dropping branches or refusing a valid offline document forever.
      while (heads.length > 32) {
        final batch = heads.take(32).toList();
        final merged = await appendOne(const CloudRichTextEdit.merge(), batch);
        heads = [...heads.skip(32), merged.operationId]..sort();
      }
      for (final edit in edits) {
        final operation = await appendOne(edit, heads);
        heads = [operation.operationId];
      }

      final bundle = CloudDocumentStoredBundle(
        root: stored.root,
        controls: oldFold.acceptedControls,
        operations: operations,
        envelopes: stored.envelopes,
        localEpochKeys: stored.localEpochKeys,
        payloads: payloads,
      );
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold) || !bundle.isStructurallyValid) {
        return null;
      }
      final snapshot = await _materializeRichText(
        bundle,
        fold,
        extraCleartexts: newCleartexts,
      );
      if (snapshot == null ||
          snapshot.invalidOperationIds.any(newCleartexts.containsKey)) {
        return null;
      }
      final saved = await _saveDocument(
        bundle,
        previous: stored,
        membershipGuard: stored.root.owner == localNodeId ? null : grant,
        publish: await _publishLocalEdits(stored.root, state.members.keys),
      );
      _emit();
      final failed = await _dispatchPublications(
        saved,
        recoveryInvites: stored.pendingPublications.keys.toSet(),
      );
      _scheduleAutomaticQuiescence(
        documentId,
        entryCount: bundle.controls.length + bundle.operations.length,
      );
      return CloudDocumentMutationResult(
        documentId: documentId,
        failedRecipients: List.unmodifiable(failed),
      );
    } finally {
      for (final clear in newCleartexts.values) {
        clear.fillRange(0, clear.length, 0);
      }
      stored.wipeLocalEpochKeys();
    }
  });

  /// Appends task/calendar map operations against the heads visible to the
  /// editor. The signed epoch log supplies causality; the collection CRDT
  /// resolves independent fields and delete/create conflicts deterministically.
  Future<CloudDocumentMutationResult?> appendCollectionEdits(
    String documentId,
    List<CloudCollectionEdit> edits, {
    List<String>? parentOperationIds,
  }) => _serialized(() async {
    if (edits.isEmpty) return null;
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return null;
    final stored = await _store.load(documentId, requireCurrent: true);
    final expectedCodec = stored == null
        ? null
        : cloudCollectionCodec(stored.root.kind);
    final operationType = stored == null
        ? null
        : cloudCollectionOperationType(stored.root.kind);
    if (stored == null ||
        expectedCodec == null ||
        operationType == null ||
        stored.root.codec != expectedCodec) {
      stored?.wipeLocalEpochKeys();
      return null;
    }
    final newCleartexts = <String, Uint8List>{};
    try {
      if (stored.root.owner != localNodeId &&
          await _hasActiveMemberFreeze(documentId, stored.root.recordHash)) {
        return null;
      }
      final oldFrame = _frameFromStored(
        CloudDocumentFrameKind.snapshot,
        stored,
      );
      final oldFold = _fold(oldFrame);
      if (!_completeAndValid(oldFrame, oldFold)) return null;
      final grant = await _memberGrantFence(stored, oldFold);
      if (grant.blocked) return null;
      final epoch = oldFold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final state = oldFold.epochs[epoch]!;
      final role = state.members[localNodeId.hex];
      if (role != CloudDocumentRole.owner && role != CloudDocumentRole.editor) {
        return null;
      }
      final epochKey = stored.localEpochKeys[epoch];
      if (epochKey == null) return null;
      final knownIds = oldFold.acceptedOperations
          .map((operation) => operation.operationId)
          .toSet();
      var heads =
          parentOperationIds == null
                ? _operationHeads(oldFold.acceptedOperations)
                : parentOperationIds.toSet().toList()
            ..sort();
      if (heads.length != heads.toSet().length ||
          heads.any((id) => !knownIds.contains(id))) {
        return null;
      }

      final operations = [...oldFold.acceptedOperations];
      final payloads = [...stored.payloads];
      final authorHead = _latestAuthorHead(
        stored.root,
        operations,
        localNodeId,
      );
      var nextSeq = (authorHead?.seq ?? -1) + 1;
      var previousAuthorHash = authorHead?.hash ?? '';

      Future<CloudDocumentOperation> appendOne(
        CloudCollectionEdit edit,
        List<String> parents,
      ) async {
        if (parents.length > 32) {
          throw StateError('too many document operation parents');
        }
        final clear = edit.encode();
        final unsigned = CloudDocumentOperation(
          documentId: stored.root.documentId,
          membershipEpoch: epoch,
          author: localNodeId,
          seq: nextSeq,
          prevAuthorHash: previousAuthorHash,
          operationId: _randomHex32(),
          parentOperationIds: [...parents]..sort(),
          opType: operationType,
          payloadHash: _randomHex32(),
          createdAtMs: _now().millisecondsSinceEpoch,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        );
        try {
          final encrypted = await encryptCloudDocumentPayload(
            operation: unsigned,
            clearText: clear,
            epochKey: epochKey,
            random: _random,
          );
          final signed = signer.signOperation(
            unsigned.withPayloadHash(encrypted.payloadHash),
          );
          operations.add(signed);
          payloads.add(encrypted);
          newCleartexts[signed.operationId] = Uint8List.fromList(clear);
          nextSeq++;
          previousAuthorHash = signed.recordHash;
          return signed;
        } finally {
          clear.fillRange(0, clear.length, 0);
        }
      }

      while (heads.length > 32) {
        final batch = heads.take(32).toList();
        final merged = await appendOne(CloudCollectionEdit.merge(), batch);
        heads = [...heads.skip(32), merged.operationId]..sort();
      }
      for (final edit in edits) {
        final operation = await appendOne(edit, heads);
        heads = [operation.operationId];
      }

      final bundle = CloudDocumentStoredBundle(
        root: stored.root,
        controls: oldFold.acceptedControls,
        operations: operations,
        envelopes: stored.envelopes,
        localEpochKeys: stored.localEpochKeys,
        payloads: payloads,
      );
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold) || !bundle.isStructurallyValid) {
        return null;
      }
      final snapshot = await _materializeCollection(
        bundle,
        fold,
        extraCleartexts: newCleartexts,
      );
      if (snapshot == null ||
          snapshot.invalidOperationIds.any(newCleartexts.containsKey)) {
        return null;
      }
      final saved = await _saveDocument(
        bundle,
        previous: stored,
        membershipGuard: stored.root.owner == localNodeId ? null : grant,
        publish: await _publishLocalEdits(stored.root, state.members.keys),
      );
      _emit();
      final failed = await _dispatchPublications(
        saved,
        recoveryInvites: stored.pendingPublications.keys.toSet(),
      );
      _scheduleAutomaticQuiescence(
        documentId,
        entryCount: bundle.controls.length + bundle.operations.length,
      );
      return CloudDocumentMutationResult(
        documentId: documentId,
        failedRecipients: List.unmodifiable(failed),
      );
    } finally {
      for (final clear in newCleartexts.values) {
        clear.fillRange(0, clear.length, 0);
      }
      stored.wipeLocalEpochKeys();
    }
  });

  /// The current file list of a shared (ACL) folder, or null if the document
  /// is not a readable file collection for this member.
  Future<List<CloudFileEntry>?> loadSharedFolder(String documentId) async {
    final state = await loadCollection(documentId);
    if (state == null || state.kind != CloudDocumentKind.fileCollection) {
      return null;
    }
    return state.files;
  }

  /// Add one file reference to a shared folder (owner/editor). The bytes are
  /// distributed by the member content path, not this metadata operation.
  /// [manifest] is the file's ContentManifest JSON; without it members can
  /// see the row but have no verifiable way to pull the bytes.
  Future<CloudDocumentMutationResult?> addSharedFolderFile(
    String documentId, {
    required String name,
    required String contentId,
    required int size,
    String? mime,
    String path = '',
    String? manifest,
  }) {
    final entry = CloudFileEntry(
      id: newCollectionEntityId(),
      name: name,
      contentId: contentId,
      size: size,
      mime: mime,
      path: path,
      manifest: manifest,
    );
    return appendCollectionEdits(documentId, [
      CloudCollectionEdit.create(entry.id, entry.toFields()),
    ]);
  }

  /// Remove one file reference by its entry id. The row's tombstone stops the
  /// member content host from serving that cid on the next republish.
  Future<CloudDocumentMutationResult?> removeSharedFolderFile(
    String documentId,
    String entryId,
  ) => appendCollectionEdits(documentId, [CloudCollectionEdit.delete(entryId)]);

  /// A row's inline manifest, structurally validated against the row itself.
  /// Returns null (row unusable for byte transfer) on any disagreement.
  ContentManifest? _sharedFolderManifest(CloudFileEntry? entry) {
    final raw = entry?.manifest;
    if (entry == null || raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final manifest = ContentManifest.fromJson(decoded);
      if (manifest == null ||
          manifest.contentId != entry.contentId ||
          manifest.size != entry.size ||
          // Mirror the bearer-path bounds: reject absurd sizes and degenerate
          // piece geometry BEFORE any allocation is sized from them.
          manifest.size < 0 ||
          manifest.size > (1 << 50) ||
          manifest.pieceSize <= 0 ||
          manifest.pieceHashes.length !=
              (manifest.size <= 0
                  ? 0
                  : (manifest.size + manifest.pieceSize - 1) ~/
                        manifest.pieceSize) ||
          !manifest.isSelfConsistent) {
        return null;
      }
      return manifest;
    } catch (_) {
      return null;
    }
  }

  /// Whether a shared-folder file and its manifest are ready locally.
  Future<bool> isSharedFileLocal(String contentId) async {
    final storage = _memberStorage;
    return storage != null &&
        !_memberHostsClosed &&
        await storage.hasFile(contentId) &&
        !_memberHostsClosed &&
        await storage.hasFile('$kContentManifestFilePrefix$contentId');
  }

  void _scheduleMemberHostReconcile({
    Duration delay = const Duration(milliseconds: 300),
  }) {
    if (_memberNetwork == null ||
        _memberStorage == null ||
        _memberHostsClosed) {
      return;
    }
    _memberHostTimer?.cancel();
    _memberHostTimer = Timer(delay, () {
      unawaited(reconcileMemberHosting());
    });
  }

  Duration get _memberLeaseLead =>
      _memberHostLifetime < const Duration(minutes: 5)
      ? _memberHostLifetime ~/ 5
      : const Duration(minutes: 1);

  bool _memberLeaseDue(CloudMemberContentHost host) =>
      (host.remainingLocalLease ?? Duration.zero) <= _memberLeaseLead;

  // A local timer check does no network or storage work while leases have
  // ample time. Limit the check period so suspend/resume is noticed even on
  // platforms whose Dart timer pauses with the process.
  void _armMemberLeaseTimer() {
    _memberLeaseTimer?.cancel();
    _memberLeaseTimer = null;
    if (_memberHostsClosed || _memberHosts.isEmpty) return;
    var delay = const Duration(minutes: 1);
    for (final state in _memberHosts.values) {
      final remaining = state.host.remainingLocalLease;
      if (remaining == null) continue;
      final untilRenewal = remaining - _memberLeaseLead;
      final candidate = untilRenewal > Duration.zero
          ? untilRenewal
          : const Duration(seconds: 30);
      if (candidate < delay) delay = candidate;
    }
    _memberLeaseTimer = Timer(delay, () {
      _memberLeaseTimer = null;
      if (_memberHostsClosed) return;
      if (_memberHosts.values.any((state) => _memberLeaseDue(state.host))) {
        unawaited(reconcileMemberHosting());
      } else {
        _armMemberLeaseTimer();
      }
    });
  }

  /// Immediate teardown of one document's member host. Called synchronously
  /// on every epoch rotation (local ACL mutation or ingested control) so a
  /// just-revoked member cannot keep pulling bytes under the OLD epoch key
  /// during the debounced-reconcile window — revocation must not wait 300ms
  /// (or longer: ongoing edits keep resetting the debounce). The new-epoch
  /// host comes back on the next reconcile.
  void _closeMemberHostFor(String documentId) {
    // Bumped BEFORE the removal, and unconditionally: a reconcile already
    // inside `network.host` has nothing here to remove, and the fence is the
    // only thing that stops it installing the key this call is revoking.
    _memberHostRevocations[documentId] =
        (_memberHostRevocations[documentId] ?? 0) + 1;
    unawaited(_retireMemberHost(documentId));
  }

  Future<void> _retireMemberHost(String documentId) {
    final state = _memberHosts.remove(documentId);
    final previous = _retiringMemberHosts[documentId];
    if (state == null) return previous ?? Future<void>.value();
    // Admission stops synchronously. Finish any accepted I/O in the
    // background so endpoint cleanup cannot turn a durable ACL edit into a
    // failure or delay distributing the new epoch.
    final draining = state.close().then<void>(
      (_) {},
      onError: (Object error, StackTrace _) {
        devLog(() => 'xVeil[cloud-member]: host retirement failed: $error');
      },
    );
    late final Future<void> retired;
    retired = Future.wait<void>([?previous, draining]).then<void>((_) {
      if (identical(_retiringMemberHosts[documentId], retired)) {
        _retiringMemberHosts.remove(documentId);
      }
    });
    _retiringMemberHosts[documentId] = retired;
    return retired;
  }

  /// Bring member content hosting in line with the stored documents: host
  /// every fileCollection we are a current member of and hold bytes for
  /// (newest first, bounded by the shared onion-service budget), re-key on
  /// epoch change, tear down what is no longer eligible. Safe to call any
  /// time; runs serialized against itself and never against the write tail.
  Future<void> reconcileMemberHosting() {
    final network = _memberNetwork;
    final storage = _memberStorage;
    if (network == null || storage == null || _memberHostsClosed) {
      return Future.value();
    }
    final result = _memberHostTail.then(
      (_) => _reconcileMemberHosts(network, storage),
    );
    _memberHostTail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _reconcileMemberHosts(
    CloudCapabilityNetworkPort network,
    CloudMemberFolderStoragePort storage,
  ) async {
    if (_memberHostsClosed) return;
    // Hosting is strictly best-effort: a failure here (store closed mid-
    // teardown, network not ready) must never surface into the unawaited
    // timer path or block metadata replication.
    try {
      await _reconcileMemberHostsInner(network, storage);
    } on CloudDocumentMetadataUnreadable {
      for (final id in _memberHosts.keys.toList()) {
        _closeMemberHostFor(id);
      }
    } catch (_) {
    } finally {
      _armMemberLeaseTimer();
    }
  }

  Future<void> _reconcileMemberHostsInner(
    CloudCapabilityNetworkPort network,
    CloudMemberFolderStoragePort storage,
  ) async {
    final plans = <String, _MemberFolderHostPlan>{};
    try {
      for (final id in await _store.listDocumentIds(requireCurrent: true)) {
        if (_memberHostsClosed) return;
        // Read BEFORE the store, so any rotation from here on is visible as a
        // change rather than being read as if it had already been applied.
        final revocation = _memberHostRevocations[id] ?? 0;
        final CloudDocumentStoredBundle? stored;
        try {
          stored = await _store.load(id, requireCurrent: true);
        } on CloudDocumentMetadataUnreadable {
          _closeMemberHostFor(id);
          continue;
        }
        if (stored == null) continue;
        try {
          if (stored.root.kind != CloudDocumentKind.fileCollection ||
              stored.root.codec != cloudFileCollectionCodecV1) {
            continue;
          }
          final frame = _frameFromStored(
            CloudDocumentFrameKind.snapshot,
            stored,
          );
          final fold = _fold(frame);
          if (!_completeAndValid(frame, fold)) continue;
          final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
          if (!fold.epochs[epoch]!.members.containsKey(localNodeId.hex)) {
            continue;
          }
          if ((await _memberGrantFence(stored, fold)).blocked) continue;
          final key = stored.localEpochKeys[epoch];
          if (key == null) continue;
          final snapshot = await _materializeCollection(stored, fold);
          if (snapshot == null) continue;
          final servable = <ContentManifest>[];
          var missing = 0;
          for (final row in snapshot.rows) {
            if (_memberHostsClosed) return;
            final manifest = _sharedFolderManifest(CloudFileEntry.fromRow(row));
            if (manifest == null) continue;
            if (!await storage.hasFile(manifest.contentId)) {
              missing++;
              continue;
            }
            servable.add(manifest);
          }
          // Host only a COMPLETE copy. Registering while still missing files
          // hurts twice, because every denial in the host is silent:
          //   * our own fetches land on our own registration (all members
          //     derive the same host alias), find nothing, and time out — so
          //     adopting one file used to make every later one unreachable;
          //   * another member routed to us gets that same silence for
          //     anything we lack, so a partial replica degrades the folder for
          //     the whole circle rather than adding redundancy.
          // A member therefore stays a pure client until it holds everything,
          // and becomes a provider exactly when it has nothing left to fetch.
          if (servable.isEmpty || missing > 0) continue;
          plans[id] = _MemberFolderHostPlan(
            epoch: epoch,
            epochKey: Uint8List.fromList(key),
            servable: servable,
            createdAtMs: stored.root.createdAtMs,
            revocation: revocation,
          );
        } finally {
          stored.wipeLocalEpochKeys();
        }
      }

      // The onion-service budget is shared with bearer shares (native cap of
      // 7 ephemeral services per node) — keep only the newest folders.
      final keep = plans.keys.toList()
        ..sort((a, b) {
          final byTime = plans[b]!.createdAtMs.compareTo(plans[a]!.createdAtMs);
          return byTime != 0 ? byTime : a.compareTo(b);
        });
      for (final id in keep.skip(_memberHostLimit)) {
        plans.remove(id)?.wipe();
      }

      for (final id in _memberHosts.keys.toList()) {
        if (_memberHostsClosed) return;
        if (!plans.containsKey(id)) {
          await _retireMemberHost(id);
        }
      }

      for (final entry in plans.entries) {
        if (_memberHostsClosed) return;
        final id = entry.key;
        final plan = entry.value;
        // Rotated while the plans were being built: this one describes a key
        // that has been revoked. Skipping is not a loss — the rotation that
        // moved the fence scheduled its own reconcile.
        //
        // An early skip, NOT the fence. Removing it leaves the race test green,
        // because the revoke that matters lands later — after this loop has
        // already started, inside `network.host`. The check below the awaits is
        // the one that closes it; this one only avoids setting up a host that
        // is already known to be stale.
        if ((_memberHostRevocations[id] ?? 0) != plan.revocation) continue;
        final existing = _memberHosts[id];
        if (existing != null && existing.epoch == plan.epoch) {
          // Same epoch — the key is unchanged; refresh the servable set.
          existing.host.rekey(plan.epochKey, plan.servable);
          if (_memberLeaseDue(existing.host)) existing.host.renewLocalLease();
          continue;
        }
        await _retireMemberHost(id);
        if (_memberHostsClosed) return;
        // ASKED BEFORE anything is registered. A resolver that cannot answer —
        // an identity whose container is not readable from here, a build with
        // no native signer — leaves this device out of hosting rather than
        // taking slot 0 and colliding with a sibling that legitimately holds
        // it.
        final int? providerSlot = memberProviderSlot == null
            ? 0
            : await memberProviderSlot!.call();
        if (_memberHostsClosed) return;
        if ((_memberHostRevocations[id] ?? 0) != plan.revocation) continue;
        if (providerSlot == null) continue;
        final docBytes = NodeId.fromHex(id).bytes;
        final vkSeed = CloudCapabilityCodec.memberHostSeed(
          documentId: docBytes,
          epochKey: plan.epochKey,
        );
        final hostSeed = Uint8List.fromList(vkSeed);
        CloudCapabilityEndpointPort? endpoint;
        try {
          final expectedVk =
              await CloudCapabilityCodec.onionServicePublicKeyFromSeed(vkSeed);
          endpoint = await network.host(
            identitySeed: hostSeed,
            alias: CloudCapabilityCodec.memberHostAlias(
              documentId: docBytes,
              epochKey: plan.epochKey,
            ),
            endpointId: CloudCapabilityCodec.memberHostEndpointId,
            providerSlot: providerSlot,
          );
          // close() may have run during the awaits above; inserting now would
          // orphan a live onion registration forever (close() already swept
          // the map and no future reconcile runs). Fail closed instead.
          if (_memberHostsClosed) {
            throw StateError('member hosting closed during host setup');
          }
          // The last await was `network.host` — an onion registration that
          // takes seconds. Everything below here is synchronous, so this is
          // the last point at which a revoke can have landed. Installing a
          // host for a revoked epoch is exactly what `_closeMemberHostFor`
          // exists to prevent, and it cannot prevent it on its own: the host
          // it would tear down is not in the map yet.
          if ((_memberHostRevocations[id] ?? 0) != plan.revocation) {
            throw StateError('member epoch rotated during host setup');
          }
          // Fail closed on any derivation drift between this Dart client and
          // the native runtime: a member would derive THIS key to reach us.
          if (!_memberBytesEqual(endpoint.servicePublicKey, expectedVk)) {
            throw StateError('member host identity derivation mismatch');
          }
          final host = CloudMemberContentHost(
            documentId: docBytes,
            servicePublicKey: endpoint.servicePublicKey,
            appId: endpoint.appId,
            endpointId: CloudCapabilityCodec.memberHostEndpointId,
            expiresAtMs:
                _now().millisecondsSinceEpoch +
                _memberHostLifetime.inMilliseconds,
            localLease: _memberHostLifetime,
            elapsed: _elapsed,
            storage: storage,
            epochKey: plan.epochKey,
            servable: plan.servable,
            send: endpoint.sendAnonymous,
            now: _now,
          );
          final bound = endpoint;
          var lostDuringListen = false;
          void lost() {
            if (_memberHostsClosed) return;
            if (!identical(_memberHosts[id]?.endpoint, bound)) {
              lostDuringListen = true;
              return;
            }
            // The old endpoint must be retired before a new host can own
            // this epoch. Reconcile still checks the revocation fence.
            unawaited(_retireMemberHost(id).then((_) {
              if (!_memberHostsClosed) {
                _scheduleMemberHostReconcile(delay: const Duration(seconds: 2));
              }
            }));
          }
          final subscription = endpoint.messages.listen((wire) {
            unawaited(host.serve(wire));
          }, onError: (Object _) => lost(), onDone: lost);
          _memberHosts[id] = _MemberFolderHostState(
            epoch: plan.epoch,
            endpoint: bound,
            host: host,
            subscription: subscription,
          );
          if (lostDuringListen) lost();
        } catch (_) {
          // Hosting is best-effort (budget exhaustion, network not ready).
          // Metadata replication is unaffected; the next reconcile retries.
          await endpoint?.close();
        } finally {
          vkSeed.fillRange(0, vkSeed.length, 0);
          hostSeed.fillRange(0, hostSeed.length, 0);
        }
      }
    } finally {
      for (final plan in plans.values) {
        plan.wipe();
      }
    }
  }

  /// Documents currently hosting member content, with their served cids —
  /// diagnostics for hooks/tests only.
  Map<
    String,
    ({
      int epoch,
      List<String> servable,
      int seen,
      int answered,
      int? leaseRemainingMs,
    })
  >
  memberHostDiagnostics() => {
    for (final entry in _memberHosts.entries)
      entry.key: (
        epoch: entry.value.epoch,
        servable: entry.value.host.servableContentIds,
        // Denials in the host are silent by design, so a host that received a
        // request for content it lacks looks exactly like one the network
        // never reached. These two separate the cases.
        seen: entry.value.host.requestsSeen,
        answered: entry.value.host.requestsAnswered,
        leaseRemainingMs: entry.value.host.remainingLocalLease?.inMilliseconds,
      ),
  };

  /// Pull one shared-folder file from the member content host and store it
  /// locally. Membership is proven with the CURRENT epoch key; the host's
  /// address itself is derived from that key, so a revoked member can
  /// neither find nor decrypt. Returns the entry on success (or when the
  /// bytes were already local), null on any failure.
  /// [onProgress] receives `(received, total)` in bytes as the fetch advances.
  /// Worth wiring: a member pull costs a full anonymous round trip per 256-byte
  /// chunk, so even a small file takes minutes and a caller with no progress to
  /// show cannot tell work from a hang.
  Future<CloudFileEntry?> downloadSharedFolderFile(
    String documentId,
    String entryId, {
    void Function(int received, int total)? onProgress,
  }) async {
    final network = _memberNetwork;
    final storage = _memberStorage;
    if (network == null || storage == null || _memberHostsClosed) return null;
    try {
      return await _memberDownloads.runRequired(
        () => _downloadSharedFolderFile(
          network,
          storage,
          documentId,
          entryId,
          onProgress,
        ),
      );
    } catch (error) {
      if (!_memberHostsClosed) {
        devLog(() => 'xVeil[cloud-member]: shared folder fetch failed: $error');
      }
      return null;
    }
  }

  void _requireMemberDownloadOpen() {
    if (_memberHostsClosed) {
      throw StateError('member download service is closed');
    }
  }

  Future<T> _memberProbe<T>(Object key, Future<T> Function() read) async {
    _requireMemberDownloadOpen();
    final value = await _memberReads.read(
      key, read, _memberProbeTimeout,
      onClosed: () => throw StateError('member download service closed'),
    );
    _requireMemberDownloadOpen();
    return value;
  }

  final _memberFileFlights = <Object, Future<CloudFileEntry?>>{};
  final _memberFileProgress = <Object, Set<void Function(int, int)>>{};

  Future<CloudFileEntry?> _downloadSharedFolderFile(
    CloudCapabilityNetworkPort network,
    CloudMemberFolderStoragePort storage,
    String documentId,
    String entryId,
    void Function(int received, int total)? onProgress,
  ) async {
    final grantGeneration = _memberHostRevocations[documentId] ?? 0;
    void checkGrant() {
      _requireMemberDownloadOpen();
      if ((_memberHostRevocations[documentId] ?? 0) != grantGeneration) {
        throw StateError('member folder grant changed');
      }
    }

    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null) return null;
    Uint8List? epochKey;
    CloudFileEntry? entry;
    ContentManifest? manifest;
    int? currentEpoch;
    try {
      if (stored.root.kind != CloudDocumentKind.fileCollection ||
          stored.root.codec != cloudFileCollectionCodecV1) {
        return null;
      }
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) return null;
      final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      currentEpoch = epoch;
      if (!fold.epochs[epoch]!.members.containsKey(localNodeId.hex)) {
        return null;
      }
      if ((await _memberGrantFence(stored, fold)).blocked) return null;
      checkGrant();
      final key = stored.localEpochKeys[epoch];
      if (key == null) return null;
      final snapshot = await _materializeCollection(stored, fold);
      if (snapshot == null) return null;
      for (final row in snapshot.rows) {
        if (row.id == entryId) {
          entry = CloudFileEntry.fromRow(row);
          break;
        }
      }
      manifest = _sharedFolderManifest(entry);
      if (manifest == null) return null;
      checkGrant();
      epochKey = Uint8List.fromList(key);
    } finally {
      stored.wipeLocalEpochKeys();
    }
    final content = manifest;
    final file = entry!;
    final key = epochKey;
    final flightKey = (
      documentId,
      entryId,
      currentEpoch,
      content.contentId,
      file.name,
      file.manifest,
    );
    final listeners = _memberFileProgress.putIfAbsent(flightKey, () => {});
    if (onProgress != null) listeners.add(onProgress);
    final active = _memberFileFlights[flightKey];
    if (active != null) {
      key.fillRange(0, key.length, 0);
      try {
        return await active == null ? null : file;
      } finally {
        listeners.remove(onProgress);
      }
    }
    late final Future<CloudFileEntry?> flight;
    flight =
        Future<CloudFileEntry?>.microtask(() async {
          try {
            checkGrant();
            final manifestId =
                '$kContentManifestFilePrefix${content.contentId}';
            var payloadWasLocal = await _memberProbe((
              'has',
              content.contentId,
            ), () => storage.hasFile(content.contentId));
            if (payloadWasLocal) {
              checkGrant();
              if (await _memberProbe((
                'has',
                manifestId,
              ), () => storage.hasFile(manifestId))) {
                checkGrant();
                return file;
              }
              // A previous attempt can leave a complete file without its manifest.
              // Verify the saved bytes and fetch any piece that now fails the check.
              for (var index = 0; index < content.pieceCount; index++) {
                if (!await _hasVerifiedMemberPiece(storage, content, index)) {
                  payloadWasLocal = false;
                  break;
                }
              }
            }
            checkGrant();
            if (!payloadWasLocal) {
              if (content.pieceCount == 0) {
                await storage.storeFile(
                  content.contentId,
                  Uint8List(0),
                  name: file.name,
                );
              } else {
                await _fetchMemberFile(
                  network,
                  storage,
                  documentId: documentId,
                  currentEpoch: currentEpoch!,
                  epochKey: key,
                  checkGrant: checkGrant,
                  manifest: content,
                  fileName: file.name,
                  onProgress: (done, total) {
                    for (final listener in listeners.toList()) {
                      try {
                        listener(done, total);
                      } catch (_) {}
                    }
                  },
                );
              }
              checkGrant();
              if (!await _memberProbe((
                'has',
                content.contentId,
              ), () => storage.hasFile(content.contentId))) {
                throw StateError('stored member file is incomplete');
              }
            }
            checkGrant();
            final manifestWasLocal = await _memberProbe((
              'has',
              manifestId,
            ), () => storage.hasFile(manifestId));
            if (!manifestWasLocal) {
              checkGrant();
              await storage.storeFile(
                manifestId,
                Uint8List.fromList(utf8.encode(jsonEncode(content.toJson()))),
              );
            }
            checkGrant();
            if (!payloadWasLocal || !manifestWasLocal) {
              _scheduleMemberHostReconcile();
            }
            return file;
          } finally {
            key.fillRange(0, key.length, 0);
          }
        }).whenComplete(() {
          if (identical(_memberFileFlights[flightKey], flight)) {
            _memberFileFlights.remove(flightKey);
            _memberFileProgress.remove(flightKey);
          }
        });
    _memberFileFlights[flightKey] = flight;
    return flight;
  }

  Future<bool> _hasVerifiedMemberPiece(
    CloudMemberFolderStoragePort storage,
    ContentManifest manifest,
    int index,
  ) async {
    _requireMemberDownloadOpen();
    final offset = index * manifest.pieceSize;
    final length = manifest.pieceLength(index);
    final bytes = await _memberProbe((
      'piece',
      manifest.contentId,
      offset,
      length,
    ), () => storage.readFileRange(manifest.contentId, offset, length));
    return bytes != null && manifest.verifyPiece(index, bytes);
  }

  Future<void> _fetchMemberFile(
    CloudCapabilityNetworkPort network,
    CloudMemberFolderStoragePort storage, {
    required String documentId,
    required int currentEpoch,
    required Uint8List epochKey,
    required void Function() checkGrant,
    required ContentManifest manifest,
    required String fileName,
    required void Function(int received, int total)? onProgress,
  }) async {
    final docBytes = NodeId.fromHex(documentId).bytes;
    final vkSeed = CloudCapabilityCodec.memberHostSeed(
      documentId: docBytes,
      epochKey: epochKey,
    );
    final Uint8List hostVk;
    try {
      hostVk = await CloudCapabilityCodec.onionServicePublicKeyFromSeed(vkSeed);
    } finally {
      vkSeed.fillRange(0, vkSeed.length, 0);
    }
    // Reuse our OWN host's appId when we are already serving this document
    // at this epoch. Deriving it instead goes through capabilityAppId, which
    // despite its name binds the capability to read the id back — on the
    // very endpoint our host already holds, so it fails with "endpoint N is
    // already bound". Adopting bytes deliberately turns a member into a
    // servable replica, which meant a member could never fetch a SECOND file
    // once it had fetched a first. Every member derives the same alias from
    // documentId + epochKey, so our own host's id IS the one being addressed.
    checkGrant();
    final ownHost = _memberHosts[documentId];
    final hostAppId = ownHost != null && ownHost.epoch == currentEpoch
        ? ownHost.endpoint.appId
        : await network.capabilityAppId(
            alias: CloudCapabilityCodec.memberHostAlias(
              documentId: docBytes,
              epochKey: epochKey,
            ),
            endpointId: CloudCapabilityCodec.memberHostEndpointId,
          );
    await _memberReturnEndpoints.run(
      network: network,
      endpointId: CloudCapabilityCodec.memberReturnEndpointId,
      randomBytes: _randomBytes,
      read: (endpoint, incoming) async {
        checkGrant();
        final client = CloudMemberContentClient(
          documentId: docBytes,
          epochKey: epochKey,
          servicePublicKey: hostVk,
          appId: hostAppId,
          endpointId: CloudCapabilityCodec.memberHostEndpointId,
          expiresAtMs: _now().millisecondsSinceEpoch + _memberHostLifetime.inMilliseconds,
          returnServicePublicKey: endpoint.servicePublicKey,
          returnAppId: endpoint.appId,
          returnEndpointId: CloudCapabilityCodec.memberReturnEndpointId,
          incoming: incoming,
          send: (data) {
            checkGrant();
            return endpoint.sendAnonymous(
              servicePublicKey: hostVk,
              targetAppId: hostAppId,
              targetEndpointId: CloudCapabilityCodec.memberHostEndpointId,
              data: data,
            );
          },
          timeout: _memberFetchTimeout,
          randomBytes: _randomBytes,
        );
        await client.fetchFileStreaming(
          manifest,
          (index, bytes) async {
            checkGrant();
            await storage.storeVerifiedFilePiece(
              manifest,
              index,
              bytes,
              name: fileName,
            );
            checkGrant();
            if (!await _hasVerifiedMemberPiece(storage, manifest, index)) {
              throw StateError('stored member piece failed verification');
            }
          },
          hasVerifiedPiece: (index) async {
            checkGrant();
            final has = await _hasVerifiedMemberPiece(storage, manifest, index);
            checkGrant();
            return has;
          },
          onProgress: (received, total) {
            checkGrant();
            onProgress?.call(received, total);
          },
        );
      },
    );
  }

  Future<CloudDocumentMutationResult?> saveRichText(
    String documentId, {
    required CloudRichTextSnapshot base,
    required String text,
    required List<CloudRichTextStyle> styles,
  }) async {
    final desired = text.characters.toList();
    if (desired.length != styles.length) return null;
    final current = base.atoms.map((atom) => atom.value).toList();
    var prefix = 0;
    while (prefix < current.length &&
        prefix < desired.length &&
        current[prefix] == desired[prefix]) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < current.length - prefix &&
        suffix < desired.length - prefix &&
        current[current.length - 1 - suffix] ==
            desired[desired.length - 1 - suffix]) {
      suffix++;
    }

    final edits = <CloudRichTextEdit>[];
    final removed =
        base.atoms
            .sublist(prefix, current.length - suffix)
            .map((atom) => atom.id)
            .toList()
          ..sort();
    if (removed.isNotEmpty) edits.add(CloudRichTextEdit.delete(removed));
    final inserted = desired.sublist(prefix, desired.length - suffix);
    if (inserted.isNotEmpty) {
      edits.add(
        CloudRichTextEdit.insertStyled(
          afterAtomId: prefix == 0 ? null : base.atoms[prefix - 1].id,
          text: inserted.join(),
          styles: styles.sublist(prefix, desired.length - suffix),
        ),
      );
    }

    final formats = <CloudRichTextStyle, List<String>>{};
    void formatIfChanged(int oldIndex, int desiredIndex) {
      final atom = base.atoms[oldIndex];
      final wanted = styles[desiredIndex];
      if (atom.style != wanted) {
        formats.putIfAbsent(wanted, () => []).add(atom.id);
      }
    }

    for (var index = 0; index < prefix; index++) {
      formatIfChanged(index, index);
    }
    for (var index = 0; index < suffix; index++) {
      formatIfChanged(
        current.length - suffix + index,
        desired.length - suffix + index,
      );
    }
    for (final entry in formats.entries) {
      entry.value.sort();
      edits.add(
        CloudRichTextEdit.format(targetAtomIds: entry.value, style: entry.key),
      );
    }
    if (edits.isEmpty) {
      return CloudDocumentMutationResult(documentId: documentId);
    }
    return appendRichTextEdits(
      documentId,
      edits,
      parentOperationIds: base.headOperationIds,
    );
  }

  Future<CloudDocumentMutationResult?> deleteRichTextDocument(
    String documentId, {
    required List<String> parentOperationIds,
  }) => appendRichTextEdits(documentId, const [
    CloudRichTextEdit.documentDelete(),
  ], parentOperationIds: parentOperationIds);

  Future<CloudRichTextSnapshot?> _materializeRichText(
    CloudDocumentStoredBundle stored,
    CloudDocumentFoldResult fold, {
    Map<String, Uint8List> extraCleartexts = const {},
  }) async {
    final cleartexts = <String, Uint8List>{};
    try {
      for (final operation in fold.acceptedOperations) {
        final supplied = extraCleartexts[operation.operationId];
        if (supplied != null) {
          cleartexts[operation.operationId] = Uint8List.fromList(supplied);
          continue;
        }
        final key = stored.localEpochKeys[operation.membershipEpoch];
        if (key == null) continue;
        final payload = stored.payloads
            .where(
              (candidate) => candidate.operationId == operation.operationId,
            )
            .firstOrNull;
        if (payload == null) return null;
        cleartexts[operation.operationId] = await decryptCloudDocumentPayload(
          operation: operation,
          payload: payload,
          epochKey: key,
        );
      }
      return materializeCloudRichText(
        operations: fold.acceptedOperations,
        cleartextByOperationId: cleartexts,
        checkpointOwner: stored.root.owner,
      );
    } catch (_) {
      return null;
    } finally {
      for (final clear in cleartexts.values) {
        clear.fillRange(0, clear.length, 0);
      }
    }
  }

  Future<CloudCollectionSnapshot?> _materializeCollection(
    CloudDocumentStoredBundle stored,
    CloudDocumentFoldResult fold, {
    Map<String, Uint8List> extraCleartexts = const {},
  }) async {
    final cleartexts = <String, Uint8List>{};
    try {
      for (final operation in fold.acceptedOperations) {
        final supplied = extraCleartexts[operation.operationId];
        if (supplied != null) {
          cleartexts[operation.operationId] = Uint8List.fromList(supplied);
          continue;
        }
        final key = stored.localEpochKeys[operation.membershipEpoch];
        if (key == null) continue;
        final payload = stored.payloads
            .where(
              (candidate) => candidate.operationId == operation.operationId,
            )
            .firstOrNull;
        if (payload == null) return null;
        cleartexts[operation.operationId] = await decryptCloudDocumentPayload(
          operation: operation,
          payload: payload,
          epochKey: key,
        );
      }
      return materializeCloudCollection(
        documentKind: stored.root.kind,
        owner: stored.root.owner,
        operations: fold.acceptedOperations,
        cleartextByOperationId: cleartexts,
      );
    } catch (_) {
      return null;
    } finally {
      for (final clear in cleartexts.values) {
        clear.fillRange(0, clear.length, 0);
      }
    }
  }

  List<String> _operationHeads(List<CloudDocumentOperation> operations) {
    final parents = <String>{
      for (final operation in operations) ...operation.parentOperationIds,
    };
    return operations
        .map((operation) => operation.operationId)
        .where((id) => !parents.contains(id))
        .toList()
      ..sort();
  }

  CloudDocumentAuthorHead? _latestAuthorHead(
    CloudDocumentRoot root,
    Iterable<CloudDocumentOperation> operations,
    NodeId author,
  ) {
    var head = root.baseAuthorFrontier[author.hex];
    for (final operation in operations) {
      if (operation.author != author) continue;
      if (head == null || operation.seq > head.seq) {
        head = CloudDocumentAuthorHead(
          seq: operation.seq,
          hash: operation.recordHash,
        );
      }
    }
    return head;
  }

  Map<String, CloudDocumentAuthorHead> _cumulativeAuthorFrontier(
    CloudDocumentRoot root,
    Iterable<CloudDocumentOperation> operations,
  ) {
    final frontier = <String, CloudDocumentAuthorHead>{
      ...root.baseAuthorFrontier,
    };
    for (final operation in operations) {
      final prior = frontier[operation.author.hex];
      if (prior == null || operation.seq > prior.seq) {
        frontier[operation.author.hex] = CloudDocumentAuthorHead(
          seq: operation.seq,
          hash: operation.recordHash,
        );
      }
    }
    return frontier;
  }

  String _stateHash(CloudDocumentRoot root, CloudDocumentFoldResult fold) {
    final currentEpoch = fold.epochs.keys.reduce(
      (left, right) => left > right ? left : right,
    );
    final current = fold.epochs[currentEpoch]!;
    final frontier = _cumulativeAuthorFrontier(root, fold.acceptedOperations);
    final authorKeys = frontier.keys.toList()..sort();
    final memberKeys = current.members.keys.toList()..sort();
    final controlHead = fold.acceptedControls.isEmpty
        ? (seq: root.baseControlSeq, hash: root.baseControlHash)
        : (
            seq: fold.acceptedControls.last.seq,
            hash: fold.acceptedControls.last.recordHash,
          );
    final canonical = utf8.encode(
      jsonEncode({
        'v': 1,
        'did': root.documentId.hex,
        'root': root.recordHash,
        'gen': root.generation,
        'epoch': currentEpoch,
        'control': {'seq': controlHead.seq, 'hash': controlHead.hash},
        'members': {
          for (final key in memberKeys) key: current.members[key]!.name,
        },
        'authors': {
          for (final key in authorKeys)
            key: {'seq': frontier[key]!.seq, 'hash': frontier[key]!.hash},
        },
      }),
    );
    return crypto.sha256.convert(canonical).toString();
  }

  String _replicationStateHash(
    CloudDocumentFrame frame,
    CloudDocumentFoldResult fold,
  ) {
    final envelopes = {
      for (final envelope in frame.envelopes)
        envelope.epoch: envelope.bundleHash,
    };
    return crypto.sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'state': _stateHash(frame.root, fold),
              'envelopes': {
                for (final epoch in envelopes.keys.toList()..sort())
                  '$epoch': envelopes[epoch],
              },
            }),
          ),
        )
        .toString();
  }

  Future<BootSessionClock?> _bootClock() =>
      _bootClockFuture ??= Future<BootSessionClock?>.sync(
        _bootClockReader,
      ).timeout(const Duration(seconds: 2)).catchError((Object _) => null);

  bool _ownerRoundAlive(_OwnerQuiescenceRound round) {
    final age = _elapsed() - round.startedAt;
    return !age.isNegative && age <= _quiescenceAckMaxAge;
  }

  Future<bool> _hasActiveMemberFreeze(
    String documentId,
    String rootHash,
  ) async {
    var freeze = _memberFreezes[documentId];
    if (freeze == null) {
      final persisted = await _store.loadQuiescenceFreeze(documentId);
      if (persisted == null) return false;
      if (persisted.rootHash != rootHash) {
        await _retireFreeze(documentId);
        return false;
      }
      final boot = await _bootClock();
      final observed = persisted.bootDeadline?.remaining(
        boot,
        persisted.expiresAtMs,
      );
      final remaining =
          observed != null && observed <= _quiescenceFreezeDuration
          ? observed
          : null;
      // Without same-boot continuity, retain a conservative bounded local
      // freeze. Never infer that an acknowledged cut has elapsed from an
      // untrusted calendar after a restart.
      final duration = remaining ?? _quiescenceFreezeDuration;
      freeze = _MemberQuiescenceFreeze(
        rootHash: persisted.rootHash,
        stateHash: persisted.stateHash,
        roundId: persisted.roundId,
        deadline: _elapsed() + duration,
      );
      _memberFreezes[documentId] = freeze;
      if (remaining == null) {
        // Once continuity is available, make the conservative recovery
        // window survive subsequent application restarts on the same boot.
        final witness = BootRelativeDeadline.observe(
          boot,
          persisted.expiresAtMs,
          duration,
        );
        if (witness != null && persisted.expiresAtMs > 0) {
          try {
            await _localWrites.runRequired(
              () => _store.saveQuiescenceFreeze(
                CloudDocumentQuiescenceFreezeRecord(
                  documentId: documentId,
                  rootHash: persisted.rootHash,
                  stateHash: persisted.stateHash,
                  roundId: persisted.roundId,
                  expiresAtMs: persisted.expiresAtMs,
                  bootDeadline: witness,
                ),
              ),
            );
          } catch (error, stack) {
            if (!_memberHostsClosed) {
              errorJournal.record(
                kind: 'cloud-document-freeze-continuity',
                error: error,
                stack: stack,
                atMs: _now().millisecondsSinceEpoch,
              );
            }
          }
        }
      }
    }
    if (freeze.rootHash != rootHash || _elapsed() >= freeze.deadline) {
      _memberFreezes.remove(documentId);
      await _retireFreeze(documentId);
      return false;
    }
    return true;
  }

  void _scheduleAutomaticQuiescence(
    String documentId, {
    required int entryCount,
  }) {
    if (_memberHostsClosed ||
        _automaticCompactionEntries <= 0 ||
        entryCount < _automaticCompactionEntries) {
      return;
    }
    _automaticQuiescenceTimers.remove(documentId)?.cancel();
    _scheduleQuiescenceAttempt(documentId, _automaticQuiescenceDelay);
  }

  void _scheduleQuiescenceAttempt(
    String documentId,
    Duration delay, {
    String? retryRoundId,
  }) {
    if (_memberHostsClosed || _automaticCompactionEntries <= 0) return;
    _automaticQuiescenceTimers.putIfAbsent(
      documentId,
      () => Timer(delay, () {
        _automaticQuiescenceTimers.remove(documentId);
        if (retryRoundId != null) {
          final round = _ownerRounds[documentId];
          // A failed local attempt may retry the exact live round, but must
          // not continually create new freezes when a member is unavailable.
          if (round == null ||
              round.roundId != retryRoundId ||
              !_ownerRoundAlive(round)) {
            return;
          }
        }
        unawaited(
          _runAutomaticQuiescence(documentId, retryRoundId: retryRoundId),
        );
      }),
    );
  }

  Future<void> _runAutomaticQuiescence(
    String documentId, {
    String? retryRoundId,
  }) async {
    if (_memberHostsClosed) return;
    try {
      await _requestQuiescence(documentId, retryRoundId: retryRoundId);
    } catch (error, stack) {
      if (_memberHostsClosed) return;
      errorJournal.record(
        kind: 'cloud-document-quiescence',
        error: error,
        stack: stack,
        atMs: _now().millisecondsSinceEpoch,
      );
      // Re-read current state and the threshold after a transient failure.
      // Do not spin or keep a stale snapshot in RAM while storage is failing.
      _scheduleQuiescenceAttempt(
        documentId,
        const Duration(minutes: 1),
        retryRoundId: retryRoundId ?? _ownerRounds[documentId]?.roundId,
      );
    }
  }

  void _rememberOwnerRound(String documentId, _OwnerQuiescenceRound round) {
    _ownerRounds.remove(documentId);
    _ownerRounds[documentId] = round;
    while (_ownerRounds.length > maxCloudDocumentQuiescenceRounds) {
      _ownerRounds.remove(_ownerRounds.keys.first);
    }
  }

  CloudDocumentQuiescenceStatus? quiescenceStatus(String documentId) {
    final round = _ownerRounds[documentId];
    if (round == null || !_ownerRoundAlive(round)) return null;
    return CloudDocumentQuiescenceStatus(
      stateHash: round.stateHash,
      requiredEditors: Set.unmodifiable(round.requiredEditors),
      acknowledgedEditors: Set.unmodifiable(round.acknowledgements.keys),
    );
  }

  Future<bool> requestQuiescence(
    String documentId, {
    bool ignoreThreshold = false,
  }) => _requestQuiescence(documentId, ignoreThreshold: ignoreThreshold);

  Future<bool> _requestQuiescence(
    String documentId, {
    bool ignoreThreshold = false,
    String? retryRoundId,
  }) async {
    final dispatch = await _serialized(
      () => _prepareQuiescence(
        documentId,
        ignoreThreshold: ignoreThreshold,
        retryRoundId: retryRoundId,
      ),
    );
    if (dispatch == null) return false;
    // Network delivery is intentionally outside [_serialized]. A recipient
    // sends its signed ACK before returning the transport-level terminal ACK;
    // holding the document lock while awaiting this send would deadlock that
    // response on the owner's ingress path.
    var admissionFailed = false;
    for (final recipient in dispatch.recipients) {
      try {
        await _sendWhileOpen(
          recipient,
          dispatch.documentId,
          dispatch.frameJson,
        );
      } catch (error, stack) {
        // The durable transport retries admitted frames, not an admission
        // that was refused. Keep the maintenance job without inventing
        // liveness/presence information about the recipient.
        admissionFailed = true;
        if (!_memberHostsClosed) {
          errorJournal.record(
            kind: 'cloud-document-quiescence-admission',
            error: error,
            stack: stack,
            atMs: _now().millisecondsSinceEpoch,
          );
        }
      }
    }
    if (admissionFailed) {
      _scheduleQuiescenceAttempt(
        documentId,
        const Duration(minutes: 1),
        retryRoundId: dispatch.roundId,
      );
    }
    return true;
  }

  // Do not skip an unpublished root transition: an existing replica accepts
  // only a direct successor root. An unpublished delta can be represented by
  // a checkpoint instead, and a pending invite can explicitly adopt it.
  bool _hasUnpublishedRootTransition(CloudDocumentStoredBundle bundle) =>
      bundle.root.generation > 0 &&
      bundle.pendingPublications.containsValue(CloudDocumentFrameKind.snapshot);

  Future<_QuiescenceDispatch?> _prepareQuiescence(
    String documentId, {
    required bool ignoreThreshold,
    String? retryRoundId,
  }) async {
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return null;
    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null || stored.root.owner != localNodeId) return null;
    try {
      // Do not freeze editors for a compaction which cannot yet take place.
      if (_hasUnpublishedRootTransition(stored)) return null;
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) return null;
      if (!ignoreThreshold &&
          stored.controls.length + stored.operations.length <
              _automaticCompactionEntries) {
        return null;
      }
      final currentEpoch = fold.epochs.keys.reduce(
        (left, right) => left > right ? left : right,
      );
      final requiredEditors = <String>{
        for (final member in fold.epochs[currentEpoch]!.members.entries)
          if (member.key != localNodeId.hex &&
              member.value == CloudDocumentRole.editor)
            member.key,
      };
      final stateHash = _stateHash(stored.root, fold);
      final prior = _ownerRounds[documentId];
      final reusePrior =
          prior?.stateHash == stateHash &&
          prior?.rootHash == stored.root.recordHash &&
          _ownerRoundAlive(prior!);
      // The serialized reread may have waited behind an edit or identity
      // change. A retry cannot start a new freeze for a different version.
      if (retryRoundId != null &&
          (!reusePrior || prior.roundId != retryRoundId)) {
        return null;
      }
      final round = _OwnerQuiescenceRound(
        rootHash: stored.root.recordHash,
        generation: stored.root.generation,
        stateHash: stateHash,
        roundId: reusePrior ? prior.roundId : _randomHex32(),
        startedAt: reusePrior ? prior.startedAt : _elapsed(),
        requiredEditors: Set.unmodifiable(requiredEditors),
      );
      if (reusePrior) {
        round.acknowledgements.addAll(prior.acknowledgements);
      }
      if (requiredEditors.every(round.acknowledgements.containsKey)) {
        // A refused commit may already have every signed acknowledgement.
        // Reuse that exact live round rather than waiting for new ACKs.
        _rememberOwnerRound(documentId, round);
        _scheduleQuiescentCompaction(documentId, stateHash);
        return _QuiescenceDispatch(
          documentId: documentId,
          roundId: round.roundId,
          frameJson: '',
          recipients: const [],
        );
      }
      final proposal = _frameFromStored(
        CloudDocumentFrameKind.quiescence,
        stored,
        quiescenceId: round.roundId,
      );
      final encoded = proposal.encode();
      if (!_completeAndValid(proposal, fold) ||
          CloudDocumentFrame.decode(encoded) == null) {
        _ownerRounds.remove(documentId);
        return null;
      }
      _rememberOwnerRound(documentId, round);
      return _QuiescenceDispatch(
        documentId: documentId,
        roundId: round.roundId,
        frameJson: encoded,
        recipients: [
          for (final member in requiredEditors)
            if (!round.acknowledgements.containsKey(member))
              NodeId.fromHex(member),
        ],
      );
    } finally {
      stored.wipeLocalEpochKeys();
    }
  }

  void _scheduleQuiescentCompaction(String documentId, String stateHash) {
    if (!_scheduledQuiescentCompactions.add(documentId)) return;
    scheduleMicrotask(() async {
      try {
        if (_memberHostsClosed) return;
        await _compactDocumentIfQuiescent(documentId, stateHash);
      } catch (error, stack) {
        // The microtask is detached from the caller that accepted a signed
        // ACK. Refused persistence or teardown must never escape to the
        // application's root zone as an unhandled asynchronous exception.
        if (!_memberHostsClosed) {
          errorJournal.record(
            kind: 'cloud-document-compaction',
            error: error,
            stack: stack,
            atMs: _now().millisecondsSinceEpoch,
          );
          final round = _ownerRounds[documentId];
          if (round != null && round.stateHash == stateHash) {
            _scheduleQuiescenceAttempt(
              documentId,
              const Duration(minutes: 1),
              retryRoundId: round.roundId,
            );
          }
        }
      } finally {
        _scheduledQuiescentCompactions.remove(documentId);
      }
    });
  }

  Future<bool> _sendQuiescenceAck(
    NodeId owner,
    CloudDocumentStoredBundle stored,
    CloudDocumentFoldResult fold,
    String roundId,
  ) async {
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return false;
    final stateHash = _stateHash(stored.root, fold);
    final unsigned = CloudDocumentQuiescenceAck(
      documentId: stored.root.documentId,
      rootHash: stored.root.recordHash,
      generation: stored.root.generation,
      stateHash: stateHash,
      roundId: roundId,
      author: localNodeId,
      issuedAtMs: _now().millisecondsSinceEpoch,
      authorPubKey: Uint8List(32),
      signature: Uint8List(64),
    );
    final ack = signer.signQuiescenceAck(unsigned);
    final frame = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.quiescenceAck,
      root: stored.root,
      controls: const [],
      operations: const [],
      envelopes: const [],
      quiescenceAck: ack,
      quiescenceId: roundId,
    );
    final boot = await _bootClock();
    final expiresAtMs =
        _now().millisecondsSinceEpoch +
        _quiescenceFreezeDuration.inMilliseconds;
    final freeze = _MemberQuiescenceFreeze(
      rootHash: stored.root.recordHash,
      stateHash: stateHash,
      roundId: roundId,
      deadline: _elapsed() + _quiescenceFreezeDuration,
    );
    final witness = BootRelativeDeadline.observe(
      boot,
      expiresAtMs,
      _quiescenceFreezeDuration,
    );
    await _localWrites.runRequired(
      () => _store.saveQuiescenceFreeze(
        CloudDocumentQuiescenceFreezeRecord(
          documentId: stored.root.documentId.hex,
          rootHash: freeze.rootHash,
          stateHash: freeze.stateHash,
          roundId: freeze.roundId,
          expiresAtMs: expiresAtMs,
          bootDeadline: witness,
        ),
      ),
    );
    _memberFreezes[stored.root.documentId.hex] = freeze;
    if (_elapsed() >= freeze.deadline) {
      _memberFreezes.remove(stored.root.documentId.hex);
      await _retireFreeze(stored.root.documentId.hex);
      return false;
    }
    try {
      await _sendWhileOpen(owner, stored.root.documentId.hex, frame.encode());
      return true;
    } catch (_) {
      _memberFreezes.remove(stored.root.documentId.hex);
      await _retireFreeze(stored.root.documentId.hex);
      return false;
    }
  }

  Future<bool> _ingestQuiescenceAck(
    NodeId sender,
    CloudDocumentFrame frame,
  ) async {
    final ack = frame.quiescenceAck;
    if (ack == null ||
        sender != ack.author ||
        frame.root.owner != localNodeId ||
        !_verifyRoot(frame.root) ||
        !_verifyQuiescenceAck(ack)) {
      return false;
    }
    final documentId = frame.root.documentId.hex;
    final round = _ownerRounds[documentId];
    if (round == null ||
        round.rootHash != ack.rootHash ||
        round.generation != ack.generation ||
        round.stateHash != ack.stateHash ||
        round.roundId != ack.roundId ||
        !_ownerRoundAlive(round) ||
        !round.requiredEditors.contains(sender.hex)) {
      return false;
    }
    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null ||
        stored.root.recordHash != ack.rootHash ||
        stored.root.generation != ack.generation) {
      stored?.wipeLocalEpochKeys();
      return false;
    }
    try {
      final localFrame = _frameFromStored(
        CloudDocumentFrameKind.snapshot,
        stored,
      );
      final fold = _fold(localFrame);
      if (!_completeAndValid(localFrame, fold) ||
          _stateHash(stored.root, fold) != ack.stateHash) {
        return false;
      }
      final epoch = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      if (fold.epochs[epoch]!.members[sender.hex] != CloudDocumentRole.editor) {
        return false;
      }
      if (!_ownerRoundAlive(round)) return false;
      round.acknowledgements[sender.hex] = ack;
      if (round.requiredEditors
          .difference(round.acknowledgements.keys.toSet())
          .isEmpty) {
        _scheduleQuiescentCompaction(documentId, round.stateHash);
      }
      return true;
    } finally {
      stored.wipeLocalEpochKeys();
    }
  }

  bool _sameRichTextState(
    CloudRichTextSnapshot before,
    CloudRichTextSnapshot after,
  ) {
    if (before.text != after.text ||
        before.hasDocumentDelete != after.hasDocumentDelete ||
        before.hasConcurrentRecovery != after.hasConcurrentRecovery ||
        before.atoms.length != after.atoms.length) {
      return false;
    }
    for (var index = 0; index < before.atoms.length; index++) {
      if (before.atoms[index].value != after.atoms[index].value ||
          before.atoms[index].style != after.atoms[index].style) {
        return false;
      }
    }
    return after.invalidOperationIds.isEmpty &&
        after.unavailableOperationIds.isEmpty;
  }

  bool _sameCollectionState(
    CloudCollectionSnapshot before,
    CloudCollectionSnapshot after,
  ) {
    Object rowsJson(CloudCollectionSnapshot snapshot) {
      final rows = [...snapshot.rows]..sort((a, b) => a.id.compareTo(b.id));
      return [
        for (final row in rows) {'id': row.id, 'fields': row.fields},
      ];
    }

    return jsonEncode(rowsJson(before)) == jsonEncode(rowsJson(after)) &&
        after.invalidOperationIds.isEmpty &&
        after.unavailableOperationIds.isEmpty;
  }

  Future<CloudDocumentMutationResult?> createDocument({
    CloudDocumentKind kind = CloudDocumentKind.note,
    String codec = 'xveil.note.rga.v1',
  }) => _serialized(() async {
    final expectedCodec = switch (kind) {
      CloudDocumentKind.note => cloudRichTextCodecV1,
      CloudDocumentKind.taskList => cloudTaskListCodecV1,
      CloudDocumentKind.calendar => cloudCalendarCodecV1,
      CloudDocumentKind.fileCollection => cloudFileCollectionCodecV1,
    };
    if (codec != expectedCodec) return null;
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return null;
    final documentId = NodeId(_randomBytes(32));
    final epochKey = _randomBytes(32);
    try {
      final envelope = await _envelopes.sealEpoch(
        documentId: documentId,
        epoch: 0,
        epochKey: epochKey,
        recipients: [localNodeId],
      );
      final unsigned = CloudDocumentRoot(
        documentId: documentId,
        owner: localNodeId,
        ownerPubKey: Uint8List(32),
        kind: kind,
        codec: codec,
        epochKeyCommitment: envelope.keyCommitment,
        epochEnvelopeHash: envelope.bundleHash,
        controlLogRoot: _randomHex32(),
        createdAtMs: _now().millisecondsSinceEpoch,
        signature: Uint8List(64),
      );
      final root = signer.signRoot(unsigned);
      final signingNode = NodeId(blake3Hash(root.ownerPubKey));
      final bundle = CloudDocumentStoredBundle(
        root: root,
        controls: const [],
        operations: const [],
        envelopes: [envelope],
        localEpochKeys: {0: epochKey},
      );
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold) || !bundle.isStructurallyValid) {
        throw StateError(
          'locally generated document failed validation '
          '(root=${fold.rootValid} owner=${localNodeId.short} '
          'signer=${signingNode.short} controls=${fold.rejectedControls.length} '
          'operations=${fold.rejectedOperations.length} '
          'withheld=${fold.withheldOperations.length} '
          'incomplete=${fold.incompleteEpochs.length} '
          'bundle=${bundle.isStructurallyValid})',
        );
      }
      await _saveDocument(bundle, previous: null);
      _emit();
      return CloudDocumentMutationResult(documentId: documentId.hex);
    } finally {
      epochKey.fillRange(0, epochKey.length, 0);
    }
  });

  Future<CloudDocumentMutationResult?> grant(
    String documentId,
    NodeId peer,
    CloudDocumentRole role,
  ) => _changeAcl(
    documentId: documentId,
    op: CloudDocumentControlOp.grant,
    target: peer,
    role: role,
  );

  Future<CloudDocumentMutationResult?> setRole(
    String documentId,
    NodeId peer,
    CloudDocumentRole role,
  ) => _changeAcl(
    documentId: documentId,
    op: CloudDocumentControlOp.setRole,
    target: peer,
    role: role,
  );

  Future<CloudDocumentMutationResult?> revoke(String documentId, NodeId peer) =>
      _changeAcl(
        documentId: documentId,
        op: CloudDocumentControlOp.revoke,
        target: peer,
      );

  Future<CloudDocumentMutationResult?> rotateEpoch(String documentId) =>
      _changeAcl(
        documentId: documentId,
        op: CloudDocumentControlOp.rotateEpoch,
      );

  /// Replaces the physical append-only history with an owner-authored typed
  /// checkpoint and a directly chained signed root. Cleartext exists only in
  /// this method's RAM and is wiped before returning.
  Future<CloudDocumentCompactionResult?> compactDocument(String documentId) =>
      _serialized(() => _compactDocument(documentId));

  Future<CloudDocumentCompactionResult?> _compactDocumentIfQuiescent(
    String documentId,
    String expectedStateHash,
  ) => _serialized(() async {
    final round = _ownerRounds[documentId];
    if (round == null ||
        round.stateHash != expectedStateHash ||
        round.requiredEditors
            .difference(round.acknowledgements.keys.toSet())
            .isNotEmpty) {
      return null;
    }
    if (!_ownerRoundAlive(round)) {
      return null;
    }
    return _compactDocument(
      documentId,
      expectedStateHash: expectedStateHash,
      expectedRoundId: round.roundId,
    );
  });

  Future<CloudDocumentCompactionResult?> _compactDocument(
    String documentId, {
    String? expectedStateHash,
    String? expectedRoundId,
  }) async {
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return null;
    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null || stored.root.owner != localNodeId) return null;
    final cleartexts = <Uint8List>[];
    var durableCommitStarted = false;
    try {
      if (_hasUnpublishedRootTransition(stored)) return null;
      final oldFrame = _frameFromStored(
        CloudDocumentFrameKind.snapshot,
        stored,
      );
      final oldFold = _fold(oldFrame);
      if (!_completeAndValid(oldFrame, oldFold)) return null;
      if (expectedStateHash != null &&
          _stateHash(stored.root, oldFold) != expectedStateHash) {
        _ownerRounds.remove(documentId);
        return null;
      }
      final currentEpoch = oldFold.epochs.keys.reduce(
        (left, right) => left > right ? left : right,
      );
      final current = oldFold.epochs[currentEpoch]!;
      final epochKey = stored.localEpochKeys[currentEpoch];
      if (epochKey == null) return null;
      final currentEnvelope = stored.envelopes
          .where((entry) => entry.epoch == currentEpoch)
          .firstOrNull;
      if (currentEnvelope == null) return null;

      CloudRichTextSnapshot? richBefore;
      CloudCollectionSnapshot? collectionBefore;
      String? operationType;
      if (stored.root.kind == CloudDocumentKind.note &&
          stored.root.codec == cloudRichTextCodecV1) {
        richBefore = await _materializeRichText(stored, oldFold);
        if (richBefore == null ||
            richBefore.invalidOperationIds.isNotEmpty ||
            richBefore.unavailableOperationIds.isNotEmpty) {
          return null;
        }
        operationType = cloudRichTextOperationType;
      } else if (stored.root.codec == cloudCollectionCodec(stored.root.kind)) {
        collectionBefore = await _materializeCollection(stored, oldFold);
        if (collectionBefore == null ||
            collectionBefore.invalidOperationIds.isNotEmpty ||
            collectionBefore.unavailableOperationIds.isNotEmpty) {
          return null;
        }
        operationType = cloudCollectionOperationType(stored.root.kind);
      }
      if (operationType == null) return null;

      final authorFrontier = _cumulativeAuthorFrontier(
        stored.root,
        oldFold.acceptedOperations,
      );
      final controlHead = oldFold.acceptedControls.isEmpty
          ? (seq: stored.root.baseControlSeq, hash: stored.root.baseControlHash)
          : (
              seq: oldFold.acceptedControls.last.seq,
              hash: oldFold.acceptedControls.last.recordHash,
            );
      final unsignedRoot = CloudDocumentRoot(
        version: 2,
        documentId: stored.root.documentId,
        owner: stored.root.owner,
        ownerPubKey: Uint8List(32),
        kind: stored.root.kind,
        codec: stored.root.codec,
        epochKeyCommitment: current.epochKeyCommitment,
        epochEnvelopeHash: current.epochEnvelopeHash,
        controlLogRoot: stored.root.controlLogRoot,
        createdAtMs: stored.root.createdAtMs,
        signature: Uint8List(64),
        generation: stored.root.generation + 1,
        predecessorRootHash: stored.root.recordHash,
        baseEpoch: currentEpoch,
        baseMembers: current.members,
        baseAuthorFrontier: authorFrontier,
        baseControlSeq: controlHead.seq,
        baseControlHash: controlHead.hash,
      );
      final root = signer.signRoot(unsignedRoot);
      if (!isDirectCloudDocumentRootTransition(stored.root, root) ||
          !_verifyRoot(root)) {
        return null;
      }

      final operations = <CloudDocumentOperation>[];
      final payloads = <CloudDocumentEncryptedPayload>[];
      var ownerHead = authorFrontier[localNodeId.hex];
      Future<CloudDocumentOperation> appendCheckpointRecord(
        Uint8List clear,
        List<String> parents,
      ) async {
        cleartexts.add(clear);
        final unsigned = CloudDocumentOperation(
          documentId: root.documentId,
          membershipEpoch: currentEpoch,
          author: localNodeId,
          seq: (ownerHead?.seq ?? -1) + 1,
          prevAuthorHash: ownerHead?.hash ?? '',
          operationId: _randomHex32(),
          parentOperationIds: [...parents]..sort(),
          opType: operationType!,
          payloadHash: _randomHex32(),
          createdAtMs: _now().millisecondsSinceEpoch,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        );
        final payload = await encryptCloudDocumentPayload(
          operation: unsigned,
          clearText: clear,
          epochKey: epochKey,
          random: _random,
        );
        final operation = signer.signOperation(
          unsigned.withPayloadHash(payload.payloadHash),
        );
        operations.add(operation);
        payloads.add(payload);
        ownerHead = CloudDocumentAuthorHead(
          seq: operation.seq,
          hash: operation.recordHash,
        );
        return operation;
      }

      if (richBefore != null) {
        final checkpoint = await appendCheckpointRecord(
          CloudRichTextEdit.checkpoint(
            text: richBefore.text,
            styles: richBefore.atoms.map((atom) => atom.style).toList(),
          ).encode(),
          const [],
        );
        if (richBefore.hasDocumentDelete) {
          await appendCheckpointRecord(
            const CloudRichTextEdit.documentDelete().encode(),
            richBefore.isDeleted ? [checkpoint.operationId] : const [],
          );
        }
      } else {
        await appendCheckpointRecord(
          CloudCollectionEdit.checkpoint(collectionBefore!.rows).encode(),
          const [],
        );
      }

      final keys = {currentEpoch: Uint8List.fromList(epochKey)};
      final bundle = CloudDocumentStoredBundle(
        root: root,
        controls: const [],
        operations: operations,
        envelopes: [currentEnvelope],
        localEpochKeys: keys,
        payloads: payloads,
      );
      try {
        final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, bundle);
        final fold = _fold(frame);
        if (!_completeAndValid(frame, fold) || !bundle.isStructurallyValid) {
          return null;
        }
        if (richBefore != null) {
          final after = await _materializeRichText(bundle, fold);
          if (after == null || !_sameRichTextState(richBefore, after)) {
            return null;
          }
        } else {
          final after = await _materializeCollection(bundle, fold);
          if (after == null ||
              !_sameCollectionState(collectionBefore!, after)) {
            return null;
          }
        }
        if (expectedRoundId != null) {
          final round = _ownerRounds[documentId];
          if (round == null ||
              round.roundId != expectedRoundId ||
              !_ownerRoundAlive(round)) {
            return null;
          }
        }
        durableCommitStarted = true;
        final saved = await _saveDocument(
          bundle,
          previous: stored,
          publish: _publishToMembers(
            current.members.keys,
            CloudDocumentFrameKind.snapshot,
          ),
        );
        _ownerRounds.remove(documentId);
        _automaticQuiescenceTimers.remove(documentId)?.cancel();
        _emit();
        final failed = await _dispatchPublications(
          saved,
          recoveryInvites: stored.pendingPublications.keys.toSet(),
        );
        return CloudDocumentCompactionResult(
          documentId: documentId,
          generation: root.generation,
          controlsBefore: stored.controls.length,
          operationsBefore: stored.operations.length,
          envelopesBefore: stored.envelopes.length,
          payloadsBefore: stored.payloads.length,
          operationsAfter: operations.length,
          failedRecipients: List.unmodifiable(failed),
        );
      } finally {
        for (final key in keys.values) {
          key.fillRange(0, key.length, 0);
        }
      }
    } catch (error, stack) {
      // An automatic attempt is responsible for reporting and rescheduling
      // an interrupted write. Returning null would silently consume the job
      // as if the state had deliberately declined compaction.
      if (expectedStateHash != null && durableCommitStarted) rethrow;
      if (!_memberHostsClosed) {
        errorJournal.record(
          kind: 'cloud-document-compaction',
          error: error,
          stack: stack,
          atMs: _now().millisecondsSinceEpoch,
        );
      }
      return null;
    } finally {
      for (final clear in cleartexts) {
        clear.fillRange(0, clear.length, 0);
      }
      stored.wipeLocalEpochKeys();
    }
  }

  Future<bool> resendInvite(String documentId, NodeId peer) async {
    if (!await _acceptedContact(peer)) return false;
    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null || stored.root.owner != localNodeId) return false;
    try {
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) return false;
      final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      if (!fold.epochs[latest]!.members.containsKey(peer.hex)) return false;
      await sendInvite(peer, stored);
      return true;
    } catch (_) {
      return false;
    } finally {
      stored.wipeLocalEpochKeys();
    }
  }

  Future<CloudDocumentMutationResult?> _changeAcl({
    required String documentId,
    required CloudDocumentControlOp op,
    NodeId? target,
    CloudDocumentRole? role,
  }) => _serialized(() async {
    final signer = _signer;
    if (signer == null || signer.selfId != localNodeId) return null;
    if (op == CloudDocumentControlOp.grant &&
        (target == null || !await _acceptedContact(target))) {
      return null;
    }
    final stored = await _store.load(documentId, requireCurrent: true);
    if (stored == null || stored.root.owner != localNodeId) return null;
    try {
      final oldFrame = _frameFromStored(
        CloudDocumentFrameKind.snapshot,
        stored,
      );
      final oldFold = _fold(oldFrame);
      if (!_completeAndValid(oldFrame, oldFold)) return null;
      final currentEpoch = oldFold.epochs.keys.reduce((a, b) => a > b ? a : b);
      final current = oldFold.epochs[currentEpoch]!;
      final nextMembers = Map<String, CloudDocumentRole>.from(current.members);
      switch (op) {
        case CloudDocumentControlOp.grant:
          if (target == localNodeId ||
              nextMembers.containsKey(target!.hex) ||
              (role != CloudDocumentRole.editor &&
                  role != CloudDocumentRole.viewer)) {
            return null;
          }
          nextMembers[target.hex] = role!;
          break;
        case CloudDocumentControlOp.setRole:
          final oldRole = target == null ? null : nextMembers[target.hex];
          if (oldRole == null ||
              oldRole == CloudDocumentRole.owner ||
              oldRole == role ||
              (role != CloudDocumentRole.editor &&
                  role != CloudDocumentRole.viewer)) {
            return null;
          }
          nextMembers[target!.hex] = role!;
          break;
        case CloudDocumentControlOp.revoke:
          final oldRole = target == null ? null : nextMembers[target.hex];
          if (oldRole == null || oldRole == CloudDocumentRole.owner) {
            return null;
          }
          nextMembers.remove(target!.hex);
          break;
        case CloudDocumentControlOp.rotateEpoch:
          if (target != null || role != null) return null;
          break;
      }

      final nextEpoch = currentEpoch + 1;
      final nextKey = _randomBytes(32);
      try {
        final envelope = await _envelopes.sealEpoch(
          documentId: stored.root.documentId,
          epoch: nextEpoch,
          epochKey: nextKey,
          recipients: [
            for (final member in nextMembers.keys) NodeId.fromHex(member),
          ],
        );
        final frontier = <String, CloudDocumentAuthorHead>{
          ...stored.root.baseAuthorFrontier,
        };
        for (final operation in oldFold.acceptedOperations) {
          // Closures carry the cumulative per-author head through the epoch,
          // not only records authored inside that one epoch. Otherwise a later
          // key-only rotation would appear to erase the prior signed prefix.
          if (operation.membershipEpoch > currentEpoch) continue;
          final prior = frontier[operation.author.hex];
          if (prior == null || operation.seq > prior.seq) {
            frontier[operation.author.hex] = CloudDocumentAuthorHead(
              seq: operation.seq,
              hash: operation.recordHash,
            );
          }
        }
        final unsigned = CloudDocumentControlEntry(
          documentId: stored.root.documentId,
          author: localNodeId,
          seq: stored.root.baseControlSeq + oldFold.acceptedControls.length + 1,
          prevControlHash: oldFold.acceptedControls.isEmpty
              ? stored.root.baseControlHash
              : oldFold.acceptedControls.last.recordHash,
          controlId: _randomHex32(),
          membershipEpoch: currentEpoch,
          nextEpoch: nextEpoch,
          op: op,
          target: target,
          role: role,
          epochKeyCommitment: envelope.keyCommitment,
          epochEnvelopeHash: envelope.bundleHash,
          closedEpochFrontier: frontier,
          createdAtMs: _now().millisecondsSinceEpoch,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        );
        final control = signer.signControl(unsigned);
        final keys = <int, Uint8List>{
          for (final entry in stored.localEpochKeys.entries)
            entry.key: Uint8List.fromList(entry.value),
          nextEpoch: Uint8List.fromList(nextKey),
        };
        Uint8List? checkpointClear;
        try {
          var operations = oldFold.acceptedOperations;
          var payloads = stored.payloads;
          String? checkpointOperationType;
          if (op == CloudDocumentControlOp.grant) {
            if (stored.root.kind == CloudDocumentKind.note &&
                stored.root.codec == cloudRichTextCodecV1) {
              final snapshot = await _materializeRichText(stored, oldFold);
              if (snapshot == null || snapshot.invalidOperationIds.isNotEmpty) {
                return null;
              }
              checkpointClear = CloudRichTextEdit.checkpoint(
                text: snapshot.text,
                styles: snapshot.atoms.map((atom) => atom.style).toList(),
              ).encode();
              checkpointOperationType = cloudRichTextOperationType;
            } else if (stored.root.codec ==
                cloudCollectionCodec(stored.root.kind)) {
              final snapshot = await _materializeCollection(stored, oldFold);
              if (snapshot == null || snapshot.invalidOperationIds.isNotEmpty) {
                return null;
              }
              checkpointClear = CloudCollectionEdit.checkpoint(
                snapshot.rows,
              ).encode();
              checkpointOperationType = cloudCollectionOperationType(
                stored.root.kind,
              );
            }
          }
          if (checkpointClear != null && checkpointOperationType != null) {
            final authorHead = _latestAuthorHead(
              stored.root,
              oldFold.acceptedOperations,
              localNodeId,
            );
            final checkpointUnsigned = CloudDocumentOperation(
              documentId: stored.root.documentId,
              membershipEpoch: nextEpoch,
              author: localNodeId,
              seq: (authorHead?.seq ?? -1) + 1,
              prevAuthorHash: authorHead?.hash ?? '',
              operationId: _randomHex32(),
              parentOperationIds: _operationHeads(
                oldFold.acceptedOperations,
              ).take(32).toList(),
              opType: checkpointOperationType,
              payloadHash: _randomHex32(),
              createdAtMs: _now().millisecondsSinceEpoch,
              authorPubKey: Uint8List(32),
              signature: Uint8List(64),
            );
            final checkpointPayload = await encryptCloudDocumentPayload(
              operation: checkpointUnsigned,
              clearText: checkpointClear,
              epochKey: nextKey,
              random: _random,
            );
            final checkpoint = signer.signOperation(
              checkpointUnsigned.withPayloadHash(checkpointPayload.payloadHash),
            );
            operations = [...operations, checkpoint];
            payloads = [...payloads, checkpointPayload];
          }
          final bundle = CloudDocumentStoredBundle(
            root: stored.root,
            controls: [...oldFold.acceptedControls, control],
            operations: operations,
            envelopes: [...stored.envelopes, envelope],
            localEpochKeys: keys,
            payloads: payloads,
          );
          final frame = _frameFromStored(
            CloudDocumentFrameKind.snapshot,
            bundle,
          );
          final fold = _fold(frame);
          if (!_completeAndValid(frame, fold) || !bundle.isStructurallyValid) {
            return null;
          }
          final publish = _publishToMembers(
            nextMembers.keys,
            CloudDocumentFrameKind.snapshot,
          );
          if (op == CloudDocumentControlOp.grant && target != null) {
            publish[target.hex] = CloudDocumentFrameKind.invite;
          }
          final CloudDocumentStoredBundle saved;
          try {
            saved = await _saveDocument(
              bundle,
              previous: stored,
              publish: publish,
              revocation: op == CloudDocumentControlOp.revoke && target != null
                  ? (peer: target.hex, encoded: frame.encode())
                  : null,
            );
          } finally {
            // A storage/index failure after publishing the new document
            // pointer is an uncertain commit, not proof the old epoch is
            // still active. Retire its host even on that path; reconciliation
            // will use the authoritative committed snapshot.
            _closeMemberHostFor(documentId);
            _scheduleMemberHostReconcile();
          }
          _emit();
          final failed = await _dispatchPublications(
            saved,
            recoveryInvites: stored.pendingPublications.keys.toSet(),
          );
          _scheduleAutomaticQuiescence(
            documentId,
            entryCount: bundle.controls.length + bundle.operations.length,
          );
          return CloudDocumentMutationResult(
            documentId: documentId,
            failedRecipients: List.unmodifiable(failed),
          );
        } finally {
          checkpointClear?.fillRange(0, checkpointClear.length, 0);
          for (final key in keys.values) {
            key.fillRange(0, key.length, 0);
          }
        }
      } finally {
        nextKey.fillRange(0, nextKey.length, 0);
      }
    } catch (_) {
      return null;
    } finally {
      stored.wipeLocalEpochKeys();
    }
  });

  Uint8List _randomBytes(int count) {
    final bytes = Uint8List(count);
    for (var index = 0; index < count; index++) {
      bytes[index] = _random.nextInt(256);
    }
    return bytes;
  }

  String _randomHex32() => _randomBytes(
    32,
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  Future<List<CloudDocumentPendingInvite>> pendingInvites() async {
    if (_memberHostsClosed) throw StateError('document service closed');
    final result = <CloudDocumentPendingInvite>[];
    for (final id in await _store.listPendingInviteIds(requireCurrent: true)) {
      final invite = await _store.loadPendingInvite(id, requireCurrent: true);
      if (_memberHostsClosed) throw StateError('document service closed');
      if (invite != null && invite.actionable) {
        // A committed adoption may have been interrupted before its cleanup.
        // Such an invite is no longer an actionable UI entry.
        CloudDocumentStoredBundle? existing;
        try {
          existing = await _store.load(id, requireCurrent: true);
          final prior = existing == null ? null : _storedLatestEpoch(existing);
          final offered = _latestFrameEpoch(invite.frame);
          if (existing == null ||
              prior == null ||
              offered == null ||
              offered > prior) {
            result.add(invite);
          }
        } on CloudDocumentMetadataUnreadable {
          // Preserve the offer for diagnosis/recovery even if the existing
          // document is unreadable. Adoption still requires current state.
          result.add(invite);
        } finally {
          existing?.wipeLocalEpochKeys();
        }
      }
    }
    if (_memberHostsClosed) throw StateError('document service closed');
    result.sort((a, b) => b.receivedAtMs.compareTo(a.receivedAtMs));
    return result;
  }

  /// Receive an accepted-contact frame. Invalid/unauthorized input is silently
  /// discarded: the return value is local diagnostics only and never ack data.
  Future<bool> ingest(NodeId sender, String frameJson) =>
      _serialized(() => _ingest(sender, frameJson));

  /// Whether the current transport copy reached a terminal result. Invalid
  /// input is still terminal, but a valid owner version received before its
  /// predecessor must remain in the sender's durable outbox. Persistence
  /// exceptions continue to propagate to the caller's retry boundary.
  Future<bool> ingestForTransport(NodeId sender, String frameJson) =>
      _serialized(() async {
        var waitingForPredecessor = false;
        await _ingest(
          sender,
          frameJson,
          onPredecessorPending: () => waitingForPredecessor = true,
        );
        return !waitingForPredecessor;
      });

  Future<bool> _ingest(
    NodeId sender,
    String frameJson, {
    void Function()? onPredecessorPending,
  }) async {
    final incoming = CloudDocumentFrame.decode(frameJson);
    if (incoming == null) return false;
    if (incoming.kind == CloudDocumentFrameKind.quiescenceAck) {
      return _ingestQuiescenceAck(sender, incoming);
    }
    // A standalone browser may invite a contact before ever editing a
    // native document. Learn only its own verified delegation. The ordinary
    // fold below still verifies the root, controls and each operation.
    final ownerEvidence = incoming.ownerDocument;
    if (ownerEvidence != null) {
      final root = incoming.root;
      if (sender != root.owner) return false;
      await learnEditorDocument?.call(
        sender,
        root.ownerPubKey,
        root.canonicalBytes(),
        root.signature,
        ownerEvidence,
      );
    }
    if (incoming.kind == CloudDocumentFrameKind.invite) {
      return _ingestInvite(
        sender,
        incoming,
        onPredecessorPending: onPredecessorPending,
      );
    }
    if (incoming.kind == CloudDocumentFrameKind.quiescence &&
        sender != incoming.root.owner) {
      return false;
    }
    final existing = await _store.load(
      incoming.root.documentId.hex,
      requireCurrent: true,
    );
    if (existing == null) {
      return _ingestInertOwnerUpdate(
        sender,
        incoming,
        onPredecessorPending: onPredecessorPending,
      );
    }
    try {
      final existingFrame = _frameFromStored(
        CloudDocumentFrameKind.snapshot,
        existing,
      );
      final oldFold = _fold(existingFrame);
      if (!_completeAndValid(existingFrame, oldFold)) return false;
      final latestEpoch = oldFold.epochs.keys.reduce((a, b) => a > b ? a : b);
      if (!oldFold.epochs[latestEpoch]!.members.containsKey(sender.hex)) {
        return false;
      }
      final grant = await _memberGrantFence(existing, oldFold);
      // A verified owner state that closes this grant is authoritative even
      // if the old local branch cannot be merged. Preserve the historical
      // bundle and the signed newer offer separately, without opening keys.
      var ownerWithdrawal = false;
      if (sender == existing.root.owner &&
          sender == incoming.root.owner &&
          _isOwnerStateForOffer(incoming.kind)) {
        final nextFold = _fold(incoming);
        if (!_completeAndValid(incoming, nextFold)) return false;
        final nextEpoch = nextFold.epochs.keys.reduce((a, b) => a > b ? a : b);
        if (nextEpoch > latestEpoch &&
            incoming.root.generation >= existing.root.generation &&
            (incoming.root.generation != existing.root.generation ||
                incoming.root.recordHash == existing.root.recordHash)) {
          if (incoming.root.recordHash == existing.root.recordHash &&
              !_extendsPendingControlPrefix(existingFrame, incoming)) {
            return false;
          }
          final oldMember = oldFold.epochs[latestEpoch]!.members.containsKey(
            localNodeId.hex,
          );
          final interrupted =
              nextFold.epochs.containsKey(latestEpoch) &&
              !_continuousLocalMembership(nextFold, latestEpoch);
          final pending = await _store.loadPendingInvite(
            incoming.root.documentId.hex,
            requireCurrent: true,
          );
          final offered = pending == null
              ? null
              : _latestFrameEpoch(pending.frame);
          final nowMember = nextFold.epochs[nextEpoch]!.members.containsKey(
            localNodeId.hex,
          );
          ownerWithdrawal = oldMember && interrupted;
          if (grant.blocked ||
              (!oldMember && offered != null && offered > latestEpoch) ||
              ((!oldMember || interrupted) &&
                  (nowMember ||
                      _membershipResumedAfterBreak(nextFold, latestEpoch)))) {
            return _ingestInertOwnerUpdate(
              sender,
              incoming,
              committedEpoch: latestEpoch,
              onPredecessorPending: onPredecessorPending,
            );
          }
        }
      }
      if (grant.blocked) return false;
      final evidence = incoming.editorDocument;
      if (evidence != null &&
          incoming.root.recordHash == existing.root.recordHash &&
          oldFold.epochs[latestEpoch]!.roleOf(sender) ==
              CloudDocumentRole.editor) {
        final edit = incoming.operations
            .where(
              (o) => o.author == sender && o.membershipEpoch == latestEpoch,
            )
            .lastOrNull;
        if (edit != null) {
          await learnEditorDocument?.call(
            sender,
            edit.authorPubKey,
            edit.canonicalBytes(),
            edit.signature,
            evidence,
          );
        }
      }
      final merged = _merge(existingFrame, incoming);
      final fold = merged == null ? null : _fold(merged);
      if (merged == null || fold == null || !_completeAndValid(merged, fold)) {
        if (ownerWithdrawal) {
          return _ingestInertOwnerUpdate(
            sender,
            incoming,
            committedEpoch: latestEpoch,
            onPredecessorPending: onPredecessorPending,
          );
        }
        if (onPredecessorPending != null &&
            sender == existing.root.owner &&
            _awaitingOwnerRoot(existingFrame, oldFold, incoming)) {
          onPredecessorPending();
        }
        return false;
      }
      final mergedLatest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
      if ((!oldFold.epochs[latestEpoch]!.members.containsKey(localNodeId.hex) &&
              fold.epochs[mergedLatest]!.members.containsKey(
                localNodeId.hex,
              )) ||
          _membershipResumedAfterBreak(fold, latestEpoch)) {
        // Relayed state must not implicitly restore a broken membership.
        return false;
      }
      final mergedState = _replicationStateHash(merged, fold);
      final changed =
          _replicationStateHash(existingFrame, oldFold) != mergedState;
      final needsKeys = merged.envelopes.any(
        (entry) =>
            !existing.localEpochKeys.containsKey(entry.epoch) &&
            fold.epochs[entry.epoch]!.members.containsKey(localNodeId.hex) &&
            entry.envelopeFor(localNodeId) != null,
      );
      final ownerFanout =
          localNodeId == merged.root.owner &&
          (changed || existing.ownerFanoutState != mergedState);
      if (!changed &&
          !needsKeys &&
          !ownerFanout &&
          incoming.kind != CloudDocumentFrameKind.quiescence) {
        // A duplicate transport delivery cannot churn A/B storage or cause
        // an owner relay loop. Quiescence still needs its signed response.
        return true;
      }
      final publish = <String, CloudDocumentFrameKind>{};
      if (ownerFanout) {
        final current = fold.epochs[mergedLatest]!.members;
        publish.addAll(
          _publishToMembers(
            current.keys,
            merged.root.recordHash == existing.root.recordHash
                ? CloudDocumentFrameKind.delta
                : CloudDocumentFrameKind.snapshot,
          ),
        );
        final sourceFold = _fold(incoming);
        if (_completeAndValid(incoming, sourceFold) &&
            _replicationStateHash(incoming, sourceFold) == mergedState) {
          // A source that already carries the exact merged state needs no
          // new copy. Previous pending invitations/intent are preserved.
          publish.remove(sender.hex);
        }
      }
      final keys = <int, Uint8List>{
        for (final entry in existing.localEpochKeys.entries)
          if (fold.epochs.containsKey(entry.key))
            entry.key: Uint8List.fromList(entry.value),
      };
      try {
        await _openMissingKeys(merged, fold, keys);
        if (!await _validateAccessiblePayloads(merged, fold, keys)) {
          return false;
        }
        final bundle = CloudDocumentStoredBundle(
          root: merged.root,
          controls: fold.acceptedControls,
          operations: fold.acceptedOperations,
          envelopes: merged.envelopes,
          localEpochKeys: keys,
          payloads: merged.payloads,
        );
        await _saveDocument(
          bundle,
          previous: existing,
          membershipGuard: existing.root.owner == localNodeId ? null : grant,
          publish: publish,
        );
        if (publish.isNotEmpty) _schedulePublicationSoon();
        // An ingested epoch rotation must stop THIS replica's old-key host
        // just as instantly as a local ACL mutation stops the owner's.
        final mergedEpoch = fold.epochs.keys.reduce(
          (left, right) => left > right ? left : right,
        );
        if (merged.root.kind == CloudDocumentKind.fileCollection &&
            mergedEpoch != latestEpoch) {
          _closeMemberHostFor(merged.root.documentId.hex);
        }
        if (merged.root.recordHash != existing.root.recordHash) {
          _memberFreezes.remove(merged.root.documentId.hex);
          await _retireFreeze(merged.root.documentId.hex);
        }
        if (incoming.kind == CloudDocumentFrameKind.quiescence) {
          final incomingFold = _fold(incoming);
          final exact =
              _completeAndValid(incoming, incomingFold) &&
              _stateHash(incoming.root, incomingFold) ==
                  _stateHash(merged.root, fold);
          final currentEpoch = fold.epochs.keys.reduce(
            (left, right) => left > right ? left : right,
          );
          if (exact &&
              fold.epochs[currentEpoch]!.members[localNodeId.hex] ==
                  CloudDocumentRole.editor) {
            await _sendQuiescenceAck(
              sender,
              bundle,
              fold,
              incoming.quiescenceId!,
            );
          } else if (!exact) {
            try {
              await sendDelta(sender, bundle);
            } catch (_) {
              // The local branch remains durable and the next owner proposal
              // will retry convergence without disclosing why it did not ACK.
            }
          }
        } else if (localNodeId == merged.root.owner) {
          _scheduleAutomaticQuiescence(
            merged.root.documentId.hex,
            entryCount: bundle.controls.length + bundle.operations.length,
          );
        }
      } finally {
        for (final key in keys.values) {
          key.fillRange(0, key.length, 0);
        }
      }
      _emit();
      return true;
    } finally {
      existing.wipeLocalEpochKeys();
    }
  }

  bool _awaitingOwnerRoot(
    CloudDocumentFrame current,
    CloudDocumentFoldResult currentFold,
    CloudDocumentFrame incoming,
  ) {
    final older = current.root, newer = incoming.root;
    if ((incoming.kind != CloudDocumentFrameKind.snapshot &&
            incoming.kind != CloudDocumentFrameKind.delta) ||
        newer.generation <= older.generation ||
        !sameCloudDocumentLineage(older, newer)) {
      return false;
    }
    final nextFold = _fold(incoming);
    if (!_completeAndValid(incoming, nextFold)) return false;
    // Never apply a skipped generation here. Only the exact missing
    // predecessor can establish ancestry on a subsequent delivery.
    if (newer.generation > older.generation + 1) return true;
    if (!isDirectCloudDocumentRootTransition(older, newer)) return false;
    final epoch = currentFold.epochs.keys.reduce((a, b) => a > b ? a : b);
    if (newer.baseEpoch > epoch) return true;
    // A complete delta may arrive before the root-transition snapshot.
    return incoming.kind == CloudDocumentFrameKind.delta &&
        _transitionCoversKnownHistory(older, currentFold, newer);
  }

  /// Latest membership epoch of a locally stored bundle, or null when it
  /// cannot be folded (unreadable local state supersedes nothing).
  int? _storedLatestEpoch(CloudDocumentStoredBundle stored) {
    try {
      final frame = _frameFromStored(CloudDocumentFrameKind.snapshot, stored);
      final fold = _fold(frame);
      if (!_completeAndValid(frame, fold)) return null;
      return fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    } catch (_) {
      return null;
    }
  }

  bool _isOwnerStateForOffer(CloudDocumentFrameKind kind) =>
      kind == CloudDocumentFrameKind.snapshot ||
      kind == CloudDocumentFrameKind.delta ||
      kind == CloudDocumentFrameKind.quiescence;

  Future<bool> _ingestInertOwnerUpdate(
    NodeId sender,
    CloudDocumentFrame incoming, {
    int? committedEpoch,
    void Function()? onPredecessorPending,
  }) async {
    if (sender != incoming.root.owner || !_isOwnerStateForOffer(incoming.kind)) {
      return false;
    }
    final pending = await _store.loadPendingInvite(
      incoming.root.documentId.hex,
      requireCurrent: true,
    );
    if (pending != null) {
      final offered = _latestFrameEpoch(pending.frame);
      if (offered == null) return false;
      if (committedEpoch == null || offered > committedEpoch) {
        return _advancePendingInvite(
          pending,
          incoming,
          explicitInvite: false,
          onPredecessorPending: onPredecessorPending,
        );
      }
    }
    // The durable transport can deliver a newer owner snapshot (or a
    // withdrawal) before the initial offer. Preserve signed state without
    // making it actionable. Never create an invitation from a snapshot.
    final fold = _fold(incoming);
    if (!_completeAndValid(incoming, fold)) return false;
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    if (committedEpoch != null && latest <= committedEpoch) return false;
    final withdrawn = !fold.epochs[latest]!.members.containsKey(
      localNodeId.hex,
    );
    if (withdrawn) {
      if (!fold.epochs.values.any(
        (epoch) => epoch.members.containsKey(localNodeId.hex),
      )) {
        return false;
      }
    } else if (!_canAdoptInvite(incoming, fold)) {
      return false;
    }
    await _localWrites.runRequired(
      () => _store.savePendingInviteReplacing(
        CloudDocumentPendingInvite(
          sender: sender,
          receivedAtMs: _now().millisecondsSinceEpoch,
          frame: _asPendingFrame(incoming, awaitingInvite: !withdrawn),
          withdrawn: withdrawn,
          awaitingInvite: !withdrawn,
        ),
        previous: pending,
      ),
    );
    _closeMemberHostFor(incoming.root.documentId.hex);
    _emit();
    return true;
  }

  int? _latestFrameEpoch(CloudDocumentFrame frame) {
    final fold = _fold(frame);
    if (!_completeAndValid(frame, fold)) return null;
    return fold.epochs.keys.reduce((a, b) => a > b ? a : b);
  }

  CloudDocumentFrame _asPendingFrame(
    CloudDocumentFrame frame, {
    required bool awaitingInvite,
  }) => CloudDocumentFrame(
    // Keep provisional records structurally distinct from invitations, even
    // on a downgrade to a version that does not recognize the local flag.
    kind: awaitingInvite
        ? CloudDocumentFrameKind.snapshot
        : CloudDocumentFrameKind.invite,
    root: frame.root,
    controls: frame.controls,
    operations: frame.operations,
    envelopes: frame.envelopes,
    payloads: frame.payloads,
  );

  bool _canAdoptInvite(CloudDocumentFrame frame, CloudDocumentFoldResult fold) {
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    if (!fold.epochs[latest]!.members.containsKey(localNodeId.hex)) {
      return false;
    }
    return frame.envelopes.any(
      (entry) =>
          entry.epoch == latest && entry.envelopeFor(localNodeId) != null,
    );
  }

  bool _membershipResumedAfterBreak(
    CloudDocumentFoldResult fold,
    int fromEpoch,
  ) {
    var absent = false;
    for (final epoch in fold.epochs.keys.toList()..sort()) {
      if (epoch < fromEpoch) continue;
      final member = fold.epochs[epoch]!.members.containsKey(localNodeId.hex);
      if (!member) absent = true;
      if (member && absent) return true;
    }
    return false;
  }

  bool _continuousLocalMembership(CloudDocumentFoldResult fold, int fromEpoch) {
    if (!fold.epochs.containsKey(fromEpoch)) return false;
    return fold.epochs.entries
        .where((entry) => entry.key >= fromEpoch)
        .every((entry) => entry.value.members.containsKey(localNodeId.hex));
  }

  bool _extendsPendingControlPrefix(
    CloudDocumentFrame older,
    CloudDocumentFrame newer,
  ) {
    final controls = {
      for (final entry in newer.controls) entry.seq: entry.recordHash,
    };
    return older.controls.every(
      (entry) => controls[entry.seq] == entry.recordHash,
    );
  }

  /// An older offer may activate a newer provisional snapshot only if the
  /// signed history proves the offered membership has never been removed.
  /// Otherwise require an offer for the later grant, rather than resurrecting
  /// a withdrawn invitation from another membership interval.
  bool _offerAuthorizesProvisional(
    CloudDocumentFrame offered,
    CloudDocumentFrame current,
    CloudDocumentFoldResult offeredFold,
    CloudDocumentFoldResult currentFold,
    int offeredEpoch,
  ) {
    if (offered.root.recordHash == current.root.recordHash) {
      return _extendsPendingControlPrefix(offered, current) &&
          _continuousLocalMembership(currentFold, offeredEpoch);
    }
    if (!isDirectCloudDocumentRootTransition(offered.root, current.root) ||
        !_transitionCoversKnownHistory(
          offered.root,
          offeredFold,
          current.root,
        )) {
      return false;
    }
    return _continuousLocalMembership(currentFold, current.root.baseEpoch);
  }

  Future<bool> _advancePendingInvite(
    CloudDocumentPendingInvite previous,
    CloudDocumentFrame incoming, {
    required bool explicitInvite,
    void Function()? onPredecessorPending,
  }) async {
    final prior = previous.frame;
    if (previous.sender != prior.root.owner ||
        incoming.root.owner != previous.sender ||
        prior.root.documentId != incoming.root.documentId) {
      return false;
    }
    final oldFold = _fold(prior);
    final nextFold = _fold(incoming);
    if (!_completeAndValid(prior, oldFold) ||
        !_completeAndValid(incoming, nextFold)) {
      return false;
    }
    final oldEpoch = oldFold.epochs.keys.reduce((a, b) => a > b ? a : b);
    final nextEpoch = nextFold.epochs.keys.reduce((a, b) => a > b ? a : b);
    final earlier =
        nextEpoch < oldEpoch ||
        incoming.root.generation < prior.root.generation;
    CloudDocumentFrame? combined;
    if (earlier) {
      if (!previous.awaitingInvite ||
          !explicitInvite ||
          !_offerAuthorizesProvisional(
            incoming,
            prior,
            nextFold,
            oldFold,
            nextEpoch,
          )) {
        return false;
      }
      // The delayed offer supplies consent, not a replacement version. Keep
      // the complete newer state (merge compatible same-root operations).
      combined = prior;
      if (incoming.root.recordHash == prior.root.recordHash) {
        final merged = _merge(prior, incoming);
        if (merged != null && _completeAndValid(merged, _fold(merged))) {
          combined = merged;
        }
      }
    } else {
      if (previous.withdrawn && nextEpoch <= oldEpoch) return false;
      if (prior.root.recordHash == incoming.root.recordHash) {
        combined = _merge(prior, incoming);
        // A complete owner epoch may close a branch in the inert offer.
        // It still must extend the same signed control history.
        if (nextEpoch > oldEpoch &&
            (combined == null ||
                !_completeAndValid(combined, _fold(combined)))) {
          if (!_extendsPendingControlPrefix(prior, incoming)) return false;
          combined = incoming;
        }
      } else if (incoming.root.generation > prior.root.generation) {
        if (explicitInvite && nextEpoch > oldEpoch) {
          combined = incoming;
        } else {
          combined = _merge(
            prior,
            _asPendingFrame(incoming, awaitingInvite: true),
          );
        }
      }
    }
    if (combined == null) {
      if (onPredecessorPending != null &&
          _awaitingOwnerRoot(
            prior,
            oldFold,
            _asPendingFrame(incoming, awaitingInvite: true),
          )) {
        onPredecessorPending();
      }
      return false;
    }
    final fold = _fold(combined);
    if (!_completeAndValid(combined, fold)) return false;
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    final withdrawn = !fold.epochs[latest]!.members.containsKey(
      localNodeId.hex,
    );
    if (!withdrawn && !_canAdoptInvite(combined, fold)) return false;
    if (explicitInvite && withdrawn) return false;
    final awaitingInvite =
        !withdrawn &&
        !explicitInvite &&
        (!previous.actionable || !_continuousLocalMembership(fold, oldEpoch));
    final frame = _asPendingFrame(combined, awaitingInvite: awaitingInvite);
    if (previous.withdrawn == withdrawn &&
        previous.awaitingInvite == awaitingInvite &&
        frame.encode() == prior.encode()) {
      return false;
    }
    await _localWrites.runRequired(
      () => _store.savePendingInviteReplacing(
        CloudDocumentPendingInvite(
          sender: previous.sender,
          receivedAtMs: !previous.actionable && !withdrawn && !awaitingInvite
              ? _now().millisecondsSinceEpoch
              : previous.receivedAtMs,
          frame: frame,
          withdrawn: withdrawn,
          awaitingInvite: awaitingInvite,
        ),
        previous: previous,
      ),
    );
    _closeMemberHostFor(incoming.root.documentId.hex);
    _emit();
    return true;
  }

  Future<bool> _ingestInvite(
    NodeId sender,
    CloudDocumentFrame frame, {
    void Function()? onPredecessorPending,
  }) async {
    if (sender != frame.root.owner) return false;
    final fold = _fold(frame);
    if (!_completeAndValid(frame, fold) || !_canAdoptInvite(frame, fold)) {
      return false;
    }
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    final id = frame.root.documentId.hex;
    final existing = await _store.load(id, requireCurrent: true);
    if (existing != null) {
      try {
        final local = _storedLatestEpoch(existing);
        // A committed member may re-adopt only a later owner epoch. A stale
        // or unreadable local generation must not be replaced by replay.
        if (local == null ||
            latest <= local ||
            existing.root.owner != sender ||
            frame.root.generation < existing.root.generation ||
            (frame.root.generation == existing.root.generation &&
                frame.root.recordHash != existing.root.recordHash)) {
          return false;
        }
      } finally {
        existing.wipeLocalEpochKeys();
      }
    }
    final pending = await _store.loadPendingInvite(id, requireCurrent: true);
    if (pending != null) {
      return _advancePendingInvite(
        pending,
        frame,
        explicitInvite: true,
        onPredecessorPending: onPredecessorPending,
      );
    }
    await _localWrites.runRequired(
      () => _store.savePendingInviteReplacing(
        CloudDocumentPendingInvite(
          sender: sender,
          receivedAtMs: _now().millisecondsSinceEpoch,
          frame: frame,
        ),
        previous: null,
      ),
    );
    _closeMemberHostFor(id);
    _emit();
    return true;
  }

  Future<bool> adopt(
    String documentId, {
    CloudDocumentAdoptionConflict? replaceHistory,
  }) => _serialized(() => _adopt(documentId, replaceHistory: replaceHistory));

  bool _offerCoversLocalOperations(
    CloudDocumentStoredBundle existing,
    CloudDocumentFrame offered,
    CloudDocumentFoldResult offeredFold,
  ) {
    final known = _cumulativeAuthorFrontier(existing.root, existing.operations);
    final records = <String, Map<int, String>>{};
    for (final operation in offeredFold.acceptedOperations) {
      records.putIfAbsent(operation.author.hex, () => {})[operation.seq] =
          operation.recordHash;
    }
    for (final entry in known.entries) {
      if (records[entry.key]?[entry.value.seq] == entry.value.hash) continue;
      final base = offered.root.baseAuthorFrontier[entry.key];
      if (base == null ||
          base.seq < entry.value.seq ||
          (base.seq == entry.value.seq && base.hash != entry.value.hash)) {
        return false;
      }
    }
    return true;
  }

  Future<bool> _adopt(
    String documentId, {
    CloudDocumentAdoptionConflict? replaceHistory,
  }) async {
    final pending = await _store.loadPendingInvite(
      documentId,
      requireCurrent: true,
    );
    if (pending == null || !pending.actionable) return false;
    final frame = pending.frame;
    final fold = _fold(frame);
    if (pending.sender != frame.root.owner || !_completeAndValid(frame, fold)) {
      return false;
    }
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    if (!fold.epochs[latest]!.members.containsKey(localNodeId.hex)) {
      return false;
    }
    // Re-checked here, not just at ingest: adopting SAVES the frame wholesale,
    // and the local bundle can catch up in between (a re-grant also arriving
    // as a control frame). Installing a snapshot that is no longer ahead would
    // drop whatever the bundle has since accumulated.
    final existing = await _store.load(documentId, requireCurrent: true);
    if (replaceHistory != null &&
        (replaceHistory.documentId != documentId ||
            replaceHistory.localRevision != existing?.storageRevision ||
            replaceHistory.inviteRevision != pending.storageRevision)) {
      existing?.wipeLocalEpochKeys();
      return false;
    }
    if (existing != null) {
      final local = _storedLatestEpoch(existing);
      existing.wipeLocalEpochKeys();
      if (local == null ||
          existing.root.owner != frame.root.owner ||
          frame.root.generation < existing.root.generation ||
          (frame.root.generation == existing.root.generation &&
              frame.root.recordHash != existing.root.recordHash)) {
        return false;
      }
      if (latest <= local) {
        await _retireInvite(pending);
        return false;
      }
      if (!_offerCoversLocalOperations(existing, frame, fold) &&
          replaceHistory == null) {
        throw CloudDocumentAdoptionConflict(
          documentId,
          existing.storageRevision!,
          pending.storageRevision!,
        );
      }
    }
    final keys = <int, Uint8List>{};
    try {
      await _openMissingKeys(frame, fold, keys);
      if (!keys.containsKey(latest)) return false;
      if (!await _validateAccessiblePayloads(frame, fold, keys)) return false;
      await _saveDocument(
        CloudDocumentStoredBundle(
          root: frame.root,
          controls: fold.acceptedControls,
          operations: fold.acceptedOperations,
          envelopes: frame.envelopes,
          localEpochKeys: keys,
          payloads: frame.payloads,
        ),
        previous: existing,
        adopting: pending,
      );
      try {
        await _retireInvite(pending);
      } catch (error, stack) {
        // The adoption is already durable. Never remove a newer invitation
        // or report the committed document as an unsuccessful adoption.
        errorJournal.record(
          kind: 'cloud-document-adopt-cleanup',
          error: error,
          stack: stack,
          atMs: _now().millisecondsSinceEpoch,
        );
      }
      _closeMemberHostFor(documentId);
      _emit();
      return true;
    } catch (_) {
      return false;
    } finally {
      for (final key in keys.values) {
        key.fillRange(0, key.length, 0);
      }
    }
  }

  Future<void> dismissInvite(String documentId) => _serialized(() async {
    final pending = await _store.loadPendingInvite(
      documentId,
      requireCurrent: true,
    );
    if (pending == null || !pending.actionable) return;
    final existing = await _store.load(documentId, requireCurrent: true);
    try {
      if (existing != null) {
        final local = _storedLatestEpoch(existing);
        final offered = _latestFrameEpoch(pending.frame);
        if (local != null && offered != null && offered > local) {
          await _localWrites.runRequired(
            () => _store.savePendingInviteReplacing(
              CloudDocumentPendingInvite(
                sender: pending.sender,
                receivedAtMs: pending.receivedAtMs,
                frame: _asPendingFrame(pending.frame, awaitingInvite: true),
                awaitingInvite: true,
              ),
              previous: pending,
            ),
          );
          _closeMemberHostFor(documentId);
          _emit();
          return;
        }
      }
    } finally {
      existing?.wipeLocalEpochKeys();
    }
    await _retireInvite(pending);
    _emit();
  });

  /// Decrypts one authenticated operation entirely in RAM. The returned bytes
  /// are owned by the caller and must never be written outside the deniable
  /// content store.
  Future<Uint8List?> decryptOperation(
    String documentId,
    String operationId,
  ) async {
    if (_memberHostsClosed) return null;
    final stored = await _store.load(documentId);
    if (_memberHostsClosed || stored == null) {
      stored?.wipeLocalEpochKeys();
      return null;
    }
    try {
      CloudDocumentOperation? operation;
      for (final candidate in stored.operations) {
        if (candidate.operationId == operationId) operation = candidate;
      }
      CloudDocumentEncryptedPayload? payload;
      for (final candidate in stored.payloads) {
        if (candidate.operationId == operationId) payload = candidate;
      }
      if (operation == null || payload == null) return null;
      final key = stored.localEpochKeys[operation.membershipEpoch];
      if (key == null) return null;
      final clear = await decryptCloudDocumentPayload(
        operation: operation,
        payload: payload,
        epochKey: key,
      );
      if (_memberHostsClosed) {
        clear.fillRange(0, clear.length, 0);
        return null;
      }
      return clear;
    } catch (_) {
      return null;
    } finally {
      stored.wipeLocalEpochKeys();
    }
  }

  Future<void> _openMissingKeys(
    CloudDocumentFrame frame,
    CloudDocumentFoldResult fold,
    Map<int, Uint8List> keys,
  ) async {
    for (final envelope in frame.envelopes) {
      if (keys.containsKey(envelope.epoch) ||
          envelope.envelopeFor(localNodeId) == null ||
          !fold.epochs[envelope.epoch]!.members.containsKey(localNodeId.hex)) {
        continue;
      }
      final opened = await _envelopes.openEpoch(
        bundle: envelope,
        expectedBundleHash: fold.epochs[envelope.epoch]!.epochEnvelopeHash,
        recipient: localNodeId,
        expectedOwner: frame.root.owner,
        ourCertVersion: ourCertVersion,
      );
      keys[envelope.epoch] = Uint8List.fromList(opened.key);
      opened.key.fillRange(0, opened.key.length, 0);
    }
  }

  Future<bool> _validateAccessiblePayloads(
    CloudDocumentFrame frame,
    CloudDocumentFoldResult fold,
    Map<int, Uint8List> keys,
  ) async {
    final byId = {
      for (final payload in frame.payloads) payload.operationId: payload,
    };
    for (final operation in fold.acceptedOperations) {
      final epoch = fold.epochs[operation.membershipEpoch];
      if (epoch == null || !epoch.members.containsKey(localNodeId.hex)) {
        continue;
      }
      final key = keys[operation.membershipEpoch];
      final payload = byId[operation.operationId];
      if (key == null || payload == null) return false;
      Uint8List? clear;
      try {
        clear = await decryptCloudDocumentPayload(
          operation: operation,
          payload: payload,
          epochKey: key,
        );
      } catch (_) {
        return false;
      } finally {
        clear?.fillRange(0, clear.length, 0);
      }
    }
    return true;
  }

  Future<void> sendInvite(NodeId peer, CloudDocumentStoredBundle bundle) async {
    await _send(
      peer,
      CloudDocumentFrameKind.invite,
      bundle,
      requireOwner: true,
    );
  }

  Future<void> sendSnapshot(NodeId peer, CloudDocumentStoredBundle bundle) =>
      _send(peer, CloudDocumentFrameKind.snapshot, bundle);

  Future<void> sendDelta(NodeId peer, CloudDocumentStoredBundle bundle) =>
      _send(peer, CloudDocumentFrameKind.delta, bundle);

  Future<void> _send(
    NodeId peer,
    CloudDocumentFrameKind kind,
    CloudDocumentStoredBundle bundle, {
    bool requireOwner = false,
    String? quiescenceId,
  }) async {
    if (_memberHostsClosed) throw StateError('document service closed');
    final frame = _frameFromStored(kind, bundle, quiescenceId: quiescenceId);
    final fold = _fold(frame);
    if (!_completeAndValid(frame, fold) ||
        (requireOwner && frame.root.owner != localNodeId)) {
      throw StateError('document frame rejected');
    }
    final latest = fold.epochs.keys.reduce((a, b) => a > b ? a : b);
    final members = fold.epochs[latest]!.members;
    if (!members.containsKey(peer.hex) ||
        !members.containsKey(localNodeId.hex)) {
      throw StateError('document sender or recipient is not a current member');
    }
    final encoded = frame.encode();
    if (encoded.length > maxCloudDocumentFrameEncodedChars ||
        frame.payloads.fold<int>(
              0,
              (size, payload) =>
                  size +
                  payload.nonce.length +
                  payload.cipherText.length +
                  payload.mac.length,
            ) >
            maxCloudDocumentFramePayloadBytes) {
      throw StateError('document frame exceeds receiver bounds');
    }
    await _sendWhileOpen(peer, frame.root.documentId.hex, encoded);
  }

  CloudDocumentFrame _frameFromStored(
    CloudDocumentFrameKind kind,
    CloudDocumentStoredBundle bundle, {
    String? quiescenceId,
  }) => CloudDocumentFrame(
    kind: kind,
    root: bundle.root,
    controls: bundle.controls,
    operations: bundle.operations,
    envelopes: bundle.envelopes,
    payloads: bundle.payloads,
    quiescenceId: quiescenceId,
  );

  CloudDocumentFrame? _merge(
    CloudDocumentFrame existing,
    CloudDocumentFrame incoming,
  ) {
    if (jsonEncode(existing.root.toJson()) !=
        jsonEncode(incoming.root.toJson())) {
      if (incoming.kind != CloudDocumentFrameKind.snapshot ||
          !isDirectCloudDocumentRootTransition(existing.root, incoming.root)) {
        return null;
      }
      final existingFold = _fold(existing);
      final incomingFold = _fold(incoming);
      if (!_completeAndValid(existing, existingFold) ||
          !_completeAndValid(incoming, incomingFold) ||
          !_transitionCoversKnownHistory(
            existing.root,
            existingFold,
            incoming.root,
          )) {
        return null;
      }
      return CloudDocumentFrame(
        kind: CloudDocumentFrameKind.snapshot,
        root: incoming.root,
        controls: incomingFold.acceptedControls,
        operations: incomingFold.acceptedOperations,
        envelopes: incoming.envelopes,
        payloads: incoming.payloads,
      );
    }
    final controls = <String, CloudDocumentControlEntry>{};
    for (final entry in [...existing.controls, ...incoming.controls]) {
      controls.putIfAbsent(entry.recordHash, () => entry);
    }
    final operations = <String, CloudDocumentOperation>{};
    for (final entry in [...existing.operations, ...incoming.operations]) {
      operations.putIfAbsent(entry.recordHash, () => entry);
    }
    final envelopes = <int, CloudDocumentEpochEnvelopeBundle>{};
    for (final entry in [...existing.envelopes, ...incoming.envelopes]) {
      final prior = envelopes[entry.epoch];
      if (prior != null && prior.bundleHash != entry.bundleHash) return null;
      envelopes[entry.epoch] = entry;
    }
    final payloads = <String, CloudDocumentEncryptedPayload>{};
    for (final entry in [...existing.payloads, ...incoming.payloads]) {
      final prior = payloads[entry.operationId];
      if (prior != null && prior.payloadHash != entry.payloadHash) return null;
      payloads[entry.operationId] = entry;
    }
    return CloudDocumentFrame(
      kind: CloudDocumentFrameKind.snapshot,
      root: existing.root,
      controls: controls.values.toList(),
      operations: operations.values.toList(),
      envelopes: envelopes.values.toList(),
      payloads: payloads.values.toList(),
    );
  }

  bool _transitionCoversKnownHistory(
    CloudDocumentRoot oldRoot,
    CloudDocumentFoldResult oldFold,
    CloudDocumentRoot nextRoot,
  ) {
    final latestEpoch = oldFold.epochs.keys.reduce(
      (left, right) => left > right ? left : right,
    );
    final oldState = oldFold.epochs[latestEpoch]!;
    if (nextRoot.baseEpoch != latestEpoch ||
        nextRoot.epochKeyCommitment != oldState.epochKeyCommitment ||
        nextRoot.epochEnvelopeHash != oldState.epochEnvelopeHash ||
        !_sameMembers(nextRoot.baseMembers, oldState.members)) {
      return false;
    }
    final knownFrontier = _cumulativeAuthorFrontier(
      oldRoot,
      oldFold.acceptedOperations,
    );
    for (final entry in knownFrontier.entries) {
      final covered = nextRoot.baseAuthorFrontier[entry.key];
      if (covered == null || covered.seq < entry.value.seq) return false;
      if (covered.seq == entry.value.seq && covered.hash != entry.value.hash) {
        return false;
      }
    }
    final knownControl = oldFold.acceptedControls.isEmpty
        ? (seq: oldRoot.baseControlSeq, hash: oldRoot.baseControlHash)
        : (
            seq: oldFold.acceptedControls.last.seq,
            hash: oldFold.acceptedControls.last.recordHash,
          );
    if (nextRoot.baseControlSeq < knownControl.seq) return false;
    return nextRoot.baseControlSeq != knownControl.seq ||
        nextRoot.baseControlHash == knownControl.hash;
  }

  bool _sameMembers(
    Map<String, CloudDocumentRole> left,
    Map<String, CloudDocumentRole> right,
  ) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (right[entry.key] != entry.value) return false;
    }
    return true;
  }
}

/// One live member content host: the bound endpoint, the serving logic and
/// the epoch it was keyed for. Closing stops admission and drains accepted
/// answers before releasing the endpoint.
class _MemberFolderHostState {
  _MemberFolderHostState({
    required this.epoch,
    required this.endpoint,
    required this.host,
    required this.subscription,
  });

  final int epoch;
  final CloudCapabilityEndpointPort endpoint;
  final CloudMemberContentHost host;
  final StreamSubscription<Uint8List> subscription;
  Future<void>? _closing;

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final draining = host.close();
    try {
      await subscription.cancel();
    } finally {
      await draining;
      await endpoint.close();
    }
  }
}

class _MemberFolderHostPlan {
  _MemberFolderHostPlan({
    required this.epoch,
    required this.epochKey,
    required this.servable,
    required this.createdAtMs,
    required this.revocation,
  });

  final int epoch;
  final Uint8List epochKey;
  final List<ContentManifest> servable;
  final int createdAtMs;

  /// The document's revocation count when this plan read its epoch. Compared
  /// again before the host is installed: a rotation in between means this plan
  /// describes a key that has just been revoked.
  final int revocation;

  void wipe() {
    epochKey.fillRange(0, epochKey.length, 0);
  }
}

bool _memberBytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
