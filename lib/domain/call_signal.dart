import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// Control-plane message for a call, carried as the JSON body of a
/// `WireKind.callSignal` envelope over the realtime call lane.
///
/// The signal uses the permitted relay chain or direct path without a mailbox,
/// respecting the same anonymity posture as messaging, for anon↔anon,
/// anon↔non-anon, and non-anon↔non-anon pairings. The media itself flows on a
/// separately-negotiated path (see [CallTransportProposal]) — the signal only
/// sets it up and tears it down.
///
/// Wire form is compact JSON with short keys so re-sends stay cheap:
///   {c:callId, k:type, m:{a,v,s}, p:posture, t:{k,r,e}, mk:mediaKey, r:reason,
///    mr:mediaRepairRequested, vr:videoRepairRequested, cm:{a,v,s} capture,
///    ap:{n,d,cd,bd,td,g,i} audio playout,
///    v:protocolVersion, ts:sentAtMs}
/// Unknown keys are ignored on decode, and an unknown [type]/[posture]/[kind]
/// enum index decodes to its `.unknown` sentinel so a newer peer's additions
/// degrade gracefully instead of throwing.
enum CallSignalType {
  /// Caller → callee: "I want to call you", carries offered media + posture +
  /// transport proposal + the caller's media key.
  offer,

  /// Callee → caller: "I accept", carries the accepted media + the callee's
  /// posture + agreed transport + the callee's media key.
  answer,

  /// Callee → caller: "I decline" (see [CallSignal.reason]).
  reject,

  /// Caller → callee: "never mind" — withdraws an offer before it is answered.
  cancel,

  /// Callee → caller: "I'm already in a call."
  busy,

  /// Either side: "hang up" an offered/connecting/active call.
  end,

  /// Either side, mid-call: media or transport change (add video, start/stop
  /// screen share, switch path). Carries the new [CallSignal.media]/transport.
  renegotiate,

  /// Either side: additional transport/reachability info discovered after the
  /// offer/answer (ICE-like late candidate for the P2P path).
  transportInfo,

  /// Either side, mid-call: a liveness heartbeat. Sent periodically once a call
  /// is connecting/active; receiving ANY signal (this one included) resets the
  /// peer-liveness timer, so a call whose peer vanishes (crash, kill, network
  /// drop — no graceful `end`) is torn down instead of hanging in "in call"
  /// forever. May also carry capture and route recovery feedback.
  health,

  /// Either side, mid-call: "my link cannot carry your video — please send
  /// audio only". A REQUEST, not a state change: the sender is describing its
  /// own downlink, which the peer has no way to observe (RTCP tells a sender
  /// what the receiver got, never the reverse). The receiver decides; nothing
  /// here switches a camera off by itself.
  ///
  /// Raised by [CallVideoAdvice.suggestDisable], which fires only once the
  /// bitrate ladder has run out of rungs and the floor is STILL failing —
  /// measured on the stand 2026-09-19 as 68% outbound video loss at the bottom
  /// rung, with no step left to take and nothing said to anyone.
  ///
  /// Placed above [unknown] deliberately: a peer on an older build decodes
  /// this index as its own `unknown` and ignores it, so the call continues
  /// exactly as it does today rather than breaking.
  askVideoOff,

  /// Caller → callee family: the endpoint selected by the first answer.
  /// Carries only a call-bound hash of that answer's contribution, never its
  /// media secret or a physical address. Older peers ignore this new type.
  answerSelected,

  /// A live caller confirmation request/response. Never an offer by itself.
  offerCheck,
  offerConfirmed,

  /// Decode-only sentinel for a type this build doesn't know. Never encoded.
  /// (Added enum values go ABOVE this one; an older peer decodes a newer type's
  /// index as its own `unknown` and ignores it — see _enumFromIndex.)
  unknown,
}

/// The SENDER's anonymity posture for this call (per-identity boot property —
/// the peer cannot infer it, so it travels in-band). Drives path negotiation.
enum CallPosture {
  /// Onion-routed identity — media must never take a location-revealing path.
  anonymous,

  /// Direct (non-anonymous) identity — may consent to a P2P media path.
  direct,

  /// Decode-only sentinel. Never encoded.
  unknown,
}

/// The negotiated (or proposed) media path.
enum CallTransportKind {
  /// Full standard onion circuit (used when either party requires anonymity).
  onion,

  /// Media forwarded through relay(s) without onion (direct identities only).
  relay,

  /// Direct peer-to-peer obfs4 (only when both are direct, both consent, and a
  /// reachable endpoint exists; otherwise negotiation falls back to [relay]).
  p2p,

  /// Decode-only sentinel. Never encoded.
  unknown,
}

/// Why a call was rejected/ended/cancelled. Carried on [CallSignalType.reject],
/// [CallSignalType.end], [CallSignalType.cancel], [CallSignalType.busy].
enum CallEndReason {
  hangup,
  declined,
  busy,
  timeout,
  cancelled,
  error,

  /// The peer's build lacks calling, or none of the offered media is supported.
  unsupported,
  unknown,

  /// Another device of the SAME identity answered this call. Sent by that
  /// device to its siblings (never to the remote peer) so their ringing stops
  /// without recording a missed call. Appended AFTER [unknown] on purpose:
  /// reasons travel by index, and inserting earlier would renumber the wire.
  answeredElsewhere,
}

/// Which media streams a call offers/carries. All three can combine.
class CallMedia {
  const CallMedia({
    this.audio = false,
    this.video = false,
    this.screen = false,
  });

  final bool audio;
  final bool video;
  final bool screen;

  bool get isEmpty => !audio && !video && !screen;

  CallMedia copyWith({bool? audio, bool? video, bool? screen}) => CallMedia(
    audio: audio ?? this.audio,
    video: video ?? this.video,
    screen: screen ?? this.screen,
  );

  Map<String, dynamic> toJson() => {
    if (audio) 'a': true,
    if (video) 'v': true,
    if (screen) 's': true,
  };

  static CallMedia fromJson(Map<String, dynamic>? j) => j == null
      ? const CallMedia()
      : CallMedia(
          audio: j['a'] == true,
          video: j['v'] == true,
          screen: j['s'] == true,
        );

  @override
  String toString() => 'CallMedia(a:$audio v:$video s:$screen)';
}

/// A proposed/agreed media path plus the hints the peer needs to join it.
class CallTransportProposal {
  const CallTransportProposal(this.kind, {this.relayNodeId, this.p2pEndpoints});

  final CallTransportKind kind;

  /// For [CallTransportKind.relay]: hex node id of the shared forwarding relay.
  final String? relayNodeId;

  /// For [CallTransportKind.p2p]: direct reachability hints (obfs4 endpoint
  /// URIs). ONLY populated for a direct↔direct call where the sender consents
  /// to reveal its endpoint — never for an anonymous party.
  final List<String>? p2pEndpoints;

  Map<String, dynamic> toJson() => {
    'k': kind.index,
    if (relayNodeId != null) 'r': relayNodeId,
    if (p2pEndpoints != null && p2pEndpoints!.isNotEmpty) 'e': p2pEndpoints,
  };

  static CallTransportProposal fromJson(Map<String, dynamic> j) =>
      CallTransportProposal(
        _enumFromIndex(
          CallTransportKind.values,
          j['k'],
          CallTransportKind.unknown,
        ),
        relayNodeId: j['r'] as String?,
        p2pEndpoints: (j['e'] as List?)?.cast<String>(),
      );

  @override
  String toString() =>
      'CallTransportProposal(${kind.name}${relayNodeId != null ? ' relay=$relayNodeId' : ''})';
}

/// Current call-signal protocol version. Bump on incompatible schema changes;
/// the receiver may downgrade behavior for a lower [CallSignal.protocolVersion].
///
/// v2 (2026-07-17): this build decodes MEDIA_BATCH_MAGIC-prefixed cells on
/// direct and relay media paths. A v2 peer may batch packets already queued at
/// the same instant without a gather timer: relay amortizes envelope+padding,
/// while direct avoids one awaited IPC acknowledgement per RTP packet. The
/// signal wire schema itself is unchanged.
/// v3 (2026-07-20): offer and answer carry independent random 32-byte media
/// contributions. Both endpoints derive directional per-call keys; RTP is then
/// symmetrically sealed once and stays below one QUIC DATAGRAM.
/// v3 seal, revised (2026-08-04): the seal is no longer a relay optimization —
/// it covers direct and onion too, and there is no unsealed mode left. Missing
/// or malformed contributions therefore mean NO media channel, not a fallback
/// path, and no code may branch on the peer's advertised version to decide
/// whether to seal: that field is unauthenticated.
/// v4: audio and video use independent transport sequence spaces and decode
/// transport feedback. This is a performance capability; media sealing never
/// depends on it. Older native libraries must continue advertising v3.
/// v5: encrypted health signals report receive-side audio playout estimates.
/// A v5 video sender requires fresh receiver measurements while its mic is on
/// before increasing video. This is endpoint feedback, never relay metadata.
/// v6: mutually consenting direct endpoints can announce an admitted P2P
/// session after relay startup. Both announce readiness before either moves.
// v7: optional call-key-sealed ephemeral health on an independent IPC sender.
const int kCallCompactHealthMinVersion = 7;
const int kCallSignalProtocolVersion = 8;
const int kCallLateP2PUpgradeMinVersion = 6;
const int kCallIndependentTransportFeedbackMinVersion = 4;
const int kCallAudioPlayoutFeedbackMinVersion = 5;

/// One native receive sample. The sequence survives engine repairs, so a
/// repeated/delayed health frame cannot renew an old healthy measurement.
/// Missing delay means the audio worker or accepted audio is not measurable.
class CallAudioPlayoutFeedback {
  const CallAudioPlayoutFeedback({
    required this.sequence,
    this.delayMs,
    this.currentDelayMs,
    this.bufferedDelayMs,
    this.targetDelayMs,
    this.bufferGrowing,
    this.interruptionCount,
    this.recoveryCount,
    this.callScopedCounters = false,
    this.recoveryOrigin,
    this.recoveryDiscardedMs,
  });

  final int sequence;
  final int? delayMs;

  /// Current receiver snapshot, distinguished from the five-second peak in
  /// [delayMs]. Absent on older peers and fixed-size group feedback.
  final int? currentDelayMs;

  /// Receiver playout queue and device delay, excluding upstream RTP age.
  final int? bufferedDelayMs;

  /// Requested jitter-buffer target; this is not measured playout delay.
  /// Absent on older peers. It shares the actual sample's freshness.
  final int? targetDelayMs;

  /// Trend over six fresh native receiver snapshots, not six heartbeats.
  /// Absent until the receiver has a complete window and on older peers.
  final bool? bufferGrowing;

  /// Monotonic across receiver repairs. Optional for older peers.
  final int? interruptionCount;

  /// Subset of interruptionCount caused by deliberate latency catch-up.
  /// Older peers conservatively treat these losses as interruptions.
  final int? recoveryCount;

  /// Both counts started at zero in this call, including across media repairs.
  /// The first measured report can therefore carry a new interruption.
  final bool callScopedCounters;

  /// Native decoder identity/cumulative decoded loss, shared with RTCP.
  /// Optional for older peers; unrelated to the call-relative recoveryCount.
  final int? recoveryOrigin;
  final int? recoveryDiscardedMs;

  Map<String, dynamic> toJson() => {
    'n': sequence,
    if (delayMs != null) 'd': delayMs,
    if (currentDelayMs != null) 'cd': currentDelayMs,
    if (bufferedDelayMs != null) 'bd': bufferedDelayMs,
    if (targetDelayMs != null) 'td': targetDelayMs,
    if (bufferGrowing != null) 'g': bufferGrowing,
    if (interruptionCount != null) 'i': interruptionCount,
    if (recoveryCount != null) 'lr': recoveryCount,
    if (callScopedCounters) 'cs': true,
    if (recoveryOrigin != null) 'ro': recoveryOrigin,
    if (recoveryDiscardedMs != null) 'rd': recoveryDiscardedMs,
  };

  static CallAudioPlayoutFeedback? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final sequence = raw['n'];
    final delay = raw['d'];
    final current = raw['cd'];
    final buffered = raw['bd'];
    final target = raw['td'];
    final growing = raw['g'];
    final interruptions = raw['i'];
    final recoveries = raw['lr'];
    final callScoped = raw['cs'];
    final recoveryOrigin = raw['ro'];
    final recoveryDiscardedMs = raw['rd'];
    if (sequence is! int || sequence < 0 || sequence > 9007199254740991) {
      return null;
    }
    if (delay != null && (delay is! int || delay < 0 || delay > 60000)) {
      return null;
    }
    if (current != null &&
        (current is! int ||
            current < 0 ||
            current > 60000 ||
            delay == null ||
            current > delay)) {
      return null;
    }
    if (target != null &&
        (target is! int || target < 0 || target > 60000 || delay == null)) {
      return null;
    }
    if (buffered != null &&
        (buffered is! int ||
            buffered < 0 ||
            current is! int ||
            buffered > current)) {
      return null;
    }
    if (growing != null && (growing is! bool || current == null)) {
      return null;
    }
    if (interruptions != null &&
        (interruptions is! int ||
            interruptions < 0 ||
            interruptions > 9007199254740991)) {
      return null;
    }
    if (recoveries != null &&
        (recoveries is! int ||
            recoveries < 0 ||
            interruptions is! int ||
            recoveries > interruptions)) {
      return null;
    }
    if (callScoped != null &&
        (callScoped is! bool ||
            (callScoped && (delay == null || recoveries == null)))) {
      return null;
    }
    if ((recoveryOrigin == null) != (recoveryDiscardedMs == null) ||
        (recoveryOrigin != null &&
            (recoveryOrigin is! int ||
                recoveryOrigin <= 0 ||
                recoveryOrigin > 9007199254740991 ||
                recoveryDiscardedMs is! int ||
                recoveryDiscardedMs < 0 ||
                recoveryDiscardedMs > 9007199254740991))) {
      return null;
    }
    return CallAudioPlayoutFeedback(
      sequence: sequence,
      delayMs: delay as int?,
      currentDelayMs: current as int?,
      bufferedDelayMs: buffered as int?,
      targetDelayMs: target as int?,
      bufferGrowing: growing as bool?,
      interruptionCount: interruptions as int?,
      recoveryCount: recoveries as int?,
      callScopedCounters: callScoped == true,
      recoveryOrigin: recoveryOrigin as int?,
      recoveryDiscardedMs: recoveryDiscardedMs as int?,
    );
  }
}

bool useIndependentCallTransportFeedback(
  int? peerVersion, {
  required bool nativeSupportsFeedback,
}) =>
    nativeSupportsFeedback &&
    (peerVersion ?? 1) >= kCallIndependentTransportFeedbackMinVersion;

/// Historical: the version from which a peer decoded relay media batching.
/// Batching is now a wire format carried INSIDE the seal, so nothing gates on
/// this any more. Kept because it names a real point in the wire's history.
const int kCallRelayBatchingMinVersion = 2;

/// Historical: the version from which a peer sealed relay media. Every peer
/// that can do media at all seals every route now; retained for the same
/// reason as [kCallRelayBatchingMinVersion].
const int kCallRelaySealedMediaMinVersion = 3;

/// Opaque endpoint election token; revealing it does not disclose the media key.
String? callAnswerEndpoint(String callId, String? contribution) {
  final key = decodeCallMediaKeyContribution(contribution);
  if (key == null) return null;
  final input = Uint8List.fromList([
    ...utf8.encode('xveil.call.answer.endpoint.v1\u0000$callId\u0000'),
    ...key,
  ]);
  try {
    return crypto.sha256.convert(input).toString();
  } finally {
    key.fillRange(0, key.length, 0);
    input.fillRange(0, input.length, 0);
  }
}

/// Generate one endpoint's E2E-authenticated call-media contribution.
String generateCallMediaKeyContribution() {
  final random = Random.secure();
  final bytes = Uint8List.fromList(
    List<int>.generate(32, (_) => random.nextInt(256), growable: false),
  );
  try {
    return base64UrlEncode(bytes).replaceAll('=', '');
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}

/// Strictly decode a v3 call-media contribution. An invalid value leaves the
/// call with no key material, and therefore with no media channel on any
/// route — there is no unsealed path it could fall back to.
Uint8List? decodeCallMediaKeyContribution(String? encoded) {
  if (encoded == null || encoded.length < 42 || encoded.length > 44) {
    return null;
  }
  try {
    final bytes = Uint8List.fromList(
      base64Url.decode(base64Url.normalize(encoded)),
    );
    return bytes.length == 32 ? bytes : null;
  } catch (_) {
    return null;
  }
}

class CallSignal {
  const CallSignal({
    required this.callId,
    required this.type,
    this.media,
    this.posture,
    this.transport,
    this.mediaKey,
    this.selectedEndpoint,
    this.reason,
    this.capture,
    this.mediaRepairRequested = false,
    this.videoRepairRequested = false,
    this.relayRecoverySuggested = false,
    this.audioPlayout,
    this.p2pUpgradeAllowed,
    this.compactHealthReady,
    this.onBehalfOf,
    this.replyDevice,
    this.supportsOfferCheck = false,
    this.offerCheckToken,
    this.protocolVersion = kCallSignalProtocolVersion,
    this.sentAtMs,
    this.stateOrderMs,
  });

  /// Stable id shared by every signal of one call (offer through end). Both
  /// sides key their call FSM on it.
  final String callId;

  final CallSignalType type;

  /// Offered/accepted/renegotiated media. Present on offer/answer/renegotiate.
  final CallMedia? media;

  /// The sender's anonymity posture. Present on offer/answer.
  final CallPosture? posture;

  /// Proposed/agreed media path. Present on offer/answer/renegotiate/transportInfo;
  /// active health also repeats it as endpoint route feedback.
  final CallTransportProposal? transport;

  /// Base64url random contribution to directional relay-media keys. The call
  /// signal's E2E envelope authenticates it; the final keys are derived only
  /// after both offer and answer contributions are known and never leave the
  /// endpoint. Present on v3 offer/answer.
  final String? mediaKey;

  /// Call-bound hash of the callee contribution chosen by the caller.
  /// Only [CallSignalType.answerSelected] carries it.
  final String? selectedEndpoint;

  /// Present on reject/end/cancel/busy.
  final CallEndReason? reason;

  /// What the sender is actually CAPTURING right now — mic muted, camera off,
  /// screen shared. Distinct from [media], which is the media set the call
  /// negotiated and keeps: muting the microphone does not un-negotiate audio,
  /// so folding a posture into [media] would tear the call's shape down.
  ///
  /// Rides on [CallSignalType.health], exactly as the group call carries each
  /// participant's posture on its heartbeat. That makes it self-healing: the
  /// heartbeat repeats every few seconds, so a posture whose realtime frame was
  /// dropped corrects itself instead of leaving the peer's screen lying.
  ///
  /// An additive key, like `mr` before it — a build that predates it simply
  /// ignores `cm` and shows what it always showed.
  final CallMedia? capture;

  /// End-to-end liveness feedback carried on [CallSignalType.health]. `true`
  /// means signaling still reaches the sender but no RTP/RTCP has arrived at
  /// this receiver for the repair grace period. The sender should refresh its
  /// anonymous outbound route; older peers ignore this additive key.
  final bool mediaRepairRequested;

  /// Asks the peer to recover stalled visual media during a live audio call.
  final bool videoRepairRequested;

  /// Direct-call health sent after this endpoint loses its direct sender
  /// during a network change and is admitted again on the overlay. The peer
  /// can start a relay probe, which still requires its own sealed response.
  final bool relayRecoverySuggested;

  /// This receiver's native audio pipeline estimate, for the peer to budget
  /// its outgoing video. Sent only inside the E2E-authenticated health body.
  /// It measures playout buffering, not acoustic end-to-end latency.
  final CallAudioPlayoutFeedback? audioPlayout;

  /// Whether this endpoint still permits a later P2P upgrade in this call.
  /// A settled relay fallback withdraws it; a failed candidate does not.
  /// Optional endpoint control repeated in health, ignored by older builds.
  final bool? p2pUpgradeAllowed;

  /// Current receiver readiness for v7 ephemeral health. Repeated only in
  /// authenticated health; protocol support alone does not prove a sender
  /// was successfully bound on this channel.
  final bool? compactHealthReady;

  /// Device fan-out (multi-device epic): the hex node id of the TRUE remote
  /// peer, present only on a copy relayed between two devices of one
  /// identity. A device that receives an offer forwards it to its siblings
  /// with this set to the caller, because the caller cannot address them:
  /// a foreign identity's instances are deliberately unaddressable from
  /// outside (InstanceRegistry entries carry no transport id).
  ///
  /// SECURITY: honored only when the wire-level sender is proven to be MY
  /// OWN device — otherwise any contact could ring this phone wearing an
  /// arbitrary caller's name. Enforced at the CallService boundary, not
  /// here; an additive `ob` key that old builds ignore.
  final String? onBehalfOf;

  /// Physical return address for this offer, supplied by the caller. A sibling
  /// that receives a forwarded offer can answer the caller before it has ever
  /// established its own session with that identity. Used only for direct
  /// calls; anonymous offers do not disclose a device address.
  final String? replyDevice;

  /// Optional capability on offers, independent of the media engine version.
  final bool supportsOfferCheck;
  final String? offerCheckToken;

  bool get isOfferCheckControl =>
      type == CallSignalType.offerCheck || type == CallSignalType.offerConfirmed;

  /// A bounded opaque nonce; ordinary call controls carry no such value.
  bool get validOfferCheckToken {
    final token = offerCheckToken;
    return token != null &&
        token.length == 36 &&
        RegExp(r'^[0-9a-f-]{36}$').hasMatch(token);
  }

  final int protocolVersion;

  /// Sender wall-clock (Unix ms) — for ring-timeout / stale-signal handling.
  final int? sentAtMs;

  /// Sender-local order for active capture and route state. It advances on
  /// the call's elapsed clock, not on calendar corrections. The original
  /// wall timestamp remains available for freshness/expiry and older peers.
  final int? stateOrderMs;

  bool get isOrderedStateControl =>
      type == CallSignalType.health ||
      type == CallSignalType.renegotiate ||
      type == CallSignalType.transportInfo;

  int? get stateStamp =>
      isOrderedStateControl ? stateOrderMs ?? sentAtMs : sentAtMs;

  /// Types accepted from the call-key-authenticated media control lane.
  /// A relay settlement carries only the committed route and upgrade consent.
  bool get isEphemeralCallControl {
    if (protocolVersion < kCallCompactHealthMinVersion ||
        onBehalfOf != null ||
        mediaKey != null ||
        reason != null ||
        relayRecoverySuggested) {
      return false;
    }
    if (type == CallSignalType.health) return true;
    return type == CallSignalType.transportInfo &&
        transport?.kind == CallTransportKind.relay &&
        transport?.relayNodeId == null &&
        transport?.p2pEndpoints == null &&
        sentAtMs != null &&
        p2pUpgradeAllowed != null &&
        media == null &&
        posture == null &&
        selectedEndpoint == null &&
        capture == null &&
        !mediaRepairRequested &&
        !videoRepairRequested &&
        audioPlayout == null &&
        compactHealthReady == null &&
        replyDevice == null;
  }

  bool get wantsAudio => media?.audio ?? false;
  bool get wantsVideo => media?.video ?? false;
  bool get wantsScreen => media?.screen ?? false;

  CallSignal copyWith({
    CallSignalType? type,
    CallMedia? media,
    CallPosture? posture,
    CallTransportProposal? transport,
    String? mediaKey,
    String? selectedEndpoint,
    CallEndReason? reason,
    CallMedia? capture,
    bool? mediaRepairRequested,
    bool? videoRepairRequested,
    bool? relayRecoverySuggested,
    CallAudioPlayoutFeedback? audioPlayout,
    bool? p2pUpgradeAllowed,
    bool? compactHealthReady,
    String? onBehalfOf,
    String? replyDevice,
    int? sentAtMs,
    int? stateOrderMs,
  }) => CallSignal(
    callId: callId,
    type: type ?? this.type,
    media: media ?? this.media,
    posture: posture ?? this.posture,
    transport: transport ?? this.transport,
    mediaKey: mediaKey ?? this.mediaKey,
    selectedEndpoint: selectedEndpoint ?? this.selectedEndpoint,
    reason: reason ?? this.reason,
    capture: capture ?? this.capture,
    mediaRepairRequested: mediaRepairRequested ?? this.mediaRepairRequested,
    videoRepairRequested: videoRepairRequested ?? this.videoRepairRequested,
    relayRecoverySuggested:
        relayRecoverySuggested ?? this.relayRecoverySuggested,
    audioPlayout: audioPlayout ?? this.audioPlayout,
    p2pUpgradeAllowed: p2pUpgradeAllowed ?? this.p2pUpgradeAllowed,
    compactHealthReady: compactHealthReady ?? this.compactHealthReady,
    onBehalfOf: onBehalfOf ?? this.onBehalfOf,
    replyDevice: replyDevice ?? this.replyDevice,
    supportsOfferCheck: supportsOfferCheck,
    offerCheckToken: offerCheckToken,
    protocolVersion: protocolVersion,
    sentAtMs: sentAtMs ?? this.sentAtMs,
    stateOrderMs: stateOrderMs ?? this.stateOrderMs,
  );

  Map<String, dynamic> toJson() => {
    'c': callId,
    'k': type.index,
    if (media != null && !media!.isEmpty) 'm': media!.toJson(),
    if (posture != null) 'p': posture!.index,
    if (transport != null) 't': transport!.toJson(),
    if (mediaKey != null) 'mk': mediaKey,
    if (selectedEndpoint != null) 'se': selectedEndpoint,
    if (reason != null) 'r': reason!.index,
    // Emitted even when every flag is false — unlike `m`, an EMPTY capture is
    // the whole point (mic off, camera off). Dropping it because it encodes to
    // `{}` would silently delete the one posture the peer most needs to see.
    if (capture != null) 'cm': capture!.toJson(),
    if (mediaRepairRequested) 'mr': true,
    if (videoRepairRequested) 'vr': true,
    if (relayRecoverySuggested) 'rh': true,
    if (audioPlayout != null) 'ap': audioPlayout!.toJson(),
    if (p2pUpgradeAllowed != null) 'pu': p2pUpgradeAllowed,
    if (compactHealthReady != null) 'hc': compactHealthReady,
    if (onBehalfOf != null) 'ob': onBehalfOf,
    if (replyDevice != null) 'rd': replyDevice,
    if (supportsOfferCheck) 'oc': true,
    if (offerCheckToken != null) 'ot': offerCheckToken,
    'v': protocolVersion,
    if (sentAtMs != null) 'ts': sentAtMs,
    if (stateOrderMs != null) 'so': stateOrderMs,
  };

  /// The string that goes in the `WireKind.callSignal` envelope body.
  String encode() => jsonEncode(toJson());

  static CallSignal? tryDecode(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map<String, dynamic>) return null;
      final callId = j['c'] as String?;
      if (callId == null || callId.isEmpty) return null;
      final type = _enumFromIndex(
        CallSignalType.values, j['k'], CallSignalType.unknown,
      );
      final order = j['so'];
      if (order != null &&
          (order is! int || order <= 0 || order > 9007199254740991 ||
              j['ts'] is! int ||
              (type != CallSignalType.health &&
               type != CallSignalType.renegotiate &&
               type != CallSignalType.transportInfo) ||
              j['ob'] != null)) {
        return null;
      }
      return CallSignal(
        callId: callId,
        type: type,
        media: j['m'] == null
            ? null
            : CallMedia.fromJson((j['m'] as Map).cast<String, dynamic>()),
        posture: j['p'] == null
            ? null
            : _enumFromIndex(CallPosture.values, j['p'], CallPosture.unknown),
        transport: j['t'] == null
            ? null
            : CallTransportProposal.fromJson(
                (j['t'] as Map).cast<String, dynamic>(),
              ),
        mediaKey: j['mk'] as String?,
        selectedEndpoint: j['se'] as String?,
        reason: j['r'] == null
            ? null
            : _enumFromIndex(
                CallEndReason.values,
                j['r'],
                CallEndReason.unknown,
              ),
        capture: j['cm'] == null
            ? null
            : CallMedia.fromJson((j['cm'] as Map).cast<String, dynamic>()),
        mediaRepairRequested: j['mr'] == true,
        videoRepairRequested: j['vr'] == true,
        relayRecoverySuggested: j['rh'] == true,
        audioPlayout: CallAudioPlayoutFeedback.fromJson(j['ap']),
        p2pUpgradeAllowed: j['pu'] is bool ? j['pu'] as bool : null,
        compactHealthReady: j['hc'] is bool ? j['hc'] as bool : null,
        onBehalfOf: j['ob'] as String?,
        replyDevice: j['rd'] as String?,
        supportsOfferCheck: j['oc'] == true,
        offerCheckToken: j['ot'] as String?,
        protocolVersion: (j['v'] as num?)?.toInt() ?? 1,
        sentAtMs: (j['ts'] as num?)?.toInt(),
        stateOrderMs: order as int?,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  String toString() =>
      'CallSignal(${type.name} call=$callId${media != null ? ' $media' : ''}'
      '${transport != null ? ' via ${transport!.kind.name}' : ''})';
}

/// Decode an enum by wire index, mapping out-of-range/missing to [fallback]
/// (the `.unknown` sentinel) so a newer peer's additions never throw.
T _enumFromIndex<T>(List<T> values, dynamic raw, T fallback) {
  if (raw is num) {
    final i = raw.toInt();
    if (i >= 0 && i < values.length) return values[i];
  }
  return fallback;
}
