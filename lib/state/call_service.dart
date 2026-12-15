import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:uuid/uuid.dart';

import '../core/log.dart';
import '../core/diagnostic_journal.dart';
import '../core/elapsed_clock.dart';
import '../core/ids.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/veil_transport.dart';
import '../domain/call.dart';
import '../domain/call_log.dart';
import '../domain/call_signal.dart';
import 'mac_media_permissions.dart';
import 'application_clock_provider.dart';
import 'messaging.dart';
import 'call_slot.dart';
import 'incoming_call_policy.dart';
import 'call_noise_suppression.dart';
import 'call_audio_feedback_schedule.dart';
import 'group_service_providers.dart';
import 'p2p_endpoint_service.dart';
import 'call_video_prompt.dart';
import 'p2p_policy_controller.dart';
import 'providers.dart';
import 'veil_call_media.dart';

const _uuid = Uuid();
Future<bool> _neverP2P(NodeId peer) async => false;

/// A local device a call can be pointed at.
///
/// `speaker` was missing until 2026-08-29, and its absence was not only a
/// missing menu: nothing in the app ever called `selectAudioOutput`, so on a
/// desktop where the user had not chosen an output by hand, playout was
/// started against whatever the engine defaulted to — and on Windows that is
/// no device at all. The engine has exposed
/// `veil_media_engine_list_audio_outputs` / `_select_audio_output` all along.
enum CallMediaDeviceKind { camera, microphone, speaker, screen, window }

CallMediaDeviceKind screenSourceDeviceKind(String nativeKind) =>
    nativeKind == 'window'
    ? CallMediaDeviceKind.window
    : CallMediaDeviceKind.screen;

/// A locally available capture device. IDs never leave this endpoint; call
/// signaling only carries the media set, not hardware details.
class CallMediaDevice {
  const CallMediaDevice({
    required this.id,
    required this.label,
    required this.kind,
    this.facing,
    this.selected = false,
    this.followsSystem = false,
  });

  final String id;
  final String label;
  final CallMediaDeviceKind kind;
  final String? facing;
  final bool selected;
  final bool followsSystem;
}

/// How long an unanswered call rings before it auto-ends (the caller's "no
/// answer" and the callee's "missed call").
/// 45 s covered the happy path but not this network's real control-plane
/// tail: when the first live send of the callee's `answer` is lost, the
/// durable copy arrives via the mailbox path (deposit → relay wake → drain),
/// which legitimately takes tens of seconds — the caller's dial timeout then
/// fired exactly as the callee accepted, tearing down a call both users
/// wanted (observed live 2026-07-17). 75 s spans the mailbox tail plus the
/// fast call-signal re-drive ladder, and is within ordinary telephony ring
/// times.
const Duration kCallRingTimeout = Duration(seconds: 75);

/// Once a call is connecting/active, each side sends a [CallSignalType.health]
/// heartbeat this often.
const Duration kCallHeartbeatInterval = Duration(seconds: 5);

/// A failed delivery probe must not replace the working relay or permanently
/// strand a call there. Retry after two heartbeat intervals, checking consent
/// and admission again. Every relay fallback requires fresh mutual readiness.
const Duration kCallP2PCandidateRetry = Duration(seconds: 10);

/// Retry a relay candidate whose end-to-end delivery could not be confirmed.
const Duration kCallRelayCandidateRetry = Duration(seconds: 5);

/// …and if NOTHING is heard from the peer for this long, the call is torn down
/// with [CallEndReason.timeout] — the peer vanished (crash, kill, network drop)
/// without a graceful `end`, so the UI must not hang on "in call" forever.
/// Generous vs the heartbeat interval (≈4 missed beats) so ordinary signaling
/// jitter over the durable channel never drops a still-live call.
const Duration kCallLivenessTimeout = Duration(seconds: 20);

/// Bound the local engine recheck before declaring a cached outage terminal.
const Duration kCallLivenessSnapshotTimeout = Duration(seconds: 2);

/// The callee can accept before the caller receives its durable answer. Until
/// the first post-connect signal or media packet comes back, allow the same
/// control-plane tail as ringing. Once the peer is confirmed, the normal
/// 20-second watchdog applies again.
const Duration kCallStartupLivenessTimeout = kCallRingTimeout;

/// A connected media engine should exchange RTP or RTCP even when speech is
/// quiet. If none arrives for this long while signaling is demonstrably alive,
/// ask the peer to refresh its outbound route. Repair must preserve onion for
/// either anonymous party; two direct parties may only fall back P2P → relay.
const Duration kCallMediaRepairAfter = Duration(seconds: 10);

/// Check the direct path after sustained receive silence. Established audio
/// has its own deadline: a live parent session does not prove delivery on the
/// independent audio connection. Unknown/startup audio keeps the normal grace.
/// A recent handover with confirmed reception can use the same audio deadline.
const Duration kCallDirectSessionSilence = Duration(seconds: 3);

const Duration _mediaWatchdogInterval = Duration(seconds: 1);

/// Maximum time call setup waits for endpoint exchange, dialing, and native
/// admission before falling back from a permitted direct route to relay.
const Duration kCallP2PSetupTimeout = Duration(seconds: 5);

/// Local metadata reads must finish well before the peer stops ringing.
const Duration kCallSetupLookupTimeout = Duration(seconds: 5);

/// How long call startup waits for the persisted replay cache.
const Duration _callHistoryRestoreTimeout = Duration(seconds: 5);

/// Submission of an offer or answer can finish after the dialog changed.
enum CallSetupResult { ignored, submitted, failed, busy, mediaStopping }

/// How long `media.start` may take before the call is torn down.
///
/// Audio comes up in well under a second. A camera, and above all a screen
/// capture, can sit on an OS consent dialog while the person reads it and
/// picks a window, which is why these two get their own budget — the 8 s that
/// fits audio would cut off a start that was going to succeed. Well inside
/// [kCallRingTimeout], so the peer is still ringing when this gives up.
const Duration kCallMediaStartTimeout = Duration(seconds: 8);
const Duration kCallVisualMediaStartTimeout = Duration(seconds: 30);

/// Pure transport negotiation: given both parties' postures (+ P2P consent and
/// reachability for the direct case), pick the media path per the design matrix.
/// **Anonymity is never sacrificed** — if EITHER side is anonymous the media
/// uses onion. When both sides are non-anonymous, direct P2P is preferred when
/// both consent and the peer is reachable; otherwise media uses a relay.
CallTransportKind negotiateCallTransport({
  required CallPosture local,
  required CallPosture peer,
  bool localConsentsP2P = false,
  bool peerConsentsP2P = false,
  bool peerReachable = false,
}) {
  final localAnon = local == CallPosture.anonymous;
  final peerAnon = peer == CallPosture.anonymous;
  if (localAnon || peerAnon) return CallTransportKind.onion;
  if (localConsentsP2P && peerConsentsP2P && peerReachable) {
    return CallTransportKind.p2p;
  }
  return CallTransportKind.relay;
}

typedef CallReceiveRepairRequest = ({
  Call call,
  Future<bool> Function() rebuild,
});

typedef CallCapturePermissions = ({
  String callId,
  MediaPermissionStatus? microphone,
  MediaPermissionStatus? camera,
});

/// Media-plane hook for the call FSM. Started when a call reaches
/// [CallStatus.connecting]; the FSM promotes to [CallStatus.active] once [start]
/// succeeds. Injected (nullable) so the control-plane FSM stays fully testable
/// without any media/native dependency — the real impl (VeilCallMediaController)
/// opens the veil media channel + drives the libwebrtc engine.
abstract class CallMediaController {
  /// Highest signaling/media protocol supported by the loaded native engine.
  /// A mobile package can carry an older media ABI than the Dart layer; in
  /// that case advertising v2 keeps both peers on the compatible relay path.
  int get signalProtocolVersion => kCallCompactHealthMinVersion - 1;

  /// Bring up the media session for [call] (open the veil media datagram
  /// channel + start the audio engine). Returns true if media is up.
  Future<bool> start(Call call);

  /// Input was unavailable at startup or a later unmute failed. Reflect the
  /// effective mute locally/to the peer until capture can successfully resume.
  bool get startedWithoutMicrophone => false;
  ValueListenable<CallCapturePermissions?>? get capturePermissions => null;

  void reportCapturePermission(
    String callId,
    MediaPermissionStatus status, {
    required bool camera,
  }) {}

  /// Call-scoped local input failure, e.g. a permission resolved after start.
  /// Producers must reject stale engine callbacks; the FSM also checks call id
  /// and current unavailable state so an old event cannot undo a working retry.
  Stream<String> get microphoneUnavailable => const Stream<String>.empty();

  /// A requested camera source failed to start. Audio/receive can stay live;
  /// the local and advertised capture posture must stop claiming a camera.
  bool get startedWithoutCamera => false;
  Stream<String> get cameraUnavailable => const Stream<String>.empty();

  /// The route the media engine actually opened. It must equal the negotiated
  /// route, except for the explicitly permitted direct P2P → non-onion relay
  /// fallback. Null until a channel is open.
  CallTransportKind? get activeTransport => null;

  /// Human-readable reason the active route uses relay instead of P2P, or null
  /// when relay was selected by policy. Surfaced by the transport badge so
  /// "relay" answers "why not p2p?".
  String? get transportFallbackReason => null;

  /// Tear down any running media session. Idempotent.
  Future<void> stop();

  /// Apply mic intent, or remember it while media is opening. False means the
  /// live native operation was refused; the UI must not announce it as applied.
  Future<bool> setMicMuted(bool muted) async => true;

  /// Enable/disable the local camera mid-call (start/stop capturing + sending
  /// video). No-op if no media session is running or the call has no video.
  Future<void> setCameraEnabled(bool enabled) async {}

  /// Remember the choice even while a screen share owns the capture source
  /// or a replacement media session is still opening.
  void updateCameraIntent(bool enabled) {}

  Future<List<CallMediaDevice>> listCameras() async => const [];
  Future<List<CallMediaDevice>> listMicrophones() async => const [];
  Future<List<CallMediaDevice>> listSpeakers() async => const [];
  Future<List<CallMediaDevice>> listScreens() async => const [];
  Future<bool> selectCamera(String id) async => false;
  Future<bool> selectMicrophone(String id) async => false;
  Future<bool> selectSpeaker(String id) async => false;
  Future<bool> selectScreen(String id) async => false;
  bool get screenCaptureAccessGranted => true;
  bool get screenCaptureConsentDeclined => false;
  bool requestScreenCaptureAccess() => true;

  /// Mount the video pipeline (send + receive) on the live session of a call
  /// that started audio-only — the mid-call audio→video upgrade. Does NOT
  /// start the camera; that stays behind [setCameraEnabled]. Returns false
  /// when there is no live session or no video backend.
  Future<bool> setVideoEnabled(bool enabled) async => false;

  /// Prepare the video pipeline for a peer's upgrade, without asking for
  /// access to the local camera.
  Future<bool> mountPeerVideo() => setVideoEnabled(true);

  /// Start/stop sharing the local screen as the call's video source (replaces
  /// the camera while on — single VP8 track). Returns false when this
  /// platform has no screen backend or capture can't start; a no-op false if
  /// no media session is running.
  Future<bool> setScreenShareEnabled(bool enabled) async => false;

  /// Emits when the OS revokes an active local screen-capture session (for
  /// example from Android's system sharing chip). The FSM folds that external
  /// stop back into local state and announces it to the peer.
  Stream<void> get screenShareStopped => const Stream<void>.empty();

  /// Local elapsed-clock timestamp of the last media packet from the peer
  /// (rx_pkts increased), or null if none yet / no media. The FSM treats this as
  /// proof of life for the liveness timeout: while the peer's media is flowing,
  /// the call is alive even if the (flakier) durable signaling heartbeat is
  /// delayed — signaling silence alone must not drop a call that's clearly up.
  DateTime? get lastMediaRxAt => null;

  bool get hasVideoReceiveTelemetry => false;
  DateTime? get lastVideoRxAt => null;
  bool get videoSendingPaused => false;

  /// Recheck this call's accepted media independently of its periodic cache.
  /// Null means unavailable; callers still apply the normal liveness deadline.
  Future<DateTime?> readLatestMediaRxAt() async => null;

  /// Whether the engine can measure accepted audio RTP independently of video
  /// and RTCP. Legacy engines keep the aggregate liveness behavior.
  bool get hasAudioReceiveTelemetry => false;
  DateTime? get lastAudioRxAt => null;

  /// Recheck accepted audio RTP at the engine before early path recovery.
  /// A periodic cached hint cannot confirm an outage after packets resume.
  /// A null result leaves the separate direct-session admission check in charge.
  Future<DateTime?> readLatestAudioRxAt() async => null;

  /// Start of the active receive path, including a route change that keeps
  /// the same media engine and receive counters.
  DateTime? get receiveSessionStartedAt => null;
  bool get isRepairingReceiveSession => false;

  /// The node or engine detected loss of local receive progress. Run the
  /// controller's rebuild under the call's network recovery lifecycle.
  Stream<CallReceiveRepairRequest> get localReceiveRepairRequests =>
      const Stream<CallReceiveRepairRequest>.empty();

  /// Call-key-authenticated state from this controller's current call only.
  /// Setup and terminal commands never use this optional, lossy carrier.
  Stream<CallSignal> get peerCallControl => const Stream<CallSignal>.empty();

  /// A fresh, authenticated request from the peer to probe the relay route.
  /// Each controller only emits observations for its current direct channel.
  Stream<Call> get peerRelayProbes => const Stream<Call>.empty();
  bool sendEphemeralCallControl(CallSignal signal) => false;
  bool get canReceiveEphemeralHealth => false;

  CallAudioPlayoutFeedback? get audioPlayoutFeedback => null;
  void observePeerAudioPlayout(CallAudioPlayoutFeedback feedback) {}

  /// Accepted capture posture, after the call/peer and timestamp checks.
  /// Intentional microphone silence must not be treated as a network outage.
  void observePeerAudioCapture(bool enabled) {}

  /// Rebuild/refresh the current outbound route after the peer reports
  /// end-to-end media silence. Implementations must preserve the negotiated
  /// route kind, be idempotent/rate-limited, and return whether media is usable.
  Future<bool> repairRoute() async => true;

  /// Probe a replacement for the live relay before rebinding the engine.
  /// A failed or superseded probe leaves the active channel in place.
  Future<bool> refreshRelayRoute({
    required Future<bool> Function() canCommit,
  }) async => false;

  /// Whether the answering device itself has an admitted native session.
  /// An identity may have another online device, which is insufficient for
  /// opening this call's direct media channel.
  Future<bool> isDirectPeerAdmitted(Call call) async => false;

  /// Read current LOCAL admission for the answering device, without dialing or
  /// consulting identity hints. Null means unavailable/unsupported, not closed.
  Future<bool?> currentDirectPeerAdmission(Call call) async => null;

  /// Follow a mutually safe mid-call route change between P2P and non-onion
  /// relay for two direct identities.
  /// Keep the live route while qualifying the candidate. If supplied, check
  /// [canCommit] inside the operation queue and again immediately before rebind.
  Future<bool> switchRoute(
    CallTransportKind transport, {
    Future<bool> Function()? canCommit,
  }) async => false;

  /// Non-sensitive live transport counters for diagnostics. Implementations
  /// must not include media bytes, keys, peer addresses, or cleartext.
  Map<String, Object?> get diagnostics => const {};
}

/// An app session can exist before its embedded node is available. If an
/// answer reaches that session, fail setup and release the call slot.
class _UnavailableCallMediaController extends CallMediaController {
  @override
  Future<bool> start(Call call) async => false;

  @override
  Future<void> stop() async {}
}

enum _PeerRelayWake { available, requested, used }

enum _LateP2PCheck { discover, reuseAdmission, admissionOnly }

enum _RelayRetryTrigger { overlay, timer, closedDirect }

/// The call-session state machine (control plane). One active call at a time.
/// Subscribes to [MessagingService.onCallSignal] for inbound offers/answers/…
/// and sends outbound signals via [MessagingService.sendCallSignal]. Media is
/// layered on via an optional [CallMediaController]: it starts when the call
/// reaches [CallStatus.connecting] and promotes the call to
/// [CallStatus.active].
class CallService {
  CallService(
    this._messaging, {
    DateTime Function()? now,
    DateTime Function()? elapsedNow,
    CallMediaController? media,
    CallSlot? callSlot,
    this.incomingPolicy,
    bool startMuted = false,
    Future<bool> Function(NodeId peer)? localAllowsP2P,
    Future<bool> Function(NodeId peer)? peerReachableForP2P,
    String? Function(NodeId peer)? p2pFallbackReason,
    Future<List<CallLogEntry>> Function()? loadFinishedCalls,
    Stream<int>? overlaySessions,
    Stream<void>? overlaySessionAdmissions,
    Stream<NetworkAttachment>? networkAttachments,
    int Function()? readNetworkChangeGeneration,
  }) : _now = now ?? DateTime.now,
       _elapsedNow = elapsedNow ?? now ?? startElapsedClock(),
       // ignore: prefer_initializing_formals — public `media:` param → private field.
       _media = media,
       // ignore: prefer_initializing_formals — public `callSlot:` → private field.
       _callSlot = callSlot,
       // ignore: prefer_initializing_formals — public `startMuted:` → private field.
       _startMuted = startMuted,
       _signalProtocolVersion =
           media?.signalProtocolVersion ?? kCallCompactHealthMinVersion - 1,
       _localAllowsP2P = localAllowsP2P ?? _neverP2P,
       _peerReachableForP2P = peerReachableForP2P ?? _neverP2P,
       // ignore: prefer_initializing_formals — public `p2pFallbackReason:` → private field.
       _p2pFallbackReason = p2pFallbackReason,
       // ignore: prefer_initializing_formals — public callback → private field.
       _loadFinishedCalls = loadFinishedCalls,
       // ignore: prefer_initializing_formals — public stream → private field.
       _overlaySessions = overlaySessions,
       // ignore: prefer_initializing_formals — public stream → private field.
       _overlaySessionAdmissions = overlaySessionAdmissions,
       // ignore: prefer_initializing_formals — public stream → private field.
       _networkAttachments = networkAttachments,
       // ignore: prefer_initializing_formals — public callback → private field.
       _readNetworkChangeGeneration = readNetworkChangeGeneration;

  final IncomingCallPolicy? incomingPolicy;
  final Stream<int>? _overlaySessions;
  StreamSubscription<int>? _overlaySessionsSub;
  final Stream<void>? _overlaySessionAdmissions;
  StreamSubscription<void>? _overlaySessionAdmissionsSub;
  final Stream<NetworkAttachment>? _networkAttachments;
  final int Function()? _readNetworkChangeGeneration;
  StreamSubscription<NetworkAttachment>? _networkAttachmentsSub;
  int _networkAttachmentGeneration = 0;
  // The OS observation precedes node IPC. The attachment stream also marks
  // when an outage or the successful IPC result reaches call recovery.
  (int, int?) get _networkObservationVersion =>
      (_networkAttachmentGeneration, _readNetworkChangeGeneration?.call());
  bool _networkOffline = false;
  int? _offlineOverlayAdmissionNetwork;
  DateTime? _localNetworkHandoverAt;
  ({String callId, int network, DateTime until})? _pendingHandoverHealth;
  int? _directLossReportedOnNetwork;
  int? _lastObservedOverlayAdmissionNetwork;
  int? _lastOverlaySessions;
  bool _overlaySessionLossObserved = false;
  bool _overlaySessionGrowthObserved = false;
  int _relayConnectionGeneration = 0;
  int? _lastOverlayAdmissionNetwork;
  // The stream can report an IPC acknowledgement of the same OS generation.
  int get _overlayAdmissionNetwork =>
      _readNetworkChangeGeneration?.call() ?? _networkAttachmentGeneration;
  Completer<bool>? _relayRebuildAdmission;

  final Future<List<CallLogEntry>> Function()? _loadFinishedCalls;
  Future<void>? _historyReady;

  final MessagingService _messaging;
  final DateTime Function() _now;
  // Shared with the media controller. Used only for process-local
  // intervals, never for signed wire timestamps or calendar history dates.
  final DateTime Function() _elapsedNow;
  DateTime? _callStartedElapsed;
  DateTime? _callConnectedElapsed;
  DateTime? _mediaStartedElapsed;
  int _lastLocalStateOrderMs = 0;
  bool _peerStateOrderSeen = false;
  DateTime get _callReceiveFloor =>
      _callConnectedElapsed ?? _callStartedElapsed ?? _elapsedNow();
  final CallMediaController? _media;
  ValueListenable<CallCapturePermissions?>? get capturePermissions =>
      _media?.capturePermissions;

  final CallSlot? _callSlot;
  final bool _startMuted;
  final int _signalProtocolVersion;
  final Future<bool> Function(NodeId peer) _localAllowsP2P;
  final Future<bool> Function(NodeId peer) _peerReachableForP2P;

  /// Short, address-free reason the P2P endpoint service last settled on relay
  /// for a peer (structured hole-punch stage). Folded into
  /// [transportFallbackReason] so `/call_state` and logs name the real cause;
  /// the UI badge still shows only its generic localized phrase.
  final String? Function(NodeId peer)? _p2pFallbackReason;

  // ---- device fan-out (multi-device epic) --------------------------------
  //
  // A caller cannot ring this identity's other devices itself: a foreign
  // identity's instances are unaddressable from outside (InstanceRegistry
  // entries carry no transport id — that is the deniability model). So the
  // device that RECEIVES the offer forwards it to its siblings, and every
  // signal a device sends onward to the remote peer speaks as the identity,
  // which is why the peer's (peer, callId) matching never notices which
  // device answered.

  /// This identity's OTHER devices (device transport ids). Null/empty on a
  /// single-device identity — fan-out then never runs.
  Future<List<NodeId>> Function()? ownSiblingDevices;

  /// Is [peer] a device of MY OWN identity (identity-document question)?
  /// Gate for honoring [CallSignal.onBehalfOf] — see the field's doc.
  Future<bool> Function(NodeId peer)? isOwnDevice;

  /// Call ids this device has finished with — ended here, or answered or
  /// declined on a sibling — and when.
  ///
  /// Every device of an identity now receives the caller's offer itself (an
  /// identity send is sealed per device), and each one also fans it out to
  /// the others. So one call reaches a device two or more times, and a copy
  /// can land AFTER the ring it belongs to is over. Measured on the stand: A
  /// declined at 47.501, and at 47.668 the copy B had fanned out arrived and
  /// A rang again, for a call its caller had already ended. An offer for an
  /// id in here is history, not a call.
  ///
  /// Also recorded when a sibling's "answered/declined elsewhere" arrives
  /// before this device's own copy of the offer, so that copy does not ring.
  final _finishedCalls = <(NodeId, String), DateTime>{};
  final _pendingOfferChecks = <(NodeId, String),
      ({CallSignal offer, String token, Timer timer})>{};
  // Sized above the retained 200-row journal, with headroom for hot entries.
  static const int _maxFinishedCalls = 256;

  void _rememberFinished(NodeId peer, String callId) {
    final key = (peer, callId);
    _finishedCalls.remove(key);
    if (_finishedCalls.length >= _maxFinishedCalls) {
      _finishedCalls.remove(_finishedCalls.keys.first);
    }
    _finishedCalls[key] = _elapsedNow();
  }

  /// An offer for this id would ring a call that is already over. Retain it
  /// through the whole admission window, including a caller whose timestamp
  /// is ahead by [_offerSkewAllowance]. Expiring at [_offerMaxAge] alone lets
  /// that already-finished offer ring again before its timestamp becomes stale.
  bool _isFinished(NodeId peer, String callId) {
    final key = (peer, callId);
    final at = _finishedCalls[key];
    if (at == null) return false;
    if (_elapsedNow().difference(at) > _offerMaxAge + _offerSkewAllowance) {
      _finishedCalls.remove(key);
      return false;
    }
    return true;
  }

  /// An offer older than this is history, not a call: durable re-drives
  /// deliver offers to devices that were offline for hours, and ringing them
  /// then would be a haunting. The mirrored call journal is the record for
  /// those. Comfortably past [kCallRingTimeout], so an offer still worth
  /// answering is never refused.
  ///
  /// It used to guard the RELAYED lane alone — the lane where one of my own
  /// devices forwards a caller's offer — while the durable re-drive this
  /// comment describes arrives on the DIRECT one. And the direct lane could
  /// not have been guarded anyway: nothing stamped an outgoing offer, so there
  /// was no age to compare. Both are fixed together, because either alone
  /// changes nothing.
  static const Duration _offerMaxAge = Duration(seconds: 90);

  /// Clock skew between two real devices, tolerated. Measured live: a
  /// sibling's relayed offer arrived age=-102ms and a gate written as
  /// `age.isNegative` silenced a third device's ring entirely. A stamp
  /// further in the future requires a live freshness confirmation when
  /// the peer supports it.
  static const Duration _offerSkewAllowance = Duration(seconds: 30);

  /// True when this offer is too old to ring for — or stamped absurdly far
  /// ahead. An offer with NO stamp cannot be judged: it comes from a peer
  /// built before offers were stamped, and refusing it would take that peer's
  /// calls away entirely, so it is admitted and said out loud.
  bool _offerIsStale(CallSignal sig, {required bool relayed}) {
    final at = sig.sentAtMs;
    if (at == null) {
      if (relayed) {
        // A relay is one of MY OWN devices; they move together, so an
        // unstamped one here is the anomaly the original gate refused.
        devLog(
          () =>
              'xVeil[call-sig]: relayed offer ${sig.callId} ignored — '
              'no timestamp to judge it by',
        );
        return true;
      }
      devLog(
        () =>
            'xVeil[call-sig]: offer ${sig.callId} carries no timestamp — '
            'admitted, but its age cannot be checked (peer predates stamping)',
      );
      return false;
    }
    final age = _now().difference(DateTime.fromMillisecondsSinceEpoch(at));
    if (age > _offerMaxAge || age < -_offerSkewAllowance) {
      devLog(
        () =>
            'xVeil[call-sig]: offer ${sig.callId} outside freshness window '
            '(age=${age.inSeconds}s, relayed=$relayed)',
      );
      return true;
    }
    return false;
  }

  // A timestamp which appears stale is not evidence that the caller's clock
  // is wrong. Ask the authenticated live caller before presenting the offer.
  // No slot, ringing state or durable work is created by an unanswered check.
  void _checkLiveOffer(NodeId peer, CallSignal offer) {
    final key = (peer, offer.callId);
    if (_disposed ||
        !offer.supportsOfferCheck ||
        _isFinished(peer, offer.callId) ||
        _current?.callId == offer.callId ||
        _pendingOfferChecks.containsKey(key) ||
        _pendingOfferChecks.length >= 16) {
      return;
    }
    final token = _uuid.v4();
    final timer = Timer(const Duration(seconds: 10), () {
      _pendingOfferChecks.remove(key);
    });
    _pendingOfferChecks[key] = (offer: offer, token: token, timer: timer);
    unawaited(_sendOfferCheck(peer, CallSignal(
      callId: offer.callId,
      type: CallSignalType.offerCheck,
      offerCheckToken: token,
    ), () => _pendingOfferChecks[key]?.token == token));
  }

  Future<void> _sendOfferCheck(NodeId peer, CallSignal signal,
      bool Function() current) async {
    try {
      await _sendCallSignal(peer, signal,
        admitHealth: () => !_disposed && current(),
      );
    } catch (_) {
      // A failed live control cannot authorize ringing.
    }
  }

  void _handleOfferCheck(NodeId peer, CallSignal signal) {
    if (_disposed ||
        !signal.validOfferCheckToken ||
        signal.onBehalfOf != null) {
      return;
    }
    final key = (peer, signal.callId);
    if (signal.type == CallSignalType.offerCheck) {
      bool dialing() {
        final call = _current;
        return call != null && call.isOutgoing &&
            call.status == CallStatus.dialing &&
            call.peer == peer && call.callId == signal.callId;
      }
      if (dialing()) {
        unawaited(_sendOfferCheck(peer, CallSignal(
          callId: signal.callId,
          type: CallSignalType.offerConfirmed,
          offerCheckToken: signal.offerCheckToken,
        ), dialing));
      }
      return;
    }
    final pending = _pendingOfferChecks[key];
    if (pending == null || pending.token != signal.offerCheckToken) return;
    _pendingOfferChecks.remove(key);
    pending.timer.cancel();
    if (!_isFinished(peer, signal.callId)) _onSignal(peer, pending.offer);
  }

  /// Give endpoint exchange and direct dialing a bounded setup window. The
  /// reachability probe keeps running after the timeout and can still warm a
  /// direct session for the next call.
  Future<bool> _peerReachableWithoutBlockingSignal(NodeId peer) =>
      Future.any<bool>([
        _probePeerReachability(peer),
        Future<bool>.delayed(kCallP2PSetupTimeout, () => false),
      ]);

  Future<bool> _probePeerReachability(NodeId peer) async {
    try {
      return await _peerReachableForP2P(peer);
    } catch (error) {
      devLog(
        () =>
            'xVeil[call-sig]: P2P reachability probe failed '
            'peer=${peer.short}: $error',
      );
      return false;
    }
  }

  final _changes = StreamController<Call?>.broadcast();
  void Function(NodeId, CallSignal)? _handler;
  Call? _current;
  Timer? _ringTimer;
  Timer? _heartbeatTimer;
  final _audioFeedbackSchedule = CallAudioFeedbackSchedule();
  Timer? _urgentAudioFeedbackTimer;
  Timer? _mediaWatchdogTimer;
  bool _mediaWatchdogCheckBusy = false;
  bool _directHandoverCheckPending = false;
  ({
    DateTime at,
    bool localNetworkChanged,
    int? failedProbeGeneration,
    bool probeRetrySpent,
  })?
  _relayHandover;
  ({
    int epoch,
    (int, int?) networkVersion,
    DateTime until,
    Completer<void> released,
  })?
  _relayHandoverProbe;
  StreamSubscription<void>? _screenShareStoppedSub;
  StreamSubscription<String>? _microphoneUnavailableSub;
  int _microphoneOperationEpoch = 0;
  StreamSubscription<String>? _cameraUnavailableSub;
  int _cameraOperationEpoch = 0;
  int _cameraSelectionEpoch = 0;
  StreamSubscription<CallSignal>? _peerCallControlSub;
  StreamSubscription<Call>? _peerRelayProbeSub;
  StreamSubscription<CallReceiveRepairRequest>? _localReceiveRepairSub;
  DateTime? _lastRegularHealthAt;
  DateTime? _peerCompactReadyUntil;
  int? _lastPeerCompactHealthAtMs;
  DateTime? _lastPeerSignalAt;
  static const _maxPeerHealthTimestamps = 64;
  final _peerHealthTimestamps = <int>{};
  int? _lastPeerHealthAtMs;
  int? _lastAppliedPeerRepairAtMs;
  DateTime? _peerAudioExpectedSince;
  DateTime? _peerVideoExpectedSince;
  DateTime? _lastVideoRepairAt;
  DateTime? _peerMediaResumedAt;
  bool _peerConfirmedAfterConnect = false;
  bool _started = false;

  /// A callee may discover that P2P is unusable immediately after accepting
  /// and send `transportInfo(relay)` before its durable `answer` reaches the
  /// caller. Keep that safe downgrade until the answer proves both parties are
  /// direct; otherwise an out-of-order signal would be silently lost and the
  /// two media engines would open different routes.
  String? _pendingRelayCallId;
  NodeId? _pendingRelayPeer;
  int? _pendingRelayAtMs;
  CallTransportKind? _outgoingProposal;
  bool _directSessionUnavailable = false;
  Completer<void>? _pendingSetupSettlement;
  int _mediaOperationEpoch = 0;
  Object? _livenessProbeToken;
  ({int epoch, (int, int?) networkVersion, DateTime until})? _mediaRepair;
  ({
    NodeId peer,
    String callId,
    bool rebuilding,
    DateTime livenessUntil,
    Future<void> future,
  })?
  _relayFallbackFlight;
  bool get _relayRebuildInProgress =>
      _relayRebuildAdmission != null ||
      _relayFallbackFlight?.rebuilding == true;
  ({
    String callId,
    DateTime failedAt,
    DateTime until,
    DateTime? preservedRetryAt,
    ({DateTime until, Completer<void> released})? handoverLiveness,
  })?
  _relayCandidateRetry;
  Timer? _relayCandidateRetryTimer;
  var _peerRelayWake = _PeerRelayWake.available;
  var _peerDirectLossWake = _PeerRelayWake.available;
  bool _closedDirectRetrySpent = false;

  // Consent is captured from BOTH original offer/answer proposals, before a
  // temporary route failure changes the active transport. A direct posture
  // alone never authorizes a later P2P upgrade.
  bool _lateP2PConsent = false;
  bool _lateP2PLocalReady = false;
  (int, int?)? _lateP2PPeerReadyNetwork;
  bool get _lateP2PPeerReady => _lateP2PPeerReadyNetwork != null;
  bool _lateP2PPeerActive = false;
  bool _lateP2PNeedsDatedReadiness = false;
  int _lastPeerRouteHealthAtMs = 0;
  bool _lateP2PAttempted = false;
  _LateP2PCheck? _lateP2PCheckInFlight;
  bool get _lateP2PBusy => _lateP2PCheckInFlight != null;
  ({DateTime at, bool allowAdmissionWake})? _lateP2PRetry;
  Timer? _lateP2PRetryTimer;
  DateTime? _lastEarlyDirectTrialAt;
  DateTime? _lateP2PActivatedAt;
  int _lateP2PGeneration = 0;
  CallP2PUpgradeStage? _lastP2PUpgradeStage;
  Object? _pendingDirectReadiness;
  void Function()? _onLateP2PAdmission;

  _LateP2PCheck? _retireLateP2PCheck() {
    final retired = _lateP2PCheckInFlight;
    _lateP2PGeneration++;
    _lateP2PCheckInFlight = null;
    final wake = _onLateP2PAdmission;
    _onLateP2PAdmission = null;
    // A pending discovery or IPC read can settle without waiting for the
    // old operation. Its response cannot clear a newer check's ownership.
    wake?.call();
    return retired;
  }

  void _resetLateP2P() {
    _cancelRelayCandidateRetry();
    _relayFallbackFlight = null;
    _peerRelayWake = _PeerRelayWake.available;
    _peerDirectLossWake = _PeerRelayWake.available;
    _closedDirectRetrySpent = false;
    _retireLateP2PCheck();
    _lateP2PConsent = false;
    _lateP2PLocalReady = false;
    _lateP2PPeerReadyNetwork = null;
    _lateP2PPeerActive = false;
    _lateP2PNeedsDatedReadiness = false;
    _lastPeerRouteHealthAtMs = 0;
    _lateP2PAttempted = false;
    _pendingDirectReadiness = null;
    _lateP2PRetry = null;
    _lateP2PRetryTimer?.cancel();
    _lateP2PRetryTimer = null;
    _lastEarlyDirectTrialAt = null;
    _lateP2PActivatedAt = null;
    _lastP2PUpgradeStage = null;
  }

  void _rearmP2PAfterRelay({
    required bool allowAdmissionWake,
    bool keepCurrentPeerReadiness = false,
  }) {
    _retireLateP2PCheck();
    _lateP2PLocalReady = false;
    if (!keepCurrentPeerReadiness ||
        _networkOffline ||
        _lateP2PPeerReadyNetwork != _networkObservationVersion) {
      _lateP2PPeerReadyNetwork = null;
    }
    _lateP2PPeerActive = false;
    _lateP2PNeedsDatedReadiness = true;
    _lateP2PAttempted = false;
    _pendingDirectReadiness = null;
    _scheduleLateP2PRetry(allowAdmissionWake: allowAdmissionWake);
    // Keep the direct activation time until relay actually commits. A failed
    // relay candidate can leave direct live; fresh peer relay health must still
    // be able to request a later fallback. _set clears the time on relay commit.
  }

  void _deferLateP2PCandidate(Call call) {
    _lateP2PAttempted = false;
    _lateP2PLocalReady = false;
    _lateP2PPeerReadyNetwork = null;
    _pendingDirectReadiness = null;
    _scheduleLateP2PRetry();
    // A concurrent peer fallback agrees with our surviving relay. There is
    // no committed direct route to undo and no reason to revoke mutual consent.
    if (_pendingRelayCallId == call.callId && _pendingRelayPeer == call.peer) {
      _pendingRelayCallId = null;
      _pendingRelayPeer = null;
      _pendingRelayAtMs = null;
    }
  }

  void _scheduleLateP2PRetry({bool allowAdmissionWake = false}) {
    final now = _elapsedNow();
    final lastEarlyTrial = _lastEarlyDirectTrialAt;
    _lateP2PRetry = (
      at: now.add(kCallP2PCandidateRetry),
      // After a rejected candidate or a quick second fallback, keep the
      // ordinary retry window even when more admissions arrive.
      allowAdmissionWake:
          allowAdmissionWake &&
          (lastEarlyTrial == null ||
              now.difference(lastEarlyTrial) >= kCallP2PCandidateRetry),
    );
    _lateP2PRetryTimer?.cancel();
    // Readiness received during the cooldown can already satisfy the peer
    // side. Check at expiration even when the next heartbeat is still far off.
    _lateP2PRetryTimer = Timer(kCallP2PCandidateRetry, () {
      _lateP2PRetryTimer = null;
      if (_current?.transport == CallTransportKind.relay) {
        unawaited(_checkLateP2P());
      }
    });
  }

  void _resumeLateP2PAfterRelay(int connections, {bool allowDiscovery = false}) {
    final retry = _lateP2PRetry;
    if (allowDiscovery && (retry == null || !_elapsedNow().isBefore(retry.at))) {
      unawaited(_checkLateP2P());
    } else if (_lateP2PPeerReadyNetwork == _networkObservationVersion ||
        _hasCurrentRelayAdmissionSince(connections)) {
      unawaited(_checkLateP2P(_LateP2PCheck.admissionOnly));
    }
  }

  bool _canUpgradeP2P(Call c) =>
      !_disposed &&
      _lateP2PConsent &&
      c.status == CallStatus.active &&
      c.localPosture == CallPosture.direct &&
      c.peerPosture == CallPosture.direct &&
      _signalProtocolVersion >= kCallLateP2PUpgradeMinVersion &&
      (c.peerProtocolVersion ?? 1) >= kCallLateP2PUpgradeMinVersion;

  void _reportP2PUpgrade(Call c, CallP2PUpgradeStage stage) {
    if (!kDiagnosticReportEnabled ||
        c.status != CallStatus.active ||
        c.transport != CallTransportKind.relay ||
        _lastP2PUpgradeStage == stage) {
      return;
    }
    _lastP2PUpgradeStage = stage;
    diagnosticJournal.record(
      DiagnosticEvent.callP2PUpgrade,
      values: {DiagnosticMetric.state: stage.index},
    );
  }

  Future<bool> _discoverLateDirectSession(
    NodeId identity,
    int lastAdmission, {
    required Future<bool> Function() readDirectAdmission,
    required bool Function() isCurrent,
  }) async {
    final result = Completer<bool>();
    var checking = false;
    var discoveryMissed = false;

    void complete(bool admitted) {
      if (!result.isCompleted) result.complete(admitted);
    }

    Future<void> checkRegistration() async {
      if (checking) return;
      checking = true;
      try {
        while (!result.isCompleted &&
            isCurrent() &&
            _hasCurrentRelayAdmissionSince(lastAdmission)) {
          lastAdmission = _relayConnectionGeneration;
          // An overlay event can name an unrelated connection. Use it only
          // to read the actual answering device, coalescing a new burst
          // until the current read finishes.
          final admitted = await readDirectAdmission();
          if (admitted && !result.isCompleted && isCurrent()) {
            devLog(
              () =>
                  'xVeil[call-media]: direct session admitted during endpoint discovery',
            );
            complete(true);
          }
        }
      } finally {
        checking = false;
        if (discoveryMissed) complete(false);
      }
    }

    void wake() {
      if (!isCurrent()) {
        // A registration on the new network must not wait for the old
        // discovery or its in-flight admission read to return.
        complete(false);
      } else {
        unawaited(checkRegistration());
      }
    }
    _onLateP2PAdmission = wake;
    final timeout = Timer(kCallP2PSetupTimeout, () => complete(false));
    try {
      unawaited(
        _probePeerReachability(identity).then((reachable) {
          if (reachable || !checking) {
            complete(reachable);
          } else {
            // Discovery can miss an already registered device. Let the exact
            // device read settle within the same deadline.
            discoveryMissed = true;
          }
        }),
      );
      wake(); // Admission may have arrived during the initial status read.
      return await result.future;
    } finally {
      timeout.cancel();
      if (identical(_onLateP2PAdmission, wake)) {
        _onLateP2PAdmission = null;
      }
    }
  }

  /// A readiness signal is encrypted endpoint control. The original relay
  /// keeps carrying media until BOTH endpoints have admitted a direct session.
  /// Heartbeats repeat readiness until the peer confirms its active direct
  /// route, so one lost signal cannot strand one side. Older peers omit that
  /// confirmation and keep the existing retry behavior.
  Future<void> _checkLateP2P([
    _LateP2PCheck check = _LateP2PCheck.discover,
  ]) async {
    final c = _current;
    final media = _media;
    final retry = _lateP2PRetry;
    final early = retry != null && _elapsedNow().isBefore(retry.at);
    if (c == null || media == null || _lateP2PBusy) return;
    final deferred = switch (c) {
      _ when _networkOffline => CallP2PUpgradeStage.offline,
      _ when !_canUpgradeP2P(c) => CallP2PUpgradeStage.upgradeNotAllowed,
      _
          when _mediaRepair?.epoch == _mediaOperationEpoch ||
              _relayHandoverProbe?.epoch == _mediaOperationEpoch ||
              _relayFallbackFlight != null ||
              _relayRebuildAdmission != null =>
        CallP2PUpgradeStage.routeOperationInProgress,
      _
          when early &&
              (!retry.allowAdmissionWake ||
                  check != _LateP2PCheck.admissionOnly) =>
        CallP2PUpgradeStage.retryCooldown,
      _
          when media.isRepairingReceiveSession ||
              (!_lateP2PLocalReady && _lateP2PAttempted) =>
        CallP2PUpgradeStage.routeOperationInProgress,
      _ => null,
    };
    if (deferred != null) {
      _reportP2PUpgrade(c, deferred);
      return;
    }
    if ((c.transport == CallTransportKind.p2p && _lateP2PPeerActive) ||
        (c.transport != CallTransportKind.relay &&
            !_lateP2PLocalReady &&
            !_lateP2PPeerReady)) {
      return;
    }
    final generation = _lateP2PGeneration;
    final networkVersion = _networkObservationVersion;
    var epoch = _mediaOperationEpoch;
    int? admissionAtCheck;
    _lateP2PCheckInFlight = check;
    // Keep scheduled discovery if an early read finds no direct session.
    if (!early) {
      _lateP2PRetryTimer?.cancel();
      _lateP2PRetryTimer = null;
    }
    bool stillCurrent() =>
        generation == _lateP2PGeneration &&
        epoch == _mediaOperationEpoch &&
        _current?.callId == c.callId &&
        _current?.peer == c.peer &&
        _current?.peerDevice == c.peerDevice &&
        _current?.status == CallStatus.active;
    // A native network notification and the resulting attachment event can
    // straddle admission. Keep their validity separate from call ownership,
    // which still settles a rejected candidate on the surviving relay.
    bool sameNetwork() =>
        stillCurrent() &&
        !_networkOffline &&
        networkVersion == _networkObservationVersion;

    void report(CallP2PUpgradeStage stage) {
      if (stillCurrent()) _reportP2PUpgrade(c, stage);
    }

    Future<bool> readOnCurrentNetwork(Future<bool> Function() read) async {
      admissionAtCheck = _relayConnectionGeneration;
      final retired = Completer<bool>();
      void onAdmission() {
        // The read cannot move media. The retry can check the new network
        // without waiting for this old IPC response or its timeout.
        if (!sameNetwork() && !retired.isCompleted) retired.complete(false);
      }

      _onLateP2PAdmission = onAdmission;
      try {
        return await Future.any([read(), retired.future]);
      } finally {
        if (identical(_onLateP2PAdmission, onAdmission)) {
          _onLateP2PAdmission = null;
        }
      }
    }

    try {
      // A forked answer binds media to its device, while contact policy and
      // endpoint discovery still belong to the authenticated identity.
      if (!await _localAllowsP2P(c.mediaIdentity) ||
          !sameNetwork() ||
          !_lateP2PConsent) {
        report(
          sameNetwork() && _lateP2PConsent
              ? CallP2PUpgradeStage.localPolicyRefused
              : CallP2PUpgradeStage.superseded,
        );
        return;
      }
      if (!_lateP2PLocalReady && check != _LateP2PCheck.admissionOnly) {
        Future<bool> readDirectAdmission() async {
          try {
            return await media.currentDirectPeerAdmission(c) == true;
          } catch (_) {
            return false;
          }
        }

        final lastAdmission = _relayConnectionGeneration;
        final alreadyAdmitted =
            (_lateP2PNeedsDatedReadiness ||
                check == _LateP2PCheck.reuseAdmission) &&
            await readOnCurrentNetwork(readDirectAdmission);
        if (!sameNetwork() || !_lateP2PConsent) return;
        // After a network handover the answering device can already have a
        // new admitted session while endpoint discovery still waits on stale
        // ads or a previous refresh. It needs no new discovery. This local
        // snapshot does not authorize the handover: keep the fresh exact-device
        // admission, both consent checks and sealed route qualification below.
        if (alreadyAdmitted) {
          devLog(
            () =>
                'xVeil[call-media]: recovered direct session already admitted; '
                'endpoint refresh not needed',
          );
        } else {
          report(CallP2PUpgradeStage.waitingForDiscovery);
          admissionAtCheck = lastAdmission;
          final reachable = await _discoverLateDirectSession(
            c.mediaIdentity,
            lastAdmission,
            readDirectAdmission: readDirectAdmission,
            isCurrent: () => sameNetwork() && _lateP2PConsent,
          );
          if (!sameNetwork() || !_lateP2PConsent) {
            report(CallP2PUpgradeStage.superseded);
            return;
          }
          if (!reachable) {
            report(CallP2PUpgradeStage.peerUnreachable);
            return;
          }
        }
      }
      // Admission can disappear between heartbeats while we await the peer.
      // Withdraw local readiness before announcing or opening a stale route.
      Future<bool> readRequiredAdmission() => media.isDirectPeerAdmitted(c);
      final beforeRequiredRead = _relayConnectionGeneration;
      var admitted = await readOnCurrentNetwork(readRequiredAdmission);
      if (!admitted &&
          sameNetwork() &&
          _lateP2PConsent &&
          _hasCurrentRelayAdmissionSince(beforeRequiredRead)) {
        // A negative snapshot can precede the registration even if its IPC
        // response arrives later. Coalesce the intervening hints into one read.
        admitted = await readOnCurrentNetwork(readRequiredAdmission);
      }
      if (!sameNetwork()) return;
      admissionAtCheck = null;
      if (!admitted || !_lateP2PConsent) {
        _lateP2PLocalReady = false;
        report(
          _lateP2PConsent
              ? CallP2PUpgradeStage.directSessionNotAdmitted
              : CallP2PUpgradeStage.superseded,
        );
        return;
      }
      if (!await _localAllowsP2P(c.mediaIdentity) ||
          !sameNetwork() ||
          !_lateP2PConsent) {
        report(
          sameNetwork() && _lateP2PConsent
              ? CallP2PUpgradeStage.localPolicyRefused
              : CallP2PUpgradeStage.superseded,
        );
        return;
      }
      _lateP2PLocalReady = true;
      _announceCallRoute(c, CallTransportKind.p2p);
      if (!sameNetwork() ||
          !_lateP2PPeerReady ||
          _lateP2PAttempted ||
          _current?.transport != CallTransportKind.relay) {
        if (!_lateP2PPeerReady) {
          report(CallP2PUpgradeStage.waitingForPeerReadiness);
        }
        return;
      }
      report(CallP2PUpgradeStage.qualifyingCandidate);
      _lateP2PAttempted = true;
      if (early && _elapsedNow().isBefore(retry.at)) {
        _lastEarlyDirectTrialAt = _elapsedNow();
        devLog(() => 'xVeil[call-media]: checking direct before retry deadline');
      }
      epoch = ++_mediaOperationEpoch;
      final ok = await media.switchRoute(
        CallTransportKind.p2p,
        canCommit: () async {
          if (!sameNetwork() || !_lateP2PConsent) return false;
          final allowed = await _localAllowsP2P(c.mediaIdentity);
          if (!sameNetwork() || !_lateP2PConsent) return false;
          if (!allowed) {
            _lateP2PConsent = false;
            _lateP2PLocalReady = false;
            _lateP2PPeerReadyNetwork = null;
          }
          return allowed;
        },
      );
      if (!stillCurrent()) return;
      final cur = _current!;
      if (ok && media.activeTransport == CallTransportKind.p2p) {
        report(CallP2PUpgradeStage.active);
        _lateP2PRetry = null;
        _lateP2PRetryTimer?.cancel();
        _lateP2PRetryTimer = null;
        _directSessionUnavailable = false;
        _set(cur.copyWith(transport: CallTransportKind.p2p));
        devLog(
          () => 'xVeil[call-media]: late direct route active call=${c.callId}',
        );
      } else {
        report(CallP2PUpgradeStage.candidateRejected);
        if (media.activeTransport == CallTransportKind.relay) {
          // An unconfirmed candidate leaves the old engine/channel untouched.
          // A transient loss or newly admitted route can recover later.
          _deferLateP2PCandidate(cur);
          _announceCallRoute(cur, CallTransportKind.relay);
        } else {
          _lateP2PConsent = false;
          _lateP2PLocalReady = false;
          unawaited(
            _sendControl(
              c.peer,
              c.callId,
              CallSignalType.end,
              CallEndReason.error,
            ),
          );
          _end(CallEndReason.error, origin: CallEndOrigin.routeHandoverFailure);
        }
      }
      if (stillCurrent() &&
          _pendingRelayCallId == c.callId &&
          _pendingRelayPeer == c.peer) {
        _pendingRelayCallId = null;
        _pendingRelayPeer = null;
        _pendingRelayAtMs = null;
        await _followRelayFallback(c.peer, c.callId);
      }
    } catch (error) {
      report(CallP2PUpgradeStage.failed);
      devLog(() => 'xVeil[call-media]: late direct route failed: $error');
      if (stillCurrent() && _lateP2PAttempted) {
        if (media.activeTransport == CallTransportKind.relay) {
          _deferLateP2PCandidate(_current!);
          _announceCallRoute(_current!, CallTransportKind.relay);
        } else {
          _lateP2PConsent = false;
          _lateP2PLocalReady = false;
          // A lost old channel still needs the guarded recovery path.
          await _followRelayFallback(c.peer, c.callId);
          if (stillCurrent()) {
            _announceCallRoute(_current!, CallTransportKind.relay);
          }
        }
      }
    } finally {
      if (generation == _lateP2PGeneration) {
        _lateP2PCheckInFlight = null;
        final admission = admissionAtCheck;
        if (early &&
            retry == _lateP2PRetry &&
            !_elapsedNow().isBefore(retry.at) &&
            stillCurrent() &&
            _current?.transport == CallTransportKind.relay) {
          // The deadline can ring while an early device read is outstanding.
          unawaited(_checkLateP2P());
        } else if (admission != null &&
            stillCurrent() &&
            networkVersion != _networkObservationVersion &&
            _hasCurrentRelayAdmissionSince(admission) &&
            _current?.transport == CallTransportKind.relay) {
          unawaited(
            _checkLateP2P(
              check == _LateP2PCheck.admissionOnly
                  ? check
                  : _LateP2PCheck.reuseAdmission,
            ),
          );
        }
      }
    }
  }

  /// Sender state order of the newest peer renegotiate applied to the current call —
  /// re-drives and out-of-order deliveries fold strictly-newer (an old
  /// re-driven media set must never regress a newer one). Reset per call.
  int _lastRenegotiateAtMs = 0;

  /// The latest visual offer can arrive before audio startup finishes. The
  /// mount token admits one operation at a time for the current call.
  ({int sentAtMs, CallMedia media})? _pendingPeerVideo;
  Object? _peerVideoMount;
  int _lastTransportInfoAtMs = 0;

  /// The single active (or just-ended) call, or null when idle.
  Call? get current => _current;
  Map<String, Object?> get mediaDiagnostics => _media?.diagnostics ?? const {};

  /// Why relay is in use despite locally permitted P2P. The media controller
  /// owns late route failures; the FSM owns an initially unavailable direct
  /// session — enriched with the P2P endpoint service's structured stage
  /// (no addresses) so `/call_state` and logs name the real cause. Policy-
  /// denied and anonymous calls deliberately return null.
  String? get transportFallbackReason {
    final mediaReason = _media?.transportFallbackReason;
    if (mediaReason != null) return mediaReason;
    final c = _current;
    if (c != null &&
        c.transport == CallTransportKind.relay &&
        _directSessionUnavailable) {
      return _p2pFallbackReason?.call(c.mediaIdentity) ??
          'direct session unavailable';
    }
    return null;
  }

  /// Emits on every FSM transition, and null when the call slot clears.
  Stream<Call?> get changes => _changes.stream;

  CallPosture get _localPosture => _messaging.isAnonymousIdentity
      ? CallPosture.anonymous
      : CallPosture.direct;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    final admissions = _overlaySessionAdmissions;
    if (admissions == null) {
      _overlaySessionsSub = _overlaySessions?.listen(
        _observeOverlaySessions,
        onError: (Object _) {},
      );
    } else {
      _overlaySessionAdmissionsSub = admissions.listen(
        (_) => _noteOverlayConnectivity('overlay session admitted'),
        onError: (Object _) {},
      );
    }
    _networkAttachmentsSub = _networkAttachments?.listen((attachment) {
      if (_disposed) return;
      _networkAttachmentGeneration++;
      final wasOffline = _networkOffline;
      _networkOffline = attachment == NetworkAttachment.offline;
      final network = _overlayAdmissionNetwork;
      final offlineNetwork = _offlineOverlayAdmissionNetwork;
      _offlineOverlayAdmissionNetwork = _networkOffline ? network : null;
      final call = _current;
      if (call == null || call.status != CallStatus.active) return;
      if (_networkOffline) {
        _pendingHandoverHealth = null;
        _relayHandover = null;
        // A relay rebuild may already be in flight when the interface drops.
        _localNetworkHandoverAt = call.transport == CallTransportKind.relay
            ? _elapsedNow()
            : null;
        return;
      }
      if (wasOffline) {
        if (network != offlineNetwork &&
            network == _lastObservedOverlayAdmissionNetwork) {
          _applyOverlayAdmission(
            network,
            'overlay connectivity observed before network notification',
          );
        } else if (_relayCandidateRetryTimer == null) {
          // The timer may have expired during the outage. Keep its retry for
          // this call and do not advance a deadline that is still pending.
          _wakeDeferredRelay(
            call.peer,
            call.callId,
            trigger: _RelayRetryTrigger.timer,
          );
        }
      }
      final relay = call.transport == CallTransportKind.relay;
      if (!relay && !_isActiveDirectCall(call)) return;
      final at = _localNetworkHandoverAt = _elapsedNow();
      // Route settlement clears the media observation, but it can happen
      // before the overlay admits the first session on this network.
      _pendingHandoverHealth = (
        callId: call.callId,
        network: network,
        until: at.add(kCallLivenessTimeout),
      );
      _announceHandoverHealth();
      if (relay) {
        // The rebuild can have released its old channel already.
        if (_media?.activeTransport != CallTransportKind.relay) return;
        // Relay can survive as the selected transport while its local network
        // changes. Use the same receive guard as a newly committed relay.
        _relayHandover = (
          at: at,
          localNetworkChanged: true,
          failedProbeGeneration: null,
          probeRetrySpent: false,
        );
        devLog(() => 'xVeil[call-media]: local network handover on relay');
        return;
      }
      // A route operation can still be running when the network changes.
      // Keep the observation for the watchdog once it can inspect the route.
      if (_mediaWatchdogCheckBusy) {
        _directHandoverCheckPending = true;
      } else {
        unawaited(_checkLostDirectSession(call));
      }
    }, onError: (Object _) {});
    if (_loadFinishedCalls == null && incomingPolicy == null) {
      _attachWireHandler();
    } else {
      // Try to load the replay cache before receiving offers. Messaging
      // keeps early signals available for retry while no handler is attached.
      _historyReady = _restoreHistoryAndAttach();
    }
    _localReceiveRepairSub = _media?.localReceiveRepairRequests.listen((request) {
      final call = request.call;
      if (_current?.peerDevice != call.peerDevice) return;
      unawaited(
        _repairMediaRoute(call.peer, call.callId, localRebuild: request.rebuild),
      );
    });
    _peerCallControlSub = _media?.peerCallControl.listen((signal) {
      final call = _current;
      if (_disposed ||
          call == null ||
          !call.isLive ||
          call.callId != signal.callId ||
          !signal.isEphemeralCallControl ||
          (signal.type == CallSignalType.transportInfo &&
              (call.status != CallStatus.active ||
                  call.localPosture != CallPosture.direct ||
                  call.peerPosture != CallPosture.direct)) ||
          (call.peerProtocolVersion ?? 1) < kCallCompactHealthMinVersion) {
        return;
      }
      if (signal.type == CallSignalType.transportInfo) {
        devLog(() => 'xVeil[call-media]: relay settlement received on media');
      }
      _onSignal(call.peer, signal);
    });
    _peerRelayProbeSub = _media?.peerRelayProbes.listen((owner) {
      final call = _current;
      if (call != null &&
          call.callId == owner.callId &&
          call.peer == owner.peer &&
          call.peerDevice == owner.peerDevice) {
        _requestRelayOnPeerPathLoss(call, fromProbe: true);
      }
    });
    _screenShareStoppedSub = _media?.screenShareStopped.listen((_) {
      if (_current?.screenOn == true) {
        unawaited(_setScreenShareEnabled(false, observedStop: true));
      }
    });
    _microphoneUnavailableSub = _media?.microphoneUnavailable.listen((callId) {
      final call = _current;
      if (_disposed ||
          call == null ||
          !call.isLive ||
          call.callId != callId ||
          !_media.startedWithoutMicrophone) {
        return;
      }
      // Invalidate an earlier pending toggle even if its optimistic UI already
      // says off: a later false result must not restore an obsolete mic-on.
      ++_microphoneOperationEpoch;
      _set(call.copyWith(micOn: false));
      unawaited(_announceCapture());
    });
    _cameraUnavailableSub = _media?.cameraUnavailable.listen((callId) {
      final call = _current;
      if (_disposed ||
          call == null ||
          !call.isLive ||
          call.callId != callId ||
          !call.cameraOn ||
          !_media.startedWithoutCamera) {
        return;
      }
      ++_cameraOperationEpoch;
      _media.updateCameraIntent(false);
      _set(call.copyWith(cameraOn: false));
      unawaited(_announceCapture());
    });
  }

  void _attachWireHandler() {
    if (_disposed) return;
    _handler = _onWireSignal;
    _messaging.onCallSignal = _handler;
    _messaging.acceptsCallDeviceSignal = _acceptsCallDeviceSignal;
  }

  Future<void> _restoreHistoryAndAttach() async {
    if (incomingPolicy != null) await incomingPolicy!.ready;
    if (_disposed) return;
    if (_loadFinishedCalls == null) {
      _attachWireHandler();
      return;
    }
    try {
      final rows = await _loadFinishedCalls().timeout(
        _callHistoryRestoreTimeout,
      );
      if (_disposed) return;
      var restored = 0;
      // Storage returns newest first. Insert oldest first so hot evictions
      // retain the newest evidence. A malformed peer cannot discard the rest.
      for (final row in rows.take(_maxFinishedCalls).toList().reversed) {
        final NodeId peer;
        try {
          peer = NodeId.fromHex(row.peerHex);
        } catch (_) {
          continue;
        }
        _rememberFinished(peer, row.id);
        restored++;
      }
      diagnosticJournal.record(
        DiagnosticEvent.callHistoryRestore,
        values: {
          DiagnosticMetric.success: 1,
          DiagnosticMetric.sources: restored,
        },
      );
    } catch (error) {
      // Journal availability is not permission to silence all fresh calls.
      // Keep this distinguishable from a successful empty journal, without
      // exporting a peer, call id, path, or exception text.
      if (!_disposed) {
        diagnosticJournal.record(
          DiagnosticEvent.callHistoryRestore,
          values: {
            DiagnosticMetric.success: 0,
            DiagnosticMetric.sources: 0,
            if (error is TimeoutException)
              DiagnosticMetric.durationMs: error.duration?.inMilliseconds ?? 0,
          },
        );
      }
    }
    _attachWireHandler();
  }

  bool _acceptsCallDeviceSignal(NodeId peer, CallSignal signal) {
    final call = _current;
    if (_disposed ||
        call == null ||
        !call.isLive ||
        call.callId != signal.callId ||
        signal.onBehalfOf != null ||
        signal.type == CallSignalType.offer) {
      return false;
    }
    // A forked offer reaches every device of the callee. The device that
    // answers has no contact row of its own at the caller, but it knows the
    // unguessable call id from the E2E offer. A relay cannot authenticate the
    // source device, so the call id is the bearer secret for this one answer.
    // Once rebound, only that same device id may send follow-up controls.
    if (signal.type == CallSignalType.answer &&
        call.direction == CallDirection.outgoing) {
      return true;
    }
    return call.peer == peer;
  }

  // ---- outbound user actions ---------------------------------------------

  /// Place a call to [peer] offering [media]. Report when another call owns
  /// capture or when its media is still closing.
  Future<CallSetupResult> placeCall(NodeId peer, CallMedia media) async {
    final ready = _historyReady;
    if (ready != null) await ready;
    if (_disposed || media.isEmpty) return CallSetupResult.ignored;
    if ((_current?.isLive ?? false) || !_takeSlot()) {
      final releasing = _callSlot?.isReleasing ?? false;
      diagnosticJournal.record(
        DiagnosticEvent.callSetupBlocked,
        values: {
          DiagnosticMetric.code: releasing ? 1 : 0,
          DiagnosticMetric.state: _callSlot?.owner?.index ?? -1,
        },
      );
      return releasing ? CallSetupResult.mediaStopping : CallSetupResult.busy;
    }
    final callId = _uuid.v4();
    final posture = _localPosture;
    // Unconditional: media on every route is sealed with a key derived from
    // both contributions, so a call that omits ours has no media plane at all
    // rather than an unsealed one. Nothing may gate this on a version.
    final localMediaKey = generateCallMediaKeyContribution();
    _set(
      Call(
        callId: callId,
        peer: peer,
        peerIdentity: peer,
        direction: CallDirection.outgoing,
        media: media,
        status: CallStatus.dialing,
        localPosture: posture,
        startedAt: _now(),
        micOn: !_startMuted,
        // Camera intent tracks the offered media set. An audio-only call must
        // start with the camera OFF, or the UI toggle reads "on" and its tap
        // (→ off) is a no-op — making the audio→video upgrade unreachable.
        cameraOn: media.video,
        localMediaKey: localMediaKey,
      ),
    );
    // Bound dialing even while the policy, local address, or durable offer
    // is pending. An accepted answer cancels this timer.
    _armRingTimeout(callId);
    bool stillDialing() =>
        _current?.callId == callId &&
        _current?.peer == peer &&
        _current?.status == CallStatus.dialing;

    // Advisory proposal from our side; the answer finalizes the path once the
    // callee knows both postures. An anonymous caller is never P2P.
    final localAllowsP2P =
        posture == CallPosture.direct && await _readCallSetupPolicy(peer);
    // The offer states consent, not proof of an admitted direct session.
    // Ring first while endpoints warm in parallel. The callee still checks
    // reachability before its answer, and native media admission remains the
    // final gate; an unavailable direct session falls back to relay.
    final proposal = CallTransportProposal(
      posture == CallPosture.anonymous
          ? CallTransportKind.onion
          : (localAllowsP2P ? CallTransportKind.p2p : CallTransportKind.relay),
    );
    if (!stillDialing()) return CallSetupResult.ignored;
    var offerAttempted = false;
    final settlement = Completer<void>();
    try {
      final replyDevice = posture == CallPosture.direct
          ? await _readCallReplyDevice()
          : null;
      if (!stillDialing()) return CallSetupResult.ignored;
      _directSessionUnavailable = false;
      _outgoingProposal = proposal.kind;
      _pendingSetupSettlement = settlement;
      offerAttempted = true;
      final sendOffer = _sendCallSignal(
        peer,
        CallSignal(
          callId: callId,
          type: CallSignalType.offer,
          media: media,
          posture: posture,
          transport: proposal,
          replyDevice: replyDevice,
          mediaKey: localMediaKey,
          protocolVersion: _signalProtocolVersion,
          // A delayed live retry must not ring after the call's window closes.
          sentAtMs: _now().millisecondsSinceEpoch,
          supportsOfferCheck: true,
        ),
      );
      if (localAllowsP2P) {
        unawaited(
          _peerReachableWithoutBlockingSignal(peer).then((connected) {
            if (stillDialing()) {
              _directSessionUnavailable = !connected;
            }
          }),
        );
      }
      // An answer or local teardown can settle setup while storage finishes.
      await Future.any<void>([sendOffer, settlement.future]);
    } catch (error) {
      // The live offer may have arrived before its durable enqueue failed.
      if (stillDialing()) {
        _endCallSetup(_current!, error, notifyPeer: offerAttempted);
        return CallSetupResult.failed;
      }
    } finally {
      if (identical(_pendingSetupSettlement, settlement)) {
        _settlePendingSetup();
      }
    }
    return _current?.callId == callId && _current?.isLive == true
        ? CallSetupResult.submitted
        : CallSetupResult.ignored;
  }

  /// Accept the ringing incoming call.
  Future<CallSetupResult> accept() async {
    final c = _current;
    if (c == null ||
        c.direction != CallDirection.incoming ||
        c.status != CallStatus.ringing) {
      return CallSetupResult.ignored;
    }
    // Only a possible direct path needs peer-specific P2P consent. Keep
    // ringing bounded while that policy reads the contact or device record.
    var transport = negotiateCallTransport(
      local: c.localPosture,
      peer: c.peerPosture ?? CallPosture.anonymous,
      localConsentsP2P: true,
      peerConsentsP2P: c.transport == CallTransportKind.p2p,
      peerReachable: true,
    );
    if (transport == CallTransportKind.p2p &&
        !await _readCallSetupPolicy(c.peer)) {
      transport = CallTransportKind.relay;
    }
    final current = _current;
    if (current == null ||
        current.callId != c.callId ||
        current.peer != c.peer ||
        current.status != CallStatus.ringing) {
      return CallSetupResult.ignored;
    }
    _cancelRingTimeout();
    _directSessionUnavailable = false;
    // Like the offer, the answer expresses policy consent. Actual admission
    // is checked by the native channel opener, which fails fast to the
    // permitted relay fallback. Do not hold the answer for a full NAT ladder.
    _lateP2PConsent = transport == CallTransportKind.p2p;
    _set(
      c.copyWith(
        status: CallStatus.connecting,
        transport: transport,
        connectedAt: _now(),
      ),
    );
    _startHeartbeat();
    bool stillAccepting() =>
        _current?.callId == c.callId &&
        _current?.peer == c.peer &&
        _current?.isLive == true;

    // The answer is authenticated under the shared identity, but native media
    // packets are attributed to the physical device that picked up. Carry its
    // address explicitly so the caller opens the media channel for that device.
    final settlement = Completer<void>();
    try {
      final answerDevice = c.localPosture == CallPosture.direct
          ? await _readCallReplyDevice()
          : null;
      if (!stillAccepting()) return CallSetupResult.ignored;
      _pendingSetupSettlement = settlement;
      final sendAnswer = _sendCallSignal(
        c.peer,
        CallSignal(
          callId: c.callId,
          type: CallSignalType.answer,
          media: c.media,
          posture: c.localPosture,
          transport: CallTransportProposal(transport),
          replyDevice: answerDevice,
          mediaKey: c.localMediaKey,
          protocolVersion: _signalProtocolVersion,
        ),
      );
      if (transport == CallTransportKind.p2p) {
        unawaited(_peerReachableWithoutBlockingSignal(c.peer));
      }
      // The live answer can reach the caller ahead of its outbox write. A
      // selection for this exact endpoint proves delivery and can start media.
      await Future.any<void>([sendAnswer, settlement.future]);
    } catch (error) {
      if (!stillAccepting()) return CallSetupResult.ignored;
      if (!settlement.isCompleted) {
        _endCallSetup(_current!, error, notifyPeer: true);
        return CallSetupResult.failed;
      }
    } finally {
      if (identical(_pendingSetupSettlement, settlement)) {
        _settlePendingSetup();
      }
    }
    if (!stillAccepting()) return CallSetupResult.ignored;
    // Device fan-out: the ring may still be sounding on this identity's other
    // devices. Tell THEM (never the caller) it was answered here, so their
    // ringing stops without a missed call. `onBehalfOf` carries the caller so
    // each sibling can match its ringing (peer, callId) pair.
    unawaited(_notifySiblings(c, CallEndReason.answeredElsewhere));
    unawaited(_startMedia());
    return CallSetupResult.submitted;
  }

  void _settlePendingSetup() {
    final pending = _pendingSetupSettlement;
    _pendingSetupSettlement = null;
    pending?.complete();
  }

  Future<bool> _readCallSetupPolicy(NodeId peer) async {
    try {
      return await _localAllowsP2P(peer).timeout(kCallSetupLookupTimeout);
    } catch (error) {
      devLog(() => 'xVeil[call-sig]: P2P policy unavailable: $error');
      return false;
    }
  }

  Future<String> _readCallReplyDevice() async =>
      (await _messaging.localDeviceId().timeout(kCallSetupLookupTimeout)).hex;

  void _endCallSetup(Call call, Object error, {required bool notifyPeer}) {
    devLog(() => 'xVeil[call-sig]: call setup failed: $error');
    _end(CallEndReason.error, origin: CallEndOrigin.setupFailure);
    if (notifyPeer) {
      // The terminal state is already committed. Address the peer's identity
      // explicitly because the ended call no longer supplies the binding.
      unawaited(
        _sendControl(
          call.mediaIdentity,
          call.callId,
          CallSignalType.end,
          CallEndReason.error,
        ),
      );
    }
  }

  /// Tell this identity's other devices (never the caller) that the ring was
  /// settled here — answered or declined — so theirs stops without a missed
  /// call.
  Future<void> _notifySiblings(Call c, CallEndReason reason) async {
    final list = ownSiblingDevices;
    if (list == null || _disposed) return;
    try {
      final siblings = await list();
      // The resolver reads `groupServiceProvider` when it RUNS, so after a
      // switch it answers with the new identity's devices — and this would
      // then tell B's devices about A's call id and A's caller. The service
      // itself is per-identity and disposed by that switch, which is the
      // signal to use (report19 XV19-H2).
      if (siblings.isEmpty || _disposed) return;
      final signal = CallSignal(
        callId: c.callId,
        type: CallSignalType.cancel,
        reason: reason,
        onBehalfOf: c.peer.hex,
        protocolVersion: _signalProtocolVersion,
        sentAtMs: _now().millisecondsSinceEpoch,
      );
      for (final device in siblings) {
        unawaited(_sendBestEffortCallSignal(device, signal));
      }
    } catch (e) {
      devLog(() => 'xVeil[call-sig]: ${reason.name} fan-out failed: $e');
    }
  }

  /// Reject the ringing incoming call.
  Future<void> reject({
    CallEndOrigin origin = CallEndOrigin.unspecified,
  }) async {
    final c = _current;
    if (c == null ||
        c.direction != CallDirection.incoming ||
        c.status != CallStatus.ringing) {
      return;
    }
    // A decline on ANY device is the identity declining (owner's decision,
    // 2026-09-26): the caller hears it at once and every sibling stops.
    //
    // It used to depend on how the ring arrived — a ring relayed by a sibling
    // declined locally only, a direct one declined for everybody. Since every
    // device now receives the caller's offer itself, which copy counts as
    // "direct" came down to arrival order, and the same tap either ended the
    // call for the caller while the siblings rang on for 80 s, or left the
    // caller dialing. Measured both ways on the stand, one after the other.
    unawaited(_notifySiblings(c, CallEndReason.declined));
    // The user's decision must clear the UI instantly: the control signal's
    // durable leg awaits an encrypted-store outbox write, which can take
    // seconds. Send it in the background; _end() never depends on it.
    unawaited(
      _sendControl(
        c.peer,
        c.callId,
        CallSignalType.reject,
        CallEndReason.declined,
      ),
    );
    _end(CallEndReason.declined, origin: origin);
  }

  /// Cancel an outgoing call we placed, before it was answered.
  Future<void> cancel({
    CallEndOrigin origin = CallEndOrigin.unspecified,
  }) async {
    final c = _current;
    if (c == null ||
        c.direction != CallDirection.outgoing ||
        c.status != CallStatus.dialing) {
      return;
    }
    unawaited(
      _sendControl(
        c.peer,
        c.callId,
        CallSignalType.cancel,
        CallEndReason.cancelled,
      ),
    );
    _end(CallEndReason.cancelled, origin: origin);
  }

  /// Hang up / dismiss the current call whatever its state (maps to
  /// cancel/reject/end as appropriate).
  Future<void> hangup({
    CallEndOrigin origin = CallEndOrigin.unspecified,
  }) async {
    final c = _current;
    if (c == null || !c.isLive) return;
    if (c.status == CallStatus.dialing) return cancel(origin: origin);
    if (c.status == CallStatus.ringing) return reject(origin: origin);
    unawaited(
      _sendControl(c.peer, c.callId, CallSignalType.end, CallEndReason.hangup),
    );
    _end(CallEndReason.hangup, origin: origin);
  }

  void reportCapturePermission(
    String callId,
    MediaPermissionStatus status, {
    required bool camera,
  }) {
    final call = _current;
    if (call?.callId != callId || call?.isLive != true) return;
    _media?.reportCapturePermission(callId, status, camera: camera);
  }

  /// Toggle the local mic on/off during a live call (the in-call mic button).
  ///
  /// Muting is not a private act: the other side hears nothing and, told
  /// nothing, reads the silence as a broken call. The peer is sent our posture
  /// straight away, and the heartbeat keeps repeating it.
  Future<void> setMicEnabled(bool on) async {
    final c = _current;
    if (c == null || !c.isLive || c.micOn == on) return;
    final operation = ++_microphoneOperationEpoch;
    _set(c.copyWith(micOn: on)); // reflect immediately; the UI watches Call
    bool? accepted;
    try {
      accepted = await _media?.setMicMuted(!on);
    } catch (_) {
      accepted = false;
    }
    final current = _current;
    if (_disposed ||
        current == null ||
        !current.isLive ||
        current.callId != c.callId ||
        operation != _microphoneOperationEpoch) {
      return;
    }
    if (accepted == false) {
      _set(current.copyWith(micOn: c.micOn));
    }
    if (on &&
        _media?.startedWithoutMicrophone == true &&
        _current?.micOn == true) {
      _set(_current!.copyWith(micOn: false));
    }
    await _announceCapture();
  }

  /// What this endpoint is capturing right now. Mirrors the group call's
  /// per-participant posture: intent AND the call's shape, so a camera that is
  /// "on" in an audio-only call does not claim to be sending video.
  CallMedia _localCapture(Call c) => CallMedia(
    audio: c.micOn,
    video: c.media.video && c.cameraOn && _media?.videoSendingPaused != true,
    screen: c.media.video && c.screenOn && _media?.videoSendingPaused != true,
  );

  /// Push the local capture posture to the peer out of the heartbeat's cycle,
  /// so a mute lands on their screen now rather than up to a beat later. The
  /// periodic heartbeat carries the same field, which is what makes a dropped
  /// frame here self-correcting rather than permanent.
  Future<void> _announceCapture({
    bool allowCompactHealth = true,
    bool relayRecoverySuggested = false,
    bool Function()? admitHealth,
  }) async {
    final cur = _current;
    if (cur == null || !cur.isLive || cur.isSettingUp) return;
    await _sendBestEffortCallSignal(
      cur.peer,
      CallSignal(
        callId: cur.callId,
        type: CallSignalType.health,
        transport: cur.status == CallStatus.active && cur.transport != null
            ? CallTransportProposal(cur.transport!)
            : null,
        p2pUpgradeAllowed: cur.status == CallStatus.active
            ? _lateP2PConsent
            : null,
        capture: _localCapture(cur),
        relayRecoverySuggested: relayRecoverySuggested,
        audioPlayout: _media?.audioPlayoutFeedback,
        protocolVersion: _signalProtocolVersion,
      ),
      allowCompactHealth: allowCompactHealth,
      admitHealth: admitHealth,
    );
  }

  Future<List<CallMediaDevice>> listCameras() =>
      _media?.listCameras() ?? Future.value(const []);

  Future<List<CallMediaDevice>> listMicrophones() =>
      _media?.listMicrophones() ?? Future.value(const []);

  Future<List<CallMediaDevice>> listSpeakers() =>
      _media?.listSpeakers() ?? Future.value(const []);

  Future<List<CallMediaDevice>> listScreens() =>
      _media?.listScreens() ?? Future.value(const []);

  Future<bool> selectCamera(String id) async {
    final c = _current;
    if (c == null || !c.isLive) return false;
    ++_cameraSelectionEpoch;
    return await _media?.selectCamera(id) ?? false;
  }

  Future<bool> selectMicrophone(String id) async {
    final c = _current;
    if (c == null || !c.isLive) return false;
    return await _media?.selectMicrophone(id) ?? false;
  }

  Future<bool> selectSpeaker(String id) async {
    final c = _current;
    if (c == null || !c.isLive) return false;
    return await _media?.selectSpeaker(id) ?? false;
  }

  Future<bool> selectScreen(String id) async {
    final c = _current;
    if (c == null || !c.isLive) return false;
    return await _media?.selectScreen(id) ?? false;
  }

  bool get screenCaptureConsentDeclined =>
      _media?.screenCaptureConsentDeclined ?? false;

  bool get screenCaptureAccessGranted =>
      _media?.screenCaptureAccessGranted ?? true;

  bool requestScreenCaptureAccess() =>
      _media?.requestScreenCaptureAccess() ?? true;

  /// Phone-oriented one-tap front/back switch. Multiple lenses of the same
  /// facing remain available in the full device picker.
  Future<bool> switchCameraFacing() async {
    final call = _current;
    if (call == null || !call.isLive || !call.cameraOn || call.screenOn) {
      return false;
    }
    final selection = ++_cameraSelectionEpoch;
    final capture = _cameraOperationEpoch;
    final devices = await listCameras();
    final current = _current;
    // The platform can list devices after the button that requested them
    // disappeared or a newer camera selection was made.
    if (_disposed ||
        current == null ||
        current.callId != call.callId ||
        !current.isLive ||
        !current.cameraOn ||
        current.screenOn ||
        selection != _cameraSelectionEpoch ||
        capture != _cameraOperationEpoch ||
        devices.length < 2) {
      return false;
    }
    final selected = devices.where((device) => device.selected).firstOrNull;
    final opposite = devices.where(
      (device) =>
          selected == null ||
          (selected.facing == 'front' && device.facing == 'back') ||
          (selected.facing != 'front' && device.facing == 'front'),
    );
    final next = opposite.isNotEmpty
        ? opposite.first
        : devices.firstWhere((device) => !device.selected);
    return selectCamera(next.id);
  }

  /// Toggle the local camera on/off during a live call (camera button).
  /// While a screen share is running the camera stays off at the source (the
  /// share owns the single video track) — only the INTENT flag flips, and
  /// ending the share restores whatever it says.
  ///
  /// On an audio-only call, turning the camera ON upgrades the call to video:
  /// the already-negotiated route (and its privacy posture) is untouched —
  /// only the media set grows, exactly like a screen share start — and the
  /// peer learns about it via the same renegotiate signal.
  Future<void> setCameraEnabled(bool on) async {
    final c = _current;
    if (c == null || !c.isLive) return;
    if (c.media.video && c.cameraOn == on) return;
    // OFF must cancel an earlier permission/video-mount await even while the
    // published call still has audio-only media. Never resurrect older intent.
    final operation = ++_cameraOperationEpoch;
    if (!c.media.video) {
      if (!on) {
        _media?.updateCameraIntent(false);
        return;
      }
      final bool ok;
      try {
        ok = await _media?.setVideoEnabled(true) ?? false;
      } catch (_) {
        return;
      }
      if (!ok) return; // no video backend — stay an audio call
      final cur = _current;
      if (_disposed ||
          cur == null ||
          !cur.isLive ||
          cur.callId != c.callId ||
          operation != _cameraOperationEpoch) {
        return;
      }
      _set(
        cur.copyWith(media: cur.media.copyWith(video: true), cameraOn: true),
      );
      _media?.updateCameraIntent(true);
      await _applyCameraIntent(c.callId, on, operation);
      if (_disposed ||
          _current?.callId != c.callId ||
          _current?.isLive != true) {
        return;
      }
      // Video receive was mounted successfully even if camera capture failed
      // or a newer OFF won meanwhile. Advertise the current media set, so a
      // later retry does not remain invisible to the peer's audio-only engine.
      await _announceMediaSet();
      return;
    }
    _set(c.copyWith(cameraOn: on));
    _media?.updateCameraIntent(on);
    if (!c.screenOn) await _applyCameraIntent(c.callId, on, operation);
    final current = _current;
    if (operation == _cameraOperationEpoch &&
        current?.callId == c.callId &&
        current?.cameraOn == on) {
      await _announceCapture();
    }
  }

  Future<void> _applyCameraIntent(String callId, bool on, int operation) async {
    var failed = false;
    try {
      await _media?.setCameraEnabled(on);
      failed = on && _media?.startedWithoutCamera == true;
    } catch (_) {
      failed = on;
    }
    final current = _current;
    if (!failed ||
        _disposed ||
        current == null ||
        !current.isLive ||
        current.callId != callId ||
        operation != _cameraOperationEpoch) {
      return;
    }
    _media?.updateCameraIntent(false);
    _set(current.copyWith(cameraOn: false));
    await _announceCapture();
  }

  /// Toggle sharing the local screen as the call's video source (screen
  /// button, desktop). The screen replaces the camera on the same VP8 track;
  /// ending the share restores the camera if [Call.cameraOn] still wants it.
  /// The peer is told via a renegotiate signal carrying the updated media set
  /// (advisory — its UI can badge the share; the video content changes anyway).
  Future<void> setScreenShareEnabled(bool on) => _setScreenShareEnabled(on);

  Future<void> _setScreenShareEnabled(
    bool on, {
    bool observedStop = false,
  }) async {
    final c = _current;
    if (c == null || !c.isLive || !c.media.video || c.screenOn == on) return;
    final ok = await _media?.setScreenShareEnabled(on) ?? false;
    // An owned OS stop is already evidence that sharing ended, even if the
    // redundant cleanup refuses. A refused manual stop proves no transition.
    if (!ok && !observedStop) return;
    // Capture can wait on an OS prompt or source teardown. Its old snapshot
    // must not restore an ended/replaced call or override newer capture intent.
    final current = _current;
    if (_disposed ||
        current == null ||
        !current.isLive ||
        current.callId != c.callId) {
      return;
    }
    _set(
      current.copyWith(
        screenOn: on,
        media: current.media.copyWith(screen: on),
      ),
    );
    if (!on && current.cameraOn) {
      // Use the normal camera result/operation guard: a failed hand-back is
      // camera unavailable, and a newer OFF must win while capture is opening.
      final operation = ++_cameraOperationEpoch;
      await _applyCameraIntent(c.callId, true, operation);
    }
    final afterCamera = _current;
    if (_disposed ||
        afterCamera == null ||
        !afterCamera.isLive ||
        afterCamera.callId != c.callId) {
      return;
    }
    await _announceMediaSet();
  }

  /// Tell the peer the call's media set changed (camera upgrade, screen share
  /// start/end) via a renegotiate signal carrying the full current set.
  Future<void> _announceMediaSet() async {
    final cur = _current;
    if (cur == null || !cur.isLive) return;
    await _sendCallSignal(
      cur.peer,
      CallSignal(
        callId: cur.callId,
        type: CallSignalType.renegotiate,
        media: cur.media,
        capture: _localCapture(cur),
        sentAtMs: _now().millisecondsSinceEpoch,
        protocolVersion: _signalProtocolVersion,
      ),
    );
  }

  // ---- inbound signal handling -------------------------------------------

  /// Wire entry. Ordinary signals go straight through; a relayed copy
  /// (`onBehalfOf` set) is admitted only after the sender is PROVEN to be my
  /// own device, and then handled as if the true caller had sent it.
  void _onWireSignal(NodeId peer, CallSignal sig) {
    if (sig.isOfferCheckControl) {
      _handleOfferCheck(peer, sig);
      return;
    }
    final claimed = sig.onBehalfOf;
    if (claimed == null) {
      // The lane the durable re-drive actually uses. A crashed or missed call
      // leaves its offer in the recipient's mailbox, and the next drain hands
      // it over intact — hours later, to a device where nobody is calling.
      if (sig.type == CallSignalType.offer &&
          _offerIsStale(sig, relayed: false)) {
        _checkLiveOffer(peer, sig);
        return;
      }
      if (_endedRemotely(sig.type)) {
        _pendingOfferChecks.remove((peer, sig.callId))?.timer.cancel();
      }
      final before = _current;
      final selectionForThisCall =
          sig.type == CallSignalType.answerSelected &&
          before?.callId == sig.callId &&
          before?.peer == peer &&
          before?.direction == CallDirection.incoming;
      _onSignal(peer, sig);
      if (selectionForThisCall) _relaySelectionToSiblings(peer, sig);
      // THE CALLER GIVING UP IS NEWS FOR THE SIBLINGS TOO. The offer is fanned
      // out (see [_relayOfferToSiblings]) and nothing fanned out its ending, so
      // the devices that were rung by the fan-out heard only the ring. Measured
      // on a three-device stand: the caller cancelled 38s in, the device the
      // rendezvous had picked cleared in 3ms, and the sibling went on ringing
      // for the rest of its 75s timeout — seventy seconds of a phone ringing
      // for a call that had ended — and then sent the caller a `reject` for a
      // call the caller had already cancelled.
      if (_endedRemotely(sig.type)) _relayEndToSiblings(peer, sig);
      return;
    }
    unawaited(() async {
      final NodeId caller;
      try {
        caller = NodeId.fromHex(claimed);
      } catch (_) {
        devLog(
          () =>
              'xVeil[call-sig]: relayed ${sig.type.name} dropped — '
              'unparseable onBehalfOf',
        );
        return;
      }
      final own = await isOwnDevice?.call(peer) ?? false;
      // ASKED AGAIN AFTER THE AWAIT. `isOwnDevice` reaches storage and can
      // reach the network, and the identity can change while it runs: this
      // service belongs to the one that is going, its pipeline is still
      // attached, and what follows would answer a stranger's ring on behalf of
      // an identity the user has left (report21 XV20-L2).
      if (_disposed) return;
      if (!own) {
        // The one attack this field invites: a contact ringing us while
        // wearing an arbitrary caller's name. Refuse loudly.
        devLog(
          () =>
              'xVeil[call-sig]: relayed ${sig.type.name} from '
              '${peer.short} REFUSED — sender is not one of my devices',
        );
        return;
      }
      if (sig.type == CallSignalType.offer &&
          _offerIsStale(sig, relayed: true)) {
        return;
      }
      _onSignal(caller, sig);
    }());
  }

  void _onSignal(NodeId peer, CallSignal sig) {
    // The one door every lane comes through, relayed or not. Detaching a
    // handler stops the NEXT signal; a service that has been disposed must not
    // answer this one either — including with the `busy` reject `_onOffer`
    // sends, which is a reply on a departed identity's pipeline.
    if (_disposed) return;
    // Mark activity from the current peer before dispatching. Best-effort
    // health can arrive twice because it is sent over both live routes.
    final live = _current;
    // A forked answer binds the dialog to a physical device, but a direct
    // session can attribute its later encrypted control to the original
    // contact identity. A transport-only bootstrap can instead attribute it
    // to the saved physical device. Normalize those two names for this exact
    // live call; another device or identity is not an alias.
    if (live != null &&
        live.isLive &&
        live.callId == sig.callId &&
        (live.peerIdentity == peer || live.peerDevice == peer) &&
        live.peer != peer) {
      peer = live.peer;
    }
    if (live != null &&
        live.isLive &&
        live.callId == sig.callId &&
        live.peer == peer) {
      if (sig.isOrderedStateControl && sig.onBehalfOf == null) {
        // One sender's state stream cannot switch back to the wall-clock
        // ordering domain after it has started using elapsed order.
        if (_peerStateOrderSeen && sig.stateOrderMs == null) return;
        if (sig.stateOrderMs != null) _peerStateOrderSeen = true;
      }
      _recordPeerActivity(sig);
      _foldPeerCapture(sig);
      final at = sig.stateStamp;
      if (sig.type == CallSignalType.health &&
          at != null &&
          (_lastPeerHealthAtMs == null || at > _lastPeerHealthAtMs!)) {
        _lastPeerHealthAtMs = at;
      }
      if (sig.type == CallSignalType.health &&
          at != null &&
          sig.protocolVersion >= kCallCompactHealthMinVersion &&
          (_lastPeerCompactHealthAtMs == null ||
              at > _lastPeerCompactHealthAtMs!)) {
        _lastPeerCompactHealthAtMs = at;
        _peerCompactReadyUntil = sig.compactHealthReady == true
            ? _elapsedNow().add(kCallHeartbeatInterval * 2)
            : null;
      }
      if (sig.type == CallSignalType.health &&
          live.status == CallStatus.active &&
          sig.audioPlayout != null) {
        _media?.observePeerAudioPlayout(sig.audioPlayout!);
      }
    }
    switch (sig.type) {
      case CallSignalType.offer:
        _onOffer(peer, sig);
      case CallSignalType.answer:
        _onAnswer(peer, sig);
      case CallSignalType.answerSelected:
        _onAnswerSelected(peer, sig);
      case CallSignalType.reject:
        _onRemoteEnd(peer, sig, CallEndReason.declined);
      case CallSignalType.busy:
        _onRemoteEnd(peer, sig, CallEndReason.busy);
      case CallSignalType.cancel:
        if (sig.reason == CallEndReason.answeredElsewhere ||
            sig.reason == CallEndReason.declined) {
          // Sibling-only lane (see [_notifySiblings]): a caller cancels with
          // `cancelled`, never with either of these.
          _onSettledElsewhere(peer, sig);
        } else {
          _onRemoteEnd(peer, sig, CallEndReason.cancelled);
        }
      case CallSignalType.end:
        _onRemoteEnd(peer, sig, sig.reason ?? CallEndReason.hangup);
      case CallSignalType.health:
        // A local upgrade does not prove the peer received our readiness.
        // Its authenticated, dated heartbeat does. Reject old route reports
        // so a delayed direct beat cannot suppress retries after a relay beat.
        final at = sig.stateStamp;
        if (live != null &&
            live.isLive &&
            live.callId == sig.callId &&
            live.peer == peer &&
            at != null &&
            at > _lastPeerRouteHealthAtMs &&
            at >= _lastTransportInfoAtMs &&
            sig.transport != null) {
          _lastPeerRouteHealthAtMs = at;
          _lateP2PPeerActive = sig.transport!.kind == CallTransportKind.p2p;
          final withdrawn = _foldPeerRelaySettlement(live, sig);
          _notePeerRelay(live, sig);
          final relayConfirmed =
              sig.transport?.kind == CallTransportKind.relay &&
              sig.p2pUpgradeAllowed == true &&
              live.transport == CallTransportKind.p2p &&
              _lateP2PActivatedAt != null &&
              _elapsedNow().difference(_lateP2PActivatedAt!) >=
                  kCallP2PCandidateRetry;
          if (withdrawn || relayConfirmed) {
            if (live.transport == CallTransportKind.p2p) {
              unawaited(_followRelayFallback(peer, sig.callId));
            } else if (_lateP2PBusy && _lateP2PAttempted) {
              _pendingRelayCallId = sig.callId;
              _pendingRelayPeer = peer;
              _pendingRelayAtMs = at;
            }
          }
        }
        if (sig.relayRecoverySuggested &&
            live != null &&
            live.callId == sig.callId &&
            live.peer == peer) {
          _notePeerDirectLoss(live, sig);
        }
        // Liveness already refreshed above. A repair request is end-to-end
        // evidence that OUR outbound media is black-holed after its first hop.
        if (sig.mediaRepairRequested) {
          unawaited(_repairMediaRoute(peer, sig.callId, peerRequestAtMs: at));
        } else if (sig.videoRepairRequested &&
            live != null &&
            (_localCapture(live).video || _localCapture(live).screen)) {
          unawaited(
            _repairMediaRoute(
              peer,
              sig.callId,
              peerRequestAtMs: at,
              visualOnly: true,
            ),
          );
        }
        break;
      case CallSignalType.renegotiate:
        _onRenegotiate(peer, sig);
      case CallSignalType.transportInfo:
        final routeCall = _current;
        if (routeCall?.callId == sig.callId && routeCall?.peer == peer) {
          final at = sig.stateStamp;
          if (at != null) {
            if (at <= _lastTransportInfoAtMs || at < _lastPeerRouteHealthAtMs) {
              break;
            }
            _lastTransportInfoAtMs = at;
          }
          _foldPeerRelaySettlement(routeCall!, sig);
          _notePeerRelay(routeCall, sig);
        }
        final upgrade = _current;
        if (upgrade != null &&
            upgrade.callId == sig.callId &&
            upgrade.peer == peer &&
            _canUpgradeP2P(upgrade) &&
            (!_lateP2PNeedsDatedReadiness || sig.stateStamp != null) &&
            sig.protocolVersion >= kCallLateP2PUpgradeMinVersion &&
            sig.transport?.kind == CallTransportKind.p2p) {
          // A relay announcement can be queued while the native direct
          // candidate is being qualified. Newer authenticated readiness from
          // the SAME peer supersedes that announcement before commit; keeping
          // the queued fallback would immediately undo the proven candidate.
          // Undated legacy fallback retains its conservative behavior.
          final pendingAt = _pendingRelayAtMs;
          if (_pendingRelayCallId == sig.callId &&
              _pendingRelayPeer == peer &&
              pendingAt != null &&
              sig.stateStamp != null &&
              sig.stateStamp! > pendingAt) {
            _pendingRelayCallId = null;
            _pendingRelayPeer = null;
            _pendingRelayAtMs = null;
          }
          final firstReadiness = !_lateP2PPeerReady;
          _lateP2PPeerReadyNetwork = _networkObservationVersion;
          // Each announcement used to provoke another announcement from its
          // peer, even after both routes were active. Heartbeats already repeat
          // readiness for lost signals; only the first transition needs a reply.
          if (firstReadiness) {
            final retry = _lateP2PRetry;
            unawaited(
              _checkLateP2P(
                retry != null && _elapsedNow().isBefore(retry.at)
                    ? _LateP2PCheck.admissionOnly
                    : _LateP2PCheck.discover,
              ),
            );
          }
          break;
        }
        final c = _current;
        final requested = sig.transport?.kind;
        if (c != null &&
            c.callId == sig.callId &&
            c.peer == peer &&
            c.direction == CallDirection.outgoing &&
            c.status == CallStatus.dialing &&
            c.localPosture == CallPosture.direct &&
            requested == CallTransportKind.relay) {
          _pendingRelayCallId = sig.callId;
          _pendingRelayPeer = peer;
          _pendingRelayAtMs = sig.stateStamp;
        } else if (c != null &&
            c.callId == sig.callId &&
            c.peer == peer &&
            c.isLive &&
            (c.transport == CallTransportKind.p2p ||
                (_lateP2PBusy && _lateP2PAttempted)) &&
            requested == CallTransportKind.relay &&
            c.localPosture == CallPosture.direct &&
            c.peerPosture == CallPosture.direct) {
          if (c.status == CallStatus.connecting ||
              c.transport != CallTransportKind.p2p) {
            // Let initial media setup or direct qualification settle before
            // following the peer's fallback. The native route may be pending.
            _pendingRelayCallId = sig.callId;
            _pendingRelayPeer = peer;
            _pendingRelayAtMs = sig.stateStamp;
          } else {
            // A committed direct route can still be repeating readiness.
            // Waiting for that send could strand recovery on the old path.
            unawaited(_followRelayFallback(peer, sig.callId));
          }
        }
        // Onion is never accepted here: the original posture negotiation is
        // the only authority that can select it.
        break;
      case CallSignalType.askVideoOff:
        _onAskVideoOff(peer, sig);
      case CallSignalType.offerCheck:
      case CallSignalType.offerConfirmed:
      case CallSignalType.unknown:
        break;
    }
  }

  void _recordPeerActivity(CallSignal signal) {
    final at = signal.stateStamp;
    if (signal.type == CallSignalType.health && at != null) {
      // Use recent duplicates rather than a timestamp floor. A genuine
      // heartbeat must still count after the sender's wall clock moves back.
      if (!_peerHealthTimestamps.add(at)) return;
      if (_peerHealthTimestamps.length > _maxPeerHealthTimestamps) {
        _peerHealthTimestamps.remove(_peerHealthTimestamps.first);
      }
    }
    _lastPeerSignalAt = _elapsedNow();
    if (_heartbeatTimer != null) _peerConfirmedAfterConnect = true;
  }

  bool _foldPeerRelaySettlement(Call call, CallSignal signal) {
    if (!call.isLive ||
        call.localPosture != CallPosture.direct ||
        call.peerPosture != CallPosture.direct ||
        signal.transport?.kind != CallTransportKind.relay ||
        signal.p2pUpgradeAllowed != false) {
      return false;
    }
    // Explicit peer withdrawal is binding even when the original call allowed
    // P2P. A transient relay report with consent retained never enters here.
    _lateP2PConsent = false;
    _lateP2PPeerReadyNetwork = null;
    _lateP2PPeerActive = false;
    _lateP2PLocalReady = false;
    return true;
  }

  /// The peer's downlink cannot carry our video and is saying so.
  ///
  /// Advisory by design: this does NOT switch the camera off. Nothing on the
  /// wire is allowed to turn off a user's camera — that would be a remote
  /// party controlling local capture — so it raises the same offer the local
  /// measurement raises and the user decides.
  ///
  /// Ignored unless we are actually sending video to this exact live call: a
  /// request about a camera that is already off has nothing to offer, and one
  /// naming another call is not about this one.
  void _onAskVideoOff(NodeId peer, CallSignal sig) {
    final c = _current;
    if (c == null || c.callId != sig.callId || c.peer != peer || !c.isLive) {
      return;
    }
    if (!c.cameraOn && !c.screenOn) return;
    callVideoPrompt.value = CallVideoPromptCause.peerAsked;
  }

  /// Tell the peer our link cannot carry their video, so they can offer their
  /// own user the same choice. Fire-and-forget: a lost request costs nothing
  /// but the offer, and the local measurement that raised it keeps standing.
  Future<void> askPeerToStopVideo() async {
    final cur = _current;
    if (cur == null || !cur.isLive) return;
    await _sendCallSignal(
      cur.peer,
      CallSignal(
        callId: cur.callId,
        type: CallSignalType.askVideoOff,
        protocolVersion: _signalProtocolVersion,
      ),
    );
  }

  /// Fold the peer's live capture posture (mic/camera/screen) out of any
  /// signal that carries one — today the heartbeat, the same carrier the group
  /// call uses. Applied newest-wins by SENDER timestamp: signals can overtake
  /// each other on the overlay, and a late older beat must never put the
  /// microphone back on after the peer has muted it.
  void _foldPeerCapture(CallSignal sig) {
    final capture = sig.capture;
    if (capture == null) return;
    final c = _current;
    if (c == null) return;
    final at = sig.stateStamp ?? 0;
    if (c.peerCapture != null && at < c.peerCaptureAtMs) return;
    if (c.peerCapture != null &&
        c.peerCapture!.audio == capture.audio &&
        c.peerCapture!.video == capture.video &&
        c.peerCapture!.screen == capture.screen) {
      if (at > c.peerCaptureAtMs) {
        _current = c.copyWith(peerCaptureAtMs: at);
      }
      return; // unchanged — every heartbeat must not churn the UI
    }
    if (capture.isEmpty) {
      _peerMediaResumedAt = null;
    } else if (c.peerCapture?.isEmpty == true) {
      _peerMediaResumedAt = _elapsedNow();
    }
    _media?.observePeerAudioCapture(capture.audio);
    _set(c.copyWith(peerCapture: capture, peerCaptureAtMs: at));
  }

  /// Mid-call media change from the peer (their screen share started/ended).
  /// Advisory: folds the new media set into the call so the UI reflects it.
  /// Durable re-drives / out-of-order deliveries use the sender's
  /// logical order (legacy timestamp otherwise; [_lastRenegotiateAtMs]) — a re-driven stale set must never
  /// overwrite a newer one.
  void _onRenegotiate(NodeId peer, CallSignal sig) {
    final c = _current;
    if (c == null || !c.isLive || c.callId != sig.callId || c.peer != peer) {
      return;
    }
    final media = sig.media;
    final at = sig.stateStamp;
    if (media == null || media.isEmpty || at == null) return;
    if (at <= _lastRenegotiateAtMs) return; // stale or duplicate re-drive
    _lastRenegotiateAtMs = at;
    final needsVideo =
        (media.video || media.screen) && !(c.media.video || c.media.screen);
    if (needsVideo) {
      _pendingPeerVideo = (sentAtMs: at, media: media);
      _mountPendingPeerVideo();
    } else {
      _pendingPeerVideo = null;
      _applyPeerMedia(c, media);
    }
  }

  void _applyPeerMedia(Call call, CallMedia media) {
    // The peer advertises its visual posture. The existing audio pipeline and
    // our local capture controls have their own owners.
    _set(
      call.copyWith(
        media: call.media.copyWith(
          video: call.media.video || media.video,
          screen: call.screenOn || media.screen,
        ),
        cameraOn: call.media.video && call.cameraOn,
      ),
    );
  }

  void _mountPendingPeerVideo() {
    final call = _current;
    final pending = _pendingPeerVideo;
    if (call == null ||
        call.status != CallStatus.active ||
        pending == null ||
        _peerVideoMount != null) {
      return;
    }
    final attempt = Object();
    _peerVideoMount = attempt;
    unawaited(_completePeerVideoMount(call, pending.sentAtMs, attempt));
  }

  Future<void> _completePeerVideoMount(
    Call call,
    int sentAtMs,
    Object attempt,
  ) async {
    var mounted = false;
    try {
      mounted = await _media?.mountPeerVideo() ?? false;
    } catch (error) {
      devLog(
        () =>
            'xVeil[call-media]: peer video mount failed (${error.runtimeType})',
      );
    }
    if (!identical(_peerVideoMount, attempt)) return;
    _peerVideoMount = null;
    final current = _current;
    final pending = _pendingPeerVideo;
    if (_disposed ||
        current == null ||
        current.status != CallStatus.active ||
        current.callId != call.callId ||
        current.peer != call.peer ||
        current.peerDevice != call.peerDevice ||
        pending == null) {
      return;
    }
    if (mounted || current.media.video || current.media.screen) {
      _pendingPeerVideo = null;
      _applyPeerMedia(current, pending.media);
    } else if (pending.sentAtMs != sentAtMs) {
      _mountPendingPeerVideo();
    } else {
      _pendingPeerVideo = null;
    }
  }

  Future<void> _repairMediaRoute(
    NodeId peer,
    String callId, {
    int? peerRequestAtMs,
    Future<bool> Function()? localRebuild,
    bool visualOnly = false,
  }) async {
    final media = _media;
    final before = _current;
    if (media == null ||
        before == null ||
        before.callId != callId ||
        before.peer != peer ||
        !before.isLive ||
        before.status != CallStatus.active ||
        _networkOffline ||
        _relayRebuildInProgress ||
        _mediaRepair?.epoch == _mediaOperationEpoch ||
        (localRebuild == null &&
            _currentRelayHandoverProbe(before, _elapsedNow()) != null) ||
        (_lateP2PBusy && _lateP2PAttempted)) {
      // A peer can become active first and request repair while this side is
      // still opening its initial media channel (Apple TCC prompts make that
      // window several seconds). There is no established local route to
      // repair yet: repairRoute() correctly returns false for a null channel,
      // but treating that as a terminal repair failure tears down a healthy
      // call just before startup completes. The normal heartbeat will request
      // again if media is still silent after both sides are active.
      return;
    }
    if (peerRequestAtMs != null) {
      // A delayed health copy must not rebuild a newer, healthy route. Use
      // only this peer's clock, also respecting newer transport announcements.
      // Consume a request only after the active-call/busy guards above: a
      // copy received during startup can still apply once media is ready.
      final latestHealth = _lastPeerHealthAtMs;
      final applied = _lastAppliedPeerRepairAtMs;
      if ((latestHealth != null && peerRequestAtMs < latestHealth) ||
          peerRequestAtMs < _lastTransportInfoAtMs ||
          (applied != null && peerRequestAtMs <= applied)) {
        return;
      }
      _lastAppliedPeerRepairAtMs = peerRequestAtMs;
    }
    // A repair takes priority over P2P preflight. Results from a policy or
    // admission read started on the old route cannot qualify its replacement.
    // A subsequent handover can likewise supersede this repair.
    final epoch = ++_mediaOperationEpoch;
    _retireLateP2PCheck();
    final connections = _relayConnectionGeneration;
    final networkVersion = _networkObservationVersion;
    Call? repairOwner() {
      final call = _current;
      if (_disposed ||
          epoch != _mediaOperationEpoch ||
          call == null ||
          call.callId != callId ||
          call.peer != peer ||
          call.peerDevice != before.peerDevice ||
          call.status != CallStatus.active) {
        return null;
      }
      return call;
    }

    var repaired = false;
    final repair = (
      epoch: epoch,
      networkVersion: networkVersion,
      until: _elapsedNow().add(
        before.media.video || before.media.screen
            ? kCallVisualMediaStartTimeout
            : kCallMediaStartTimeout,
      ),
    );
    _mediaRepair = repair;
    try {
      repaired = await (localRebuild ?? media.repairRoute)();
    } catch (e) {
      devLog(() => 'xVeil[call-media]: route repair failed call=$callId: $e');
    } finally {
      if (_mediaRepair == repair) _mediaRepair = null;
    }
    final cur = repairOwner();
    if (cur == null) return;
    final actual = media.activeTransport;
    if (repaired && actual == cur.transport) {
      // Readiness, admission or the retry deadline may have arrived while
      // the relay was busy. Re-evaluate once the repair releases it.
      if (actual == CallTransportKind.relay) {
        _resumeLateP2PAfterRelay(connections, allowDiscovery: true);
      }
      return;
    }
    // repaired with NO open channel = a rebuild is still converging (repair
    // pending). Ending here would kill a call that is seconds from recovery;
    // a genuinely failed rebuild resurfaces as repaired=false on the peer's
    // next repair request and fails closed below.
    if (repaired && actual == null) return;
    if (repaired &&
        cur.transport == CallTransportKind.p2p &&
        actual == CallTransportKind.relay &&
        cur.localPosture == CallPosture.direct &&
        cur.peerPosture == CallPosture.direct) {
      _rearmP2PAfterRelay(allowAdmissionWake: true);
      _set(cur.copyWith(transport: CallTransportKind.relay));
      _announceCallRoute(cur, CallTransportKind.relay);
      if (_hasCurrentRelayAdmissionSince(connections)) {
        unawaited(_checkLateP2P(_LateP2PCheck.admissionOnly));
      }
      return;
    }
    if (!repaired && visualOnly) return;
    if (!repaired && actual == null) {
      // The OS may already have switched networks while the notification
      // to the node is still queued. A failed rebuild can finish in that gap.
      final handover = _observedNetworkHandover(networkVersion, _elapsedNow());
      if (cur.transport == CallTransportKind.relay ||
          (handover && _isActiveDirectCall(cur))) {
        if (_relayRebuildAdmission != null) return;
        // A rebuild can finish just before the replacement session registers.
        // A direct call whose channel closed may recover on a qualified relay.
        var reconnected = _hasCurrentRelayAdmissionSince(connections);
        if (handover && !reconnected) {
          final deadline = Completer<bool>();
          final timer = Timer(
            kCallRelayCandidateRetry,
            () => deadline.complete(false),
          );
          try {
            while (!deadline.isCompleted &&
                await _waitForRelayRebuildAdmission(deadline.future)) {
              if (repairOwner() == null) return;
              // The attachment may have changed after the admission callback
              // but before this continuation. Keep the original deadline.
              if (_hasCurrentRelayAdmissionSince(connections) &&
                  !deadline.isCompleted) {
                reconnected = true;
                break;
              }
            }
          } finally {
            timer.cancel();
          }
        }
        final live = repairOwner();
        if (live == null ||
            live.transport != cur.transport ||
            media.activeTransport == live.transport) {
          return;
        }
        if (reconnected && media.activeTransport == null) {
          devLog(() => 'xVeil[call-media]: recovering on relay after reconnect');
          await _followRelayFallback(peer, callId, rebuilding: true);
          return;
        }
      }
    }
    // A local watchdog failure still leaves ordinary liveness in charge.
    if (localRebuild != null) return;
    // Fail closed. A broken route must not silently become onion (or any other
    // route) merely to keep the call UI alive.
    unawaited(
      _sendControl(peer, callId, CallSignalType.end, CallEndReason.error),
    );
    _end(CallEndReason.error, origin: CallEndOrigin.mediaRepairFailure);
  }

  bool _hasCurrentRelayAdmissionSince(int connections) =>
      connections != _relayConnectionGeneration &&
      !_networkOffline &&
      _lastOverlayAdmissionNetwork == _overlayAdmissionNetwork;

  bool _observedNetworkHandover((int, int?) version, DateTime now) {
    final changedAt = _localNetworkHandoverAt;
    return version != _networkObservationVersion ||
        (changedAt != null && now.difference(changedAt) < kCallLivenessTimeout);
  }

  bool _holdLivenessForRecovery(Call call, DateTime now) {
    if (_relayRebuildInProgress) return true;
    final repair = _mediaRepair;
    return repair != null &&
        repair.epoch == _mediaOperationEpoch &&
        now.isBefore(repair.until) &&
        (call.transport == CallTransportKind.relay || _isActiveDirectCall(call)) &&
        _observedNetworkHandover(repair.networkVersion, now);
  }

  Future<bool> _waitForRelayRebuildAdmission(Future<bool> deadline) async {
    final wait = Completer<bool>();
    _relayRebuildAdmission = wait;
    // Retire a timeout probe that started before this recovery. Its snapshot
    // can return after admission has already handed control to the rebuild.
    _livenessProbeToken = null;
    try {
      return await Future.any([wait.future, deadline]);
    } finally {
      if (identical(_relayRebuildAdmission, wait)) {
        _relayRebuildAdmission = null;
      }
    }
  }

  void _observeOverlaySessions(int count) {
    if (_disposed || count < 0) return;
    final previous = _lastOverlaySessions;
    _lastOverlaySessions = count;
    if (previous == null || count == 0 || count == previous) return;
    if (count < previous) {
      _overlaySessionLossObserved = true;
    } else {
      _overlaySessionGrowthObserved = true;
    }
    // A stale direct session or another Core can keep the count positive
    // throughout reconnect. Pair loss and growth in either order: the new
    // owner can register before the old runner exits. Consume one wake hint,
    // not only at 0 -> positive. A snapshot, duplicate count, or movement in
    // just one direction cannot bypass the normal retry delay.
    // This is still only a hint: a pending handover must qualify its candidate.
    if (previous != 0 &&
        (!_overlaySessionLossObserved || !_overlaySessionGrowthObserved)) {
      return;
    }
    _overlaySessionLossObserved = false;
    _overlaySessionGrowthObserved = false;
    _noteOverlayConnectivity(
      previous == 0
          ? 'overlay sessions restored'
          : 'overlay sessions restored after partial loss',
    );
  }

  void _noteOverlayConnectivity(String description) {
    if (_disposed) return;
    final network = _overlayAdmissionNetwork;
    // The dispatch result and native admission arrive on independent streams.
    // Remember the hint for the matching attachment and early peer signal.
    _lastObservedOverlayAdmissionNetwork = network;
    // A queued admission can be delivered after the local network is gone.
    // It cannot wake recovery until there is a usable local attachment.
    if (_networkOffline) return;
    _applyOverlayAdmission(network, description);
  }

  void _applyOverlayAdmission(int network, String description) {
    _relayConnectionGeneration++;
    _lastOverlayAdmissionNetwork = network;
    final waiting = _relayRebuildAdmission;
    if (waiting != null && !waiting.isCompleted) waiting.complete(true);
    final call = _current;
    if (call != null) {
      devLog(() => 'xVeil[call-media]: $description');
      _wakeDeferredRelay(call.peer, call.callId);
      _announceHandoverHealth();
      final onAdmission = _onLateP2PAdmission;
      if (onAdmission != null) {
        onAdmission();
      } else if (call.transport == CallTransportKind.relay) {
        // Discovery can finish before the direct registration arrives. Let
        // the event check the device even with no discovery in flight, but
        // don't start another identity lookup for an unrelated registration.
        unawaited(_checkLateP2P(_LateP2PCheck.admissionOnly));
      }
    }
  }

  void _announceHandoverHealth({bool retryOnRouteChange = true}) {
    final pending = _pendingHandoverHealth;
    final call = _current;
    if (pending == null ||
        call == null ||
        call.callId != pending.callId ||
        call.status != CallStatus.active ||
        pending.network != _lastObservedOverlayAdmissionNetwork ||
        pending.network != _overlayAdmissionNetwork ||
        !_elapsedNow().isBefore(pending.until)) {
      return;
    }
    _pendingHandoverHealth = null;
    Call? currentOwner() {
      final current = _current;
      if (_disposed ||
          _networkOffline ||
          current == null ||
          current.callId != pending.callId ||
          current.status != CallStatus.active ||
          current.peer != call.peer ||
          current.peerDevice != call.peerDevice ||
          pending.network != _overlayAdmissionNetwork ||
          !_elapsedNow().isBefore(pending.until)) {
        return null;
      }
      return current;
    }

    var mayRetry = retryOnRouteChange;
    // The peer's timeout can precede our next beat, and the old media route
    // may still be stalled. Use the live signaling lanes.
    final suggestRelay =
        _isActiveDirectCall(call) &&
        _directLossReportedOnNetwork == pending.network;
    if (suggestRelay) {
      devLog(
        () => 'xVeil[call-media]: announcing direct loss on reconnected overlay',
      );
    }
    unawaited(
      _announceCapture(
        allowCompactHealth: false,
        relayRecoverySuggested: suggestRelay,
        admitHealth: () {
          final current = currentOwner();
          if (current == null) return false;
          if (current.transport == call.transport) return true;
          if (mayRetry) {
            mayRetry = false;
            // Send a fresh snapshot once, even if another leg of the old
            // send is still waiting. Keep the original handover deadline.
            scheduleMicrotask(() {
              if (_pendingHandoverHealth == null && currentOwner() != null) {
                _pendingHandoverHealth = pending;
                _announceHandoverHealth(retryOnRouteChange: false);
              }
            });
          }
          return false;
        },
      ),
    );
  }

  void _cancelRelayCandidateRetry() {
    _relayCandidateRetryTimer?.cancel();
    _relayCandidateRetryTimer = null;
    final retry = _relayCandidateRetry;
    _relayCandidateRetry = null;
    retry?.handoverLiveness?.released.complete();
  }

  void _notePeerDirectLoss(Call call, CallSignal signal) {
    final at = signal.stateStamp;
    if (signal.transport?.kind != CallTransportKind.p2p ||
        signal.onBehalfOf != null ||
        signal.mediaRepairRequested ||
        signal.videoRepairRequested ||
        at == null ||
        at <= _lastTransportInfoAtMs ||
        at < _lastPeerRouteHealthAtMs) {
      return;
    }
    // A coincident ordinary direct heartbeat can have the same timestamp.
    _requestRelayOnPeerPathLoss(call);
  }

  void _requestRelayOnPeerPathLoss(Call call, {bool fromProbe = false}) {
    if (_disposed ||
        _networkOffline ||
        !_isActiveDirectCall(call) ||
        _peerDirectLossWake != _PeerRelayWake.available) {
      return;
    }
    // Both authenticated observations share one wake on this direct route.
    // The candidate still earns a fresh echo in the existing route operation.
    if (fromProbe) {
      devLog(
        () => 'xVeil[call-media]: authenticated relay probe woke recovery',
      );
    }
    if (_relayFallbackFlight != null ||
        _relayCandidateRetry?.callId == call.callId) {
      _peerDirectLossWake = _PeerRelayWake.requested;
      _wakeDeferredRelay(call.peer, call.callId);
      return;
    }
    _peerDirectLossWake = _PeerRelayWake.used;
    devLog(() => 'xVeil[call-media]: peer lost direct session; probing relay');
    unawaited(_followRelayFallback(call.peer, call.callId));
  }

  void _notePeerRelay(Call call, CallSignal signal) {
    if (_peerRelayWake != _PeerRelayWake.available ||
        signal.stateStamp == null ||
        signal.transport?.kind != CallTransportKind.relay ||
        signal.p2pUpgradeAllowed == null ||
        call.status != CallStatus.active ||
        call.transport != CallTransportKind.p2p ||
        (_relayCandidateRetry?.callId != call.callId &&
            _relayFallbackFlight?.callId != call.callId)) {
      return;
    }
    // The peer report can advance an existing recovery once. A stream of
    // fresh heartbeats must still respect the normal retry cadence.
    _peerRelayWake = _PeerRelayWake.requested;
    _wakeDeferredRelay(call.peer, call.callId);
  }

  void _armRelayCandidateRetry(
    NodeId peer,
    String callId,
    Duration delay, {
    _RelayRetryTrigger trigger = _RelayRetryTrigger.timer,
  }) {
    _relayCandidateRetryTimer?.cancel();
    late final Timer timer;
    timer = Timer(delay, () {
      if (!identical(_relayCandidateRetryTimer, timer)) return;
      _relayCandidateRetryTimer = null;
      _wakeDeferredRelay(peer, callId, trigger: trigger);
    });
    _relayCandidateRetryTimer = timer;
  }

  void _wakeDeferredRelay(
    NodeId peer,
    String callId, {
    _RelayRetryTrigger trigger = _RelayRetryTrigger.overlay,
  }) {
    final retry = _relayCandidateRetry;
    if (retry == null || retry.callId != callId) return;
    final call = _current;
    if (_disposed ||
        call == null ||
        call.callId != callId ||
        call.peer != peer ||
        call.status != CallStatus.active ||
        call.transport != CallTransportKind.p2p ||
        call.localPosture != CallPosture.direct ||
        call.peerPosture != CallPosture.direct) {
      _cancelRelayCandidateRetry();
      return;
    }
    if (_networkOffline || _relayFallbackFlight != null) return;
    if (_media?.isRepairingReceiveSession != false) {
      // A native rebuild may outlive the failed candidate. Retain the intent
      // without interrupting that operation or losing the reconnect wake.
      _armRelayCandidateRetry(
        peer,
        callId,
        const Duration(seconds: 1),
        trigger: trigger,
      );
      return;
    }
    // A wake hint cannot authorize a route. The native candidate still needs
    // fresh sealed proof.
    // A wake can start an extra attempt before a scheduled opportunity.
    // Keep that opportunity if the extra attempt fails. An attempt that
    // starts at or after it consumes it and returns to the steady cadence.
    final peerLostDirect = _peerDirectLossWake == _PeerRelayWake.requested;
    if (peerLostDirect) _peerDirectLossWake = _PeerRelayWake.used;
    final retryAt = trigger == _RelayRetryTrigger.closedDirect || peerLostDirect
        ? retry.until
        : retry.preservedRetryAt;
    final retryBy = retryAt != null && _elapsedNow().isBefore(retryAt) ? retryAt : null;
    _cancelRelayCandidateRetry();
    if (_peerRelayWake == _PeerRelayWake.requested) {
      _peerRelayWake = _PeerRelayWake.used;
      devLog(() => 'xVeil[call-media]: peer on relay; retrying deferred relay');
    } else if (peerLostDirect) {
      devLog(
        () => 'xVeil[call-media]: peer lost direct session; retrying relay',
      );
    } else {
      devLog(() => switch (trigger) {
        _RelayRetryTrigger.overlay =>
          'xVeil[call-media]: overlay reconnected; retrying deferred relay',
        _RelayRetryTrigger.timer =>
          'xVeil[call-media]: deferred relay retry deadline reached',
        _RelayRetryTrigger.closedDirect =>
          'xVeil[call-media]: closed direct session woke relay retry',
      });
    }
    unawaited(_followRelayFallback(peer, callId, retryBy: retryBy));
  }

  Future<void> _followRelayFallback(
    NodeId peer,
    String callId, {
    DateTime? retryBy,
    bool rebuilding = false,
  }) {
    final call = _current;
    if (_disposed ||
        call == null ||
        call.callId != callId ||
        call.peer != peer ||
        !call.isLive) {
      return Future.value();
    }
    final pending = _relayFallbackFlight;
    if (pending != null && pending.peer == peer && pending.callId == callId) {
      return pending.future;
    }
    if (_relayCandidateRetry?.callId == callId &&
        _elapsedNow().isBefore(_relayCandidateRetry!.until)) {
      return Future.value();
    }
    final connections = _relayConnectionGeneration;
    final livenessUntil = _elapsedNow().add(kCallMediaStartTimeout);
    _cancelRelayCandidateRetry();
    if (rebuilding) _livenessProbeToken = null;
    late final Future<void> future;
    future = _applyRelayFallback(
      peer,
      callId,
      retryBy: retryBy,
      rebuilding: rebuilding,
      livenessUntil: livenessUntil,
    ).whenComplete(
      () {
        if (identical(_relayFallbackFlight?.future, future)) {
          _relayFallbackFlight = null;
          // Keep hints that arrived while the old candidate was qualifying.
          if (connections != _relayConnectionGeneration ||
              _peerRelayWake == _PeerRelayWake.requested ||
              _peerDirectLossWake == _PeerRelayWake.requested) {
            _wakeDeferredRelay(peer, callId);
          }
          if (_current?.transport == CallTransportKind.relay) {
            _resumeLateP2PAfterRelay(connections);
          }
        }
      },
    );
    _relayFallbackFlight = (
      peer: peer,
      callId: callId,
      rebuilding: rebuilding,
      livenessUntil: livenessUntil,
      future: future,
    );
    return future;
  }

  Future<void> _applyRelayFallback(
    NodeId peer,
    String callId, {
    DateTime? retryBy,
    required bool rebuilding,
    required DateTime livenessUntil,
  }) async {
    final media = _media;
    final before = _current;
    if (_disposed ||
        media == null ||
        before == null ||
        before.callId != callId ||
        before.peer != peer ||
        !before.isLive) {
      return;
    }
    _rearmP2PAfterRelay(allowAdmissionWake: false);
    // Supersede an in-flight P2P start. Its eventual failure belongs to the
    // abandoned route and must not tear down the relay session opened below.
    final epoch = ++_mediaOperationEpoch;
    Call? fallbackOwner() {
      final call = _current;
      if (_disposed ||
          epoch != _mediaOperationEpoch ||
          call == null ||
          call.callId != callId ||
          call.peer != peer ||
          !call.isLive) {
        return null;
      }
      return call;
    }

    Future<bool> openRelay() async {
      try {
        return await media.switchRoute(CallTransportKind.relay);
      } catch (error) {
        devLog(
          () => 'xVeil[call-media]: relay follow failed call=$callId: $error',
        );
        return false;
      }
    }

    final deadline = Completer<bool>();
    bool needsRelayRebuild() =>
        !deadline.isCompleted &&
        fallbackOwner() != null &&
        media.activeTransport == null;

    Future<bool> rebuildRelay() async {
      var retriedOnSameNetwork = false;
      while (needsRelayRebuild()) {
        final connections = _relayConnectionGeneration;
        final network = _overlayAdmissionNetwork;
        if (await openRelay()) return true;
        if (network == _overlayAdmissionNetwork) {
          // A new session can register while this attempt is opening a
          // route on the same attachment. Let it help once per rebuild.
          // A changed peer count alone does not witness a registration.
          if (retriedOnSameNetwork ||
              _overlaySessionAdmissions == null ||
              !_hasCurrentRelayAdmissionSince(connections)) {
            return false;
          }
          retriedOnSameNetwork = true;
          continue;
        }
        // An open overtaken by a network change can be replaced after a
        // current registration. Every attempt shares the original deadline.
        while (needsRelayRebuild() &&
            !_hasCurrentRelayAdmissionSince(connections)) {
          if (!await _waitForRelayRebuildAdmission(deadline.future)) {
            return false;
          }
        }
      }
      return false;
    }

    final startBudget = before.media.video || before.media.screen
        ? kCallVisualMediaStartTimeout
        : kCallMediaStartTimeout;
    final network = _overlayAdmissionNetwork;
    final ok = rebuilding
        ? await rebuildRelay().timeout(
            startBudget,
            onTimeout: () {
              deadline.complete(false);
              devLog(() => 'xVeil[call-media]: relay rebuild timed out');
              return false;
            },
          )
        : await openRelay();
    final cur = fallbackOwner();
    if (cur == null) return;
    if (ok && media.activeTransport == CallTransportKind.relay) {
      _cancelRelayCandidateRetry();
      // Starting the fallback cleared old readiness. A dated peer update
      // received while this relay was opening still counts on this attachment.
      _rearmP2PAfterRelay(
        allowAdmissionWake: true,
        keepCurrentPeerReadiness: true,
      );
      final settled = cur.copyWith(
        transport: CallTransportKind.relay,
        status: cur.status == CallStatus.connecting
            ? CallStatus.active
            : cur.status,
      );
      _set(settled);
      // Announce the surviving relay while preserving original consent.
      // A later return still needs fresh readiness and delivery qualification.
      _announceCallRoute(
        settled,
        CallTransportKind.relay,
        mirrorOnMedia:
            before.status == CallStatus.active &&
            before.transport == CallTransportKind.p2p,
      );
      return;
    }
    if (!ok &&
        cur.status == CallStatus.active &&
        cur.transport == CallTransportKind.p2p &&
        media.activeTransport == CallTransportKind.p2p) {
      // A candidate can be locally admitted while its peer echo is late or
      // absent. The old engine still owns its route. Keep it alive and bound
      // retries instead of ending a call on an unproven replacement path.
      final now = _elapsedNow();
      // A probe can fail while the replacement path is still coming up.
      // Keep the scheduled opportunity, including when it elapsed during
      // this attempt. The following attempt returns to the normal cadence.
      final delay = switch (retryBy?.difference(now)) {
        final remaining? when remaining.isNegative => Duration.zero,
        final remaining? when remaining < kCallRelayCandidateRetry => remaining,
        _ => kCallRelayCandidateRetry,
      };
      _relayCandidateRetry = (
        callId: callId,
        failedAt: now,
        until: now.add(delay),
        preservedRetryAt: retryBy,
        handoverLiveness: network == _overlayAdmissionNetwork
            ? null
            : (until: livenessUntil, released: Completer<void>()),
      );
      // Inbound media may stay fresh while our outbound P2P path is dead.
      // A cooldown alone never retries in that asymmetric state: silence
      // detection will not fire and the peer may already be sending relay.
      _armRelayCandidateRetry(cur.peer, cur.callId, delay);
      _lateP2PLocalReady = true;
      devLog(() => 'xVeil[call-media]: relay candidate deferred; kept direct');
      return;
    }
    unawaited(
      _sendControl(peer, callId, CallSignalType.end, CallEndReason.error),
    );
    _end(
      CallEndReason.error,
      origin: before.transport == CallTransportKind.relay
          ? CallEndOrigin.mediaRepairFailure
          : CallEndOrigin.routeHandoverFailure,
    );
  }

  /// Exercise the existing direct-to-relay recovery on an authenticated stand.
  /// The diagnostic hook must never expose an anonymous call or start a route
  /// for a call that is still ringing/connecting. Signaling and operation
  /// serialization stay identical to the real outage recovery below.
  Future<bool> requestRelayRecoveryForDiagnostics() async {
    final call = _current;
    if (_disposed ||
        call == null ||
        call.status != CallStatus.active ||
        call.transport != CallTransportKind.p2p ||
        call.localPosture != CallPosture.direct ||
        call.peerPosture != CallPosture.direct) {
      return false;
    }
    await _recoverSilentDirect(
      call,
      origin: CallRelayRecoveryOrigin.diagnostic,
    );
    final current = _current;
    return !_disposed &&
        current?.callId == call.callId &&
        current?.status == CallStatus.active &&
        current?.transport == CallTransportKind.relay;
  }

  /// Both control and media can disappear with a punched UDP path. Waiting
  /// for the peer's repair request then cannot recover this endpoint. After
  /// the existing receive grace, use the already permitted direct-posture
  /// relay and announce it on the durable live lanes.
  Future<void> _recoverSilentDirect(
    Call call, {
    required CallRelayRecoveryOrigin origin,
    Duration? confirmedAudioSilence,
    DateTime? retryBy,
  }) async {
    if (_relayFallbackFlight != null ||
        (_relayCandidateRetry?.callId == call.callId &&
            _elapsedNow().isBefore(_relayCandidateRetry!.until)) ||
        call.transport != CallTransportKind.p2p ||
        call.localPosture != CallPosture.direct ||
        call.peerPosture != CallPosture.direct) {
      return;
    }
    if (kDiagnosticReportEnabled) {
      diagnosticJournal.record(
        DiagnosticEvent.callRelayRecovery,
        values: {
          DiagnosticMetric.origin: origin.index,
          DiagnosticMetric.audioReceiveAgeMs:
              ?confirmedAudioSilence?.inMilliseconds,
        },
      );
    }
    devLog(
      () =>
          'xVeil[call-media]: silent direct path — relay recovery '
          'call=${call.callId}',
    );
    await _followRelayFallback(call.peer, call.callId, retryBy: retryBy);
  }

  bool _isActiveDirectCall(Call call) =>
      call.status == CallStatus.active &&
      call.transport == CallTransportKind.p2p &&
      call.localPosture == CallPosture.direct &&
      call.peerPosture == CallPosture.direct;

  bool _canInspectDirectSession(Call call) =>
      !_disposed &&
      !_networkOffline &&
      _isActiveDirectCall(call) &&
      _relayRebuildAdmission == null &&
      _relayFallbackFlight == null &&
      _media?.isRepairingReceiveSession == false;

  bool _directSessionSilent(Call call) => _mediaReceiveNeedsRepair(
    call,
    after: kCallDirectSessionSilence,
    ignoreCapturePosture: true,
  );

  bool _establishedAudioReceiveStalled(
    Call call, {
    DateTime? latestRxAt,
    DateTime? routeStartedAt,
  }) {
    final media = _media;
    final audioRx = latestRxAt ?? media?.lastAudioRxAt;
    final expectedSince = _peerAudioExpectedSince;
    if (media == null ||
        !media.hasAudioReceiveTelemetry ||
        !call.media.audio ||
        call.peerCapture?.audio != true ||
        audioRx == null ||
        expectedSince == null) {
      return false;
    }
    var since = _callReceiveFloor;
    if (routeStartedAt != null && routeStartedAt.isAfter(since)) {
      since = routeStartedAt;
    }
    final sessionStart = media.receiveSessionStartedAt;
    if (sessionStart != null && sessionStart.isAfter(since)) {
      since = sessionStart;
    }
    if (expectedSince.isAfter(since)) since = expectedSince;
    // A new receive session or unmute must first establish actual audio.
    // Old counters cannot shorten startup grace on the replacement route.
    return !audioRx.isBefore(since) &&
        _elapsedNow().difference(audioRx) >= kCallDirectSessionSilence;
  }

  void _finishMediaWatchdogCheck() {
    _mediaWatchdogCheckBusy = false;
    if (!_directHandoverCheckPending) return;
    _directHandoverCheckPending = false;
    // Coalesce changes that arrived while reading the previous path. The
    // latest handover can use the freed slot before the next watchdog tick.
    final call = _current;
    if (call != null) unawaited(_checkLostDirectSession(call));
  }

  Future<void> _checkRelayHandoverAudio(Call call) async {
    final media = _media;
    final handover = _relayHandover;
    if (media == null || handover == null || _mediaWatchdogCheckBusy) return;
    final networkVersion = _networkObservationVersion;
    final handoverAt = handover.at;
    bool canProbe() =>
        !handover.probeRetrySpent &&
        handover.failedProbeGeneration != _relayConnectionGeneration;

    final cachedAudio = media.lastAudioRxAt;
    // Waiting for admission limits unproven probes. Audio that actually
    // arrived after the handover can still justify a confirmed early repair.
    if (!canProbe() &&
        (cachedAudio == null || cachedAudio.isBefore(handoverAt))) {
      return;
    }

    // The handover window applies to the last audio before the outage.
    // A packet near its end still needs the full silence interval, the
    // next watchdog tick, and a bounded native confirmation.
    final windowEnd = handoverAt.add(kCallMediaRepairAfter);
    final checkUntil = windowEnd.add(
      kCallDirectSessionSilence + _mediaWatchdogInterval,
    );

    bool stillOnHandover() =>
        !_disposed &&
        networkVersion == _networkObservationVersion &&
        _relayHandover == handover &&
        !(_lateP2PBusy && _lateP2PAttempted) &&
        _mediaRepair?.epoch != _mediaOperationEpoch &&
        !_relayRebuildInProgress &&
        media.activeTransport == CallTransportKind.relay;

    // A recent packet from before a local network change can justify a safe
    // probe, but only after a full silence interval on the new network.
    final audioFloor = handover.localNetworkChanged
        ? handoverAt.subtract(kCallDirectSessionSilence)
        : handoverAt;
    bool stalled(Call call, DateTime? audioRxAt) =>
        audioRxAt != null &&
        audioRxAt.isBefore(windowEnd) &&
        _establishedAudioReceiveStalled(
          call,
          latestRxAt: audioRxAt,
          routeStartedAt: audioFloor,
        );

    if (!_elapsedNow().isBefore(checkUntil) ||
        _elapsedNow().difference(handoverAt) < kCallDirectSessionSilence ||
        !stillOnHandover() ||
        media.isRepairingReceiveSession ||
        !stalled(call, cachedAudio)) {
      return;
    }

    var epoch = _mediaOperationEpoch;
    Call? ownedCall() {
      final current = _current;
      if (!stillOnHandover() ||
          epoch != _mediaOperationEpoch ||
          current == null ||
          current.callId != call.callId ||
          current.peer != call.peer ||
          current.peerDevice != call.peerDevice ||
          current.status != CallStatus.active ||
          current.transport != CallTransportKind.relay) {
        return null;
      }
      return current;
    }

    Future<DateTime?> readAudio() async {
      try {
        return await media.readLatestAudioRxAt().timeout(
          kCallLivenessSnapshotTimeout,
          onTimeout: () => null,
        );
      } catch (_) {
        // An unavailable snapshot leaves the ordinary deadline in charge.
        return null;
      }
    }

    _mediaWatchdogCheckBusy = true;
    final DateTime? latestRxAt;
    try {
      latestRxAt = await readAudio();
    } finally {
      _finishMediaWatchdogCheck();
    }
    final current = ownedCall();
    if (current == null ||
        latestRxAt == null ||
        media.isRepairingReceiveSession ||
        !stalled(current, latestRxAt)) {
      return;
    }

    // Before any audio has arrived on the new network, keep the active
    // channel open. Only a candidate with a fresh peer echo may replace it.
    if (latestRxAt.isBefore(handoverAt)) {
      if (!canProbe()) return;
      if (handover.failedProbeGeneration != null) {
        devLog(() => 'xVeil[call-media]: retrying relay probe after admission');
      }
      final probeGeneration = _relayConnectionGeneration;
      var refreshed = false;
      var originalRelayRecovered = false;
      // Qualify the replacement relay before an outstanding direct
      // admission read can switch routes. The existing relay keeps carrying
      // media while we wait for the peer's echo on the candidate.
      epoch = ++_mediaOperationEpoch;
      final retiredCheck = _retireLateP2PCheck();
      final handoverUntil = handoverAt.add(kCallLivenessTimeout);
      final probeUntil = _elapsedNow().add(kCallMediaStartTimeout);
      final probe = (
        epoch: epoch,
        networkVersion: networkVersion,
        until: probeUntil.isBefore(handoverUntil) ? probeUntil : handoverUntil,
        released: Completer<void>(),
      );
      _relayHandoverProbe = probe;
      _mediaWatchdogCheckBusy = true;
      try {
        refreshed = await media.refreshRelayRoute(
          canCommit: () async {
            if (ownedCall() == null || !_elapsedNow().isBefore(probe.until)) {
              return false;
            }
            final latest = await readAudio();
            final live = ownedCall();
            if (live == null || latest == null) return false;
            final now = _elapsedNow();
            if (!now.isBefore(probe.until)) return false;
            originalRelayRecovered =
                !latest.isBefore(handoverAt) &&
                !latest.isAfter(now) &&
                now.difference(latest) < kCallDirectSessionSilence;
            return stalled(live, latest);
          },
        );
      } catch (_) {
        devLog(() => 'xVeil[call-media]: early relay probe failed');
      } finally {
        if (_relayHandoverProbe == probe) _relayHandoverProbe = null;
        probe.released.complete();
        // A fresh packet on the original relay can cancel the replacement.
        // Its recovery also releases direct checks deferred by this probe.
        final relayUsable =
            (refreshed || originalRelayRecovered) && ownedCall() != null;
        if (_relayHandover == handover) {
          // Admission during the probe also counts. Allow one probe retry,
          // but keep observing actual audio even after that retry fails.
          _relayHandover =
              !refreshed && ownedCall() != null && _elapsedNow().isBefore(checkUntil)
              ? (
                  at: handoverAt,
                  localNetworkChanged: handover.localNetworkChanged,
                  failedProbeGeneration: probeGeneration,
                  probeRetrySpent: handover.failedProbeGeneration != null,
                )
              : null;
        }
        _finishMediaWatchdogCheck();
        if (relayUsable) {
          _resumeLateP2PAfterRelay(
            probeGeneration,
            allowDiscovery:
                retiredCheck != null &&
                retiredCheck != _LateP2PCheck.admissionOnly,
          );
        }
      }
      return;
    }

    // Spend at most one early rebuild per handover.
    _relayHandover = null;
    final ageMs = _elapsedNow().difference(latestRxAt).inMilliseconds;
    devLog(
      () =>
          'xVeil[call-media]: relay handover audio stalled — early repair '
          'native_age=${ageMs}ms',
    );
    await _repairMediaRoute(current.peer, current.callId);
  }

  Future<void> _checkLostDirectSession(Call call) async {
    final media = _media;
    if (media == null ||
        _mediaWatchdogCheckBusy ||
        !_canInspectDirectSession(call)) {
      return;
    }
    final networkChangedAt = _localNetworkHandoverAt;
    final handoverDeadline = networkChangedAt?.add(kCallDirectSessionSilence);
    bool sameHandover() =>
        networkChangedAt != null &&
        networkChangedAt == _localNetworkHandoverAt;

    // A local network change can retire the direct session before the normal
    // silence interval has elapsed. Use it only to ask for current admission.
    final early = !_directSessionSilent(call);
    if (early &&
        (handoverDeadline == null || !_elapsedNow().isBefore(handoverDeadline))) {
      return;
    }
    final networkVersion = _networkObservationVersion;
    var connectionGeneration = _relayConnectionGeneration;
    final mediaEpoch = _mediaOperationEpoch;
    Call? ownedCall({bool requireUnchangedAdmission = true}) {
      final current = _current;
      if (networkVersion != _networkObservationVersion ||
          (requireUnchangedAdmission &&
              connectionGeneration != _relayConnectionGeneration) ||
          mediaEpoch != _mediaOperationEpoch ||
          current == null ||
          current.callId != call.callId ||
          current.peer != call.peer ||
          current.peerDevice != call.peerDevice ||
          !_canInspectDirectSession(current)) {
        return null;
      }
      return current;
    }

    final retry = _relayCandidateRetry;
    // The endpoint switching networks already retries on its own admission.
    // The far endpoint can have the same relay sessions throughout.
    final canAdvanceRetry =
        !early &&
        networkChangedAt == null &&
        !_closedDirectRetrySpent &&
        retry != null &&
        retry.callId == call.callId &&
        retry.handoverLiveness == null &&
        _elapsedNow().isBefore(retry.until) &&
        _elapsedNow().difference(retry.failedAt) >= _mediaWatchdogInterval;

    if (!canAdvanceRetry && _establishedAudioReceiveStalled(call)) {
      _mediaWatchdogCheckBusy = true;
      DateTime? latestRxAt;
      try {
        latestRxAt = await media.readLatestAudioRxAt().timeout(
          const Duration(seconds: 2),
          onTimeout: () => null,
        );
      } catch (_) {
        // An unavailable snapshot cannot confirm the cached outage.
      } finally {
        _finishMediaWatchdogCheck();
      }
      final current = ownedCall();
      if (current == null || !_directSessionSilent(current)) {
        return;
      }
      if (latestRxAt != null) {
        if (!_establishedAudioReceiveStalled(current, latestRxAt: latestRxAt)) {
          devLog(
            () =>
                'xVeil[call-media]: fresh audio cancels cached direct outage '
                'call=${call.callId}',
          );
          return;
        }
        // Primary QUIC can stop delivering while parent admission, RTCP or video
        // still works. Recover on permitted live relay lanes; do not wait for a
        // negative parent query or a peer repair message on the stalled path.
        devLog(
          () =>
              'xVeil[call-media]: established direct audio stalled — '
              'early relay recovery call=${call.callId} '
              'native_age=${_elapsedNow().difference(latestRxAt!).inMilliseconds}ms',
        );
        await _recoverSilentDirect(
          current,
          origin: CallRelayRecoveryOrigin.establishedAudioStalled,
          confirmedAudioSilence: _elapsedNow().difference(latestRxAt),
        );
        return;
      }
      // Missing audio telemetry cannot confirm an audio outage. A current
      // negative admission can still independently confirm session loss.
    }
    if (_mediaWatchdogCheckBusy) return;
    _mediaWatchdogCheckBusy = true;
    Future<bool?> readAdmission() => media
        .currentDirectPeerAdmission(call)
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
    bool? admitted;
    try {
      admitted = await readAdmission();
      // The deadline bounds when a check can start. Its bounded replies
      // remain useful for as long as this handover still owns the check.
      if (early && admitted == false && sameHandover() && ownedCall() != null) {
        DateTime? latestRxAt;
        try {
          latestRxAt = await media.readLatestMediaRxAt().timeout(
            kCallLivenessSnapshotTimeout,
          );
        } catch (_) {
          // The receive snapshot is supplementary. Its failure does not
          // erase an answer from the outgoing session registry.
        }
        if (sameHandover() &&
            ownedCall() != null &&
            ((latestRxAt ?? media.lastMediaRxAt)?.isAfter(networkChangedAt!) ??
                false)) {
          // Inbound activity can be buffered traffic from the old path or a
          // sign of a replacement. Recheck the sender after the observation.
          // A receipt alone cannot restore a missing outbound session.
          admitted = await readAdmission();
          devLog(
            () => 'xVeil[call-media]: handover admission rechecked after '
                'inbound media result=${admitted ?? 'unknown'}',
          );
        }
      }
      // An overlay registration invalidates the old answer, but may have
      // been for another node. Read this peer once more on the same network
      // before releasing the early handover check, even if its start window
      // has closed. Another registration still invalidates the new answer.
      if (early &&
          connectionGeneration != _relayConnectionGeneration &&
          sameHandover() &&
          ownedCall(requireUnchangedAdmission: false) != null) {
        connectionGeneration = _relayConnectionGeneration;
        admitted = await readAdmission();
      }
    } catch (_) {
      // A failed query is not proof of a closed session.
      admitted = null;
    } finally {
      _finishMediaWatchdogCheck();
    }
    final current = ownedCall();
    if (admitted != false ||
        current == null ||
        (early ? !sameHandover() : !_directSessionSilent(current))) {
      return;
    }
    if (canAdvanceRetry && _relayCandidateRetry == retry) {
      // A fresh registry result confirms that the direct sender is gone.
      // Try the retained relay once before the regular retry deadline. The
      // existing sealed peer probe still decides whether it can take over.
      _closedDirectRetrySpent = true;
      _wakeDeferredRelay(
        current.peer,
        current.callId,
        trigger: _RelayRetryTrigger.closedDirect,
      );
      return;
    }
    if (networkChangedAt != null && sameHandover()) {
      final network = _overlayAdmissionNetwork;
      final until = networkChangedAt.add(kCallLivenessTimeout);
      if (_directLossReportedOnNetwork != network && _elapsedNow().isBefore(until)) {
        _directLossReportedOnNetwork = network;
        _pendingHandoverHealth ??= (
          callId: current.callId,
          network: network,
          until: until,
        );
        _announceHandoverHealth();
      }
    }
    devLog(
      () => early
          ? 'xVeil[call-media]: direct session closed after local handover — '
                'early relay recovery call=${call.callId}'
          : 'xVeil[call-media]: silent direct session closed — '
                'early relay recovery call=${call.callId}',
    );
    await _recoverSilentDirect(
      current,
      origin: early
          ? CallRelayRecoveryOrigin.networkHandover
          : CallRelayRecoveryOrigin.directSessionClosed,
      retryBy: early && _elapsedNow().isBefore(handoverDeadline!)
          ? handoverDeadline
          : null,
    );
  }

  void _announceCallRoute(
    Call call,
    CallTransportKind route, {
    bool mirrorOnMedia = false,
  }) {
    final direct = route == CallTransportKind.p2p;
    if (direct && _pendingDirectReadiness != null) return;
    final readiness = direct ? Object() : null;
    if (readiness != null) _pendingDirectReadiness = readiness;
    // Signal over the durable lanes, but let the media route queue run while
    // the outbox is busy. The native candidate still needs sealed peer proof.
    // Date the announcement before contact lookup or storage can delay it.
    final signal = _stampStateControl(CallSignal(
      callId: call.callId,
      type: CallSignalType.transportInfo,
      transport: CallTransportProposal(route),
      p2pUpgradeAllowed: direct ? null : _lateP2PConsent,
      sentAtMs: _now().millisecondsSinceEpoch,
      protocolVersion: _signalProtocolVersion,
    ));
    if (mirrorOnMedia &&
        !_disposed &&
        _current?.callId == call.callId &&
        signal.isEphemeralCallControl &&
        (call.peerProtocolVersion ?? 1) >= kCallCompactHealthMinVersion) {
      // The qualified relay can already carry this call while ratchet or
      // mailbox traffic is stalled. Keep the durable copy below as a backstop.
      if (_trySendEphemeralCallControl(signal)) {
        devLog(() => 'xVeil[call-media]: relay settlement queued on media');
      }
    }
    unawaited(() async {
      try {
        await _sendCallSignal(call.peer, signal);
      } catch (error) {
        devLog(() => 'xVeil[call-media]: ${route.name} route send failed: $error');
      } finally {
        if (readiness != null && identical(_pendingDirectReadiness, readiness)) {
          _pendingDirectReadiness = null;
        }
      }
    }());
  }

  void _onOffer(NodeId peer, CallSignal sig) {
    if (_isFinished(peer, sig.callId)) {
      diagnosticJournal.record(
        DiagnosticEvent.callReplayRejected,
        minInterval: const Duration(seconds: 1),
      );
      devLog(
        () =>
            'xVeil[call-sig]: offer ${sig.callId} ignored — that call is '
            'already over on this device',
      );
      return;
    }
    final existing = _current;
    if (existing != null && existing.callId == sig.callId) {
      // A re-driven copy of the call we are already in (durable offers keep
      // re-driving until acked, and an ACK can be lost).
      // Answering it with `busy` — the old behavior — had the answering
      // device shelling its own caller with busy storms, one per re-drive.
      return;
    }
    // Decide before glare handling or claiming the shared media slot.
    if (incomingPolicy != null && incomingPolicy!.value?.direct != true) {
      if (incomingPolicy!.value != null) {
        _rememberFinished(peer, sig.callId);
        unawaited(_sendControl(
          peer, sig.callId, CallSignalType.reject, CallEndReason.declined,
        ));
      }
      return;
    }
    if (existing != null && existing.isLive) {
      // Glare: we each offered at the same time. Deterministic tie-break — the
      // lexicographically-smaller callId wins as the caller; the loser adopts
      // the winner's offer. Any other busy case → tell them we're busy.
      final glare =
          existing.peer == peer &&
          existing.direction == CallDirection.outgoing &&
          existing.status == CallStatus.dialing;
      if (glare && sig.callId.compareTo(existing.callId) < 0) {
        _cancelRingTimeout(); // our outgoing offer loses; adopt their incoming
      } else {
        unawaited(
          _sendControl(
            peer,
            sig.callId,
            CallSignalType.busy,
            CallEndReason.busy,
          ),
        );
        return;
      }
    }
    if (existing == null && !_takeSlot()) {
      unawaited(
        _sendControl(peer, sig.callId, CallSignalType.busy, CallEndReason.busy),
      );
      return;
    }
    final offeredMedia = sig.media ?? const CallMedia(audio: true);
    final peerMediaKey = decodeCallMediaKeyContribution(sig.mediaKey) == null
        ? null
        : sig.mediaKey;
    NodeId? callerDevice;
    if (sig.posture == CallPosture.direct && sig.replyDevice != null) {
      try {
        callerDevice = NodeId.fromHex(sig.replyDevice!);
        _messaging.pinCallReplyDevice(sig.callId, peer, callerDevice);
      } catch (_) {
        devLog(() => 'xVeil[call-sig]: invalid reply device in offer');
      }
    }
    _set(
      Call(
        callId: sig.callId,
        peer: peer,
        peerIdentity: peer,
        peerDevice: callerDevice,
        direction: CallDirection.incoming,
        media: offeredMedia,
        status: CallStatus.ringing,
        localPosture: _localPosture,
        peerPosture: sig.posture,
        startedAt: _now(),
        transport: sig.transport?.kind,
        peerProtocolVersion: sig.protocolVersion,
        micOn: !_startMuted,
        cameraOn: offeredMedia.video,
        // See placeCall: never gated, on either side of the handshake.
        localMediaKey: generateCallMediaKeyContribution(),
        peerMediaKey: peerMediaKey,
      ),
    );
    _armRingTimeout(sig.callId);
    // Device fan-out: the caller could only reach ONE of this identity's
    // devices (rendezvous picks one), so the device it reached rings the
    // rest. Only the ORIGINAL copy forwards — a relayed one stops here, or
    // two siblings would bounce the offer between them forever.
    if (sig.onBehalfOf == null) {
      unawaited(_relayOfferToSiblings(peer, sig));
    }
  }

  /// The caller is gone — which of its signals says so.
  ///
  /// `reject` and `busy` are what WE answer with, never what a caller sends to
  /// a ringing device, so they are not here.
  static bool _endedRemotely(CallSignalType type) =>
      type == CallSignalType.cancel || type == CallSignalType.end;

  /// Caller/call pairs whose offer this device fanned out, so their ending
  /// can follow the same path.
  ///
  /// Bounded: a set that only grows would keep every call id this device ever
  /// relayed for the life of the process. Ids are dropped as soon as the end
  /// is relayed, and the oldest is evicted if a caller never sends one.
  final _fannedOffers = <(NodeId, String)>{};
  static const int _maxFannedOffers = 32;

  /// Pass the caller's ending to the siblings this device rang on its behalf.
  ///
  /// Deliberately the same shape as [_relayOfferToSiblings], including
  /// `onBehalfOf`: the sibling's relayed lane proves the sender is one of my
  /// own devices and then treats the signal as the true caller's, which is
  /// exactly what this is. Only a device that actually fanned the offer out
  /// forwards the ending — a sibling that received the relayed offer has
  /// `onBehalfOf` set and never reaches here, so there is no ping-pong.
  ///
  /// The reason travels unchanged: a sibling must record a cancelled call as
  /// missed, not as `answeredElsewhere`, which is a different lane with a
  /// different meaning (see [_onSettledElsewhere]).
  void _relayEndToSiblings(NodeId caller, CallSignal sig) {
    if (!_fannedOffers.remove((caller, sig.callId))) return;
    unawaited(() async {
      final list = ownSiblingDevices;
      if (list == null || _disposed) return;
      try {
        final siblings = await list();
        if (siblings.isEmpty || _disposed) return;
        final relayed = sig.copyWith(
          onBehalfOf: caller.hex,
          sentAtMs: sig.sentAtMs ?? _now().millisecondsSinceEpoch,
        );
        devLog(
          () =>
              'xVeil[call-sig]: fanning ${sig.type.name} ${sig.callId} from '
              '${caller.short} out to ${siblings.length} sibling device(s)',
        );
        for (final device in siblings) {
          unawaited(_sendBestEffortCallSignal(device, relayed));
        }
      } catch (e) {
        // Best-effort, like the offer fan-out: this device has already ended
        // its own call and a failed forward must not touch that. The sibling
        // still stops at its own ring timeout, which is the behaviour this
        // replaces rather than depends on.
        devLog(() => 'xVeil[call-sig]: end fan-out failed: $e');
      }
    }());
  }

  Future<void> _relayOfferToSiblings(NodeId caller, CallSignal sig) async {
    final list = ownSiblingDevices;
    if (list == null || _disposed) return;
    try {
      final siblings = await list();
      // Same resolver, same reason: an offer fanned out after teardown would
      // reach the NEXT identity's devices carrying this one's caller.
      if (siblings.isEmpty || _disposed || _isFinished(caller, sig.callId)) {
        return;
      }
      final relayed = sig.copyWith(
        onBehalfOf: caller.hex,
        sentAtMs: sig.sentAtMs ?? _now().millisecondsSinceEpoch,
      );
      devLog(
        () =>
            'xVeil[call-sig]: fanning offer ${sig.callId} from '
            '${caller.short} out to ${siblings.length} sibling device(s)',
      );
      // Remembered BEFORE the sends, and only for an offer that really went
      // out: these are the devices whose ringing this one is now responsible
      // for ending (see [_relayEndToSiblings]).
      if (_fannedOffers.length >= _maxFannedOffers) {
        _fannedOffers.remove(_fannedOffers.first);
      }
      _fannedOffers.add((caller, sig.callId));
      for (final device in siblings) {
        unawaited(_sendBestEffortCallSignal(device, relayed));
      }
    } catch (e) {
      // Best-effort by construction: this device is already ringing, and a
      // failed fan-out must not touch that.
      devLog(() => 'xVeil[call-sig]: offer fan-out failed: $e');
    }
  }

  /// Ringing ended on THIS device because a sibling answered or declined.
  /// Local-only: no missed call the user has to dismiss, no signal to the
  /// caller — the sibling already answered it.
  void _onSettledElsewhere(NodeId caller, CallSignal sig) {
    // Remembered even when nothing rings here yet: this device's own copy of
    // the offer may still be on its way, and it must not ring on arrival.
    _rememberFinished(caller, sig.callId);
    final c = _current;
    if (c == null ||
        c.callId != sig.callId ||
        c.peer != caller ||
        c.direction != CallDirection.incoming ||
        c.status != CallStatus.ringing) {
      return;
    }
    final declined = sig.reason == CallEndReason.declined;
    devLog(
      () =>
          'xVeil[call-sig]: call ${sig.callId} '
          '${declined ? 'declined' : 'answered'} on another device — '
          'stopping this ring',
    );
    _end(
      declined ? CallEndReason.declined : CallEndReason.answeredElsewhere,
      origin: CallEndOrigin.siblingSelection,
    );
  }

  void _announceAnswerSelection(Call call) {
    final selected = callAnswerEndpoint(call.callId, call.peerMediaKey);
    if (selected == null) {
      return; // legacy answers carried no media contribution
    }
    unawaited(
      _sendBestEffortCallSignal(
        call.peer,
        CallSignal(
          callId: call.callId,
          type: CallSignalType.answerSelected,
          selectedEndpoint: selected,
          protocolVersion: _signalProtocolVersion,
        ),
      ),
    );
  }

  void _relaySelectionToSiblings(NodeId caller, CallSignal signal) {
    unawaited(() async {
      try {
        final siblings = await ownSiblingDevices?.call() ?? <NodeId>[];
        if (_disposed) return;
        final relayed = signal.copyWith(onBehalfOf: caller.hex);
        for (final device in siblings) {
          unawaited(_sendBestEffortCallSignal(device, relayed));
        }
      } catch (error) {
        devLog(
          () => 'xVeil[call-sig]: answer selection fan-out failed: $error',
        );
      }
    }());
  }

  void _onAnswerSelected(NodeId peer, CallSignal signal) {
    final selected = signal.selectedEndpoint;
    if (selected == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(selected)) {
      return;
    }
    final call = _current;
    if (call == null || call.callId != signal.callId) {
      _rememberFinished(peer, signal.callId);
      return;
    }
    if (call.direction != CallDirection.incoming || call.peer != peer) return;
    if (callAnswerEndpoint(call.callId, call.localMediaKey) == selected) {
      _settlePendingSetup();
      return;
    }
    _rememberFinished(peer, signal.callId);
    // Both devices can already be connecting/active when sibling hush arrives.
    // Only the caller that accepted an answer elects the winner; local sibling
    // timing cannot decide which media contribution the caller actually uses.
    _end(
      CallEndReason.answeredElsewhere,
      origin: CallEndOrigin.siblingSelection,
    );
  }

  void _onAnswer(NodeId peer, CallSignal sig) {
    final current = _current;
    if (current == null ||
        current.callId != sig.callId ||
        current.direction != CallDirection.outgoing ||
        !current.isLive) {
      return;
    }
    if (current.status != CallStatus.dialing) {
      _announceAnswerSelection(current);
      return;
    }
    var c = current;
    if (c.peer != peer) {
      // Device fan-out, the caller's half: we dialed the IDENTITY, and the
      // device that took the call answers under its own transport id — the
      // identity's other devices are exactly who the offer was fanned to.
      // The callId is this call's unguessable secret, delivered E2E only to
      // the callee's devices, so an answer that knows it is the callee
      // answering — the same trust the follow-up
      // matching below already leans on. Rebind the call to the answering
      // device (SIP forking's semantics: the dialog belongs to whoever
      // picked up), so media and every later signal target the device with
      // the human at it.
      devLog(
        () =>
            'xVeil[call-sig]: answer for ${sig.callId} came from '
            '${peer.short} — rebinding the call from ${c.peer.short}',
      );
      c = c.copyWith(peer: peer, peerDevice: peer);
      _set(c);
    }
    // The durable answer can be delivered from the identity address even when
    // a different physical device answered. Without this, the caller registers
    // its native media channel for the identity while ingress packets arrive
    // from the answering device and are discarded as "no-channel".
    if (c.peer == c.mediaIdentity &&
        sig.posture == CallPosture.direct &&
        sig.replyDevice != null) {
      try {
        final device = NodeId.fromHex(sig.replyDevice!);
        if (device != c.peerDevice) c = c.copyWith(peerDevice: device);
      } catch (_) {
        devLog(() => 'xVeil[call-sig]: invalid reply device in answer');
      }
    }
    _cancelRingTimeout();
    final peerPosture = sig.posture ?? CallPosture.anonymous;
    final proposed = sig.transport?.kind;
    final directSessionUnavailableBeforeAnswer = _directSessionUnavailable;
    // The answer is a proposal, not authority to weaken either side's policy.
    // Any anonymous party forces onion. Two direct parties use P2P only when
    // our own offer also allowed it; every other answer is a non-onion relay.
    final outgoingProposal = _outgoingProposal;
    var transport =
        c.localPosture == CallPosture.anonymous ||
            peerPosture != CallPosture.direct
        ? CallTransportKind.onion
        : proposed == CallTransportKind.p2p &&
              outgoingProposal == CallTransportKind.p2p
        ? CallTransportKind.p2p
        : CallTransportKind.relay;
    _directSessionUnavailable =
        c.localPosture == CallPosture.direct &&
        peerPosture == CallPosture.direct &&
        (directSessionUnavailableBeforeAnswer ||
            (outgoingProposal == CallTransportKind.p2p &&
                proposed != CallTransportKind.p2p));
    _lateP2PConsent = transport == CallTransportKind.p2p;
    _outgoingProposal = null;
    final pendingRelay =
        _pendingRelayCallId == sig.callId && _pendingRelayPeer == peer;
    _pendingRelayCallId = null;
    _pendingRelayPeer = null;
    _pendingRelayAtMs = null;
    if (pendingRelay &&
        transport == CallTransportKind.p2p &&
        c.localPosture == CallPosture.direct &&
        sig.posture == CallPosture.direct) {
      transport = CallTransportKind.relay;
    }
    final peerMediaKey = decodeCallMediaKeyContribution(sig.mediaKey) == null
        ? null
        : sig.mediaKey;
    final answeringDevice = c.peerDevice;
    if (answeringDevice != null) {
      _messaging.pinCallReplyDevice(c.callId, c.mediaIdentity, answeringDevice);
    }
    _set(
      c.copyWith(
        status: CallStatus.connecting,
        peerPosture: sig.posture,
        transport: transport,
        connectedAt: _now(),
        peerProtocolVersion: sig.protocolVersion,
        peerMediaKey: peerMediaKey,
      ),
    );
    _settlePendingSetup();
    _announceAnswerSelection(_current!);
    _startHeartbeat(peerAlreadyConfirmed: true);
    unawaited(_startMedia());
  }

  void _onRemoteEnd(NodeId peer, CallSignal sig, CallEndReason reason) {
    // Live routes can reorder control signals: on the Poco/Mac stand the
    // cancel arrived before an offer delayed by a minute. Remember the
    // authenticated caller's ending even before its offer reaches us.
    if (sig.type == CallSignalType.cancel || sig.type == CallSignalType.end) {
      _rememberFinished(peer, sig.callId);
    }
    final c = _current;
    if (c == null || c.callId != sig.callId || c.peer != peer) return;
    // Reject/busy answer an outstanding offer. A sibling may have produced
    // its refusal before learning which endpoint answered; identity-addressed
    // delivery can bring that refusal AFTER the selected endpoint is active.
    // Only end/cancel control can then terminate the established dialog.
    if ((sig.type == CallSignalType.reject ||
            sig.type == CallSignalType.busy) &&
        (c.direction != CallDirection.outgoing ||
            c.status != CallStatus.dialing)) {
      return;
    }
    _end(reason, origin: CallEndOrigin.remoteSignal);
  }

  // ---- helpers ------------------------------------------------------------

  bool _canReceiveEphemeralHealth() {
    try {
      return _media?.canReceiveEphemeralHealth ?? false;
    } catch (_) {
      diagnosticJournal.recordCallMediaControlFailure(
        CallMediaControlOperation.readiness,
      );
      return false;
    }
  }

  bool _trySendEphemeralCallControl(CallSignal signal) {
    try {
      return _media?.sendEphemeralCallControl(signal) ?? false;
    } catch (_) {
      diagnosticJournal.recordCallMediaControlFailure(
        CallMediaControlOperation.send,
      );
      return false;
    }
  }

  /// Keep control on the contact's identity conversation after a forked
  /// answer pins media to a device. A device id has neither the identity's
  /// realtime inbox nor its ratchet conversation; a later admitted session
  /// must not move these controls into that unrelated conversation. The
  /// receiver still matches the exact call id and saved answering peer.
  /// Sibling fan-out remains device-addressed through onBehalfOf.
  CallSignal _stampStateControl(CallSignal signal) {
    final call = _current;
    if (!signal.isOrderedStateControl ||
        signal.onBehalfOf != null ||
        signal.stateOrderMs != null ||
        call == null ||
        call.callId != signal.callId) {
      return signal;
    }
    final now = _elapsedNow();
    final origin = _callStartedElapsed ?? now;
    final candidate = call.startedAt.millisecondsSinceEpoch +
        now.difference(origin).inMilliseconds;
    final order = candidate > _lastLocalStateOrderMs
        ? candidate
        : _lastLocalStateOrderMs + 1;
    _lastLocalStateOrderMs = order;
    return signal.copyWith(
      sentAtMs: signal.sentAtMs ?? _now().millisecondsSinceEpoch,
      stateOrderMs: order,
    );
  }

  Future<void> _sendCallSignal(
    NodeId peer,
    CallSignal signal, {
    bool allowCompactHealth = true,
    bool Function()? admitHealth,
  }) {
    signal = _stampStateControl(signal);
    final call = _current;
    if (call != null &&
        call.callId == signal.callId &&
        call.peer == peer &&
        signal.type == CallSignalType.health &&
        signal.onBehalfOf == null) {
      signal = signal.copyWith(
        // Compact control bypasses MessagingService's timestamping. Stamp
        // here so an immediate mute/feedback report is newer than the last
        // periodic heartbeat on either carrier.
        sentAtMs: signal.sentAtMs ?? _now().millisecondsSinceEpoch,
        compactHealthReady: _canReceiveEphemeralHealth(),
      );
      _audioFeedbackSchedule.recordAttempt(signal.audioPlayout, _elapsedNow());
    }
    // Withdraw local readiness on the regular lane when receive polling fails.
    if (admitHealth == null &&
        allowCompactHealth &&
        call != null &&
        call.callId == signal.callId &&
        call.peer == peer &&
        call.status == CallStatus.active &&
        signal.type == CallSignalType.health &&
        signal.onBehalfOf == null &&
        signal.compactHealthReady == true &&
        !signal.mediaRepairRequested &&
        !signal.videoRepairRequested &&
        _signalProtocolVersion >= kCallCompactHealthMinVersion &&
        (call.peerProtocolVersion ?? 1) >= kCallCompactHealthMinVersion &&
        !_mediaReceiveNeedsRepair(call) &&
        _peerCompactReadyUntil != null &&
        _elapsedNow().isBefore(_peerCompactReadyUntil!) &&
        _lastRegularHealthAt != null &&
        _elapsedNow().difference(_lastRegularHealthAt!) <
            const Duration(seconds: 30) &&
        _trySendEphemeralCallControl(signal)) {
      return Future<void>.value();
    }
    // A guarded handover send may still be dropped after consent or IO waits.
    // It must not delay the next ordinary heartbeat on the signaling lane.
    if (admitHealth == null &&
        call != null &&
        call.callId == signal.callId &&
        signal.type == CallSignalType.health &&
        signal.onBehalfOf == null) {
      _lastRegularHealthAt = _elapsedNow();
    }
    final destination =
        call != null &&
            call.callId == signal.callId &&
            call.peer == peer &&
            call.peerIdentity != null &&
            signal.onBehalfOf == null &&
            signal.type != CallSignalType.offer
        ? call.mediaIdentity
        : peer;
    return admitHealth == null
        ? _messaging.sendCallSignal(destination, signal)
        : _messaging.sendCallHealth(
            destination,
            signal,
            admitTransport: admitHealth,
          );
  }

  // Observe failures in notifications, health updates and terminal signals.
  // Their delivery is independent of the call's local state and cleanup.
  Future<void> _sendBestEffortCallSignal(
    NodeId peer,
    CallSignal signal, {
    bool allowCompactHealth = true,
    bool Function()? admitHealth,
  }) async {
    try {
      await _sendCallSignal(
        peer,
        signal,
        allowCompactHealth: allowCompactHealth,
        admitHealth: admitHealth,
      );
    } catch (error) {
      devLog(() => 'xVeil[call-sig]: ${signal.type.name} send failed: $error');
    }
  }

  Future<void> _sendControl(
    NodeId peer,
    String callId,
    CallSignalType type,
    CallEndReason reason,
  ) {
    return _sendBestEffortCallSignal(
      peer,
      CallSignal(
        callId: callId,
        type: type,
        reason: reason,
        protocolVersion: _signalProtocolVersion,
      ),
    );
  }

  void _armRingTimeout(String callId) {
    _cancelRingTimeout();
    _ringTimer = Timer(kCallRingTimeout, () {
      final c = _current;
      // Defense in depth: a ring timer belongs to exactly one unanswered call.
      // It must never act on a replacement call or on this call after answer.
      if (c == null ||
          c.callId != callId ||
          (c.status != CallStatus.dialing && c.status != CallStatus.ringing)) {
        return;
      }
      devLog(
        () =>
            'xVeil[call]: ring timeout call=${c.callId} '
            'dir=${c.direction.name} status=${c.status.name}',
      );
      // Auto-end an unanswered call, telling the peer so their side stops ringing.
      unawaited(
        _sendControl(
          c.peer,
          c.callId,
          c.isOutgoing ? CallSignalType.cancel : CallSignalType.reject,
          CallEndReason.timeout,
        ),
      );
      _end(CallEndReason.timeout, origin: CallEndOrigin.ringTimeout);
    });
  }

  void _cancelRingTimeout() {
    _ringTimer?.cancel();
    _ringTimer = null;
  }

  void _sendUrgentAudioFeedbackWhenDue(Call call) {
    if (call.status != CallStatus.active ||
        !call.media.audio ||
        _signalProtocolVersion < kCallAudioPlayoutFeedbackMinVersion ||
        (call.peerProtocolVersion ?? 1) < kCallAudioPlayoutFeedbackMinVersion) {
      return;
    }
    final delay = _audioFeedbackSchedule.urgentDelay(
      _media?.audioPlayoutFeedback,
      _elapsedNow(),
    );
    _urgentAudioFeedbackTimer?.cancel();
    _urgentAudioFeedbackTimer = null;
    if (delay == null) return;
    if (delay == Duration.zero) {
      unawaited(_announceCapture());
      return;
    }
    // Recheck the latest sample at the due time. An urgent pressure report
    // may move the deadline ahead of a pending reserve confirmation.
    _urgentAudioFeedbackTimer = Timer(delay, () {
      _urgentAudioFeedbackTimer = null;
      final current = _current;
      if (current != null && current.callId == call.callId) {
        _sendUrgentAudioFeedbackWhenDue(current);
      }
    });
  }

  /// Start the mid-call liveness heartbeat once a call reaches `connecting`.
  /// Each tick sends a [CallSignalType.health] beat to the peer and, if the peer
  /// has been silent past [kCallLivenessTimeout], tears the call down — this is
  /// what stops a call hanging on "in call" when the peer crashed / was killed /
  /// dropped off the network without sending a graceful `end`.
  void _startHeartbeat({bool peerAlreadyConfirmed = false}) {
    _cancelHeartbeat();
    _lastPeerSignalAt = _elapsedNow();
    _peerConfirmedAfterConnect = peerAlreadyConfirmed;
    _mediaWatchdogTimer = Timer.periodic(_mediaWatchdogInterval, (_) {
      final call = _current;
      if (call != null) {
        if (call.status == CallStatus.active &&
            call.transport == CallTransportKind.relay) {
          unawaited(_checkRelayHandoverAudio(call));
        } else {
          unawaited(_checkLostDirectSession(call));
        }
        _sendUrgentAudioFeedbackWhenDue(call);
      }
    });
    _heartbeatTimer = Timer.periodic(kCallHeartbeatInterval, (_) {
      final c = _current;
      if (c == null || !c.isLive) {
        _cancelHeartbeat();
        return;
      }
      // Proof of life = the most recent of (a signal from the peer) OR (media
      // packets arriving from the peer). Media is the RELIABLE liveness signal;
      // the durable signaling heartbeat is only a backstop for the pre-media
      // (connecting) window — it must never, on its own, drop a call whose
      // media is plainly flowing (the durable channel is exactly what's flaky).
      final alive = _latestPeerActivity();
      final timeout = _peerConfirmedAfterConnect
          ? kCallLivenessTimeout
          : kCallStartupLivenessTimeout;
      // The lost route can still recover while awaiting admission or opening
      // its replacement. Each phase has a deadline. Keep sending health.
      final now = _elapsedNow();
      if (!_holdLivenessForRecovery(c, now) &&
          alive != null &&
          now.difference(alive) > timeout) {
        if (_livenessProbeToken == null) {
          final token = Object();
          _livenessProbeToken = token;
          unawaited(_confirmLivenessTimeout(c, token));
        }
        return;
      }
      final receiveNeedsRepair =
          c.status == CallStatus.active && _mediaReceiveNeedsRepair(c);
      final videoNeedsRepair = !receiveNeedsRepair && _takeVideoRepair(c, now);
      if (videoNeedsRepair) {
        unawaited(_repairMediaRoute(c.peer, c.callId, visualOnly: true));
      }
      if (receiveNeedsRepair) {
        if (c.transport == CallTransportKind.relay) {
          // The peer repair request uses the same live network as media. If
          // both disappear, waiting for its reply cannot initiate recovery.
          // Reuse the existing guarded repair on our agreed relay route; the
          // receive grace and native rebuild state prevent repair churn.
          devLog(
            () =>
                'xVeil[call-media]: silent relay receive — local repair '
                'call=${c.callId}',
          );
          unawaited(_repairMediaRoute(c.peer, c.callId));
        } else {
          unawaited(
            _recoverSilentDirect(
              c,
              origin: CallRelayRecoveryOrigin.mediaReceiveDeadline,
            ),
          );
        }
      }
      unawaited(_checkLateP2P());
      // An urgent report/capture announcement already carries this health
      // state. Keep liveness checks and route repair, coalesce its duplicate.
      if (!receiveNeedsRepair &&
          !videoNeedsRepair &&
          _audioFeedbackSchedule.attemptedRecently(_elapsedNow())) {
        return;
      }
      unawaited(
        _sendBestEffortCallSignal(
          c.peer,
          CallSignal(
            callId: c.callId,
            type: CallSignalType.health,
            transport: c.status == CallStatus.active && c.transport != null
                ? CallTransportProposal(c.transport!)
                : null,
            p2pUpgradeAllowed: c.status == CallStatus.active
                ? _lateP2PConsent
                : null,
            mediaRepairRequested: receiveNeedsRepair,
            videoRepairRequested: videoNeedsRepair,
            capture: _localCapture(c),
            audioPlayout: _media?.audioPlayoutFeedback,
            sentAtMs: _now().millisecondsSinceEpoch,
            protocolVersion: _signalProtocolVersion,
          ),
        ),
      );
    });
  }

  DateTime? _latestPeerActivity({DateTime? freshMedia}) {
    DateTime? alive = _lastPeerSignalAt;
    for (final rx in [_media?.lastMediaRxAt, freshMedia]) {
      if (rx == null) continue;
      _peerConfirmedAfterConnect = true;
      if (alive == null || rx.isAfter(alive)) alive = rx;
    }
    return alive;
  }

  Future<void> _confirmLivenessTimeout(Call call, Object token) async {
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        final networkVersion = _networkObservationVersion;
        DateTime? fresh;
        try {
          fresh = await _media?.readLatestMediaRxAt().timeout(
            kCallLivenessSnapshotTimeout,
            onTimeout: () => null,
          );
        } catch (_) {
          // Unavailable telemetry is not proof of life or a new deadline.
        }
        final cur = _current;
        if (_disposed ||
            !identical(_livenessProbeToken, token) ||
            cur == null ||
            !cur.isLive ||
            cur.callId != call.callId ||
            cur.peer != call.peer ||
            cur.peerDevice != call.peerDevice) {
          return;
        }
        final now = _elapsedNow();
        if (fresh != null &&
            (fresh.isAfter(now) || fresh.isBefore(_callStartedElapsed ?? now))) {
          fresh = null;
        }
        // Activity may have arrived while the snapshot was pending.
        final alive = _latestPeerActivity(freshMedia: fresh);
        final timeout = _peerConfirmedAfterConnect
            ? kCallLivenessTimeout
            : kCallStartupLivenessTimeout;
        if (alive == null || now.difference(alive) <= timeout) return;
        if (_holdLivenessForRecovery(cur, now)) return;
        if (attempt == 0) {
          final until = _pendingRelayRecovery(cur)?.until;
          if (until != null && now.isBefore(until)) {
            await _awaitRelayRecovery(cur, token, until);
            if (!identical(_livenessProbeToken, token)) return;
            continue;
          }
          // One retry also covers a network change during the sample.
          if (networkVersion != _networkObservationVersion) continue;
        }
        devLog(
          () =>
              'xVeil[call]: liveness timeout call=${cur.callId} '
              'confirmed=$_peerConfirmedAfterConnect silence='
              '${now.difference(alive).inSeconds}s',
        );
        unawaited(
          _sendControl(
            cur.peer,
            cur.callId,
            CallSignalType.end,
            CallEndReason.timeout,
          ),
        );
        _end(CallEndReason.timeout, origin: CallEndOrigin.livenessTimeout);
        return;
      }
    } finally {
      if (identical(_livenessProbeToken, token)) _livenessProbeToken = null;
    }
  }

  ({DateTime until, Future<void> future})? _pendingRelayRecovery(Call call) {
    final fallback = _relayFallbackFlight;
    if (fallback != null &&
        fallback.callId == call.callId &&
        fallback.peer == call.peer) {
      return (until: fallback.livenessUntil, future: fallback.future);
    }
    final probe = _currentRelayHandoverProbe(call, _elapsedNow());
    if (probe != null) return probe;
    final retry = _relayCandidateRetry;
    final wait = retry?.handoverLiveness;
    if (retry?.callId != call.callId || wait == null) return null;
    return (until: wait.until, future: wait.released.future);
  }

  ({DateTime until, Future<void> future})? _currentRelayHandoverProbe(
    Call call,
    DateTime now,
  ) {
    final probe = _relayHandoverProbe;
    // A candidate is already proving this relay route end to end. Give it
    // the remaining handover budget before repairing or ending the call.
    if (probe == null ||
        probe.epoch != _mediaOperationEpoch ||
        probe.networkVersion != _networkObservationVersion ||
        call.transport != CallTransportKind.relay ||
        !now.isBefore(probe.until)) {
      return null;
    }
    return (until: probe.until, future: probe.released.future);
  }

  Future<void> _awaitRelayRecovery(
    Call call,
    Object token,
    DateTime until,
  ) async {
    // The old path can fail before the new network admits a session. A started
    // candidate and a retry deferred by that change share the original budget.
    while (identical(_livenessProbeToken, token)) {
      final remaining = until.difference(_elapsedNow());
      if (remaining <= Duration.zero) return;
      final pending = _pendingRelayRecovery(call);
      if (pending == null) return;
      try {
        await pending.future.timeout(remaining);
      } catch (_) {
        // A failed or expired switch still needs a liveness sample.
        return;
      }
    }
  }

  void _cancelHeartbeat() {
    _directHandoverCheckPending = false;
    _mediaRepair = null;
    _livenessProbeToken = null;
    _localNetworkHandoverAt = null;
    _pendingHandoverHealth = null;
    _directLossReportedOnNetwork = null;
    _lastObservedOverlayAdmissionNetwork = null;
    final waiting = _relayRebuildAdmission;
    _relayRebuildAdmission = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete(false);
    _relayHandover = null;
    _relayHandoverProbe = null;
    _mediaWatchdogTimer?.cancel();
    _mediaWatchdogTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _urgentAudioFeedbackTimer?.cancel();
    _urgentAudioFeedbackTimer = null;
    _lastPeerSignalAt = null;
    _lastRegularHealthAt = null;
    _audioFeedbackSchedule.reset();
    _peerCompactReadyUntil = null;
    _lastPeerCompactHealthAtMs = null;
    _peerConfirmedAfterConnect = false;
  }

  bool _takeVideoRepair(Call call, DateTime now) {
    final media = _media;
    final expected = _peerVideoExpectedSince;
    if (expected == null ||
        call.status != CallStatus.active ||
        !(call.media.video || call.media.screen) ||
        _networkOffline ||
        _relayRebuildInProgress ||
        _mediaRepair?.epoch == _mediaOperationEpoch ||
        media == null ||
        !media.hasVideoReceiveTelemetry ||
        media.isRepairingReceiveSession) {
      return false;
    }
    final session = media.receiveSessionStartedAt;
    var since = session != null && session.isAfter(expected)
        ? session
        : expected;
    final latest = media.lastVideoRxAt;
    if (latest != null && latest.isAfter(since)) since = latest;
    final previous = _lastVideoRepairAt;
    // A single advisory per outage. New video or a new capture posture
    // rearms it; audio continues through an intentional or prolonged pause.
    if (now.difference(since) < kCallMediaRepairAfter * 2 ||
        (previous != null && (latest == null || !latest.isAfter(previous)))) {
      return false;
    }
    _lastVideoRepairAt = now;
    return true;
  }

  bool _mediaReceiveNeedsRepair(
    Call call, {
    Duration after = kCallMediaRepairAfter,
    bool ignoreCapturePosture = false,
  }) {
    final media = _media;
    if (_networkOffline ||
        _relayRebuildInProgress ||
        media?.isRepairingReceiveSession == true) {
      return false;
    }
    // A receive-only peer can still hear us and send authenticated control.
    // Lack of media alone then cannot request a rebuild or a route change.
    // The direct-session query still runs and can confirm actual closure.
    if (!ignoreCapturePosture && call.peerCapture?.isEmpty == true) return false;
    var since = _callReceiveFloor;
    final sessionStart = media?.receiveSessionStartedAt;
    if (sessionStart != null && sessionStart.isAfter(since)) {
      since = sessionStart;
    }
    final resumedAt = _peerMediaResumedAt;
    if (resumedAt != null && resumedAt.isAfter(since)) since = resumedAt;
    final anyRx = media?.lastMediaRxAt;
    final aggregateSince = anyRx != null && anyRx.isAfter(since)
        ? anyRx
        : since;
    if (_elapsedNow().difference(aggregateSince) >= after) return true;
    final expectedSince = _peerAudioExpectedSince;
    if (media == null ||
        !media.hasAudioReceiveTelemetry ||
        call.peerCapture?.audio != true ||
        expectedSince == null) {
      return false;
    }
    if (expectedSince.isAfter(since)) since = expectedSince;
    final audioRx = media.lastAudioRxAt;
    if (audioRx != null && audioRx.isAfter(since)) since = audioRx;
    return _elapsedNow().difference(since) >= after;
  }

  void _set(Call call) {
    // Nothing is published after teardown. Without this a late continuation —
    // an offer arriving through the relayed lane, a media start finishing —
    // would put `_current` back and undo the boundary above.
    if (_disposed) return;
    if (_current?.callId != call.callId) {
      _callStartedElapsed = _elapsedNow();
      _callConnectedElapsed = null;
      _mediaStartedElapsed = null;
      _lastLocalStateOrderMs = 0;
      _peerStateOrderSeen = false;
    }
    if (_current?.peer != call.peer || _current?.peerDevice != call.peerDevice) {
      _peerStateOrderSeen = false;
    }
    if (call.connectedAt != null && _callConnectedElapsed == null) {
      _callConnectedElapsed = _elapsedNow();
    }
    if (call.status == CallStatus.active && call.mediaStartedAt == null) {
      _mediaStartedElapsed = _elapsedNow();
      call = call.copyWith(mediaStartedAt: _now());
    }
    if (_current?.transport != call.transport) {
      _peerRelayWake = _PeerRelayWake.available;
      _peerDirectLossWake = _PeerRelayWake.available;
      _closedDirectRetrySpent = false;
      _localNetworkHandoverAt = null;
      _directLossReportedOnNetwork = null;
      _relayHandover =
          _current?.callId == call.callId &&
              _current?.status == CallStatus.active &&
              _current?.transport == CallTransportKind.p2p &&
              call.status == CallStatus.active &&
              call.transport == CallTransportKind.relay
          ? (
              at: _elapsedNow(),
              localNetworkChanged: false,
              failedProbeGeneration: null,
              probeRetrySpent: false,
            )
          : null;
    }
    if (_current?.callId != call.callId) {
      _resetLateP2P();
      _peerAudioExpectedSince = null;
      _peerVideoExpectedSince = null;
      _lastVideoRepairAt = null;
      _peerMediaResumedAt = null;
      _peerHealthTimestamps.clear();
      _lastPeerHealthAtMs = null;
      _lastAppliedPeerRepairAtMs = null;
      _lastRenegotiateAtMs = 0;
      _pendingPeerVideo = null;
      _peerVideoMount = null;
      _lastTransportInfoAtMs = 0;
      _pendingRelayCallId = null;
      _pendingRelayPeer = null;
      _pendingRelayAtMs = null;
      _outgoingProposal = null;
      _directSessionUnavailable = false;
    }
    if (call.peerCapture?.video == true || call.peerCapture?.screen == true) {
      final previous = _current?.peerCapture;
      if (_peerVideoExpectedSince == null ||
          previous?.video != call.peerCapture?.video ||
          previous?.screen != call.peerCapture?.screen) {
        _peerVideoExpectedSince = _elapsedNow();
        _lastVideoRepairAt = null;
      }
    } else {
      _peerVideoExpectedSince = null;
      _lastVideoRepairAt = null;
    }
    // A repeated "mic on" heartbeat must not restart the audio outage clock.
    // A real unmute gets a full startup grace before requesting route repair.
    if (call.peerCapture?.audio == true) {
      if (_peerAudioExpectedSince == null) {
        var since = _elapsedNow();
        final previous = _current;
        final media = _media;
        final audioRx = media?.lastAudioRxAt;
        // The first capture report can trail actual audio. It describes an
        // existing sender, not a mute -> unmute transition. Keep that proven
        // receive history so a network cut before the report does not turn an
        // established outage back into startup. Different calls, devices and
        // receive sessions must establish their own audio first.
        if (previous != null &&
            previous.callId == call.callId &&
            previous.peer == call.peer &&
            previous.peerDevice == call.peerDevice &&
            previous.status == CallStatus.active &&
            call.status == CallStatus.active &&
            previous.peerCapture == null &&
            previous.media.audio &&
            call.media.audio &&
            media?.hasAudioReceiveTelemetry == true &&
            audioRx != null) {
          var floor = _callReceiveFloor;
          final sessionStart = media?.receiveSessionStartedAt;
          if (sessionStart != null && sessionStart.isAfter(floor)) {
            floor = sessionStart;
          }
          if (!audioRx.isBefore(floor) && !audioRx.isAfter(since)) {
            since = audioRx;
          }
        }
        _peerAudioExpectedSince = since;
      }
    } else {
      _peerAudioExpectedSince = null;
    }
    // Offline mailbox deposits do ML-KEM sealing and multi-relay onion fanout.
    // Keep that durable work parked while realtime call setup/media is live;
    // the messaging outbox retains every frame and resumes on the next flush
    // after `_end` clears this gate.
    _messaging.backgroundStashPaused = call.status != CallStatus.ended;
    if (_current?.status != call.status ||
        _current?.transport != call.transport ||
        _current?.endReason != call.endReason) {
      diagnosticJournal.record(
        DiagnosticEvent.callState,
        values: {
          DiagnosticMetric.state: call.status.index,
          DiagnosticMetric.transport: call.transport?.index ?? -1,
          DiagnosticMetric.direction: call.direction.index,
          DiagnosticMetric.endReason: call.endReason?.index ?? -1,
          DiagnosticMetric.video: call.media.video ? 1 : 0,
        },
      );
    }
    if (call.status == CallStatus.active &&
        call.transport == CallTransportKind.p2p) {
      _lateP2PActivatedAt ??= _elapsedNow();
    } else {
      _lateP2PActivatedAt = null;
    }
    final becameActive =
        call.status == CallStatus.active &&
        _current?.status != CallStatus.active;
    _current = call;
    if (!_changes.isClosed) _changes.add(call);
    if (becameActive) _mountPendingPeerVideo();
  }

  /// Bring up media for the currently-connecting call, then promote it to
  /// [CallStatus.active]. No-op (call stays `connecting`) when there is no media
  /// controller or media fails to start. Guards against races: only promotes if
  /// the same call is still connecting when `start` returns.
  Future<void> _startMedia() async {
    final media = _media;
    if (media == null) {
      devLog(() => 'xVeil[call-media]: no media controller');
      return;
    }
    final c = _current;
    if (c == null || c.status != CallStatus.connecting) return;
    final callId = c.callId;
    final operationEpoch = ++_mediaOperationEpoch;
    bool ok = false;
    var startTimedOut = false;
    try {
      devLog(
        () =>
            'xVeil[call-media]: start call=${c.callId} '
            'media=a${c.media.audio ? 1 : 0}v${c.media.video ? 1 : 0}'
            's${c.media.screen ? 1 : 0}',
      );
      // A LONGER WAIT, not a kinder verdict. This used to answer `true` for a
      // video or screen start that had not come back in 8 s — the call was
      // promoted to `active` on the strength of "it is probably still
      // coming": slot and stash held, a transport badge for a route nothing
      // was flowing on, and the late start's side effects landing on a call
      // the person had already given up on. The real problem it was papering
      // over is that a camera or a screen-capture consent dialog does not fit
      // in the budget audio needs, so give it one that fits and then believe
      // the answer (report18 XV18-M9).
      final visual = c.media.video || c.media.screen;
      ok = await media
          .start(c)
          .timeout(
            visual ? kCallVisualMediaStartTimeout : kCallMediaStartTimeout,
            onTimeout: () {
              startTimedOut = true;
              devLog(() => 'xVeil[call-media]: start timeout call=$callId');
              return false;
            },
          );
      devLog(() => 'xVeil[call-media]: start result call=$callId ok=$ok');
    } catch (e) {
      devLog(() => 'xVeil[call-media]: start failed call=$callId: $e');
      ok = false;
    }
    final cur = _current;
    if (operationEpoch != _mediaOperationEpoch ||
        cur == null ||
        cur.callId != callId ||
        cur.status != CallStatus.connecting) {
      return;
    }
    if (!startTimedOut &&
        _pendingRelayCallId == callId &&
        _pendingRelayPeer == cur.peer) {
      _pendingRelayCallId = null;
      _pendingRelayPeer = null;
      _pendingRelayAtMs = null;
      if (!ok || media.activeTransport != CallTransportKind.relay) {
        await _followRelayFallback(cur.peer, callId);
        return;
      }
    }
    if (ok) {
      final micOn = cur.micOn && !media.startedWithoutMicrophone;
      final cameraOn = cur.cameraOn && !media.startedWithoutCamera;
      if (!cameraOn && cur.cameraOn) media.updateCameraIntent(false);
      final actualTransport = media.activeTransport;
      if (actualTransport != null && actualTransport != cur.transport) {
        if (cur.transport == CallTransportKind.p2p &&
            actualTransport == CallTransportKind.relay &&
            cur.localPosture == CallPosture.direct &&
            cur.peerPosture == CallPosture.direct) {
          final relayed = cur.copyWith(
            status: CallStatus.active,
            transport: CallTransportKind.relay,
            micOn: micOn,
            cameraOn: cameraOn,
          );
          _set(relayed);
          if (micOn != cur.micOn ||
              cameraOn != cur.cameraOn ||
              media.startedWithoutCamera) {
            unawaited(_announceCapture());
          }
          _announceCallRoute(relayed, CallTransportKind.relay);
          unawaited(_checkLateP2P());
          return;
        }
        devLog(
          () =>
              'xVeil[call-media]: refused route mismatch call=$callId '
              'negotiated=${cur.transport?.name ?? 'unset'} '
              'actual=${actualTransport.name}',
        );
        unawaited(
          _sendControl(
            cur.peer,
            callId,
            CallSignalType.end,
            CallEndReason.error,
          ),
        );
        _end(CallEndReason.error, origin: CallEndOrigin.routeMismatch);
        return;
      }
      _set(cur.copyWith(
        status: CallStatus.active, micOn: micOn, cameraOn: cameraOn,
      ));
      if (micOn != cur.micOn ||
          cameraOn != cur.cameraOn ||
          media.startedWithoutCamera) {
        unawaited(_announceCapture());
      }
      unawaited(_checkLateP2P());
      return;
    }
    unawaited(
      _sendControl(cur.peer, callId, CallSignalType.end, CallEndReason.error),
    );
    _end(CallEndReason.error, origin: CallEndOrigin.mediaStartFailure);
  }

  ({String? callId, Future<void> stopped})? _mediaStop;

  Future<void> _stopMediaAndReleaseSlot({String? callId}) {
    // Audio routing and the microphone foreground grant are shared with group
    // calls. A service that never acquired the slot or already released it
    // has no media to stop, even if its provider is only now being disposed.
    if (_callSlot != null && _slotLease == null) return Future.value();
    final targetCallId = callId ?? _current?.callId;
    final pending = _mediaStop;
    if (pending != null &&
        (targetCallId == null || targetCallId == pending.callId)) {
      return pending.stopped;
    }
    final completion = Completer<void>();
    final stopping = (callId: targetCallId, stopped: completion.future);
    final lease = _slotLease;
    // Publish before entering the port: a preview listener can dispose the
    // service synchronously from stop. A second stop may already see a detached
    // engine and return while the first still owns capture teardown.
    _mediaStop = stopping;
    _callSlot?.beginRelease(lease);
    unawaited(() async {
      try {
        await _media?.stop();
      } catch (_) {
        // Teardown is best-effort, but the global slot must never leak.
      } finally {
        if (identical(_slotLease, lease)) _releaseSlot();
        if (_mediaStop == stopping) _mediaStop = null;
        completion.complete();
      }
    }());
    return completion.future;
  }

  void _end(
    CallEndReason reason, {
    CallEndOrigin origin = CallEndOrigin.unspecified,
  }) {
    _settlePendingSetup();
    _cancelRingTimeout();
    _cancelHeartbeat();
    _resetLateP2P();
    final ending = _current;
    if (ending != null) {
      // _end publishes its terminal snapshot directly, bypassing _set. Keep
      // the cause before the live slot clears; completed journal rows do not
      // retain it. Only enum codes and coarse posture enter the report.
      diagnosticJournal.record(
        DiagnosticEvent.callEnded,
        values: {
          DiagnosticMetric.state: ending.status.index,
          DiagnosticMetric.transport: ending.transport?.index ?? -1,
          DiagnosticMetric.direction: ending.direction.index,
          DiagnosticMetric.endReason: reason.index,
          DiagnosticMetric.origin: origin.index,
          DiagnosticMetric.video: ending.media.video ? 1 : 0,
        },
      );
      devLog(
        () =>
            'xVeil[call-end]: reason=${reason.name} origin=${origin.name} '
            'phase=${ending.status.name} route=${ending.transport?.name ?? 'unset'}',
      );
      _rememberFinished(ending.peer, ending.callId);
      if (ending.mediaIdentity != ending.peer) {
        _rememberFinished(ending.mediaIdentity, ending.callId);
      }
    }
    _pendingRelayCallId = null;
    _pendingRelayPeer = null;
    _pendingRelayAtMs = null;
    _outgoingProposal = null;
    _directSessionUnavailable = false;
    _mediaOperationEpoch++;
    _pendingPeerVideo = null;
    _peerVideoMount = null;
    _messaging.backgroundStashPaused = false;
    if (_media == null) {
      _releaseSlot();
    } else {
      unawaited(_stopMediaAndReleaseSlot());
    }
    final c = _current;
    if (c != null && !_changes.isClosed) {
      // Emit the terminal snapshot (so the UI can show "call ended" / reason),
      // then clear the slot with a trailing null so a new call can start.
      _changes.add(
        c.copyWith(
          status: CallStatus.ended,
          endReason: reason,
          mediaDuration: _mediaStartedElapsed == null
              ? Duration.zero
              : _elapsedNow().difference(_mediaStartedElapsed!),
          endedAt: _now(),
        ),
      );
    }
    _current = null;
    _callStartedElapsed = null;
    _callConnectedElapsed = null;
    _mediaStartedElapsed = null;
    // Belt and braces with the media controller's own clear: this path also
    // runs for a call whose media never came up, where there is no controller
    // to do it and a stale prompt would outlive the call that raised it.
    callVideoPrompt.value = null;
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Torn down. The boundary, and it is marked BEFORE anything else runs.
  ///
  /// Every async mutator here already re-checks after its awaits: `placeCall`
  /// compares callId and status, `accept` compares callId, peer and status.
  /// Every one of those checks PASSED after teardown, because teardown
  /// cancelled the timers, released the slot, closed the stream — and left
  /// `_current` holding the very call it had just torn down. The continuation
  /// therefore found exactly what it expected and went on to send an offer or
  /// an answer, arm a ring timer, start a heartbeat and start media, from a
  /// service whose identity is gone and whose call slot now belongs to its
  /// successor (report18 XV18-H2).
  bool _disposed = false;

  /// This call's claim on the device's one media stack, while it holds one.
  ///
  /// Held rather than re-derived: the slot compares LEASES now, so a teardown
  /// arriving after its call is gone releases nothing instead of clearing its
  /// successor's claim (report19 XV19-H4).
  CallSlotLease? _slotLease;

  /// Take the slot for this call. False means somebody else has it.
  ///
  /// A null slot is the test wiring and always succeeds. Refuses outright once
  /// disposed: a continuation that acquires after teardown holds a lease
  /// nothing will ever give back, and the next call is refused forever
  /// (report19 XV19-H2).
  bool _takeSlot() {
    if (_disposed) return false;
    final slot = _callSlot;
    if (slot == null) return true;
    final lease = slot.acquire(CallSlotOwner.direct);
    if (lease == null) return false;
    _slotLease = lease;
    return true;
  }

  /// Give up this call's claim, if it still holds one.
  void _releaseSlot() {
    final lease = _slotLease;
    _slotLease = null;
    _callSlot?.release(lease);
  }

  void dispose() {
    for (final pending in _pendingOfferChecks.values) {
      pending.timer.cancel();
    }
    _pendingOfferChecks.clear();
    final disposedCallId = _current?.callId;
    _disposed = true;
    _settlePendingSetup();
    _resetLateP2P();
    // Cleared here, not left behind: it is what those post-await checks read.
    _current = null;
    _pendingPeerVideo = null;
    _peerVideoMount = null;
    callVideoPrompt.value = null;
    _cancelRingTimeout();
    _cancelHeartbeat();
    if (_messaging.onCallSignal == _handler) _messaging.onCallSignal = null;
    if (_messaging.acceptsCallDeviceSignal == _acceptsCallDeviceSignal) {
      _messaging.acceptsCallDeviceSignal = null;
    }
    _messaging.backgroundStashPaused = false;
    unawaited(_screenShareStoppedSub?.cancel());
    _screenShareStoppedSub = null;
    unawaited(_microphoneUnavailableSub?.cancel());
    _microphoneUnavailableSub = null;
    unawaited(_cameraUnavailableSub?.cancel());
    _cameraUnavailableSub = null;
    unawaited(_peerCallControlSub?.cancel());
    _peerCallControlSub = null;
    unawaited(_peerRelayProbeSub?.cancel());
    _peerRelayProbeSub = null;
    unawaited(_localReceiveRepairSub?.cancel());
    _localReceiveRepairSub = null;
    unawaited(_overlaySessionsSub?.cancel());
    _overlaySessionsSub = null;
    unawaited(_overlaySessionAdmissionsSub?.cancel());
    _overlaySessionAdmissionsSub = null;
    unawaited(_networkAttachmentsSub?.cancel());
    _networkAttachmentsSub = null;
    if (_media == null) {
      _releaseSlot();
    } else {
      unawaited(_stopMediaAndReleaseSlot(callId: disposedCallId));
    }
    _changes.close();
  }
}

/// Whether a call begins with the microphone off, on every platform.
///
/// Named rather than inlined because the value used to be
/// `Platform.isAndroid`: every call on a phone connected muted, the person
/// answering said hello into a dead mic, and the caller heard only the DTX
/// comfort-noise floor (about two 33-byte packets a second) with nothing in the
/// UI announcing it. The stated reason — "the physical phone is used as a
/// receive/camera endpoint and must never begin transmitting room audio" —
/// described the verification stand, not the product, and it arrived inside a
/// commit about camera throughput. A constant keeps the decision in one place
/// and lets a test pin it; `CallService(startMuted:)` still exists so the stand
/// and unit tests can opt in explicitly.
const bool kCallsStartMuted = false;

/// The call service for the ACTIVE identity's messaging pipeline. Rebuilds (and
/// disposes the prior one) whenever [messagingServiceProvider] re-points at an
/// identity switch / node reboot.
final callServiceProvider = Provider<CallService>((ref) {
  final messaging = ref.watch(messagingServiceProvider);
  // Media plane: drive the libwebrtc engine over veil when the concrete
  // embedded transport is available (macOS/desktop with libveil_media.dylib).
  final transport = ref.read(veilTransportProvider);
  final audioProcessing = transport is VeilFlutterTransport
      ? ref.watch(callNoiseSuppressionProvider)
      : null;
  final elapsedNow = startElapsedClock();
  final media = transport is VeilFlutterTransport
      ? VeilCallMediaController(
          transport,
          elapsedNow: elapsedNow,
          audioProcessingReady: audioProcessing!.ready,
        )
      : null;
  if (media != null) {
    final detach = audioProcessing!.bind(media, media.setNoiseSuppression);
    ref.onDispose(detach);
  }
  final svc = CallService(
    messaging,
    incomingPolicy: ref.watch(incomingCallPolicyProvider),
    now: ref.watch(applicationWallClockProvider),
    elapsedNow: elapsedNow,
    media: media ?? _UnavailableCallMediaController(),
    callSlot: ref.read(callSlotProvider),
    loadFinishedCalls: ref.read(storageProvider).callLogEntries,
    overlaySessions: transport.sessionCount(),
    overlaySessionAdmissions: transport is VeilFlutterTransport
        ? transport.overlaySessionAdmissions
        : null,
    networkAttachments: transport is VeilFlutterTransport
        ? transport.networkAttachments
        : null,
    readNetworkChangeGeneration: transport is VeilFlutterTransport
        ? () => transport.networkChangeGeneration
        : null,
    // Calls start UNMUTED on every platform. Android used to pass
    // `Platform.isAndroid` here, so every call on a phone connected with the
    // microphone off: the person answering said hello into a muted mic and the
    // caller heard the DTX comfort-noise floor — around two 33-byte packets a
    // second — with nothing in the UI announcing the mute. The stated reason
    // ("the physical phone is used as a receive/camera endpoint and must never
    // begin transmitting room audio") is a description of the verification
    // stand, not of the product, and it arrived inside a commit about camera
    // throughput. `startMuted` stays a parameter so the stand and the tests can
    // still opt in explicitly.
    startMuted: kCallsStartMuted,
    localAllowsP2P: (peer) =>
        ref.read(p2pPolicyProvider.notifier).allowsPeer(peer),
    // Reachability starts endpoint sharing + dialing. CallService applies its
    // own short signaling budget, so this work can continue in the background
    // without holding the offer/answer. When the service is unavailable
    // (loopback/dev stack), keep the old optimistic answer and let the native
    // admission gate decide.
    peerReachableForP2P: (peer) async {
      final p2p = ref.read(p2pEndpointServiceProvider);
      if (p2p == null) return true;
      return p2p.ensureReady(peer);
    },
    // Surface the endpoint service's structured relay-fallback reason (a
    // short, address-free stage name) into the transport badge / `/call_state`
    // / logs. Null when the service isn't up (loopback/dev stack).
    p2pFallbackReason: (peer) =>
        ref.read(p2pEndpointServiceProvider)?.lastFallbackReason(peer),
  )..start();
  // Device fan-out wiring. Read LAZILY inside the closures: the group
  // service is per-identity and may not exist yet while the call service is
  // being built — a null read here would freeze fan-out off for the session.
  // addressableOwnDevices, NOT otherDeviceIds: on a LINKED device the latter is
  // empty (the owner it would name is dropped as "me" on the master), so the
  // offer fan-out and the hang-up fan-out both addressed nobody from there.
  svc.ownSiblingDevices = () async =>
      await ref.read(groupServiceProvider)?.addressableOwnDevices() ?? const [];
  // A RELAYED signal is admitted only from one of my own devices — and on a
  // linked device the relaying master is not "one of mine" by the member list.
  svc.isOwnDevice = (peer) async =>
      await ref.read(groupServiceProvider)?.isMyDeviceOrMaster(peer) ?? false;
  ref.onDispose(svc.dispose);
  return svc;
});

class _CurrentCallNotifier extends StateNotifier<Call?> {
  _CurrentCallNotifier(CallService svc) : super(svc.current) {
    _sub = svc.changes.listen((c) => state = c);
  }

  StreamSubscription<Call?>? _sub;

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

/// The single active call (or null) for the UI to watch.
final currentCallProvider = StateNotifierProvider<_CurrentCallNotifier, Call?>(
  (ref) => _CurrentCallNotifier(ref.watch(callServiceProvider)),
);
