// Group domain core (groups epic, phase 0, brick 1): the pure data model for
// a group — the manifest + the signed CONTROL-LOG that mutates membership,
// roles and policy. No wire, no DHT, no crypto side effects here; signatures
// are canonical bytes the app signs/verifies with the veil identity elsewhere.
//
// This mirrors the agreed design (ROADMAP "группы и каналы"): a group is a
// manifest (genesis key, id, policy) plus an append-only control-log of
// author-signed ops. Policy is evaluated LOCALLY and deterministically (see
// group_policy.dart): an op that its author lacks permission for is rejected
// — never applied, never shown.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../core/ids.dart';
import 'group_epoch.dart';
import 'space_access.dart';
import 'space_channel.dart';
import 'space_lifecycle.dart';
import 'space_moderation.dart';
import 'space_post.dart';
import 'space_recommendation.dart';
import 'space_retention.dart';
import 'space_rules.dart';

part 'space_succession.dart';

/// A member's role. Higher [rank] can manage lower ranks (see policy).
enum GroupRole {
  owner(3),
  admin(2),
  member(1);

  const GroupRole(this.rank);
  final int rank;

  static GroupRole? fromName(String? s) {
    for (final r in GroupRole.values) {
      if (r.name == s) return r;
    }
    return null;
  }
}

/// Network visibility of a user-facing [SpaceManifest]. Secret spaces never
/// publish a discovery record; possession of an invite is required to learn
/// even their metadata.
enum SpaceVisibility {
  public,
  private,
  secret;

  static SpaceVisibility? fromName(String? value) {
    for (final visibility in values) {
      if (visibility.name == value) return visibility;
    }
    return null;
  }
}

/// Shared immutable wire root for a group chat, a user-facing Space, or an
/// infrastructure device group. The explicit version/kind is the domain
/// boundary; sharing a container does not make group chats into Spaces.
class SpaceManifest {
  SpaceManifest({
    required this.groupId,
    required this.owner,
    required this.genesisPubKey,
    required this.name,
    required this.createdAtMs,
    this.version = 1,
    this.kind,
    this.signatureAlgorithm,
    this.previousDeviceGroup,
    this.ownerPreferenceDevice,
    this.sovereignBundleHash,
    this.description,
    this.avatarContentId,
    this.coverContentId,
    this.visibility,
    this.discoverable,
    Uint8List? signature,
  }) : signature = signature ?? Uint8List(0);

  factory SpaceManifest.space({
    required NodeId spaceId,
    required NodeId owner,
    required Uint8List genesisPubKey,
    required String name,
    required int createdAtMs,
    String description = '',
    String? avatarContentId,
    String? coverContentId,
    SpaceVisibility visibility = SpaceVisibility.private,
    bool? discoverable,
  }) => SpaceManifest(
    groupId: spaceId,
    owner: owner,
    genesisPubKey: genesisPubKey,
    name: name,
    description: description,
    avatarContentId: avatarContentId,
    coverContentId: coverContentId,
    visibility: visibility,
    discoverable: visibility == SpaceVisibility.secret
        ? false
        : discoverable ?? false,
    createdAtMs: createdAtMs,
    version: spaceVersion,
    kind: spaceKind,
    signatureAlgorithm: 'ed25519',
  );

  final NodeId groupId; // opaque 32-byte group id (random at creation)
  NodeId get spaceId => groupId;
  final NodeId owner; // the genesis owner's node id = BLAKE3(genesisPubKey)
  /// Legacy manifests carry a 32-byte Ed25519 key. Sovereign device
  /// manifests are algorithm-tagged and permit variable key sizes so a
  /// Falcon/hybrid bundle does not require another wire migration.
  final Uint8List genesisPubKey;
  final String name;
  final int createdAtMs;
  final int version;
  final String? kind;
  final String? signatureAlgorithm;

  /// Signed predecessor of a causal device registry.
  final NodeId? previousDeviceGroup;

  /// Physical signing device authorized to write under the owner identity.
  final NodeId? ownerPreferenceDevice;

  /// Optional immutable genesis profile. Later changes are signed control-log
  /// entries rather than manifest rewrites.
  final String? description;
  final String? avatarContentId;
  final String? coverContentId;
  final SpaceVisibility? visibility;
  final bool? discoverable;

  /// SHA-256 of the encrypted sovereign bundle replicated with this device
  /// group. Its signed hash prevents a member device from replacing the blob.
  final Uint8List? sovereignBundleHash;
  final Uint8List signature;

  static const int sovereignDeviceVersion = 2;
  static const String sovereignDeviceKind = 'xveil.devices';
  static const int spaceVersion = 3;
  static const String spaceKind = 'xveil.space';
  static const int causalDeviceVersion = 4;

  bool get isLegacyGroup => version == 1;

  bool get isSpace =>
      version == spaceVersion &&
      kind == spaceKind &&
      signatureAlgorithm == 'ed25519' &&
      name.trim().isNotEmpty &&
      name.length <= 160 &&
      description != null &&
      description!.length <= 4096 &&
      (avatarContentId == null || avatarContentId!.length <= 512) &&
      (coverContentId == null || coverContentId!.length <= 512) &&
      visibility != null &&
      discoverable != null &&
      (visibility != SpaceVisibility.secret || !discoverable!) &&
      signature.isNotEmpty;

  bool get isSovereignDevice =>
      (version == sovereignDeviceVersion || version == causalDeviceVersion) &&
      (version == causalDeviceVersion
          ? previousDeviceGroup != null && previousDeviceGroup != groupId
          : previousDeviceGroup == null && ownerPreferenceDevice == null) &&
      kind == sovereignDeviceKind &&
      signatureAlgorithm != null &&
      signature.isNotEmpty;

  Uint8List canonicalBytes() => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'v': version,
        if (kind != null) 'kind': kind,
        'gid': groupId.hex,
        'owner': owner.hex,
        'gpk': base64Encode(genesisPubKey),
        'name': name,
        'ts': createdAtMs,
        if (signatureAlgorithm != null) 'alg': signatureAlgorithm,
        if (previousDeviceGroup != null)
          'prevDeviceGroup': previousDeviceGroup!.hex,
        if (ownerPreferenceDevice != null)
          'ownerPreferenceDevice': ownerPreferenceDevice!.hex,
        if (version == spaceVersion) ...{
          'desc': description ?? '',
          if (avatarContentId != null) 'avatar': avatarContentId,
          if (coverContentId != null) 'cover': coverContentId,
          'visibility': visibility?.name,
          'discoverable': discoverable,
        },
        if (sovereignBundleHash != null)
          'sbh': base64Encode(sovereignBundleHash!),
      }),
    ),
  );

  SpaceManifest withSignature(Uint8List value) => SpaceManifest(
    groupId: groupId,
    owner: owner,
    genesisPubKey: genesisPubKey,
    name: name,
    createdAtMs: createdAtMs,
    version: version,
    kind: kind,
    signatureAlgorithm: signatureAlgorithm,
    previousDeviceGroup: previousDeviceGroup,
    ownerPreferenceDevice: ownerPreferenceDevice,
    sovereignBundleHash: sovereignBundleHash,
    description: description,
    avatarContentId: avatarContentId,
    coverContentId: coverContentId,
    visibility: visibility,
    discoverable: discoverable,
    signature: value,
  );

  bool sameGenesis(SpaceManifest other) =>
      base64Encode(canonicalBytes()) == base64Encode(other.canonicalBytes()) &&
      base64Encode(signature) == base64Encode(other.signature);

  /// Root fields that an owner-signed legacy -> Space upgrade may not change.
  /// Profile extensions are intentionally excluded; ids, keys, creation time
  /// and the original name continue to bind the existing logs.
  bool sameImmutableRoot(SpaceManifest other) =>
      groupId == other.groupId &&
      owner == other.owner &&
      base64Encode(genesisPubKey) == base64Encode(other.genesisPubKey) &&
      name == other.name &&
      createdAtMs == other.createdAtMs;

  Map<String, dynamic> toJson() => {
    'v': version,
    if (kind != null) 'kind': kind,
    'gid': groupId.hex,
    'owner': owner.hex,
    'gpk': base64Encode(genesisPubKey),
    'name': name,
    'ts': createdAtMs,
    if (signatureAlgorithm != null) 'alg': signatureAlgorithm,
    if (previousDeviceGroup != null)
      'prevDeviceGroup': previousDeviceGroup!.hex,
    if (ownerPreferenceDevice != null)
      'ownerPreferenceDevice': ownerPreferenceDevice!.hex,
    if (version == spaceVersion) ...{
      'desc': description ?? '',
      if (avatarContentId != null) 'avatar': avatarContentId,
      if (coverContentId != null) 'cover': coverContentId,
      'visibility': visibility?.name,
      'discoverable': discoverable,
    },
    if (sovereignBundleHash != null) 'sbh': base64Encode(sovereignBundleHash!),
    if (signature.isNotEmpty) 'msig': base64Encode(signature),
  };

  static SpaceManifest? fromJson(Object? j) {
    if (j is! Map) return null;
    final version = j['v'] is int ? j['v'] as int : 1;
    if (version != 1 &&
        version != sovereignDeviceVersion &&
        version != spaceVersion &&
        version != causalDeviceVersion) {
      return null;
    }
    final gid = j['gid'], owner = j['owner'];
    final gpk = j['gpk'], name = j['name'], ts = j['ts'];
    if (gid is! String ||
        owner is! String ||
        gpk is! String ||
        name is! String ||
        ts is! int) {
      return null;
    }
    try {
      final pk = base64Decode(gpk);
      final previous = j['prevDeviceGroup'];
      final ownerPreference = j['ownerPreferenceDevice'];
      if (j.containsKey('ownerPreferenceDevice') &&
          (version != causalDeviceVersion || ownerPreference is! String)) {
        return null;
      }
      if (version == causalDeviceVersion
          ? previous is! String
          : previous != null) {
        return null;
      }
      final previousDeviceGroup = previous is String
          ? NodeId.fromHex(previous)
          : null;
      final groupId = NodeId.fromHex(gid);
      if (previousDeviceGroup == groupId) return null;
      final signature = j['msig'] is String
          ? Uint8List.fromList(base64Decode(j['msig'] as String))
          : Uint8List(0);
      final bundleHash = j['sbh'] is String
          ? Uint8List.fromList(base64Decode(j['sbh'] as String))
          : null;
      if (pk.isEmpty || pk.length > 16384 || signature.length > 16384) {
        return null;
      }
      if (bundleHash != null && bundleHash.length != 32) return null;
      if (version == 1 &&
          (pk.length != 32 || j['kind'] == sovereignDeviceKind)) {
        return null;
      }
      if ((version == sovereignDeviceVersion ||
              version == causalDeviceVersion) &&
          (j['kind'] != sovereignDeviceKind ||
              j['alg'] is! String ||
              (j['alg'] as String).isEmpty ||
              signature.isEmpty)) {
        return null;
      }
      final visibility = SpaceVisibility.fromName(
        j['visibility'] is String ? j['visibility'] as String : null,
      );
      final description = j['desc'];
      final avatar = j['avatar'];
      final cover = j['cover'];
      final discoverable = j['discoverable'];
      if (version == spaceVersion &&
          (j['kind'] != spaceKind ||
              j['alg'] != 'ed25519' ||
              pk.length != 32 ||
              signature.length != 64 ||
              name.trim().isEmpty ||
              name.length > 160 ||
              visibility == null ||
              discoverable is! bool ||
              (visibility == SpaceVisibility.secret && discoverable) ||
              description is! String ||
              description.length > 4096 ||
              (avatar != null && (avatar is! String || avatar.length > 512)) ||
              (cover != null && (cover is! String || cover.length > 512)))) {
        return null;
      }
      return SpaceManifest(
        groupId: groupId,
        owner: NodeId.fromHex(owner),
        genesisPubKey: Uint8List.fromList(pk),
        name: name,
        createdAtMs: ts,
        version: version,
        kind: j['kind'] is String ? j['kind'] as String : null,
        signatureAlgorithm: j['alg'] is String ? j['alg'] as String : null,
        previousDeviceGroup: previousDeviceGroup,
        ownerPreferenceDevice: ownerPreference is String
            ? NodeId.fromHex(ownerPreference)
            : null,
        sovereignBundleHash: bundleHash,
        description: description is String ? description : null,
        avatarContentId: avatar is String ? avatar : null,
        coverContentId: cover is String ? cover : null,
        visibility: visibility,
        discoverable: discoverable is bool ? discoverable : null,
        signature: signature,
      );
    } catch (_) {
      return null;
    }
  }
}

/// The kinds of control-log op. Kept versioned/extensible from day one.
enum ControlOp {
  addMember,
  removeMember,
  setRole,
  mute,
  unmute,
  ban,
  rotateEpoch,
  setPolicy,
  setName, // rename the group (payload in ControlEntry.text)
  setDescription, // update Space description (payload in ControlEntry.text)
  setProfileMedia, // update Space avatar/cover (canonical JSON in .text)
  publishRules,
  acceptRules,
  moderate,
  revokeModeration,
  setRetention,
  createChannel,
  updateChannel,
  transferOwnership,
  archiveSpace,
  deleteSpace,
  restoreSpace,
  setPostPin,
  setRecommendationCampaign,
  setRecommendationPolicy,
  checkpoint,
  revokeAuthority, // the owner withdraws (or returns) one member's authority
  leave; // the author removes THEMSELVES (any member may leave)

  static ControlOp? fromName(String? s) {
    for (final o in ControlOp.values) {
      if (o.name == s) return o;
    }
    return null;
  }
}

final RegExp _profileMediaContentId = RegExp(r'^[0-9a-f]{64}$');

/// Canonical `setProfileMedia` payload carried in [ControlEntry.text].
/// An absent key clears that slot; a present key must be a 64-hex shared
/// content id served through the membership-authorized content path.
String encodeSpaceProfileMedia({
  String? avatarContentId,
  String? coverContentId,
}) => jsonEncode({'avatar': ?avatarContentId, 'cover': ?coverContentId});

({String? avatarContentId, String? coverContentId})? decodeSpaceProfileMedia(
  String text,
) {
  if (text.length > 256) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  for (final entry in decoded.entries) {
    if ((entry.key != 'avatar' && entry.key != 'cover') ||
        entry.value is! String ||
        !_profileMediaContentId.hasMatch(entry.value as String)) {
      return null;
    }
  }
  return (
    avatarContentId: decoded['avatar'] as String?,
    coverContentId: decoded['cover'] as String?,
  );
}

/// Signed terminal of one member's publication chain at the instant their
/// publishing authority is revoked. `seq == -1` means that the member had no
/// accepted publications; otherwise [hash] binds the exact terminal row.
class SpacePostBoundary {
  const SpacePostBoundary({required this.seq, required this.hash});

  final int seq;
  final String hash;

  bool get isStructurallyValid =>
      (seq == -1 && hash.isEmpty) ||
      (seq >= 0 && RegExp(r'^[0-9a-f]{64}$').hasMatch(hash));

  Map<String, dynamic> toJson() => {'seq': seq, 'hash': hash};

  static SpacePostBoundary? fromJson(Object? value) {
    if (value is! Map || value['seq'] is! int || value['hash'] is! String) {
      return null;
    }
    final boundary = SpacePostBoundary(
      seq: value['seq'] as int,
      hash: value['hash'] as String,
    );
    return boundary.isStructurallyValid ? boundary : null;
  }
}

/// The owner's signed statement that one member's control authority does not
/// (or does again) cover a stretch of that member's own chain.
///
/// [fromSeq] is the last entry of the target's chain that keeps its authority;
/// everything after it is withdrawn, with `-1` meaning "everything they ever
/// wrote". The boundary is a chain POSITION rather than a moment, and that is
/// the whole reason this works. Where the owner drew it is a question about
/// the past, answered once, on the owner's device, with the arrival moments
/// only that device has (see `GroupBundle.effectiveControlTimeMs`); what
/// travels is the answer. Every other device then applies a rule that reads
/// nothing but signed bytes, so a moderator's history folds identically on a
/// device that watched it happen and on one that joined this morning.
///
/// It also closes the obvious escape. A control row's `createdAtMs` is chosen
/// by its author, so a moderator who sees the demotion coming would otherwise
/// date the next ban a week back and slip under any boundary expressed as a
/// date. A chain position cannot be slipped under: seq is per-author monotone
/// and hash-chained, so anything written after the owner looked has a higher
/// seq no matter what year it claims.
///
/// [effectiveFromMs] is the date the owner actually picked. It is carried for
/// the audit trail and for what the members are shown, and is deliberately not
/// what the fold enforces.
class SpaceAuthorityBoundary {
  const SpaceAuthorityBoundary({
    required this.effectiveFromMs,
    required this.fromSeq,
    this.restore = false,
  });

  final int effectiveFromMs;
  final int fromSeq;

  /// False withdraws authority after [fromSeq]; true returns it, overriding
  /// every earlier boundary that sits lower in the target's chain. Restoring
  /// is forward-only by construction — a row below this position was already
  /// written under authority the owner declared void, and returning someone's
  /// role is not a statement that what they did without one was fine.
  final bool restore;

  bool get isStructurallyValid => effectiveFromMs >= 0 && fromSeq >= -1;

  Map<String, dynamic> toJson() => {
    'from': effectiveFromMs,
    'seq': fromSeq,
    if (restore) 'restore': true,
  };

  static SpaceAuthorityBoundary? fromJson(Object? value) {
    if (value is! Map || value['from'] is! int || value['seq'] is! int) {
      return null;
    }
    final restore = value['restore'];
    if (restore != null && restore is! bool) return null;
    final boundary = SpaceAuthorityBoundary(
      effectiveFromMs: value['from'] as int,
      fromSeq: value['seq'] as int,
      restore: restore == true,
    );
    return boundary.isStructurallyValid ? boundary : null;
  }
}

/// One entry in a group's control-log: an [op] by [author] at their own
/// monotonic [seq], chained by [prevHash] (hash of the author's previous
/// entry, or empty for their first), bound to the [policyVersion] it was
/// authored against, and signed ([signature] over [canonicalBytes]).
class ControlEntry {
  ControlEntry({
    this.version = 1,
    this.groupId,
    required this.author,
    required this.seq,
    required this.prevHash,
    required this.op,
    required this.target,
    required this.role,
    required this.policyVersion,
    required this.createdAtMs,
    required this.signature,
    this.seen,
    this.text,
    this.epochDescriptor,
    this.channel,
    this.channelControl,
    this.postBoundary,
    this.controlCheckpoint,
    this.rules,
    this.rulesAcceptance,
    this.moderationAction,
    this.moderationRevocation,
    this.channelModeration,
    this.channelRetention,
    this.retentionPolicy,
    this.lifecycleTransition,
    this.postPin,
    this.recommendationCampaign,
    this.recommendationPolicy,
    this.accessPolicy,
    this.authorityBoundary,
    List<String>? retiredPreferenceHashes,
    Uint8List? authorPubKey,
  }) : authorPubKey = authorPubKey ?? Uint8List(0),
       retiredPreferenceHashes = retiredPreferenceHashes == null
           ? null
           : List.unmodifiable(retiredPreferenceHashes);

  static const int maxRetiredPreferenceHashes = 8192;
  static final _preferenceHash = RegExp(r'^[0-9a-f]{64}$');

  /// V1 is the deployed legacy row whose `prev` field was informational.
  /// V2 makes `(seq, prevHash)` a strict per-author signed hash chain. V3 adds
  /// a signed publication revocation boundary. V4 carries a reusable Merkle
  /// control checkpoint. V5 carries an opaque restricted/secret channel
  /// control revision. V6 atomically transfers the one effective owner role;
  /// the immutable manifest owner remains the genesis trust root. V7 carries
  /// a versioned Space rules document or one member's acknowledgement. V8
  /// carries an immutable moderation action or a signed revocation of one. V9
  /// carries a typed Space retention policy revision. V10 carries an exact
  /// causal Space archive/restore boundary. V11 adds recoverable deletion and
  /// restoration bound to a signed recovery deadline. V12 carries one
  /// community-wide Space publication pin/unpin state. V13 carries creation
  /// or revocation of a Space recommendation campaign. V14 carries an opaque
  /// moderation action encrypted for one restricted channel. V15 carries an
  /// opaque retention revision encrypted for one restricted text channel.
  /// V16 carries a clear Space/channel media-only retention revision; keeping
  /// it separate from V9 prevents older clients from treating it as full
  /// history deletion. V17 carries one complete, atomic Space access-policy
  /// snapshot containing legacy Space-wide custom-role grants, participant
  /// groups and direct roles. V18 carries schema-2 access snapshots whose
  /// positive grants bind a functional area or an exact signed
  /// category/channel. V22 carries the owner's retroactive withdrawal or
  /// return of one member's control authority over a stretch of that member's
  /// own chain. V19 carries schema-3 access snapshots with explicit
  /// denials; applicable denials override positive and built-in non-owner
  /// grants without changing any V17/V18 canonical bytes. V20 lets a bounded
  /// manageRoles delegate author a transition-checked access snapshot. V21
  /// carries one complete Space recommendation-policy revision. V23 binds a
  /// device revocation to the exact presentation revisions already observed.
  final int version;

  /// Group binding for replay resistance. Legacy entries omit it and retain
  /// their old canonical bytes; every newly-authored entry includes it.
  final NodeId? groupId;
  final NodeId author;
  final int seq;
  final String prevHash; // hex of the author's previous entry hash, or ''
  final ControlOp op;
  final NodeId?
  target; // member the op acts on (null for rotateEpoch/setPolicy)
  final GroupRole? role; // for setRole/addMember
  final String? text; // string payload (the new name for setName)
  final SpaceChannel? channel; // typed payload for nested channel mutations
  final SpaceChannelControlEnvelope? channelControl;
  final SpacePostBoundary? postBoundary;
  final SpaceControlCheckpoint? controlCheckpoint;
  final SpaceRulesVersion? rules;
  final SpaceRulesAcceptance? rulesAcceptance;
  final SpaceModerationAction? moderationAction;
  final SpaceModerationRevocation? moderationRevocation;
  final SpaceChannelModerationEnvelope? channelModeration;
  final SpaceChannelRetentionEnvelope? channelRetention;
  final SpaceRetentionPolicy? retentionPolicy;
  final SpaceLifecycleTransition? lifecycleTransition;
  final SpacePostPin? postPin;
  final SpaceRecommendationCampaign? recommendationCampaign;
  final SpaceRecommendationPolicy? recommendationPolicy;
  final SpaceAccessPolicy? accessPolicy;
  final SpaceAuthorityBoundary? authorityBoundary;

  /// Exact signed rows retained as causal history at a device revocation.
  /// The enclosing owner-signed removal binds the author and registry.
  final List<String>? retiredPreferenceHashes;

  bool get _validRetirement {
    final hashes = retiredPreferenceHashes;
    if (version != 23) return hashes == null;
    if (op != ControlOp.removeMember ||
        groupId == null ||
        target == null ||
        hashes == null ||
        hashes.isEmpty ||
        hashes.length > maxRetiredPreferenceHashes) {
      return false;
    }
    String? prior;
    for (final hash in hashes) {
      if (!_preferenceHash.hasMatch(hash) ||
          (prior != null && prior.compareTo(hash) >= 0)) {
        return false;
      }
      prior = hash;
    }
    return true;
  }

  /// Optional scale-free recipient-envelope root for the epoch established by
  /// this control entry. Legacy entries omit it and keep identical bytes.
  final GroupEpochDescriptor? epochDescriptor;
  final int policyVersion;

  /// The newest control row this author had ALREADY APPLIED when they wrote
  /// this one — `<author hex>:<seq>`, or null for a row that saw nothing (a
  /// first row) or was written before this field existed.
  ///
  /// This is the happens-before edge the log never carried. `prevHash` binds
  /// an author to their OWN previous row; between authors there was nothing,
  /// so the fold ordered concurrent heads by [createdAtMs] — a number each
  /// author picks. Dating a row forward made it the standing last word over
  /// every honest row until that date arrived (report5-plan §5.3).
  ///
  /// A reference cannot be forged into an advantage: naming a row only ever
  /// holds this one BACK until that row is settled, and naming one that never
  /// arrives leaves it to the flush, where the ordinary authorization checks
  /// reject it exactly as they do today.
  ///
  /// Additive: it is absent from the canonical bytes when null, so every row
  /// signed before it existed still verifies, and a log that mixes the two
  /// folds deterministically — rows without a reference simply carry no edge.
  final String? seen;
  final int createdAtMs;
  final Uint8List signature; // ed25519 over canonicalBytes (verified app-side)

  /// The author's 32-byte ed25519 public key, carried so a receiver can
  /// verify (the verifier binds it: node_id == BLAKE3(authorPubKey)). NOT part
  /// of [canonicalBytes] — the binding is enforced outside the signed payload.
  final Uint8List authorPubKey;

  bool get isStructurallyValid =>
      (version == 1 ||
          version == 2 ||
          version == 3 ||
          version == 4 ||
          version == 5 ||
          version == 6 ||
          version == 7 ||
          version == 8 ||
          version == 9 ||
          version == 10 ||
          version == 11 ||
          version == 12 ||
          version == 13 ||
          version == 14 ||
          version == 15 ||
          version == 16 ||
          version == 17 ||
          version == 18 ||
          version == 19 ||
          version == 20 ||
          version == 21 ||
          version == 22 ||
          version == 23 ||
          version == 24 ||
          version == 25) &&
      (version < 24 ||
          (groupId != null &&
              role == null &&
              text != null &&
              text!.length <= 384 &&
              epochDescriptor == null &&
              channel == null &&
              channelControl == null &&
              postBoundary == null &&
              (version == 24
                  ? op == ControlOp.setPolicy && target == null
                  : op == ControlOp.transferOwnership && target == author))) &&
      _validRetirement &&
      seq >= 0 &&
      policyVersion >= 0 &&
      createdAtMs >= 0 &&
      (version == 1
          ? prevHash.length <= 128
          : (seq == 0
                ? prevHash.isEmpty
                : RegExp(r'^[0-9a-f]{64}$').hasMatch(prevHash))) &&
      signature.length <= 16384 &&
      authorPubKey.length <= 16384 &&
      (op == ControlOp.setName
          ? text != null &&
                text!.trim().isNotEmpty &&
                text == text!.trim() &&
                text!.length <= 160
          : op == ControlOp.setDescription
          ? text != null && text!.length <= 4096
          : true) &&
      (version == 4
          ? op == ControlOp.checkpoint
          : op != ControlOp.checkpoint) &&
      (version == 5
          ? (op == ControlOp.createChannel || op == ControlOp.updateChannel) &&
                channel == null &&
                channelControl != null &&
                channelControl!.isStructurallyValid
          : channelControl == null) &&
      (version == 6 || version == 25
          ? op == ControlOp.transferOwnership &&
                groupId != null &&
                target != null &&
                role == null &&
                (version == 25 || text == null) &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null
          : op != ControlOp.transferOwnership) &&
      (version == 7
          ? ((op == ControlOp.publishRules &&
                        rules != null &&
                        rules!.isStructurallyValid &&
                        rulesAcceptance == null) ||
                    (op == ControlOp.acceptRules &&
                        rules == null &&
                        rulesAcceptance != null &&
                        rulesAcceptance!.isStructurallyValid)) &&
                groupId != null &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null
          : rules == null &&
                rulesAcceptance == null &&
                op != ControlOp.publishRules &&
                op != ControlOp.acceptRules) &&
      (version == 8
          ? ((op == ControlOp.moderate &&
                        moderationAction != null &&
                        moderationAction!.isStructurallyValid &&
                        moderationRevocation == null &&
                        target == moderationAction!.target &&
                        (moderationAction!.kind.removesMembership
                            ? postBoundary != null
                            : epochDescriptor == null &&
                                  (!moderationAction!.kind.blocksPosts ||
                                      postBoundary != null))) ||
                    (op == ControlOp.revokeModeration &&
                        moderationAction == null &&
                        moderationRevocation != null &&
                        moderationRevocation!.isStructurallyValid &&
                        epochDescriptor == null &&
                        postBoundary == null)) &&
                groupId != null &&
                target != null &&
                role == null &&
                text == null &&
                channel == null &&
                channelControl == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null
          : moderationAction == null &&
                moderationRevocation == null &&
                (version == 14
                    ? op == ControlOp.moderate
                    : op != ControlOp.moderate &&
                          op != ControlOp.revokeModeration)) &&
      (version == 9 || version == 16
          ? op == ControlOp.setRetention &&
                retentionPolicy != null &&
                retentionPolicy!.isStructurallyValid &&
                (version == 16
                    ? retentionPolicy!.mediaOnly
                    : !retentionPolicy!.mediaOnly) &&
                groupId != null &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null
          : retentionPolicy == null &&
                (version == 15
                    ? op == ControlOp.setRetention
                    : op != ControlOp.setRetention)) &&
      (version == 10 || version == 11
          ? ((version == 10 &&
                        (op == ControlOp.archiveSpace ||
                            op == ControlOp.restoreSpace) &&
                        lifecycleTransition?.recoveryDeadlineMs == null) ||
                    (version == 11 &&
                        (op == ControlOp.deleteSpace ||
                            op == ControlOp.restoreSpace) &&
                        lifecycleTransition?.recoveryDeadlineMs != null)) &&
                lifecycleTransition != null &&
                lifecycleTransition!.isStructurallyValid &&
                lifecycleTransition!.state ==
                    (op == ControlOp.archiveSpace
                        ? SpaceLifecycleState.archived
                        : op == ControlOp.deleteSpace
                        ? SpaceLifecycleState.deleted
                        : SpaceLifecycleState.active) &&
                groupId == lifecycleTransition!.spaceId &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                retentionPolicy == null
          : lifecycleTransition == null &&
                op != ControlOp.archiveSpace &&
                op != ControlOp.deleteSpace &&
                op != ControlOp.restoreSpace) &&
      (version == 12
          ? op == ControlOp.setPostPin &&
                postPin != null &&
                postPin!.isStructurallyValid &&
                groupId == postPin!.spaceId &&
                postPin!.changedAtMs == createdAtMs &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                retentionPolicy == null &&
                lifecycleTransition == null
          : postPin == null && op != ControlOp.setPostPin) &&
      (version == 13
          ? op == ControlOp.setRecommendationCampaign &&
                recommendationCampaign != null &&
                recommendationCampaign!.isStructurallyValid &&
                groupId == recommendationCampaign!.spaceId &&
                recommendationCampaign!.changedAtMs == createdAtMs &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                retentionPolicy == null &&
                lifecycleTransition == null &&
                postPin == null
          : recommendationCampaign == null &&
                op != ControlOp.setRecommendationCampaign) &&
      (version == 21
          ? op == ControlOp.setRecommendationPolicy &&
                recommendationPolicy != null &&
                recommendationPolicy!.isStructurallyValid &&
                groupId == recommendationPolicy!.spaceId &&
                recommendationPolicy!.changedBy == author &&
                recommendationPolicy!.changedAtMs == createdAtMs &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                channelModeration == null &&
                channelRetention == null &&
                retentionPolicy == null &&
                lifecycleTransition == null &&
                postPin == null &&
                recommendationCampaign == null &&
                accessPolicy == null
          : recommendationPolicy == null &&
                op != ControlOp.setRecommendationPolicy) &&
      (version == 22
          ? op == ControlOp.revokeAuthority &&
                authorityBoundary != null &&
                authorityBoundary!.isStructurallyValid &&
                groupId != null &&
                target != null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                channelModeration == null &&
                channelRetention == null &&
                retentionPolicy == null &&
                lifecycleTransition == null &&
                postPin == null &&
                recommendationCampaign == null &&
                recommendationPolicy == null &&
                accessPolicy == null
          : authorityBoundary == null && op != ControlOp.revokeAuthority) &&
      (version == 14
          ? op == ControlOp.moderate &&
                channelModeration != null &&
                channelModeration!.isStructurallyValid &&
                groupId == channelModeration!.spaceId &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                retentionPolicy == null &&
                lifecycleTransition == null &&
                postPin == null &&
                recommendationCampaign == null
          : channelModeration == null) &&
      (version == 15
          ? op == ControlOp.setRetention &&
                channelRetention != null &&
                channelRetention!.isStructurallyValid &&
                groupId == channelRetention!.spaceId &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                channelModeration == null &&
                retentionPolicy == null &&
                lifecycleTransition == null &&
                postPin == null &&
                recommendationCampaign == null
          : channelRetention == null) &&
      (version == 17 || version == 18 || version == 19 || version == 20
          ? op == ControlOp.setPolicy &&
                accessPolicy != null &&
                accessPolicy!.isStructurallyValid &&
                (version == 20
                    ? accessPolicy!.schemaVersion >= 1 &&
                          accessPolicy!.schemaVersion <= 3
                    : accessPolicy!.schemaVersion ==
                          (version == 17
                              ? 1
                              : version == 18
                              ? 2
                              : 3)) &&
                groupId == accessPolicy!.spaceId &&
                accessPolicy!.changedBy == author &&
                accessPolicy!.changedAtMs == createdAtMs &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null &&
                controlCheckpoint == null &&
                rules == null &&
                rulesAcceptance == null &&
                moderationAction == null &&
                moderationRevocation == null &&
                channelModeration == null &&
                channelRetention == null &&
                retentionPolicy == null &&
                lifecycleTransition == null &&
                postPin == null &&
                recommendationCampaign == null
          : accessPolicy == null) &&
      (controlCheckpoint == null
          ? op != ControlOp.checkpoint
          : version == 4 &&
                op == ControlOp.checkpoint &&
                controlCheckpoint!.isStructurallyValid &&
                target == null &&
                role == null &&
                text == null &&
                epochDescriptor == null &&
                channel == null &&
                channelControl == null &&
                postBoundary == null) &&
      (postBoundary == null ||
          (version >= 3 &&
              postBoundary!.isStructurallyValid &&
              (op == ControlOp.mute ||
                  op == ControlOp.removeMember ||
                  op == ControlOp.ban ||
                  (op == ControlOp.moderate &&
                      moderationAction?.kind.blocksPosts == true) ||
                  op == ControlOp.leave) &&
              (op == ControlOp.leave ? target == null : target != null)));

  ControlEntry withSignature(Uint8List sig, Uint8List pubKey) => ControlEntry(
    version: version,
    groupId: groupId,
    author: author,
    seq: seq,
    prevHash: prevHash,
    op: op,
    target: target,
    role: role,
    text: text,
    epochDescriptor: epochDescriptor,
    channel: channel,
    channelControl: channelControl,
    postBoundary: postBoundary,
    controlCheckpoint: controlCheckpoint,
    rules: rules,
    rulesAcceptance: rulesAcceptance,
    moderationAction: moderationAction,
    moderationRevocation: moderationRevocation,
    channelModeration: channelModeration,
    channelRetention: channelRetention,
    retentionPolicy: retentionPolicy,
    lifecycleTransition: lifecycleTransition,
    postPin: postPin,
    recommendationCampaign: recommendationCampaign,
    recommendationPolicy: recommendationPolicy,
    accessPolicy: accessPolicy,
    authorityBoundary: authorityBoundary,
    retiredPreferenceHashes: retiredPreferenceHashes,
    seen: seen,
    policyVersion: policyVersion,
    createdAtMs: createdAtMs,
    signature: sig,
    authorPubKey: pubKey,
  );

  /// The exact bytes the author signs — a canonical (stable field order) JSON
  /// of everything BUT the signature. Both ends must reproduce this identically
  /// for the signature to verify, so field order and encoding are fixed here.
  Uint8List canonicalBytes() {
    final map = {
      if (version >= 2) 'v': version,
      if (groupId != null) 'gid': groupId!.hex,
      'author': author.hex,
      'seq': seq,
      'prev': prevHash,
      'op': op.name,
      if (target != null) 'target': target!.hex,
      if (role != null) 'role': role!.name,
      if (text != null) 'text': text,
      if (epochDescriptor != null) 'ek': epochDescriptor!.toJson(),
      if (channel != null) 'channel': channel!.toJson(),
      if (channelControl != null) 'channelControl': channelControl!.toJson(),
      if (postBoundary != null) 'postBoundary': postBoundary!.toJson(),
      if (controlCheckpoint != null)
        'controlCheckpoint': controlCheckpoint!.toJson(),
      if (rules != null) 'rules': rules!.toJson(),
      if (rulesAcceptance != null) 'rulesAcceptance': rulesAcceptance!.toJson(),
      if (moderationAction != null)
        'moderationAction': moderationAction!.toJson(),
      if (moderationRevocation != null)
        'moderationRevocation': moderationRevocation!.toJson(),
      if (channelModeration != null)
        'channelModeration': channelModeration!.toJson(),
      if (channelRetention != null)
        'channelRetention': channelRetention!.toJson(),
      if (retentionPolicy != null) 'retentionPolicy': retentionPolicy!.toJson(),
      if (lifecycleTransition != null)
        'lifecycleTransition': lifecycleTransition!.toJson(),
      if (postPin != null) 'postPin': postPin!.toJson(),
      if (recommendationCampaign != null)
        'recommendationCampaign': recommendationCampaign!.toJson(),
      if (recommendationPolicy != null)
        'recommendationPolicy': recommendationPolicy!.toJson(),
      if (accessPolicy != null) 'accessPolicy': accessPolicy!.toJson(),
      if (authorityBoundary != null)
        'authorityBoundary': authorityBoundary!.toJson(),
      if (retiredPreferenceHashes != null)
        'retiredPreferences': retiredPreferenceHashes,
      if (seen != null) 'seen': seen,
      'pv': policyVersion,
      'ts': createdAtMs,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(map)));
  }

  Map<String, dynamic> toJson() => {
    if (version >= 2) 'v': version,
    if (groupId != null) 'gid': groupId!.hex,
    'author': author.hex,
    'seq': seq,
    'prev': prevHash,
    'op': op.name,
    if (target != null) 'target': target!.hex,
    if (role != null) 'role': role!.name,
    if (text != null) 'text': text,
    if (epochDescriptor != null) 'ek': epochDescriptor!.toJson(),
    if (channel != null) 'channel': channel!.toJson(),
    if (channelControl != null) 'channelControl': channelControl!.toJson(),
    if (postBoundary != null) 'postBoundary': postBoundary!.toJson(),
    if (controlCheckpoint != null)
      'controlCheckpoint': controlCheckpoint!.toJson(),
    if (rules != null) 'rules': rules!.toJson(),
    if (rulesAcceptance != null) 'rulesAcceptance': rulesAcceptance!.toJson(),
    if (moderationAction != null)
      'moderationAction': moderationAction!.toJson(),
    if (moderationRevocation != null)
      'moderationRevocation': moderationRevocation!.toJson(),
    if (channelModeration != null)
      'channelModeration': channelModeration!.toJson(),
    if (channelRetention != null)
      'channelRetention': channelRetention!.toJson(),
    if (retentionPolicy != null) 'retentionPolicy': retentionPolicy!.toJson(),
    if (lifecycleTransition != null)
      'lifecycleTransition': lifecycleTransition!.toJson(),
    if (postPin != null) 'postPin': postPin!.toJson(),
    if (recommendationCampaign != null)
      'recommendationCampaign': recommendationCampaign!.toJson(),
    if (recommendationPolicy != null)
      'recommendationPolicy': recommendationPolicy!.toJson(),
    if (accessPolicy != null) 'accessPolicy': accessPolicy!.toJson(),
    if (authorityBoundary != null)
      'authorityBoundary': authorityBoundary!.toJson(),
    if (retiredPreferenceHashes != null)
      'retiredPreferences': retiredPreferenceHashes,
    if (seen != null) 'seen': seen,
    'pv': policyVersion,
    'ts': createdAtMs,
    'sig': base64Encode(signature),
    if (authorPubKey.isNotEmpty) 'apk': base64Encode(authorPubKey),
  };

  static ControlEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final version = j['v'] ?? 1;
    final author = j['author'], seq = j['seq'], prev = j['prev'];
    final opName = j['op'], pv = j['pv'], ts = j['ts'], sig = j['sig'];
    if (version is! int ||
        (version != 1 &&
            version != 2 &&
            version != 3 &&
            version != 4 &&
            version != 5 &&
            version != 6 &&
            version != 7 &&
            version != 8 &&
            version != 9 &&
            version != 10 &&
            version != 11 &&
            version != 12 &&
            version != 13 &&
            version != 14 &&
            version != 15 &&
            version != 16 &&
            version != 17 &&
            version != 18 &&
            version != 19 &&
            version != 20 &&
            version != 21 &&
            version != 22 &&
            version != 23 &&
            version != 24 &&
            version != 25) ||
        author is! String ||
        seq is! int ||
        prev is! String ||
        opName is! String ||
        pv is! int ||
        ts is! int ||
        sig is! String) {
      return null;
    }
    final op = ControlOp.fromName(opName);
    if (op == null || seq < 0 || pv < 0) return null;
    try {
      final epochDescriptor = j.containsKey('ek')
          ? GroupEpochDescriptor.fromJson(j['ek'])
          : null;
      if (j.containsKey('ek') && epochDescriptor == null) return null;
      final channel = j.containsKey('channel')
          ? SpaceChannel.fromJson(j['channel'])
          : null;
      if (j.containsKey('channel') && channel == null) return null;
      final channelControl = j.containsKey('channelControl')
          ? SpaceChannelControlEnvelope.fromJson(j['channelControl'])
          : null;
      if (j.containsKey('channelControl') && channelControl == null) {
        return null;
      }
      final postBoundary = j.containsKey('postBoundary')
          ? SpacePostBoundary.fromJson(j['postBoundary'])
          : null;
      if (j.containsKey('postBoundary') && postBoundary == null) return null;
      final controlCheckpoint = j.containsKey('controlCheckpoint')
          ? SpaceControlCheckpoint.fromJson(j['controlCheckpoint'])
          : null;
      if (j.containsKey('controlCheckpoint') && controlCheckpoint == null) {
        return null;
      }
      final rules = j.containsKey('rules')
          ? SpaceRulesVersion.fromJson(j['rules'])
          : null;
      if (j.containsKey('rules') && rules == null) return null;
      final rulesAcceptance = j.containsKey('rulesAcceptance')
          ? SpaceRulesAcceptance.fromJson(j['rulesAcceptance'])
          : null;
      if (j.containsKey('rulesAcceptance') && rulesAcceptance == null) {
        return null;
      }
      final moderationAction = j.containsKey('moderationAction')
          ? SpaceModerationAction.fromJson(j['moderationAction'])
          : null;
      if (j.containsKey('moderationAction') && moderationAction == null) {
        return null;
      }
      final moderationRevocation = j.containsKey('moderationRevocation')
          ? SpaceModerationRevocation.fromJson(j['moderationRevocation'])
          : null;
      if (j.containsKey('moderationRevocation') &&
          moderationRevocation == null) {
        return null;
      }
      final channelModeration = j.containsKey('channelModeration')
          ? SpaceChannelModerationEnvelope.fromJson(j['channelModeration'])
          : null;
      if (j.containsKey('channelModeration') && channelModeration == null) {
        return null;
      }
      final channelRetention = j.containsKey('channelRetention')
          ? SpaceChannelRetentionEnvelope.fromJson(j['channelRetention'])
          : null;
      if (j.containsKey('channelRetention') && channelRetention == null) {
        return null;
      }
      final retentionPolicy = j.containsKey('retentionPolicy')
          ? SpaceRetentionPolicy.fromJson(j['retentionPolicy'])
          : null;
      if (j.containsKey('retentionPolicy') && retentionPolicy == null) {
        return null;
      }
      final lifecycleTransition = j.containsKey('lifecycleTransition')
          ? SpaceLifecycleTransition.fromJson(j['lifecycleTransition'])
          : null;
      if (j.containsKey('lifecycleTransition') && lifecycleTransition == null) {
        return null;
      }
      final postPin = j.containsKey('postPin')
          ? SpacePostPin.fromJson(j['postPin'])
          : null;
      if (j.containsKey('postPin') && postPin == null) return null;
      final recommendationCampaign = j.containsKey('recommendationCampaign')
          ? SpaceRecommendationCampaign.fromJson(j['recommendationCampaign'])
          : null;
      if (j.containsKey('recommendationCampaign') &&
          recommendationCampaign == null) {
        return null;
      }
      final recommendationPolicy = j.containsKey('recommendationPolicy')
          ? SpaceRecommendationPolicy.fromJson(j['recommendationPolicy'])
          : null;
      if (j.containsKey('recommendationPolicy') &&
          recommendationPolicy == null) {
        return null;
      }
      final accessPolicy = j.containsKey('accessPolicy')
          ? SpaceAccessPolicy.fromJson(j['accessPolicy'])
          : null;
      if (j.containsKey('accessPolicy') && accessPolicy == null) return null;
      final authorityBoundary = j.containsKey('authorityBoundary')
          ? SpaceAuthorityBoundary.fromJson(j['authorityBoundary'])
          : null;
      if (j.containsKey('authorityBoundary') && authorityBoundary == null) {
        return null;
      }
      final retired = j['retiredPreferences'];
      if (j.containsKey('retiredPreferences') &&
          (retired is! List ||
              retired.length > maxRetiredPreferenceHashes ||
              retired.any((hash) => hash is! String))) {
        return null;
      }
      final entry = ControlEntry(
        version: version,
        groupId: j['gid'] is String ? NodeId.fromHex(j['gid'] as String) : null,
        author: NodeId.fromHex(author),
        seq: seq,
        prevHash: prev,
        op: op,
        target: j['target'] is String
            ? NodeId.fromHex(j['target'] as String)
            : null,
        role: GroupRole.fromName(j['role'] as String?),
        text: j['text'] is String ? j['text'] as String : null,
        epochDescriptor: epochDescriptor,
        channel: channel,
        channelControl: channelControl,
        postBoundary: postBoundary,
        controlCheckpoint: controlCheckpoint,
        rules: rules,
        rulesAcceptance: rulesAcceptance,
        moderationAction: moderationAction,
        moderationRevocation: moderationRevocation,
        channelModeration: channelModeration,
        channelRetention: channelRetention,
        retentionPolicy: retentionPolicy,
        lifecycleTransition: lifecycleTransition,
        postPin: postPin,
        recommendationCampaign: recommendationCampaign,
        recommendationPolicy: recommendationPolicy,
        accessPolicy: accessPolicy,
        authorityBoundary: authorityBoundary,
        retiredPreferenceHashes: (retired as List?)?.cast<String>(),
        seen: j['seen'] is String ? j['seen'] as String : null,
        policyVersion: pv,
        createdAtMs: ts,
        signature: Uint8List.fromList(base64Decode(sig)),
        authorPubKey: j['apk'] is String
            ? Uint8List.fromList(base64Decode(j['apk'] as String))
            : null,
      );
      return entry.isStructurallyValid ? entry : null;
    } catch (_) {
      return null;
    }
  }
}

/// Digest used both by V2 `prevHash` and deterministic same-seq fork choice.
/// The signature is included: the predecessor is the exact accepted signed
/// row, not merely an unsigned payload that could carry another signature.
String controlEntryHash(ControlEntry entry) => crypto.sha256.convert(<int>[
  ...entry.canonicalBytes(),
  ...entry.signature,
]).toString();

/// Deterministic tie-break key for two concurrent control-log heads.
///
/// Bound to the SLOT an entry occupies in its author's chain — `(author, seq)`
/// — and to nothing else. Both halves are already signed, already on the wire
/// and already unique per accepted entry, so this adds no field and no state.
/// Deliberately NOT [controlEntryHash]: that covers `createdAtMs`, which its
/// author picks freely, so a content digest is ground to any value the author
/// wants at one signature per attempt — and a ground digest buys back exactly
/// the last-forever position this ordering exists to remove.
String controlSlotKey(ControlEntry entry) => crypto.sha256
    .convert(utf8.encode('${entry.author.hex}:${entry.seq}'))
    .toString();

/// A member's current standing in the group (the folded result of the log).
class GroupMember {
  const GroupMember({
    required this.nodeId,
    required this.role,
    this.muted = false,
    this.joinedAtMs = 0,
  });

  final NodeId nodeId;
  final GroupRole role;
  final bool muted;
  final int joinedAtMs;

  GroupMember copyWith({GroupRole? role, bool? muted}) => GroupMember(
    nodeId: nodeId,
    role: role ?? this.role,
    muted: muted ?? this.muted,
    joinedAtMs: joinedAtMs,
  );
}
