import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'chat.dart' show isAcceptableWireSeq;
import 'group.dart' show SpaceManifest;
import 'group_message.dart';
import 'space_post.dart' show SpaceControlHead;

typedef LegacyPreferenceHead = ({int seq, String id});

/// A versioned, calendar-independent payload for presentation preferences.
/// The signed device journal is the authority for the row and its author.
/// This codec does not implement membership or signature admission.
final class DevicePreferenceChange {
  DevicePreferenceChange({
    required this.key,
    required this.value,
    required Iterable<String> parents,
    required this.displayDateMs,
    this.afterCheckpoint,
    this.sourceSeq,
    this.sourceGroup,
    this.membershipGrant,
    Map<String, LegacyPreferenceHead>? legacyHeads,
  }) : parents = List.unmodifiable(
         (parents.take(maxParents + 1).toList()..sort()),
       ),
       legacyHeads = legacyHeads == null
           ? null
           : Map.unmodifiable(legacyHeads) {
    if (!isValidValue(key, value) ||
        !isValidDisplayDate(displayDateMs) ||
        (afterCheckpoint != null &&
            (this.parents.isNotEmpty || !_hash.hasMatch(afterCheckpoint!))) ||
        (sourceSeq != null &&
            (afterCheckpoint != null ||
                this.parents.isEmpty ||
                !isAcceptableWireSeq(sourceSeq!))) ||
        (sourceGroup != null &&
            (sourceSeq == null || !_hash.hasMatch(sourceGroup!))) ||
        (membershipGrant != null && !_hash.hasMatch(membershipGrant!)) ||
        this.parents.length > maxParents ||
        this.parents.toSet().length != this.parents.length ||
        this.parents.any((id) => !_hash.hasMatch(id))) {
      throw const FormatException('invalid preference revision');
    }
    if (legacyHeads != null &&
        (afterCheckpoint != null ||
            sourceSeq != null ||
            legacyHeads.entries.any(
              (entry) =>
                  !_hash.hasMatch(entry.key) ||
                  !_hash.hasMatch(entry.value.id) ||
                  !isAcceptableWireSeq(entry.value.seq),
            ) ||
            toBody().length > _maxBaselineBodyBytes)) {
      throw const FormatException('invalid legacy preference baseline');
    }
  }

  static const presentationKeys = {'show_reactions', 'locale'};
  static const int maxParents = 32;
  static const int maxBodyBytes = 4096;
  static const _maxBaselineBodyBytes = 32768;
  static const _queuedPrefix = '{"v":2,"k":"preferenceQueued",';
  static const _baselineKind = 'preferenceBaseline';
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  static final _locale = RegExp(r'^[a-z]{2,3}$');

  // Deliberately not a general settings codec. Identity, authentication,
  // contact decisions, signature policies and permissions use their own
  // admission rules and are not eligible for this presentation register.
  static bool isValidValue(String key, String value) => switch (key) {
    'show_reactions' => value == '0' || value == '1',
    'locale' => value.isEmpty || _locale.hasMatch(value),
    _ => false,
  };
  static bool isValidDisplayDate(int value) =>
      value >= -8640000000000000 && value <= 8640000000000000;

  final String key;
  final String value;
  final List<String> parents;
  final int displayDateMs;
  final String? afterCheckpoint;
  final int? sourceSeq;
  // Absent for the original one-hop format, where the manifest supplies it.
  final String? sourceGroup;
  /// Hash of the signed add-member row under which the author wrote.
  final String? membershipGrant;
  final Map<String, LegacyPreferenceHead>? legacyHeads;

  String toBody() {
    final heads = legacyHeads;
    return jsonEncode({
      'v': 2,
      'k': heads != null
          ? _baselineKind
          : afterCheckpoint == null
          ? 'preferenceRevision'
          : 'preferenceQueued',
      'id': key,
      'ts': displayDateMs,
      'p': {
        'value': value,
        'parents': parents,
        if (afterCheckpoint != null) 'after': afterCheckpoint,
        if (sourceSeq != null) 'sourceSeq': sourceSeq,
        if (sourceGroup != null) 'sourceGroup': sourceGroup,
        if (membershipGrant != null) 'membership': membershipGrant,
        if (heads != null)
          'legacy': {
            for (final author in heads.keys.toList()..sort())
              author: [heads[author]!.seq, heads[author]!.id],
          },
      },
    });
  }

  static DevicePreferenceChange? fromBody(String body) {
    final max = body.startsWith('{"v":2,"k":"$_baselineKind",')
        ? _maxBaselineBodyBytes
        : maxBodyBytes;
    if (body.length > max || utf8.encode(body).length > max) {
      return null;
    }
    try {
      final data = jsonDecode(body);
      if (data is! Map ||
          data.length != 5 ||
          data['v'] is! int ||
          data['v'] != 2 ||
          (data['k'] != 'preferenceRevision' &&
              data['k'] != 'preferenceQueued' &&
              data['k'] != _baselineKind) ||
          data['id'] is! String ||
          data['ts'] is! int ||
          data['p'] is! Map) {
        return null;
      }
      final payload = data['p'] as Map;
      final parents = payload['parents'];
      final value = payload['value'];
      final queued = data['k'] == 'preferenceQueued';
      final checkpoint = payload['after'];
      final carried = payload.containsKey('sourceSeq');
      final hasSourceGroup = payload.containsKey('sourceGroup');
      final hasGrant = payload.containsKey('membership');
      final baseline = data['k'] == _baselineKind;
      final sourceSeq = payload['sourceSeq'];
      final sourceGroup = payload['sourceGroup'];
      final grant = payload['membership'];
      final fields = queued || carried || baseline ? 3 : 2;
      if (payload.length !=
              fields + (hasSourceGroup ? 1 : 0) + (hasGrant ? 1 : 0) ||
          (queued && checkpoint is! String) ||
          (carried && sourceSeq is! int) ||
          (hasSourceGroup && (!carried || sourceGroup is! String)) ||
          (hasGrant && grant is! String) ||
          value is! String ||
          parents is! List ||
          parents.length > maxParents ||
          parents.any((id) => id is! String)) {
        return null;
      }
      Map<String, LegacyPreferenceHead>? heads;
      if (baseline) {
        final legacy = payload['legacy'];
        if (legacy is! Map) return null;
        heads = {};
        for (final entry in legacy.entries) {
          final head = entry.value;
          if (entry.key is! String ||
              head is! List ||
              head.length != 2 ||
              head[0] is! int ||
              head[1] is! String) {
            return null;
          }
          heads[entry.key as String] = (
            seq: head[0] as int,
            id: head[1] as String,
          );
        }
      }
      final change = DevicePreferenceChange(
        key: data['id'] as String,
        value: value,
        parents: parents.cast<String>(),
        displayDateMs: data['ts'] as int,
        afterCheckpoint: queued ? checkpoint as String : null,
        sourceSeq: carried ? sourceSeq as int : null,
        sourceGroup: sourceGroup as String?,
        membershipGrant: grant as String?,
        legacyHeads: heads,
      );
      return (!queued && !carried && !baseline && !hasGrant) ||
              change.toBody() == body
          ? change
          : null;
    } catch (_) {
      return null;
    }
  }

  static bool isBaselineBody(String body) =>
      body.startsWith('{"v":2,"k":"$_baselineKind",');

  static DevicePreferenceChange? queuedFromAdmittedRow(GroupMessage row) =>
      row.body.startsWith(_queuedPrefix) && isPlainDevicePreferenceRow(row)
      ? fromBody(row.body)
      : null;
}

bool isPlainDevicePreferenceRow(GroupMessage row) =>
    row.seq >= 0 &&
    row.attachment == null &&
    row.replyTo == null &&
    row.editOf == null &&
    row.deleteOf == null &&
    row.customEmoji.isEmpty &&
    row.channelId == null &&
    row.spacePostId == null;

/// Only construct from a row already admitted by the device group's signed
/// membership, author-chain and signature validator. The record identifier
/// is computed from that exact signed row, not a sender-declared version.
final class AdmittedDevicePreferenceRevision {
  AdmittedDevicePreferenceRevision._(
    this.id,
    this.groupId,
    this.author,
    this.seq,
    this.change,
  );
  final String id;
  final String groupId;
  final String author;
  final int seq;
  final DevicePreferenceChange change;

  static AdmittedDevicePreferenceRevision? fromAdmittedRow(
    GroupMessage row, {
    String Function(GroupMessage)? writerFor,
  }) {
    final change = DevicePreferenceChange.fromBody(row.body);
    if (change == null ||
        change.afterCheckpoint != null ||
        !isPlainDevicePreferenceRow(row)) {
      return null;
    }
    return AdmittedDevicePreferenceRevision._(
      groupMessageHash(row),
      row.groupId.hex,
      writerFor?.call(row) ?? row.author.hex,
      row.seq,
      change,
    );
  }
}

/// Result of folding one presentation preference. No calendar is consulted.
/// A missing predecessor is not proof, and a concurrent edit never claims to
/// have happened later in real time. A stable author/row tie-break only chooses
/// which concurrent value to display, while retaining the full frontier.
final class DevicePreferenceCausalState {
  DevicePreferenceCausalState._({
    required this.winner,
    required Iterable<AdmittedDevicePreferenceRevision> frontier,
    required Iterable<AdmittedDevicePreferenceRevision> admittedOrder,
    required this.pendingCount,
    required this.overLimit,
  }) : frontier = List.unmodifiable(frontier),
       _admittedOrder = List.unmodifiable(admittedOrder);

  final AdmittedDevicePreferenceRevision? winner;
  final List<AdmittedDevicePreferenceRevision> frontier;
  final List<AdmittedDevicePreferenceRevision> _admittedOrder;
  final int pendingCount;
  final bool overLimit;

  bool get isComplete => !overLimit && pendingCount == 0;
  int get admittedCount => _admittedOrder.length;
  bool get hasLegacyBaseline =>
      _admittedOrder.any((row) => row.change.legacyHeads != null);

  Map<String, LegacyPreferenceHead>? get legacyBaseline {
    final inherited = <String>{};
    Map<String, LegacyPreferenceHead>? baseline;
    for (final row in _admittedOrder.reversed) {
      if (inherited.contains(row.id)) {
        inherited.addAll(row.change.parents);
      } else if (row.change.legacyHeads case final heads?) {
        if (baseline != null) return null;
        baseline = heads;
        inherited.addAll(row.change.parents);
      }
    }
    return baseline;
  }

  AdmittedDevicePreferenceRevision? latestByAuthor(
    String author, {
    bool includeLegacyBaselines = true,
  }) {
    AdmittedDevicePreferenceRevision? latest;
    for (final row in _admittedOrder) {
      if (row.author == author &&
          (includeLegacyBaselines || row.change.legacyHeads == null) &&
          (latest == null || row.seq > latest.seq)) {
        latest = row;
      }
    }
    return latest;
  }

  bool containsAllRevisions(Iterable<String> ids) {
    final missing = ids.toSet();
    for (final row in _admittedOrder) {
      missing.remove(row.id);
      if (missing.isEmpty) return true;
    }
    return missing.isEmpty;
  }

  /// Registry minting signs every copied revision under one writer. A
  /// frontier row signed by that writer bounds their copied sequence.
  bool isCopiedRevision(
    AdmittedDevicePreferenceRevision revision,
    List<String> copiedFrontier,
  ) => _admittedOrder.any(
    (row) =>
        row.author == revision.author &&
        row.seq >= revision.seq &&
        copiedFrontier.contains(row.id),
  );

  /// A sovereign group recreation re-signs every carried row under its new
  /// group and writer. Migrate ancestors first, then concurrent tips in
  /// their original tie order: the new writer's sequence preserves the
  /// currently selected value without inventing the order of old calendars.
  /// An unresolved graph cannot be silently converted into new roots.
  List<AdmittedDevicePreferenceRevision>? get migrationOrder {
    if (!isComplete) return null;
    final tips = {for (final row in frontier) row.id};
    final orderedTips = frontier.toList()..sort(_compareConcurrentPreferences);
    return [
      for (final row in _admittedOrder)
        if (!tips.contains(row.id)) row,
      ...orderedTips,
    ];
  }

  /// A writer observes *all* current tips, not just the displayed winner.
  /// An incomplete history cannot be silently replaced or checkpointed.
  List<String>? get nextParents =>
      isComplete && frontier.length <= DevicePreferenceChange.maxParents
      ? [for (final row in frontier) row.id]
      : null;
}

/// Read-only proposal for an owner-authorized checkpoint of a complete
/// admitted presentation graph. This is not a replacement root: it grants
/// no authority to discard rows or to admit a revision with missing parents.
/// A proposal must be revalidated against the current group before use.
final class DevicePreferenceCheckpointProposal {
  DevicePreferenceCheckpointProposal._({
    required this.groupId,
    required this.controlContext,
    required this.key,
    required this.winnerId,
    required this.value,
    required this.displayDateMs,
    required this.frontier,
    required Uint8List signature,
    this.controlHead,
  }) : _signature = Uint8List.fromList(signature);

  final String groupId;
  final String controlContext;
  final String key;
  final String winnerId;
  final String value;
  final int displayDateMs;
  final List<String> frontier;
  final SpaceControlHead? controlHead;
  final Uint8List _signature;
  Uint8List get signature => Uint8List.fromList(_signature);

  static DevicePreferenceCheckpointProposal? fromState(
    DevicePreferenceCausalState state, {
    required String groupId,
    required String controlContext,
    SpaceControlHead? controlHead,
  }) {
    final winner = state.winner;
    final parents = state.nextParents;
    if (winner == null ||
        parents == null ||
        winner.groupId != groupId ||
        !DevicePreferenceChange._hash.hasMatch(controlContext)) {
      return null;
    }
    return DevicePreferenceCheckpointProposal._(
      groupId: groupId,
      controlContext: controlContext,
      key: winner.change.key,
      winnerId: winner.id,
      value: winner.change.value,
      displayDateMs: winner.change.displayDateMs,
      frontier: List.unmodifiable(parents),
      signature: Uint8List(0),
      controlHead: controlHead,
    );
  }

  Uint8List canonicalBytes() => Uint8List.fromList(
    utf8.encode(
      jsonEncode([
        'xveil-device-presentation-checkpoint-proposal/1',
        groupId,
        controlContext,
        key,
        winnerId,
        value,
        displayDateMs,
        frontier,
        if (controlHead != null) controlHead!.toJson(),
      ]),
    ),
  );

  /// Equivalent owner proofs of the same exact state have one receipt ID,
  /// including when the signature algorithm produces different signatures.
  String get receiptId => crypto.sha256.convert(canonicalBytes()).toString();

  static const int maxSignatureBytes = 16384;
  static const int maxBodyBytes = 32768;

  /// Draft durable representation. The ordinary device journal admits the
  /// enclosing row; this body still needs the separate owner proof and an
  /// exact current frontier check before anyone can use it as evidence.
  String toBody() {
    if (_signature.isEmpty || _signature.length > maxSignatureBytes) {
      throw const FormatException('invalid checkpoint signature length');
    }
    return jsonEncode({
      'v': 2,
      'k': 'preferenceCheckpoint',
      'id': key,
      'ts': displayDateMs,
      'p': {
        'group': groupId,
        'context': controlContext,
        'winner': winnerId,
        'value': value,
        'frontier': frontier,
        'signature': base64Encode(_signature),
        if (controlHead != null) 'controlHead': controlHead!.toJson(),
      },
    });
  }

  static DevicePreferenceCheckpointProposal? fromBody(String body) {
    if (body.length > maxBodyBytes || utf8.encode(body).length > maxBodyBytes) {
      return null;
    }
    try {
      final data = jsonDecode(body);
      if (data is! Map ||
          data.length != 5 ||
          data['v'] is! int ||
          data['v'] != 2 ||
          data['k'] != 'preferenceCheckpoint' ||
          data['id'] is! String ||
          data['ts'] is! int ||
          data['p'] is! Map) {
        return null;
      }
      final key = data['id'] as String;
      final displayDateMs = data['ts'] as int;
      final payload = data['p'] as Map;
      final groupId = payload['group'];
      final controlContext = payload['context'];
      final winnerId = payload['winner'];
      final value = payload['value'];
      final frontier = payload['frontier'];
      final signature = payload['signature'];
      final hasControlHead = payload.containsKey('controlHead');
      final controlHead = SpaceControlHead.fromJson(payload['controlHead']);
      if (payload.length != (hasControlHead ? 7 : 6) ||
          (hasControlHead && controlHead == null) ||
          groupId is! String ||
          !DevicePreferenceChange._hash.hasMatch(groupId) ||
          controlContext is! String ||
          !DevicePreferenceChange._hash.hasMatch(controlContext) ||
          winnerId is! String ||
          !DevicePreferenceChange._hash.hasMatch(winnerId) ||
          value is! String ||
          !DevicePreferenceChange.isValidValue(key, value) ||
          !DevicePreferenceChange.isValidDisplayDate(displayDateMs) ||
          frontier is! List ||
          frontier.isEmpty ||
          frontier.length > DevicePreferenceChange.maxParents ||
          frontier.any(
            (id) => id is! String || !DevicePreferenceChange._hash.hasMatch(id),
          ) ||
          frontier.toSet().length != frontier.length ||
          !frontier.contains(winnerId) ||
          signature is! String) {
        return null;
      }
      final signatureBytes = base64Decode(signature);
      if (signatureBytes.isEmpty || signatureBytes.length > maxSignatureBytes) {
        return null;
      }
      final proposal = DevicePreferenceCheckpointProposal._(
        groupId: groupId,
        controlContext: controlContext,
        key: key,
        winnerId: winnerId,
        value: value,
        displayDateMs: displayDateMs,
        frontier: List.unmodifiable(frontier.cast<String>().toList()..sort()),
        signature: signatureBytes,
        controlHead: controlHead,
      );
      // The same evidence has one stored spelling, including field ordering,
      // frontier ordering and base64. No aliasing via duplicate JSON keys.
      return proposal.toBody() == body ? proposal : null;
    } catch (_) {
      return null;
    }
  }

  static DevicePreferenceCheckpointProposal? fromAdmittedRow(GroupMessage row) {
    final proposal = fromBody(row.body);
    if (proposal == null ||
        row.groupId.hex != proposal.groupId ||
        !isPlainDevicePreferenceRow(row)) {
      return null;
    }
    return proposal;
  }

  DevicePreferenceCheckpointProposal withSignature(Uint8List signature) =>
      DevicePreferenceCheckpointProposal._(
        groupId: groupId,
        controlContext: controlContext,
        key: key,
        winnerId: winnerId,
        value: value,
        displayDateMs: displayDateMs,
        frontier: frontier,
        signature: signature,
        controlHead: controlHead,
      );
}

/// Owner-signed equivalence between a source checkpoint and the new
/// registry's copied frontier. It is scoped to one preference and migration.
final class DevicePreferenceHandoff {
  DevicePreferenceHandoff({
    required this.sourceGroup,
    required this.targetGroup,
    required this.key,
    required this.checkpoint,
    required Iterable<String> targetFrontier,
    this.targetControlHead,
    Uint8List? signature,
  }) : targetFrontier = List.unmodifiable(
         targetFrontier.take(DevicePreferenceChange.maxParents + 1).toList()
           ..sort(),
       ),
       _signature = Uint8List.fromList(signature ?? const []) {
    final hash = DevicePreferenceChange._hash;
    if (!hash.hasMatch(sourceGroup) ||
        !hash.hasMatch(targetGroup) ||
        sourceGroup == targetGroup ||
        !hash.hasMatch(checkpoint) ||
        !DevicePreferenceChange.presentationKeys.contains(key) ||
        this.targetFrontier.isEmpty ||
        this.targetFrontier.length > DevicePreferenceChange.maxParents ||
        this.targetFrontier.toSet().length != this.targetFrontier.length ||
        !this.targetFrontier.every(hash.hasMatch) ||
        _signature.length >
            DevicePreferenceCheckpointProposal.maxSignatureBytes) {
      throw const FormatException('invalid device preference handoff');
    }
  }

  final String sourceGroup;
  final String targetGroup;
  final String key;
  final String checkpoint;
  final List<String> targetFrontier;
  final SpaceControlHead? targetControlHead;
  final Uint8List _signature;
  Uint8List get signature => Uint8List.fromList(_signature);

  List<Object> get _fields => [
    sourceGroup,
    targetGroup,
    key,
    checkpoint,
    targetFrontier,
    if (targetControlHead != null) targetControlHead!.toJson(),
  ];

  Uint8List canonicalBytes() => Uint8List.fromList(
    utf8.encode(jsonEncode(['xveil-device-preference-handoff/1', ..._fields])),
  );

  String toBody() => jsonEncode({
    'v': 2,
    'k': 'preferenceHandoff',
    'p': [..._fields, base64Encode(_signature)],
  });

  DevicePreferenceHandoff withSignature(Uint8List signature) =>
      DevicePreferenceHandoff(
        sourceGroup: sourceGroup,
        targetGroup: targetGroup,
        key: key,
        checkpoint: checkpoint,
        targetFrontier: targetFrontier,
        targetControlHead: targetControlHead,
        signature: signature,
      );

  static DevicePreferenceHandoff? fromAdmittedRow(GroupMessage row) {
    final body = row.body;
    const max = DevicePreferenceCheckpointProposal.maxBodyBytes;
    if (!body.startsWith('{"v":2,"k":"preferenceHandoff",') ||
        body.length > max ||
        utf8.encode(body).length > max ||
        !isPlainDevicePreferenceRow(row)) {
      return null;
    }
    try {
      final fields = (jsonDecode(body) as Map)['p'] as List;
      if ((fields.length != 6 && fields.length != 7) ||
          fields[1] != row.groupId.hex) {
        return null;
      }
      final head = fields.length == 7
          ? SpaceControlHead.fromJson(fields[5])
          : null;
      if (fields.length == 7 && head == null) return null;
      final handoff = DevicePreferenceHandoff(
        sourceGroup: fields[0] as String,
        targetGroup: fields[1] as String,
        key: fields[2] as String,
        checkpoint: fields[3] as String,
        targetFrontier: (fields[4] as List).cast<String>(),
        targetControlHead: head,
        signature: base64Decode(fields.last as String),
      );
      return handoff._signature.isNotEmpty && handoff.toBody() == body
          ? handoff
          : null;
    } catch (_) {
      return null;
    }
  }
}

/// One device acknowledges that it has independently validated the exact
/// current owner checkpoint and graph. The enclosing admitted journal row,
/// NOT a field in this body, identifies the acknowledging device.
final class DevicePreferenceCheckpointAck {
  DevicePreferenceCheckpointAck._({
    required this.groupId,
    required this.controlContext,
    required this.key,
    required this.checkpointId,
    required this.sealsWrites,
    required this.sealsCausalDeviceGroup,
    this.reconciledPredecessor,
  });

  final String groupId;
  final String controlContext;
  final String key;
  final String checkpointId;
  final bool sealsWrites;
  final bool sealsCausalDeviceGroup;
  final String? reconciledPredecessor;

  factory DevicePreferenceCheckpointAck.forProposal(
    DevicePreferenceCheckpointProposal proposal, {
    bool sealsWrites = false,
    bool sealsCausalDeviceGroup = false,
    String? reconciledPredecessor,
  }) => DevicePreferenceCheckpointAck._(
    groupId: proposal.groupId,
    controlContext: proposal.controlContext,
    key: proposal.key,
    checkpointId: proposal.receiptId,
    sealsWrites: sealsWrites || sealsCausalDeviceGroup,
    sealsCausalDeviceGroup: sealsCausalDeviceGroup,
    reconciledPredecessor: reconciledPredecessor,
  );

  bool matches(DevicePreferenceCheckpointProposal proposal) =>
      groupId == proposal.groupId &&
      controlContext == proposal.controlContext &&
      key == proposal.key &&
      checkpointId == proposal.receiptId;

  String toBody() => jsonEncode({
    'v': 2,
    'k': sealsWrites ? 'preferenceCheckpointSeal' : 'preferenceCheckpointAck',
    'id': key,
    'p': {
      'group': groupId,
      'context': controlContext,
      'checkpoint': checkpointId,
      if (sealsCausalDeviceGroup) 'next': SpaceManifest.causalDeviceVersion,
      if (reconciledPredecessor != null) 'prev': reconciledPredecessor,
    },
  });

  static DevicePreferenceCheckpointAck? fromBody(String body) {
    if (body.length > 512 || utf8.encode(body).length > 512) return null;
    try {
      final data = jsonDecode(body);
      if (data is! Map ||
          data.length != 4 ||
          data['v'] is! int ||
          data['v'] != 2 ||
          (data['k'] != 'preferenceCheckpointAck' &&
              data['k'] != 'preferenceCheckpointSeal') ||
          data['id'] is! String ||
          !DevicePreferenceChange.presentationKeys.contains(data['id']) ||
          data['p'] is! Map) {
        return null;
      }
      final payload = data['p'] as Map;
      final group = payload['group'];
      final context = payload['context'];
      final checkpoint = payload['checkpoint'];
      final causal = payload.containsKey('next');
      final hasPredecessor = payload.containsKey('prev');
      final predecessor = payload['prev'];
      if (payload.length != 3 + (causal ? 1 : 0) + (hasPredecessor ? 1 : 0) ||
          (hasPredecessor &&
              (!causal ||
                  predecessor is! String ||
                  predecessor == group ||
                  !DevicePreferenceChange._hash.hasMatch(predecessor))) ||
          (causal &&
              (data['k'] != 'preferenceCheckpointSeal' ||
                  payload['next'] is! int ||
                  payload['next'] != SpaceManifest.causalDeviceVersion)) ||
          group is! String ||
          !DevicePreferenceChange._hash.hasMatch(group) ||
          context is! String ||
          !DevicePreferenceChange._hash.hasMatch(context) ||
          checkpoint is! String ||
          !DevicePreferenceChange._hash.hasMatch(checkpoint)) {
        return null;
      }
      final ack = DevicePreferenceCheckpointAck._(
        groupId: group,
        controlContext: context,
        checkpointId: checkpoint,
        key: data['id'] as String,
        sealsWrites: data['k'] == 'preferenceCheckpointSeal',
        sealsCausalDeviceGroup: causal,
        reconciledPredecessor: predecessor as String?,
      );
      return ack.toBody() == body ? ack : null;
    } catch (_) {
      return null;
    }
  }

  static DevicePreferenceCheckpointAck? fromAdmittedRow(GroupMessage row) {
    final ack = fromBody(row.body);
    if (ack == null ||
        row.groupId.hex != ack.groupId ||
        !isPlainDevicePreferenceRow(row)) {
      return null;
    }
    return ack;
  }
}

/// Durable receipt and writer-seal evidence. Sealing queues later edits
/// outside the frozen frontier. An offline member remains required.
final class DevicePreferenceCheckpointReceipts {
  DevicePreferenceCheckpointReceipts._(
    this.proposal,
    Set<String> required,
    Set<String> acknowledged,
    Set<String> sealed,
    Map<String, int> causal,
    Map<String, ({int seq, DevicePreferenceChange change})> queued,
  ) : requiredMembers = Set.unmodifiable(required),
      acknowledgedMembers = Set.unmodifiable(acknowledged),
      sealedMembers = Set.unmodifiable(sealed),
      causalSealSequences = Map.unmodifiable(causal),
      queuedEdits = Map.unmodifiable(queued);

  factory DevicePreferenceCheckpointReceipts.fromAdmittedRows({
    required DevicePreferenceCheckpointProposal proposal,
    required Iterable<String> requiredMembers,
    required Iterable<GroupMessage> admitted,
    String? reconciledPredecessor,
    String Function(GroupMessage)? writerFor,
  }) {
    final required = requiredMembers.toSet();
    final acknowledged = <String>{};
    final seals = <String, int>{};
    final causal = <String, int>{};
    final expected = DevicePreferenceCheckpointAck.forProposal(
      proposal,
    ).toBody();
    final expectedSeal = DevicePreferenceCheckpointAck.forProposal(
      proposal,
      sealsWrites: true,
    ).toBody();
    final oldCausalSeal = DevicePreferenceCheckpointAck.forProposal(
      proposal,
      sealsCausalDeviceGroup: true,
    ).toBody();
    final causalSeal = reconciledPredecessor == null
        ? oldCausalSeal
        : DevicePreferenceCheckpointAck.forProposal(
            proposal,
            sealsCausalDeviceGroup: true,
            reconciledPredecessor: reconciledPredecessor,
          ).toBody();
    for (final row in admitted) {
      if (row.body != expected &&
          row.body != expectedSeal &&
          row.body != oldCausalSeal &&
          row.body != causalSeal) {
        continue;
      }
      final author = writerFor?.call(row) ?? row.author.hex;
      if (required.contains(author) &&
          row.groupId.hex == proposal.groupId &&
          isPlainDevicePreferenceRow(row)) {
        acknowledged.add(author);
        final firstSeal = seals[author];
        if (row.body != expected &&
            (firstSeal == null || row.seq < firstSeal)) {
          seals[author] = row.seq;
        }
        final compatibleSeal = causal[author];
        if (row.body == causalSeal &&
            (compatibleSeal == null || row.seq < compatibleSeal)) {
          causal[author] = row.seq;
        }
      }
    }
    final queued = <String, ({int seq, DevicePreferenceChange change})>{};
    if (seals.isNotEmpty) {
      final checkpoint = proposal.receiptId;
      for (final row in admitted) {
        if (!row.body.startsWith(DevicePreferenceChange._queuedPrefix)) {
          continue;
        }
        final author = writerFor?.call(row) ?? row.author.hex;
        final seal = seals[author];
        if (seal == null ||
            row.seq <= seal ||
            row.seq <= (queued[author]?.seq ?? -1) ||
            row.groupId.hex != proposal.groupId) {
          continue;
        }
        final change = DevicePreferenceChange.queuedFromAdmittedRow(row);
        if (change != null &&
            change.key == proposal.key &&
            change.afterCheckpoint == checkpoint) {
          queued[author] = (seq: row.seq, change: change);
        }
      }
    }
    return DevicePreferenceCheckpointReceipts._(
      proposal,
      required,
      acknowledged,
      seals.keys.toSet(),
      causal,
      queued,
    );
  }

  final DevicePreferenceCheckpointProposal proposal;
  final Set<String> requiredMembers;
  final Set<String> acknowledgedMembers;
  final Set<String> sealedMembers;
  final Map<String, int> causalSealSequences;
  final Map<String, ({int seq, DevicePreferenceChange change})> queuedEdits;

  Set<String> get missingMembers =>
      requiredMembers.difference(acknowledgedMembers);
  bool get isComplete => requiredMembers.isNotEmpty && missingMembers.isEmpty;
  bool get allWritersSealed =>
      requiredMembers.isNotEmpty &&
      sealedMembers.length == requiredMembers.length;
  bool get allWritersSupportCausalDeviceGroup =>
      requiredMembers.isNotEmpty &&
      causalSealSequences.length == requiredMembers.length;
}

/// Bounded causal graph, evaluated only over validated local journal rows.
/// Retention/checkpointing is owned by the journal: this fold deliberately
/// refuses an over-budget input instead of dropping arbitrary ancestors.
final class DevicePreferenceCausalFold {
  static const int maxRecordsPerSetting = 4096;

  static DevicePreferenceCausalState fold(
    String key,
    Iterable<AdmittedDevicePreferenceRevision> revisions, {
    required String groupId,
  }) {
    final rows = <String, AdmittedDevicePreferenceRevision>{};
    for (final row in revisions) {
      if (row.groupId != groupId ||
          row.change.key != key ||
          rows.containsKey(row.id)) {
        continue;
      }
      if (rows.length == maxRecordsPerSetting) {
        return DevicePreferenceCausalState._(
          winner: null,
          frontier: const [],
          admittedOrder: const [],
          pendingCount: 0,
          overLimit: true,
        );
      }
      rows[row.id] = row;
    }
    final waiting = <String, int>{};
    final children = <String, List<String>>{};
    final ready = Queue<String>();
    for (final row in rows.values) {
      waiting[row.id] = row.change.parents.length;
      if (row.change.parents.isEmpty) ready.add(row.id);
      for (final parent in row.change.parents) {
        // An unknown parent never reduces the dependency count. A later
        // validated journal reload can make the exact row available.
        if (rows.containsKey(parent)) {
          children.putIfAbsent(parent, () => []).add(row.id);
        }
      }
    }
    final frontier = <String>{};
    final accepted = <AdmittedDevicePreferenceRevision>[];
    while (ready.isNotEmpty) {
      final id = ready.removeFirst();
      final row = rows[id]!;
      accepted.add(row);
      frontier.removeAll(row.change.parents);
      frontier.add(id);
      for (final child in children[id] ?? const <String>[]) {
        final left = waiting[child]! - 1;
        waiting[child] = left;
        if (left == 0) ready.add(child);
      }
    }
    final tips = frontier.toList()..sort();
    final candidates = tips.map((id) => rows[id]!).toList()
      ..sort(_compareConcurrentPreferences);
    return DevicePreferenceCausalState._(
      winner: candidates.isEmpty ? null : candidates.last,
      frontier: tips.map((id) => rows[id]!),
      admittedOrder: accepted,
      pendingCount: rows.length - accepted.length,
      overLimit: false,
    );
  }
}

int _compareConcurrentPreferences(
  AdmittedDevicePreferenceRevision a,
  AdmittedDevicePreferenceRevision b,
) {
  final writer = a.author.compareTo(b.author);
  if (writer != 0) return writer;
  final seq = a.seq.compareTo(b.seq);
  return seq == 0 ? a.id.compareTo(b.id) : seq;
}
