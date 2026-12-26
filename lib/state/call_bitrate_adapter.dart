import 'dart:math' as math;

import '../core/diagnostic_journal.dart';
import '../core/elapsed_clock.dart';
import 'call_audio_playout_reserve.dart';
import 'call_video_delivery_model.dart';
import 'call_audio_receive_activity.dart';
import 'call_audio_buffer_window.dart';
import 'call_rtcp_loss.dart';
import 'call_audio_transient_loss.dart';
import 'call_audio_soft_loss.dart';

// Decision histories are stand diagnostics, not part of a shipped call.
// Match the debug hook's profile opt-in and exclude product builds even if
// someone accidentally supplies the stand defines to a release build.
const _captureAdaptationDiagnostics =
    !bool.fromEnvironment('dart.vm.product') &&
    (!bool.fromEnvironment('dart.vm.profile') ||
        (bool.fromEnvironment('XVEIL_DEBUG_HOOK') &&
            bool.fromEnvironment('XVEIL_DEBUG_HOOK_PROFILE')));

/// Pure sender-side link-quality ladder for live call video.
///
/// Uses current audio buffer trends and fresh media loss to cut video.
/// Transport estimates still gate improvement and serve as a fallback without
/// playout telemetry.
/// Walks a fixed ladder of bitrate fractions below the
/// route profile's budget. The route profile is a hard ceiling: adaptation
/// only ever spends LESS than the negotiated route allows (the padded onion
/// budget stays authoritative), so privacy decisions are never traded for
/// quality.
///
/// Pure and synchronous — no timers, no engine handles — so the policy is unit
/// testable; the media controller owns wiring it to the 1 s stats poll.
/// What the ladder has to say about video beyond its own rungs.
///
/// The ladder can only spend less; it cannot spend nothing. Once the bottom
/// rung is reached and the link is STILL bad, stepping down is no longer an
/// available move and continuing to send is not a neutral choice — measured on
/// the stand 2026-09-19, the previous bottom rung (270 kbps of a 900 kbps profile) still
/// lost 68% of outbound video, i.e. two thirds of everything sent was pushed
/// into a link that could not carry it, crowding the audio that shared it.
///
/// Advisory on purpose: the ladder states the finding, the call decides. A
/// codec policy must not silently switch off a camera the user turned on.
enum CallVideoAdvice {
  /// The link is carrying what the current rung asks of it.
  keep,

  /// The ladder is at its floor and the link is still failing. Offer to drop
  /// video; audio alone needs a fraction of the budget (measured: ~35 kbit/s
  /// against ~330 kbit/s for video+audio on the same call).
  suggestDisable,
}

class CallBitrateAdapter {
  CallBitrateAdapter({
    required this.baseBitrateKbps,
    required this.baseFps,
    int? initialLevel,
    this.videoFpsCeiling,
    this.supportsLowRateVideo = true,
    DateTime Function()? elapsedNow,
  }) : _elapsedNow = elapsedNow ?? startElapsedClock(),
       assert(
         initialLevel == null ||
             (initialLevel >= 0 && initialLevel < ladder.length),
       ),
       _level = initialLevel ?? ladder.length - 1,
       _startupRecovery = initialLevel == null;

  /// Route-profile budget this call negotiated; the ladder scales below it.
  final int baseBitrateKbps;
  final int baseFps;
  final int? videoFpsCeiling;
  // All fallback observations and native budget acknowledgements must use
  // the same local elapsed coordinate as the caller's explicit samples.
  final DateTime Function() _elapsedNow;

  double get _maximumVideoFps =>
      (videoFpsCeiling ?? baseFps).clamp(1, baseFps).toDouble();

  /// Older native engines clamp to 30 kbit/s and integer fps. Their targets
  /// must describe the effective budget rather than cache an unapplied one.
  final bool supportsLowRateVideo;

  /// Fractions of the base bitrate budget, best-first.
  // A slow mobile link may not carry even the old 270-kbit floor. Keep one
  // further step before suggesting that the person turn the camera off.
  static const List<double> ladder = [1.0, 0.75, 0.5, 0.3, 0.05];

  /// Spend fewer video frames when audio reports persistent congestion.
  /// Small anonymous frames still occupy padded cells; shrinking their byte
  /// payload alone cannot release that part of the link's bandwidth. Healthy
  /// calls retain their full cadence, and recovery uses the same hysteresis.
  static const List<double> cadenceLadder = [1.0, 0.5, 0.25, 0.1, 0.02];

  /// Consecutive bad samples (~seconds) before stepping down.
  static const int degradeAfter = 2;

  /// Consecutive bad samples (~seconds) AT THE BOTTOM RUNG before advising
  /// that video be dropped. Deliberately much longer than [degradeAfter]: a
  /// rung change is invisible, while this one reaches the user, and a prompt
  /// that appears during a two-second burst is worse than no prompt at all.
  static const int adviseAfter = 8;

  /// Consecutive good samples (~seconds) before stepping back up. Recovery is
  /// deliberately much slower than degradation so a marginal link settles
  /// instead of oscillating.
  static const int recoverAfter = 12;

  /// Give a reduced rung time to affect delivery before another short
  /// concealment/catch-up event can cut it again. Hard loss and sustained
  /// buffer pressure bypass this interval; damage at the applied floor still
  /// protects audio immediately through the independent pause path.
  static const softVideoTrial = Duration(seconds: 6);

  static const CallVideoBudget _relayStartupBudget = (
    maxBitrateKbps: 100,
    maxFps: 8,
  );
  static const CallVideoBudget _directHandoverBudget = (
    maxBitrateKbps: 200,
    maxFps: 16,
  );
  static const CallVideoBudget _directRecoveryBudget = (
    maxBitrateKbps: 100,
    maxFps: 8,
  );
  static const _directRecoveryAudioReportLifetime = Duration(seconds: 2);

  DateTime? _directHandoverAt;
  DateTime? _directVideoStartupAt;
  int? _previousHandoverRttEpoch;
  bool _videoPausedAtDirectHandover = false;
  bool _directVideoStartupWaitingForGrowth = false;
  int? _directRecoveryPeerThrough;
  Duration? _directRecoveryAudioReportAge;

  /// Called only after a live native media route has committed.
  void noteDirectHandover(DateTime? at) {
    _directHandoverAt = at;
    _directVideoStartupAt = at;
    _previousHandoverRttEpoch = at == null ? null : _lastRttRouteEpoch;
    _directVideoStartupWaitingForGrowth = false;
    _directRecoveryPeerThrough = null;
    _videoPausedAtDirectHandover =
        at != null && (_appliedPause == true || audioReserve);
  }

  bool _withinWindow(DateTime now, DateTime? at, Duration window) =>
      at != null && !now.isBefore(at) && now.difference(at) < window;

  bool directHandoverSettling(DateTime now) =>
      _withinWindow(now, _directHandoverAt, const Duration(seconds: 4));

  // A camera paused across the handover can recover after the startup window.
  // Keep the new route's playout checks for that sparse retry.
  bool directHandoverHasFreshAudio(
    DateTime now,
    Map<String, dynamic> stats,
    int? peerSequence, {
    bool resumePausedVideo = false,
  }) =>
      (_withinWindow(now, _directHandoverAt, const Duration(seconds: 12)) ||
          (resumePausedVideo && _videoPausedAtDirectHandover)) &&
      _freshDirectRouteAudio(stats, peerSequence);

  bool _freshDirectRouteAudio(
    Map<String, dynamic> stats,
    int? peerSequence,
  ) {
    final previous = _previousHandoverRttEpoch;
    final route = _lastRttRouteEpoch;
    final baseline = _videoTimingPeerBaseline;
    return previous != null &&
        route != null &&
        route > previous &&
        stats['audio_rtt_route_epoch'] == route &&
        stats['video_rtt_route_epoch'] == route &&
        baseline != null &&
        peerSequence != null &&
        peerSequence > baseline;
  }

  /// Healthy measured audio can retry the one-fps floor after three samples.
  /// A larger video budget still needs [recoverAfter] healthy samples. Small
  /// intermittent decoded trims must not restart a twelve-second camera hold.
  static const int probeResumeAfter = 3;

  /// A new low-latency call can probe one rung after three healthy local
  /// video samples and a new peer report during that measured period. Peer
  /// reports arrive less often than local stats; requiring three reports per
  /// rung stalled healthy startup. Any measured failure retires this shortcut.
  static const int startupRecoverAfter = 3;

  /// A multi-second RTT means even the ordinary sparse floor can keep an
  /// ordered route queued. Reserve almost all local video bandwidth until
  /// fresh audio feedback proves recovery; retain capture and remote video.
  static const int severeRttMs = 2000;
  // Opus DTX still supplies comfort-noise packets about every 400 ms. A
  // measured one-second RTP hole is already an audio outage, even when the
  // last RTCP RTT/receiver buffer estimate remains small.
  static const int audioReceivePauseMs = 1000;
  static const int audioReceiveRecoverMs = 500;

  /// Native buffer delay is not acoustic latency. Reduce video only on a
  /// rising window or at this ceiling; stable lower buffers hold their rung.
  /// End-to-end quality is verified separately with decoded PCM measurements.
  static const int playoutDegradeMs = CallAudioBufferWindow.ceilingMs;
  static const int playoutRecoverMs = 160;
  static const int quietPlayoutProbeDelayMs =
      playoutRecoverMs + CallAudioPlayoutReserve.nominalTargetMs;
  static const int _probeRecoveryBoundaryMs = 5;
  // Keep one short audio packet of headroom when part of the recovery window
  // was measured before the transport accepted a probe.
  static const int _pendingProbeHeadroomMs = 20;

  /// Bufferbloat guard, relative to the call's own RTT baseline. The relay
  /// leg is TCP-like: congestion NEVER shows as loss (the transport hides
  /// it), only as queueing delay — with the old absolute 400 ms threshold a
  /// 70 ms-baseline path could accumulate +300 ms of standing queue before
  /// the ladder reacted, felt live as "delay grows the longer the call runs".
  /// Degrade once RTT stands [bloatDegradeMs] above the windowed-min
  /// baseline; count a sample as good only within [bloatRecoverMs] of it.
  static const int bloatDegradeMs = 150;
  static const int absoluteRttDegradeMs = 400;
  // With current playout measured independently, an otherwise healthy 120ms
  // path must not keep a reduced camera pinned behind a rare 20ms RTT minimum.
  // Keep a margin below degradation and retain the bounded acknowledged ramp.
  static const int bloatRecoverMs = 120;

  /// Windowed-min RTT baseline: two ~[minWindowSamples]-sample buckets
  /// (≈2 min total at the 1 s poll). Taking the min of the current + previous
  /// bucket tracks the propagation floor while standing queues build on top
  /// of it, yet forgets a stale floor within ~2 min after a genuine route
  /// change (a plain lifetime-min would mark the new longer path "bloated"
  /// forever and pin the ladder at the bottom rung).
  static const int minWindowSamples = 60;

  // An unmeasured link has not earned a full video budget. Start with a
  // small, sparse frame stream and climb only after sustained healthy audio.
  // initialLevel can restore an already measured policy; new calls omit it.
  int _level;
  final _delivery = CallVideoDeliveryModel();
  CallVideoBudget? _deliveryTarget;
  bool _deliveryProbe = false;

  void _cutVideo({required bool preserveCadence}) {
    if (!_delivery.supported || _appliedTarget == null) {
      _level = (_level + 2).clamp(0, ladder.length - 1);
      return;
    }
    final previous = _appliedTarget!;
    final floorKbps = (baseBitrateKbps / baseFps).round().clamp(
      1,
      baseBitrateKbps,
    );
    final kbps = (previous.maxBitrateKbps / 2).floor().clamp(
      floorKbps,
      baseBitrateKbps,
    );
    // Keep motion while the average frame allocation is at least 750 bytes.
    // A lower budget reduces cadence along with bitrate.
    const minKbpsPerFps = 6;
    final keepFps =
        preserveCadence && kbps >= previous.maxFps * minKbpsPerFps;
    _deliveryTarget = (
      maxBitrateKbps: kbps,
      maxFps: keepFps
          ? previous.maxFps
          : (previous.maxFps / 2).clamp(1.0, baseFps.toDouble()),
    );
    _setDeliveryLevel();
  }

  void _setDeliveryLevel() {
    final fps = _deliveryTarget?.maxFps;
    if (fps == null) return;
    _level = fps <= 1
        ? ladder.length - 1
        : cadenceLadder.indexWhere((fraction) => baseFps * fraction <= fps);
    if (_level < 0) _level = ladder.length - 2;
    if (fps > 1 && _level == ladder.length - 1) _level--;
  }

  int _badStreak = 0;
  int _floorBadStreak = 0;
  CallVideoAdvice _advice = CallVideoAdvice.keep;
  int _goodStreak = 0;
  bool _startupRecovery;
  int _startupGoodStreak = 0;
  int? _initialVideoTrialSamples;
  int _audioRecoveryStreak = 0;
  bool _audioRecoveryStartedPending = false;
  bool _audioRecoveryBoundaryHeld = false;
  bool _reserveRecoveryRenewalWaited = false;

  void _resetAudioRecovery() {
    _audioRecoveryStreak = 0;
    _audioRecoveryStartedPending = false;
    _audioRecoveryBoundaryHeld = false;
    _reserveRecoveryRenewalWaited = false;
  }

  void _recordVideoPauseRecovery({
    required bool handoverProbe,
    required int streak,
    bool awaitingFeedback = false,
    bool awaitingPeer = false,
    bool audioUnverified = false,
    bool audioFailure = false,
    bool bufferPressure = false,
    bool headroomInsufficient = false,
    bool sourcePressure = false,
    bool heldForReceiveGap = false,
    bool upstreamLagOnly = false,
  }) {
    if (!kDiagnosticReportEnabled) return;
    diagnosticJournal.record(
      DiagnosticEvent.videoPauseRecovery,
      values: {
        DiagnosticMetric.videoPauseRecoveryStreak: streak.clamp(
          0,
          recoverAfter,
        ),
        if (handoverProbe) DiagnosticMetric.videoPauseRecoveryWithoutRtt: 1,
        if (awaitingFeedback)
          DiagnosticMetric.videoPauseRecoveryAwaitingFeedback: 1,
        if (awaitingPeer) DiagnosticMetric.videoPauseRecoveryAwaitingPeer: 1,
        if (audioUnverified)
          DiagnosticMetric.videoPauseRecoveryPlayoutUnverified: 1,
        if (audioFailure) DiagnosticMetric.videoPauseRecoveryAudioFailure: 1,
        if (bufferPressure)
          DiagnosticMetric.videoPauseRecoveryBufferPressure: 1,
        if (headroomInsufficient)
          DiagnosticMetric.videoPauseRecoveryHeadroomInsufficient: 1,
        if (sourcePressure) DiagnosticMetric.videoSourceBudgetPressured: 1,
        if (heldForReceiveGap) DiagnosticMetric.videoPauseRecoveryReceiveHold: 1,
        if (upstreamLagOnly) DiagnosticMetric.videoPauseRecoveryUpstreamLagOnly: 1,
      },
    );
  }

  int _severeStreak = 0;
  bool _audioReserve = false;
  bool _reserveRecoveryTrial = false;
  bool _sourceFloor = false, _sourcePause = false;
  Set<DiagnosticMetric> _pauseCauses = const {};

  void _pauseForAudio(
    Set<DiagnosticMetric> Function() describe, {
    int? receivePressureDelay,
    int? peerPressureDelay,
    ({num? localMs, num? peerMs})? audioDamageWindow,
  }) {
    _audioReserve = true;
    _pauseCauses = describe();
    if (!kDiagnosticReportEnabled) return;
    diagnosticJournal.record(
      DiagnosticEvent.videoPauseDecision,
      values: {
        for (final cause in _pauseCauses) cause: 1,
        DiagnosticMetric.audioPressureDelayMs: ?receivePressureDelay,
        DiagnosticMetric.videoPausePeerAudioPressureDelayMs: ?peerPressureDelay,
        DiagnosticMetric.audioLocalDamageWindowMs: ?audioDamageWindow?.localMs,
        DiagnosticMetric.audioPeerDamageWindowMs: ?audioDamageWindow?.peerMs,
      },
    );
  }

  /// An owning source coordinator may require secondary work to yield before
  /// changing audio. Native ACKs still flow through the usual budget/pause
  /// methods: releasing this constraint cannot restore an unacknowledged rung.
  void constrainSource({
    required bool floor,
    required bool paused,
    int pressuredDirectPeers = 0,
  }) {
    _pressuredDirectPeers = pressuredDirectPeers;
    if (kDiagnosticReportEnabled && paused && !_sourcePause) {
      diagnosticJournal.record(
        DiagnosticEvent.videoPauseDecision,
        values: {DiagnosticMetric.videoPauseSharedSourcePressure: 1},
      );
    }
    _sourceFloor = floor || paused;
    _sourcePause = paused;
  }

  bool _supportsNativeReceiveAge = false;
  int _mutedRecoveryStreak = 0;
  int _mutedProbeStreak = 0;
  int? _lastTxDrops;
  int? _lastAudioTxDrops;
  int? _lastVideoTxDrops;
  final _rtcpLoss = CallRtcpLoss();
  final _peerRecoveryLoss = CallRtcpLoss();
  final _peerConcealment = CallRtcpLoss();
  final _localConcealment = CallRtcpLoss();
  final _softLoss = CallAudioSoftLoss();
  late final _transientLoss = CallAudioTransientLoss(elapsedNow: _elapsedNow);
  late final _receiveTransientLoss = CallAudioTransientLoss(
    elapsedNow: _elapsedNow,
  );
  late final _networkAudioLoss = CallAudioTransientLoss(elapsedNow: _elapsedNow);
  bool? _lastTransientSendExpected;
  bool? _lastTransientReceiveExpected;
  DateTime? _lastVideoCutAt;
  ({int count, String key})? _lastVideoTxFrames;
  int _videoIdleSamples = 0;
  ({int count, String key})? _floorTrialLastFrames;
  int _floorTrialFrames = 0;
  int? _lastPeerSampleSequence;
  int? _recoveryPeerBaseline;
  int? _floorPeerSampleSequence;
  int? _curWindowMin;
  int? _prevWindowMin;
  int _windowFill = 0;
  int? _lastRttRouteEpoch;
  bool _videoTimingPeerRefreshRequired = false;
  int? _videoTimingPeerBaseline;
  final _receiveBuffer = CallAudioBufferWindow();
  final _peerBuffer = CallAudioBufferWindow();
  // The global trend can still describe a higher rung after its budget was
  // cut. Pausing the one-fps trial needs growth in a fresh trial-only window.
  final _floorReceiveBuffer = CallAudioBufferWindow();
  final _floorPeerBuffer = CallAudioBufferWindow();
  bool _bufferPressure = false;
  bool get audioBufferPressure => _bufferPressure;
  int _bufferObservationSequence = 0;
  Map<String, Object?>? _bufferInputs;
  final List<Map<String, Object?>> _bufferHistory = [];

  /// The exact last policy inputs, unlike a later native stats snapshot.
  /// Kept local to diagnostics; no fields enter peer feedback or relay traffic.
  Map<String, Object?>? _bufferSnapshot() {
    final inputs = _bufferInputs;
    if (inputs == null) return null;
    return Map<String, Object?>.unmodifiable({
      ...inputs,
      'rtt_route_epoch': _lastRttRouteEpoch,
      'rtt_baseline_ms_after': rttBaselineMs,
      'level_after': _level,
      'bad_streak_after': _badStreak,
      'good_streak_after': _goodStreak,
      'startup_recovery': _startupRecovery,
      'startup_ramp_sample_healthy': _startupRampSampleHealthy,
      'rtt_probe_eligible': _deliveryRttProbeEligible,
      'jitter_probe_eligible': _deliveryJitterProbeEligible,
      'quiet_playout_probe_eligible': _deliveryQuietPlayoutProbeEligible,
      'startup_good_streak_after': _startupGoodStreak,
      'growth_pause_transient': _growthSampleTransient,
      'ramp_recovery_needed': _rampNeedsRecovery,
      'ramp_recovery_samples_after': _rampRecoverySamples,
      'audio_recovery_streak_after': _audioRecoveryStreak,
      'muted_recovery_streak_after': _mutedRecoveryStreak,
      'muted_probe_streak_after': _mutedProbeStreak,
      'reserve_recovery_trial': _reserveRecoveryTrial,
      'severe_streak_after': _severeStreak,
      'paused_after': _audioReserve,
    });
  }

  ({int maxBitrateKbps, double maxFps})? _appliedTarget;
  ({int maxBitrateKbps, double maxFps})? _restartTarget;
  bool _growthAllowed = false;
  bool _growthSampleHealthy = false, _rampNeedsRecovery = false;
  bool _startupRampSampleHealthy = false;
  bool _deliveryRttProbeEligible = false;
  bool _deliveryJitterProbeEligible = false;
  bool _deliveryQuietPlayoutProbeEligible = false;
  bool _deliveryDirectRecoveryProbeEligible = false;
  CallVideoBudget? _startupProbeBudget;
  int? _resolutionTrialAudioCuts;
  int? _pendingResolutionTrialAudioCuts;
  bool get _deliveryTransportProbeEligible =>
      _deliveryRttProbeEligible ||
      _deliveryJitterProbeEligible ||
      _deliveryQuietPlayoutProbeEligible ||
      _deliveryDirectRecoveryProbeEligible ||
      _startupProbeBudget != null;
  bool _growthSampleTransient = false;
  int _rampRecoverySamples = 0;
  int _lastGrowthObservation = -1;
  DateTime? _growthSampleAt, _lastGrowthAt;

  /// Budget to restore on a newly mounted stream. An earned nominal rung can
  /// still be above the last acknowledged ramp step; recreating a stream must
  /// not jump across those unmeasured steps.
  ({int maxBitrateKbps, double maxFps}) get targetForStart {
    final previous = _appliedTarget ?? _restartTarget;
    final desired = target;
    if (previous == null) return desired;
    return _limitDirectFanout((
      maxBitrateKbps: previous.maxBitrateKbps < desired.maxBitrateKbps
          ? previous.maxBitrateKbps
          : desired.maxBitrateKbps,
      maxFps: previous.maxFps < desired.maxFps
          ? previous.maxFps
          : desired.maxFps,
    ));
  }

  /// Small source-owned snapshot for anonymous reports, including release AOT.
  /// Stand decision history and peer/clock identifiers remain separate.
  Map<String, Object?> get videoDeliveryDiagnostics => {
    ..._delivery.diagnostics,
    'quiet_playout_probe_eligible': _deliveryQuietPlayoutProbeEligible,
    'relay_startup_probe_eligible': _startupProbeBudget == _relayStartupBudget,
    'direct_handover_probe_eligible':
        _startupProbeBudget == _directHandoverBudget,
    'direct_recovery_probe_eligible': _deliveryDirectRecoveryProbeEligible,
  };

  VideoGrowthDecision? get videoGrowthDecision =>
      _delivery.growthDecision ??
      (_delivery.supported && _appliedTarget == null
          ? VideoGrowthDecision.awaitingAppliedBudget
          : null);

  Map<String, Object?> get bufferDiagnostics => !_captureAdaptationDiagnostics
      ? const {}
      : {
          'latest': _bufferHistory.isEmpty ? null : _bufferHistory.last,
          'recent': List<Map<String, Object?>>.unmodifiable(_bufferHistory),
          'applied_video_kbps': _appliedTarget?.maxBitrateKbps,
          'applied_video_fps': _appliedTarget?.maxFps,
          'delivery_model': videoDeliveryDiagnostics,
        };

  void _recordBufferDecision() {
    if (!_captureAdaptationDiagnostics) return;
    final snapshot = _bufferSnapshot();
    if (snapshot == null ||
        (_bufferHistory.isNotEmpty &&
            _bufferHistory.last['observation'] == snapshot['observation'])) {
      return;
    }
    _bufferHistory.add(snapshot);
    if (_bufferHistory.length > 16) _bufferHistory.removeAt(0);
  }

  /// Apply reductions immediately and ramp increases against fresh healthy
  /// observations. A busy native worker spends no growth step. Null means
  /// there is no admissible change now; a larger nominal rung can stay pending.
  bool? applyPendingTarget(
    bool Function(({int maxBitrateKbps, double maxFps}) target) apply,
  ) {
    final desired = target;
    if (_appliedTarget == desired) return null;
    final previous = _appliedTarget;
    var proposed = desired;
    var grows = false;
    var floorProbe = false;
    if (previous == null) {
      proposed = targetForStart;
      // Remember the cold request even if the worker is busy. Healthy audio
      // while no video budget is acknowledged cannot earn larger rungs.
      _restartTarget ??= proposed;
    } else {
      if (!_growthSampleHealthy &&
          !_growthSampleTransient &&
          !_deliveryTransportProbeEligible &&
          (desired.maxBitrateKbps > previous.maxBitrateKbps ||
              desired.maxFps > previous.maxFps)) {
        _rampNeedsRecovery = true;
        _rampRecoverySamples = 0;
      }
      // The measured one-fps recovery trial has its own audio admission gate.
      // Fund it immediately rather than spending many polls below a usable
      // codec/header allocation after the protective pause.
      floorProbe =
          atFloor &&
          (!_audioReserve || _appliedPause == true) &&
          previous.maxFps < 1;
      final sampleAt = _growthSampleAt;
      var timeReady = true;
      final lastAt = _lastGrowthAt;
      if (sampleAt != null && lastAt != null) {
        if (sampleAt.isBefore(lastAt)) {
          // A wall-clock correction grants no step and cannot latch growth
          // against the old clock for minutes. Establish a new local interval.
          _lastGrowthAt = sampleAt;
          timeReady = false;
        } else {
          // Tolerate jitter around the caller's one-second stats timer.
          timeReady =
              sampleAt.difference(lastAt) >= const Duration(milliseconds: 950);
        }
      }
      final mayGrow =
          floorProbe ||
          (timeReady &&
              _growthAllowed &&
              _lastGrowthObservation != _bufferObservationSequence);
      final cadenceFactor = (previous.maxFps + 1) / previous.maxFps;
      final factor = cadenceFactor < 1.1 ? cadenceFactor : 1.1;
      var kbpsStep = previous.maxBitrateKbps >= baseBitrateKbps
          ? baseBitrateKbps
          : (previous.maxBitrateKbps * factor).floor().clamp(
              previous.maxBitrateKbps + 1,
              baseBitrateKbps,
            );
      var fpsStep = (previous.maxFps + 1).clamp(1, baseFps).toDouble();
      if (supportsLowRateVideo &&
          _startupRecovery &&
          _startupRampSampleHealthy) {
        // A measured low-latency startup can fund cadence and bytes together.
        // The ordinary 10% byte ramp from a 15-kbit/s floor took twenty polls
        // to fund even six fps, despite already admitting those frames. Keep
        // a profile-relative ceiling of 10% per observation and a native ACK
        // for every step. Loss, unknown audio and subsequent recovery retain
        // the ordinary ramp below the same negotiated route ceiling.
        final maxCadenceStep = (baseFps / 10).clamp(1.0, double.infinity);
        final cadenceStep = (previous.maxFps / 2).clamp(1.0, maxCadenceStep);
        fpsStep = (previous.maxFps + cadenceStep).clamp(1, baseFps).toDouble();
        if (previous.maxBitrateKbps < baseBitrateKbps) {
          final byteCeiling =
              (previous.maxBitrateKbps + (baseBitrateKbps / 10).ceil()).clamp(
                1,
                baseBitrateKbps,
              );
          kbpsStep = (baseBitrateKbps * fpsStep / baseFps).round().clamp(
            previous.maxBitrateKbps + 1,
            byteCeiling,
          );
        }
      }
      if (_delivery.supported && _deliveryProbe) {
        kbpsStep = desired.maxBitrateKbps;
        fpsStep = desired.maxFps;
      }
      final upKbps = floorProbe ? desired.maxBitrateKbps : kbpsStep;
      final upFps = floorProbe ? desired.maxFps : fpsStep;
      proposed = (
        maxBitrateKbps: desired.maxBitrateKbps <= previous.maxBitrateKbps
            ? desired.maxBitrateKbps
            : mayGrow
            ? desired.maxBitrateKbps.clamp(1, upKbps)
            : previous.maxBitrateKbps,
        maxFps: desired.maxFps <= previous.maxFps
            ? desired.maxFps
            : mayGrow
            ? desired.maxFps.clamp(0.02, upFps)
            : previous.maxFps,
      );
      // Cadence and bitrate ramp independently. The final rung's byte
      // allowance may be too large for the frames actually sent this step.
      proposed = _limitDirectFanout(proposed);
      if (proposed == previous) return null;
      grows =
          proposed.maxBitrateKbps > previous.maxBitrateKbps ||
          proposed.maxFps > previous.maxFps;
    }
    if (!apply(proposed)) return false;
    final resolutionTrial = _pendingResolutionTrialAudioCuts;
    if (resolutionTrial != null && grows && proposed == desired) {
      _resolutionTrialAudioCuts = resolutionTrial;
      if (kDiagnosticReportEnabled) {
        diagnosticJournal.record(
          DiagnosticEvent.videoResolutionProbe,
          values: {
            DiagnosticMetric.videoConfiguredBitrateBps:
                proposed.maxBitrateKbps * 1000,
            DiagnosticMetric.videoConfiguredFps: proposed.maxFps,
          },
        );
      }
    }
    if (floorProbe) {
      // This separately admitted trial starts a fresh, measured floor. Its
      // ordinary recovery period must not be preceded by an old ramp hold.
      _rampNeedsRecovery = false;
      _rampRecoverySamples = 0;
    }
    if (grows) {
      _lastGrowthObservation = _bufferObservationSequence;
      _lastGrowthAt = _growthSampleAt;
      if (_deliveryDirectRecoveryProbeEligible) {
        _directRecoveryPeerThrough = _lastPeerSampleSequence;
        if (kDiagnosticReportEnabled) {
          diagnosticJournal.record(
            DiagnosticEvent.videoDirectRecoveryProbe,
            values: {
              DiagnosticMetric.videoConfiguredBitrateBps:
                  proposed.maxBitrateKbps * 1000,
              DiagnosticMetric.videoConfiguredFps: proposed.maxFps,
              DiagnosticMetric.videoDirectRecoveryPeerReportAgeMs:
                  ?_directRecoveryAudioReportAge?.inMilliseconds,
            },
          );
        }
      }
    }
    final reduced =
        previous != null &&
        (proposed.maxFps < previous.maxFps ||
            proposed.maxBitrateKbps < previous.maxBitrateKbps);
    if (_directVideoStartupWaitingForGrowth && (grows || reduced)) {
      _directVideoStartupWaitingForGrowth = false;
      _directVideoStartupAt = reduced
          ? null
          : (_growthSampleAt ?? _elapsedNow());
    }
    if (atFloor && !_audioReserve && proposed == desired) {
      // A report that preceded this trial cannot prove it failed.
      _floorPeerSampleSequence = _lastPeerSampleSequence;
      _floorReceiveBuffer.reset();
      _floorPeerBuffer.reset();
      _resetFloorFrames();
    }
    if (_delivery.supported && proposed != previous) {
      _delivery.applied(
        _growthSampleAt ?? _elapsedNow(),
        reduced: reduced,
      );
    }
    _deliveryProbe = false;
    _appliedTarget = proposed;
    // Reaching the nominal top rung is not enough: its acknowledged cadence
    // and bitrate may still be several ramp steps behind it.
    if (_level == 0 && proposed == desired) _startupRecovery = false;
    _restartTarget = null;
    return true;
  }

  bool? _appliedPause;
  int? _pausedPeerSampleSequence;
  ({int maxBitrateKbps, double maxFps})? get acknowledgedTarget =>
      _appliedTarget;
  bool? get acknowledgedPause => _appliedPause;

  /// Pause immediately under severe audio pressure. A busy resume stays
  /// pending; unknown feedback never resumes video by itself.
  bool? applyPendingPause(bool Function(bool paused) apply) {
    final desired = audioReserve;
    if (_appliedPause == desired) return null;
    // A late pause may have left the encoder at the sparse fallback. Keep
    // the gate closed until the worker accepts a usable recovery budget.
    final appliedTarget = _appliedTarget;
    if (!desired &&
        _appliedPause == true &&
        appliedTarget != null &&
        appliedTarget.maxFps < 1) {
      return null;
    }
    final audioCauses = _audioReserve ? _pauseCauses : const <DiagnosticMetric>{};
    final sourcePause = _sourcePause;
    var applied = false;
    try {
      applied = apply(desired);
    } finally {
      if (kDiagnosticReportEnabled) {
        diagnosticJournal.record(
          desired
              ? DiagnosticEvent.videoPauseApply
              : DiagnosticEvent.videoResumeApply,
          values: {
            DiagnosticMetric.videoSendPaused: desired ? 1 : 0,
            DiagnosticMetric.success: applied ? 1 : 0,
            for (final cause in audioCauses) cause: 1,
            if (sourcePause) DiagnosticMetric.videoPauseSharedSourcePressure: 1,
          },
        );
      }
    }
    if (!applied) return false;
    if (desired && _directVideoStartupWaitingForGrowth) {
      _directVideoStartupWaitingForGrowth = false;
      _directVideoStartupAt = null;
    }
    if (!desired && _appliedPause == true && _videoPausedAtDirectHandover) {
      // The one-fps retry can run before timing or decoder progress arrives.
      // Keep the bounded ramp available until native accepts a growth step.
      _directVideoStartupAt = _growthSampleAt ?? _directVideoStartupAt;
      _directVideoStartupWaitingForGrowth = true;
      _videoPausedAtDirectHandover = false;
    }
    _appliedPause = desired;
    _pausedPeerSampleSequence = desired ? _lastPeerSampleSequence : null;
    _resetFloorFrames();
    return true;
  }

  /// A diagnostic override changed native state outside this policy.
  void invalidateAppliedTarget() {
    _delivery.reset();
    _directVideoStartupWaitingForGrowth = false;
    _pendingResolutionTrialAudioCuts = null;
    _deliveryTarget = null;
    _deliveryProbe = false;
    _appliedTarget = null;
    _restartTarget = null;
    _growthAllowed = false;
    _growthSampleHealthy = false;
    _startupRampSampleHealthy = false;
    _deliveryRttProbeEligible = false;
    _deliveryJitterProbeEligible = false;
    _deliveryQuietPlayoutProbeEligible = false;
    _deliveryDirectRecoveryProbeEligible = false;
    _startupProbeBudget = null;
    _growthSampleTransient = false;
  }

  /// A replacement engine has no memory of either the bitrate or the pause
  /// applied to its predecessor. Keep the policy, reapply both native controls.
  void invalidateAppliedState() {
    noteDirectHandover(null);
    _startupProbeBudget = null;
    _resolutionTrialAudioCuts = null;
    _pendingResolutionTrialAudioCuts = null;
    _initialVideoTrialSamples = null;
    _restartTarget = targetForStart;
    _delivery.reset();
    _deliveryTarget = null;
    _deliveryProbe = false;
    _appliedTarget = null;
    _growthAllowed = false;
    _growthSampleHealthy = false;
    _startupRampSampleHealthy = false;
    _deliveryRttProbeEligible = false;
    _deliveryJitterProbeEligible = false;
    _deliveryQuietPlayoutProbeEligible = false;
    _deliveryDirectRecoveryProbeEligible = false;
    _growthSampleTransient = false;
    _rampRecoverySamples = 0;
    _lastGrowthObservation = -1;
    _appliedPause = null;
    _pausedPeerSampleSequence = null;
    _lastRttRouteEpoch = null;
    _videoTimingPeerRefreshRequired = false;
    _videoTimingPeerBaseline = null;
    // Native counters belong to the replaced engine. Its first snapshot is
    // a new baseline, even if it already exceeds the predecessor's count.
    _lastAudioTxDrops = null;
    _lastVideoTxDrops = null;
    _resetVideoProgress();
    _rtcpLoss.reset();
    _peerRecoveryLoss.reset();
    _peerConcealment.reset();
    _localConcealment.reset();
    _softLoss.reset();
    _transientLoss.reset();
    _receiveTransientLoss.reset();
    _networkAudioLoss.reset();
    _lastTransientSendExpected = null;
    _lastTransientReceiveExpected = null;
    _lastVideoCutAt = null;
    _resetFloorFrames();
    _floorPeerSampleSequence = null;
    // A rebuilt engine may restart native report numbering; encrypted peer
    // health may instead continue its call-wide sequence. Neither can inherit
    // the old engine's partially earned producer growth.
    _lastPeerSampleSequence = null;
    _recoveryPeerBaseline = null;
    _resetRouteDecisionStreaks();
    _receiveBuffer.reset();
    _peerBuffer.reset();
    _floorReceiveBuffer.reset();
    _floorPeerBuffer.reset();
    _bufferPressure = false;
    _bufferInputs = null;
    _bufferHistory.clear();
  }

  // Keep the selected budget and pause across media boundaries. Re-establish
  // the consecutive observations needed to change either on the new path.
  void _resetRouteDecisionStreaks() {
    _badStreak = 0;
    _floorBadStreak = 0;
    _goodStreak = 0;
    _startupGoodStreak = 0;
    _severeStreak = 0;
    _mutedRecoveryStreak = 0;
    _mutedProbeStreak = 0;
    _resetAudioRecovery();
  }

  /// Current RTT baseline (windowed min), or null before any RTT sample.
  int? get rttBaselineMs => switch ((_curWindowMin, _prevWindowMin)) {
    (null, null) => null,
    (final int c, null) => c,
    (null, final int p) => p,
    (final int c, final int p) => c < p ? c : p,
  };

  void _feedBaseline(int rttMs) {
    _curWindowMin = _curWindowMin == null || rttMs < _curWindowMin!
        ? rttMs
        : _curWindowMin;
    if (++_windowFill >= minWindowSamples) {
      _prevWindowMin = _curWindowMin;
      _curWindowMin = null;
      _windowFill = 0;
    }
  }

  // The native shim advances this local epoch only after rebinding to a
  // confirmed route. It reports unknown RTT until RR/SR echoes refer to a
  // sender report generated after that handover. Old libraries omit epochs.
  bool _observeRttRoute(
    Map<String, dynamic> stats,
    bool audio,
    int? peerAudioSampleSequence,
  ) {
    final key = audio ? 'audio_rtt_route_epoch' : 'video_rtt_route_epoch';
    if (!stats.containsKey(key)) return true;
    final epoch = stats[key];
    if (epoch is! int || epoch < 0) return false;
    final previous = _lastRttRouteEpoch;
    if (previous != null && epoch < previous) return false;
    if (epoch != previous) {
      _lastRttRouteEpoch = epoch;
      // A matching video RTT proves the new network route, but cached audio
      // playout can still describe its predecessor. Require a newer peer
      // report before using video timing to grow on that route.
      _videoTimingPeerRefreshRequired = previous != null || epoch > 0;
      _videoTimingPeerBaseline = peerAudioSampleSequence;
      _curWindowMin = null;
      _prevWindowMin = null;
      _windowFill = 0;
      _resetRouteDecisionStreaks();
      // The old slope cannot establish continuing growth on the new route.
      // Peer reports keep their sequence across a handover, so an already
      // consumed report cannot reseed the empty windows.
      _receiveBuffer.reset();
      _peerBuffer.reset(keepSequence: true);
      _floorReceiveBuffer.reset();
      _floorPeerBuffer.reset(keepSequence: true);
      _floorPeerSampleSequence = _lastPeerSampleSequence;
      // Start fresh repetition windows without replaying decoder reports
      // still present in the first snapshots on this route.
      _transientLoss.reset();
      _receiveTransientLoss.reset();
      _networkAudioLoss.reset();
      if (previous != null || epoch > 0) _startupRecovery = false;
    }
    if (_videoTimingPeerRefreshRequired &&
        _videoTimingPeerBaseline == null &&
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence > 0) {
      _videoTimingPeerBaseline = peerAudioSampleSequence;
    }
    return true;
  }

  /// Current rung (0 = full route budget).
  int get level => _level;

  /// Whether the ladder has run out of rungs on a link that is still failing.
  ///
  /// Latched rather than momentary: it is raised after [adviseAfter] bad
  /// samples at the floor and cleared only when the ladder actually climbs
  /// back off the floor. A value that flickered with each sample would drive a
  /// prompt that appears and vanishes while the user reaches for it.
  CallVideoAdvice get videoAdvice => _advice;

  /// True while the ladder is on its last rung and cannot spend less.
  bool get atFloor => _level == ladder.length - 1;

  bool get audioReserve => _audioReserve || _sourcePause;

  // Process tests run without the diagnostic journal. Expose only current
  // policy reasons, separately from the native pause acknowledgement.
  List<String> get debugPauseCauses => [
    if (_audioReserve)
      for (final cause in _pauseCauses) cause.name,
    if (_sourcePause) DiagnosticMetric.videoPauseSharedSourcePressure.name,
  ];

  /// Begin with a one-frame/second trial when expected audio is not yet known
  /// to be healthy. Unknown feedback cannot earn a larger video budget.
  void prepareVideoSend(
    Map<String, dynamic> stats, {
    bool sendAudioExpected = true,
    bool requireAudioReceivePlayout = false,
    int? audioReceiveDelayMs,
    int? audioReceiveTargetDelayMs,
    bool audioInterrupted = false,
    int? peerAudioDelayMs,
    int? peerCurrentAudioDelayMs,
    int? peerBufferedAudioDelayMs,
    int? peerTargetAudioDelayMs,
    bool requirePeerAudioPlayout = false,
    bool receiveAudioExpected = false,
    bool allowInitialVideoTrial = false,
    ({bool expected, int? ageMs})? audioReceiveQuality,
  }) {
    if (!supportsLowRateVideo) return;
    if (!sendAudioExpected &&
        !(receiveAudioExpected || (audioReceiveQuality?.expected ?? false))) {
      _releaseAudioHold();
      return;
    }
    final receive = _receiveQuality(
      stats,
      receiveAudioExpected,
      audioReceiveQuality,
    );
    final receiveUnproven =
        receive.expected &&
        (receive.ageMs == null ||
            receive.ageMs! < 0 ||
            receive.ageMs! >= audioReceiveRecoverMs);
    bool valid(int? value) => value != null && value >= 0 && value <= 60000;
    final hasCurrent =
        valid(peerAudioDelayMs) &&
        valid(peerCurrentAudioDelayMs) &&
        peerCurrentAudioDelayMs! <= peerAudioDelayMs!;
    final currentPeer = hasCurrent ? peerCurrentAudioDelayMs : peerAudioDelayMs;
    final peerCredit = hasCurrent
        ? CallAudioPlayoutReserve.creditMs(
            currentPeer,
            peerTargetAudioDelayMs,
            bufferedDelayMs: peerBufferedAudioDelayMs,
          )
        : 0;
    final peerDelay = CallAudioPlayoutReserve.pressureDelayMs(
      currentPeer,
      peerCredit,
    );
    final playoutUnproven =
        requirePeerAudioPlayout &&
        (peerDelay == null ||
            peerDelay >= playoutRecoverMs ||
            !CallAudioPlayoutReserve.targetAllowsGrowth(
              peerTargetAudioDelayMs,
              peerCredit,
              recoverMs: playoutRecoverMs,
            ));
    final receiveDelay = audioReceiveDelayMs ?? _nativeReceiveDelay(stats);
    final receiveTarget =
        audioReceiveTargetDelayMs ??
        CallAudioReceiveActivity.nativeTargetDelay(stats);
    final receiveCredit =
        audioReceiveDelayMs == null || audioReceiveTargetDelayMs != null
        ? CallAudioPlayoutReserve.creditMs(
            receiveDelay,
            receiveTarget,
            bufferedDelayMs: audioReceiveDelayMs == null
                ? CallAudioReceiveActivity.nativePlayoutDelay(
                    stats,
                    bufferedOnly: true,
                  )
                : null,
          )
        : 0;
    final receivePressureDelay = CallAudioPlayoutReserve.pressureDelayMs(
      receiveDelay,
      receiveCredit,
    );
    final receivePlayoutUnproven =
        requireAudioReceivePlayout &&
        (receiveAudioExpected || (audioReceiveQuality?.expected ?? false)) &&
        (receivePressureDelay == null ||
            receivePressureDelay >= playoutRecoverMs ||
            !CallAudioPlayoutReserve.targetAllowsGrowth(
              receiveTarget,
              receiveCredit,
              recoverMs: playoutRecoverMs,
            ));
    if (allowInitialVideoTrial &&
        _appliedTarget == null &&
        _restartTarget == null &&
        !audioInterrupted &&
        (receive.ageMs == null || receive.ageMs! < audioReceivePauseMs) &&
        (peerDelay == null || peerDelay < playoutDegradeMs) &&
        (receivePressureDelay == null ||
            receivePressureDelay < playoutDegradeMs) &&
        CallAudioSoftLoss.bothWindowsBelowThreshold(stats) != false) {
      _initialVideoTrialSamples ??= CallAudioBufferWindow.samples;
      return;
    }
    _initialVideoTrialSamples = null;
    if (receiveUnproven ||
        playoutUnproven ||
        receivePlayoutUnproven ||
        audioInterrupted) {
      _level = ladder.length - 1;
      _goodStreak = 0;
      _startupGoodStreak = 0;
      _resetAudioRecovery();
    }
  }

  ({bool expected, int? ageMs}) _receiveQuality(
    Map<String, dynamic> stats,
    bool receiveAudioExpected,
    ({bool expected, int? ageMs})? audioReceiveQuality,
  ) {
    if (stats.containsKey('audio_rx_native_age_ms')) {
      _supportsNativeReceiveAge = true;
    }
    return audioReceiveQuality ??
        (
          expected: receiveAudioExpected && _supportsNativeReceiveAge,
          ageMs:
              ((stats['audio_rx_pkts'] as num?) ?? 0) > 0 &&
                  (stats['worker_stalled'] as num?) != 1
              ? (stats['audio_rx_native_age_ms'] as num?)?.toInt()
              : null,
        );
  }

  int _pressuredDirectPeers = 0;

  ({int maxBitrateKbps, double maxFps}) get target =>
      _limitDirectFanout(_uncappedTarget);

  /// Under audio pressure Veil shares one 8192-byte allowance per 200 ms
  /// across all locally produced video copies (local_source_activity.rs).
  /// Reserve an extra frame for scheduling jitter. Allow 200 bytes per
  /// packet for RTP and encapsulation (165 bytes beyond RTP observed on
  /// the ordered mesh path). This is an encoder hint, not admission.
  ({int maxBitrateKbps, double maxFps}) _limitDirectFanout(
    ({int maxBitrateKbps, double maxFps}) desired,
  ) {
    if (_pressuredDirectPeers < 2 || desired.maxFps < 1) return desired;
    final frames = (desired.maxFps / 5).ceil() + 1;
    final bytes = 8192 ~/ (_pressuredDirectPeers * frames);
    final payload = (bytes - 200).clamp(0, 1000);
    final limit = (payload * desired.maxFps * 8 / 1000).floor();
    final minimum = supportsLowRateVideo ? 1 : 30;
    if (desired.maxBitrateKbps <= minimum || desired.maxBitrateKbps <= limit) {
      return desired;
    }
    return (
      maxBitrateKbps: limit.clamp(minimum, desired.maxBitrateKbps),
      maxFps: desired.maxFps,
    );
  }

  ({int maxBitrateKbps, double maxFps}) get _uncappedTarget {
    // The acknowledged native gate already stops both capture admission and
    // queued video RTP. Retain the usable floor ceiling while it is closed:
    // capping GCC at 1 kbit/s also collapses its pacer, so resumed keyframe
    // fragments can emerge seconds apart and expire before assembly.
    // An absent/failed pause still needs the old sparse fallback.
    if (_audioReserve && _appliedPause != true) {
      return (maxBitrateKbps: 1, maxFps: 0.02);
    }
    if (_delivery.supported &&
        _deliveryTarget != null &&
        !_audioReserve &&
        !_sourceFloor) {
      return _deliveryTarget!;
    }
    var fps = supportsLowRateVideo
        ? (_level == ladder.length - 1 ? 1.0 : baseFps * cadenceLadder[_level])
              .clamp(1.0, baseFps.toDouble())
        : (baseFps * cadenceLadder[_level]).round().clamp(1, 60).toDouble();
    if (fps > _maximumVideoFps) fps = _maximumVideoFps;
    if (_sourceFloor && fps > 1) fps = 1;
    final rungKbps = (baseBitrateKbps * ladder[_level]).round();
    // A congestion-driven cadence reduction must not enlarge the encoded
    // frame budget. But a permanent camera ceiling is not congestion: at
    // the fully recovered rung, permit the negotiated byte budget even if
    // the camera produces only 30 rather than 60 fps. Startup, source-floor
    // and reduced rungs retain their conservative frame-size limits. This
    // also lets devices without decoder-feedback growth reach full quality.
    final cadenceKbps = _level == 0 && !_sourceFloor
        ? baseBitrateKbps
        : (baseBitrateKbps * fps / baseFps).round();
    final cappedKbps = rungKbps < cadenceKbps ? rungKbps : cadenceKbps;
    return (
      maxBitrateKbps: cappedKbps.clamp(
        supportsLowRateVideo
            ? 1
            : (baseBitrateKbps < 30 ? baseBitrateKbps : 30),
        baseBitrateKbps,
      ),
      maxFps: fps,
    );
  }

  /// Native zero defaults, expired reports and older libraries without report
  /// freshness are unknown quality. Without playout telemetry local drops
  /// still govern the legacy ladder; unknown audio never earns improvement.
  /// A room supplies its connected receiver count: incomplete audio feedback
  /// gives bandwidth back and cannot earn recovery; known bad reports still
  /// substantiate congestion even when other receivers have not reported.
  ({int maxBitrateKbps, double maxFps})? onNativeStats(
    Map<String, dynamic> stats, {
    DateTime? sampledAt,
    bool sourceBudgetPressured = false,
    bool filledJitterReserveConfirmed = false,
    bool quietPlayoutConfirmed = false,
    bool audioBufferDelayOnly = false,
    bool handoverBufferHold = false,
    bool audioRtpLossCovered = false,
    bool preserveCadenceOnVideoLoss = false,
    bool allowResolutionProbe = false,
    bool relayCamera = false,
    bool sparseGroupAudioRecovery = false,
    bool sourceRecoveryProbeReady = false,
    bool sourceRecoveryProbeRequested = false,
    bool videoSendExpected = true,
    bool sendAudioExpected = true,
    bool requireAudioReceivePlayout = false,
    int? audioReceiveDelayMs,
    int? audioReceiveTargetDelayMs,
    bool audioInterrupted = false,
    bool peerAudioInterrupted = false,
    int? peerAudioDelayMs,
    int? peerCurrentAudioDelayMs,
    int? peerBufferedAudioDelayMs,
    int? peerTargetAudioDelayMs,
    int? peerAudioSampleSequence,
    Duration? peerAudioReportAge,
    bool? peerAudioBufferGrowing,
    bool requirePeerAudioPlayout = false,
    int? expectedAudioFeedbackReports,
    int? expectedVideoFeedbackReports,
    bool audioRecoveryObserved = false,
    bool? peerRecoveryObserved,
    bool receiveAudioExpected = false,
    // A room supplies the worst expected receiver, retaining unknown when
    // another receiver is missing. A healthy peer cannot mask a silent one.
    ({bool expected, int? ageMs})? audioReceiveQuality,
  }) {
    _growthAllowed = false;
    _growthSampleHealthy = false;
    _startupRampSampleHealthy = false;
    _deliveryRttProbeEligible = false;
    _deliveryJitterProbeEligible = false;
    _deliveryQuietPlayoutProbeEligible = false;
    _deliveryDirectRecoveryProbeEligible = false;
    _startupProbeBudget = null;
    _pendingResolutionTrialAudioCuts = null;
    _growthSampleTransient = false;
    _growthSampleAt = sampledAt;
    // Require a distinct peer report during this earned recovery period,
    // without requiring its arrival to coincide with the promotion poll.
    // Short holds preserve this period; failures and unapplied ramps restart
    // it through the same zero healthy streak as before.
    if (_goodStreak == 0) {
      _recoveryPeerBaseline = peerAudioSampleSequence;
    }
    final routeRttUsable = _observeRttRoute(
      stats,
      sendAudioExpected,
      peerAudioSampleSequence,
    );
    final networkLoss = _rtcpLoss.observe(
      audioReportUs: stats['audio_loss_report_us'],
      previousAudioReportUs: stats['audio_previous_loss_report_us'],
      videoReportUs: stats.containsKey('video_persistent_loss_report_us')
          ? stats['video_persistent_loss_report_us']
          : stats['video_loss_report_us'],
      audioExpected: sendAudioExpected,
      videoExpected: videoSendExpected,
    );
    final peerRecovered = _peerRecoveryLoss
        .observe(
          audioReportUs: stats['audio_peer_recovery_report_us'],
          audioExpected: sendAudioExpected,
          videoExpected: false,
        )
        .audio;
    final concealed = _peerConcealment
        .observe(
          audioReportUs: stats['audio_peer_concealment_report_us'],
          audioExpected: sendAudioExpected,
          videoExpected: false,
        )
        .audio;
    final localConcealed = _localConcealment
        .observe(
          audioReportUs: stats['audio_local_concealment_report_us'],
          audioExpected:
              (audioReceiveQuality?.expected ?? receiveAudioExpected) &&
              stats['worker_stalled'] == 0,
          videoExpected: false,
        )
        .audio;
    final softLoss = _softLoss.observe(
      stats,
      sending: sendAudioExpected,
      receiving:
          (audioReceiveQuality?.expected ?? receiveAudioExpected) &&
          stats['worker_stalled'] == 0,
    );
    // A repair rejected by local admission is not another failed original
    // frame. Counting every NACK retry cuts the live source repeatedly for
    // the same historical loss. Keep receiver loss evidence independent.
    final sourceDrops = stats['video_tx_source_rtp_drops'];
    final validSourceDrops = sourceDrops is int && sourceDrops >= 0;
    final videoDrops = validSourceDrops
        ? sourceDrops
        : stats['video_tx_rtp_drops'];
    final audioDrops = stats['audio_tx_rtp_drops'];
    final effectiveDrops =
        validSourceDrops &&
            (!sendAudioExpected || (audioDrops is int && audioDrops >= 0))
        ? sourceDrops + (sendAudioExpected ? audioDrops as int : 0)
        : (stats['tx_drops'] as num?)?.toInt() ?? 0;
    final validVideoDrops = videoDrops is int && videoDrops >= 0;
    final videoLoss =
        validVideoDrops &&
        videoSendExpected &&
        _lastVideoTxDrops != null &&
        videoDrops > _lastVideoTxDrops!;
    if (validVideoDrops) _lastVideoTxDrops = videoDrops;
    final expectedReports = sendAudioExpected
        ? expectedAudioFeedbackReports
        : expectedVideoFeedbackReports;
    final requiredReports = expectedReports != null && expectedReports > 0
        ? expectedReports
        : 1;
    final reports =
        ((stats[sendAudioExpected
                ? 'audio_feedback_reports'
                : 'video_feedback_reports']
            as num?) ??
        0);
    final anyFeedbackAvailable =
        stats[sendAudioExpected ? 'worker_stalled' : 'video_worker_stalled'] !=
            1 &&
        reports > 0;
    final feedbackAvailable =
        anyFeedbackAvailable && reports >= requiredReports;
    final receive = _receiveQuality(
      stats,
      receiveAudioExpected,
      audioReceiveQuality,
    );
    final receiveRequested =
        receiveAudioExpected || (audioReceiveQuality?.expected ?? false);
    final receiveDelay = audioReceiveDelayMs ?? _nativeReceiveDelay(stats);
    final receiveBufferedDelay = audioReceiveDelayMs == null
        ? CallAudioReceiveActivity.nativePlayoutDelay(stats, bufferedOnly: true)
        : null;
    final receiveTarget =
        audioReceiveTargetDelayMs ??
        CallAudioReceiveActivity.nativeTargetDelay(stats);
    // With the local mic muted, no outbound audio report can establish
    // recovery. Healthy incoming audio can earn a sparse video probe; growing
    // beyond that floor still needs fresh video reports from every receiver.
    if (!sendAudioExpected) {
      final reserveCredit =
          requireAudioReceivePlayout &&
              requiredReports == 1 &&
              (audioReceiveDelayMs == null || audioReceiveTargetDelayMs != null)
          ? CallAudioPlayoutReserve.creditMs(
              receiveDelay,
              receiveTarget,
              bufferedDelayMs: receiveBufferedDelay,
            )
          : 0;
      final pressureDelay = CallAudioPlayoutReserve.pressureDelayMs(
        receiveDelay,
        reserveCredit,
      );
      final incomingHealthy =
          !receiveRequested ||
          (receive.expected &&
              receive.ageMs != null &&
              receive.ageMs! >= 0 &&
              receive.ageMs! < audioReceiveRecoverMs &&
              (!requireAudioReceivePlayout ||
                  (pressureDelay != null &&
                      pressureDelay < playoutRecoverMs &&
                      CallAudioPlayoutReserve.targetAllowsGrowth(
                        receiveTarget,
                        reserveCredit,
                        recoverMs: playoutRecoverMs,
                      ))));
      final drops = effectiveDrops;
      final newDrops = _lastTxDrops != null && drops > _lastTxDrops!;
      // With the mic off, the scoped source-drop counter is video-only.
      // Keep the aggregate drop guard if the native counters are older.
      final videoPaused = _appliedPause == true;
      if ((videoPaused || (!networkLoss.video && !videoLoss)) &&
          (!receiveRequested ||
              (incomingHealthy &&
                  !audioInterrupted &&
                  !peerAudioInterrupted &&
                  (!newDrops || (videoPaused && validSourceDrops))))) {
        _mutedRecoveryStreak++;
        // The active direction can earn the same sparse probe as a call
        // with two healthy receivers. Require fresh native playout and a
        // quiet decoder window throughout the probe's recovery streak.
        final measuredProbe =
            _audioReserve &&
            videoPaused &&
            receiveRequested &&
            requireAudioReceivePlayout &&
            requiredReports == 1 &&
            audioReceiveQuality == null &&
            audioReceiveDelayMs == null &&
            !audioRecoveryObserved &&
            !localConcealed &&
            softLoss.receive == false &&
            CallAudioSoftLoss.receiveWindowBelowThreshold(stats);
        _mutedProbeStreak = measuredProbe ? _mutedProbeStreak + 1 : 0;
        if (_audioReserve &&
            (!receiveRequested ||
                _mutedProbeStreak >= probeResumeAfter ||
                _mutedRecoveryStreak >= recoverAfter)) {
          _releaseAudioHold();
          return target;
        }
      } else {
        _mutedRecoveryStreak = 0;
        _mutedProbeStreak = 0;
      }
    } else {
      _mutedRecoveryStreak = 0;
      _mutedProbeStreak = 0;
    }
    _deliveryProbe = false;
    final measuredRttMs = anyFeedbackAvailable && routeRttUsable
        ? (stats[sendAudioExpected ? 'rtt_ms' : 'video_feedback_rtt_ms']
                      as num?)
                  ?.toInt() ??
              0
        : 0;
    // Audio SR/RR can lag video feedback by several report periods. A measured
    // video RTT may fund decoder-ACKed probes while audio timing is unknown,
    // but only with current playout measurements for every expected audio
    // direction and matching native route epochs. This supplies network timing;
    // the audio loss, outage, buffer and source-pressure guards below still run.
    final videoRtt = stats['video_feedback_rtt_ms'];
    final videoLossPct = stats['video_feedback_loss_pct'];
    final audioRoute = stats['audio_rtt_route_epoch'];
    bool measuredDelay(int? value) =>
        value != null && value >= 0 && value <= 60000;
    final peerReportOnRoute =
        !_videoTimingPeerRefreshRequired ||
        (_videoTimingPeerBaseline != null &&
            peerAudioSampleSequence != null &&
            peerAudioSampleSequence > _videoTimingPeerBaseline!);
    final now = sampledAt ?? _elapsedNow();
    final directHandoverActive =
        _previousHandoverRttEpoch != null &&
        _withinWindow(now, _directVideoStartupAt, const Duration(seconds: 12));
    final directRouteAudioFresh = _freshDirectRouteAudio(
      stats,
      peerAudioSampleSequence,
    );
    final directHandoverProbe =
        (directHandoverActive || _directVideoStartupWaitingForGrowth) &&
        directRouteAudioFresh;
    final videoTimingAvailable =
        supportsLowRateVideo &&
        sendAudioExpected &&
        videoSendExpected &&
        routeRttUsable &&
        stats['worker_stalled'] == 0 &&
        stats['video_worker_stalled'] == 0 &&
        videoRtt is int &&
        videoRtt > 0 &&
        videoRtt <= 60000 &&
        videoLossPct is int &&
        videoLossPct >= 0 &&
        videoLossPct <= 1 &&
        ((stats['video_feedback_reports'] as num?) ?? 0) >=
            ((expectedVideoFeedbackReports ?? 0) > 0
                ? expectedVideoFeedbackReports!
                : 1) &&
        audioRoute is int &&
        audioRoute >= 0 &&
        stats['video_rtt_route_epoch'] == audioRoute &&
        requirePeerAudioPlayout &&
        measuredDelay(peerAudioDelayMs) &&
        measuredDelay(peerCurrentAudioDelayMs) &&
        peerCurrentAudioDelayMs! <= peerAudioDelayMs! &&
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence > 0 &&
        peerReportOnRoute &&
        (!receiveRequested ||
            (requireAudioReceivePlayout &&
                receive.expected &&
                receive.ageMs != null &&
                receive.ageMs! >= 0 &&
                receive.ageMs! < audioReceiveRecoverMs &&
                measuredDelay(receiveDelay)));
    final missingAudioTiming = videoTimingAvailable && measuredRttMs == 0;
    final audioReportAge = stats['audio_feedback_age_ms'];
    final videoReportAge = stats['video_feedback_age_ms'];
    // Keep the audio RTT for cuts, normal growth and pacing. After a jitter
    // burst it may still describe an earlier queue while the decoder has
    // confirmed delivery on the recovered route. Only a newer receiver
    // report can qualify a separate, decoder-ACKed video probe.
    final newerVideoTiming =
        videoTimingAvailable &&
        requiredReports == 1 &&
        receiveRequested &&
        measuredRttMs >= absoluteRttDegradeMs &&
        measuredRttMs < severeRttMs &&
        videoLossPct == 0 &&
        audioReportAge is int &&
        audioReportAge >= 2000 &&
        audioReportAge <= 15000 &&
        videoReportAge is int &&
        videoReportAge >= 0 &&
        videoReportAge <= 1000;
    if (supportsLowRateVideo) {
      final generation = _delivery.generation;
      _delivery.observe(
        stats,
        now,
        expectedVideoFeedbackReports ?? 1,
        rttMs: missingAudioTiming ? videoRtt : measuredRttMs,
        sourcePaused:
            !videoSendExpected ||
            _appliedPause == true ||
            stats['video_send_paused'] == 1,
      );
      if (generation != _delivery.generation) {
        _deliveryTarget = _appliedTarget;
        _setDeliveryLevel();
      }
    }
    final useVideoTiming = missingAudioTiming && _delivery.supported;
    final growthFeedbackAvailable = feedbackAvailable || useVideoTiming;
    const admissionKey = 'video_tx_admitted_frame_markers';
    final videoFrameKey = stats.containsKey(admissionKey)
        ? admissionKey
        : 'video_tx_frames';
    final videoProgress = _videoCanEarnRecovery(
      stats,
      videoSendExpected,
      videoFrameKey,
    );
    final floorTrialMeasured = _observeFloorTrial(
      stats,
      videoSendExpected,
      videoFrameKey,
    );
    final videoFrames = stats[videoFrameKey];
    final audioLossAge = CallRtcpLoss.audioLossAge(stats);
    final cachedAudioLossPrecedesProbe = CallAudioSoftLoss.lossPrecedesProbe(
      stats,
    );
    // A distant predecessor outside both quiet windows does not make the
    // current small loss sustained. The current witness still holds growth.
    final repeatedAudioLoss =
        networkLoss.repeatedAudio == true &&
            CallAudioSoftLoss.lossPrecedesProbe(stats, previous: true)
        ? false
        : networkLoss.repeatedAudio;
    final localDamage = kDiagnosticReportEnabled
        ? stats['audio_local_soft_loss_window_ms']
        : null;
    final peerDamage = kDiagnosticReportEnabled
        ? stats['audio_peer_soft_loss_window_ms']
        : null;
    // A different listener's stale report can disable room-wide duration
    // accounting. Keep the growth hold, but do not reinterpret a measured
    // short concealment as unmeasured repeated damage. Catch-up events,
    // significant loss and recovery/growth gates keep their own checks.
    final smallGroupRepair =
        concealed &&
        !(peerRecoveryObserved ?? peerRecovered) &&
        stats['group_measured_concealment'] == 1 &&
        stats['audio_peer_soft_loss_report_us'] == 0 &&
        CallAudioSoftLoss.peerWindowBelowThreshold(stats);
    final outcome = onSample(
      sampledAt: sampledAt,
      sourceBudgetPressured: sourceBudgetPressured,
      filledJitterReserveConfirmed:
          filledJitterReserveConfirmed && peerReportOnRoute,
      quietPlayoutConfirmed: quietPlayoutConfirmed && peerReportOnRoute,
      audioBufferDelayOnly:
          handoverBufferHold || (audioBufferDelayOnly && peerReportOnRoute),
      audioRtpLossCovered: audioRtpLossCovered && peerReportOnRoute,
      preserveCadenceOnVideoLoss: preserveCadenceOnVideoLoss,
      relayCamera: relayCamera && peerReportOnRoute,
      directHandoverProbe: directHandoverProbe,
      directRouteAudioFresh: directRouteAudioFresh,
      allowDirectHandoverResume:
          supportsLowRateVideo &&
          directHandoverHasFreshAudio(
            now,
            stats,
            peerAudioSampleSequence,
            resumePausedVideo: true,
          ) &&
          videoSendExpected &&
          requiredReports == 1 &&
          stats['worker_stalled'] == 0 &&
          audioDrops is int &&
          audioDrops >= 0,
      sparseGroupAudioRecovery: sparseGroupAudioRecovery && peerReportOnRoute,
      sourceRecoveryProbeReady: sourceRecoveryProbeReady && peerReportOnRoute,
      sourceRecoveryProbeRequested:
          sourceRecoveryProbeRequested && peerReportOnRoute,
      audioSoftLossBelowThreshold:
          softLoss.send == false &&
          softLoss.receive == false &&
          CallAudioSoftLoss.bothWindowsBelowThreshold(stats) == true,
      audioSoftLossAllowsProbe:
          softLoss.send == false &&
          softLoss.receive == false &&
          CallAudioSoftLoss.allowsRecoveryProbe(stats),
      cachedAudioLossPrecedesProbe: cachedAudioLossPrecedesProbe,
      audioDamageWindow: kDiagnosticReportEnabled
          ? (
              localMs: localDamage is num ? localDamage : null,
              peerMs: peerDamage is num ? peerDamage : null,
            )
          : null,
      videoSendExpected: videoProgress,
      measuredVideoProgress:
          videoProgress && videoFrames is num && videoFrames > 0,
      sendAudioExpected: sendAudioExpected,
      receiveAudioExpected: receiveRequested,
      rttMs: useVideoTiming ? videoRtt : measuredRttMs,
      newerVideoProbeRttMs: newerVideoTiming ? videoRtt : null,
      txJitterMs: anyFeedbackAvailable
          ? (stats[sendAudioExpected
                            ? 'tx_jitter_ms'
                            : 'video_feedback_jitter_ms']
                        as num?)
                    ?.toInt() ??
                0
          : 0,
      txLossPct: anyFeedbackAvailable
          ? (stats[sendAudioExpected
                            ? 'tx_loss_pct'
                            : 'video_feedback_loss_pct']
                        as num?)
                    ?.toInt() ??
                0
          : 0,
      txDrops: effectiveDrops,
      audioTxDrops:
          sendAudioExpected &&
              stats['audio_tx_rtp_drops'] is int &&
              (stats['audio_tx_rtp_drops'] as int) >= 0
          ? stats['audio_tx_rtp_drops'] as int
          : null,
      feedbackAvailable: growthFeedbackAvailable,
      anyAudioFeedbackAvailable: anyFeedbackAvailable,
      peerAudioDelayMs: peerAudioDelayMs,
      peerCurrentAudioDelayMs: peerCurrentAudioDelayMs,
      peerBufferedAudioDelayMs: peerBufferedAudioDelayMs,
      peerTargetAudioDelayMs: peerTargetAudioDelayMs,
      peerAudioTargetCoherent: requiredReports == 1,
      peerAudioSampleSequence: peerAudioSampleSequence,
      peerAudioReportAge: peerAudioReportAge,
      peerAudioBufferGrowing: peerAudioBufferGrowing,
      requirePeerAudioPlayout: requirePeerAudioPlayout && sendAudioExpected,
      requireAudioReceive: receive.expected,
      audioReceiveAgeMs: receive.ageMs,
      requireAudioReceivePlayout:
          requireAudioReceivePlayout && receiveRequested,
      audioReceiveDelayMs: receiveDelay,
      audioReceiveBufferedDelayMs: receiveBufferedDelay,
      audioReceiveTargetDelayMs: receiveTarget,
      audioReceiveTargetCoherent:
          requiredReports == 1 &&
          (audioReceiveDelayMs == null || audioReceiveTargetDelayMs != null),
      missingAudioReceiverFeedback: !growthFeedbackAvailable,
      audioInterrupted: audioInterrupted,
      peerAudioInterrupted: peerAudioInterrupted,
      videoLossObserved: videoLoss,
      videoDeliveryQueuePressure: _delivery.queuePressure,
      audioNetworkLossObserved: networkLoss.audio,
      audioNetworkLossAge: audioLossAge,
      nativeRepeatedAudioLoss: repeatedAudioLoss,
      firstGroupLoss:
          stats['group_loss_predecessor_us'] == 0 &&
          CallRtcpLoss.withinAudioDamageBudget(stats['group_loss_fraction']),
      firstGroupConcealment: stats['group_first_concealment'] == 1,
      smallAudioNetworkLoss: CallRtcpLoss.isSmallAudioLoss(
        stats['audio_loss_report_fraction'],
      ),
      audioConcealmentObserved: concealed,
      audioReceiveConcealmentObserved: localConcealed,
      audioSendSoftLossSignificant:
          softLoss.send ?? (smallGroupRepair ? false : null),
      audioReceiveSoftLossSignificant: softLoss.receive,
      videoNetworkLossObserved: networkLoss.video,
      audioRecoveryObserved: peerRecoveryObserved ?? peerRecovered,
      audioReceiveRecoveryObserved: audioRecoveryObserved,
      videoFloorApplied:
          _appliedTarget == target &&
          _appliedPause != true &&
          floorTrialMeasured,
    );
    _bufferInputs?['video_timing_fallback'] = useVideoTiming;
    if (_delivery.supported) {
      final previous = _appliedTarget;
      var next = previous == null
          ? null
          : _delivery.propose(
              previous,
              (maxBitrateKbps: baseBitrateKbps, maxFps: _maximumVideoFps),
              now,
              healthy:
                  (_growthSampleHealthy || _deliveryTransportProbeEligible) &&
                  (!directHandoverActive || directHandoverProbe) &&
                  !sourceBudgetPressured &&
                  !_sourceFloor &&
                  !_sourcePause &&
                  !_audioReserve &&
                  _appliedPause != true &&
                  videoSendExpected &&
                  !_delivery.queuePressure,
              probeOnly: _deliveryTransportProbeEligible,
              startupBudget: _startupProbeBudget,
              recoveryBudget: _deliveryDirectRecoveryProbeEligible
                  ? _directRecoveryBudget
                  : null,
            );
      final pixelCap = stats['video_frame_pixel_cap'];
      final audioCuts = stats['video_audio_pixel_cuts'];
      final encoderBps = stats['video_encoder_target_bps'];
      // When the camera is still visibly constrained after an audio cut,
      // spend one approved decoder-ACKed step on bytes per frame. A second
      // step after that cut returns to ordinary cadence growth.
      if (allowResolutionProbe &&
          previous != null &&
          previous.maxFps >= 6 &&
          next != null &&
          next.maxFps > previous.maxFps &&
          next.maxBitrateKbps > previous.maxBitrateKbps &&
          _startupProbeBudget == null &&
          !_deliveryDirectRecoveryProbeEligible &&
          stats['video_audio_feedback_state'] == 0 &&
          pixelCap is int &&
          pixelCap > 0 &&
          pixelCap <= 160 * 90 &&
          audioCuts is int &&
          audioCuts > 0 &&
          audioCuts != _resolutionTrialAudioCuts &&
          encoderBps is int &&
          // A 25% increase can reach the native 60-kbit/s recovery floor.
          encoderBps >= 48000) {
        _pendingResolutionTrialAudioCuts = audioCuts;
        next = (
          maxBitrateKbps: next.maxBitrateKbps.clamp(
            previous.maxBitrateKbps + 1,
            (previous.maxBitrateKbps * 1.25).ceil(),
          ),
          maxFps: previous.maxFps,
        );
      }
      _growthAllowed = next != null;
      if (next != null) {
        _deliveryTarget = next;
        _deliveryProbe = true;
        _setDeliveryLevel();
        _recordBufferDecision();
        return target;
      }
    }
    _recordBufferDecision();
    return outcome;
  }

  /// Count original frame markers admitted by the SDK under the current
  /// budget. Older engines provide attempted frames or only settings.
  bool _observeFloorTrial(
    Map<String, dynamic> stats,
    bool expected,
    String key,
  ) {
    if (!stats.containsKey(key)) return expected;
    final value = stats[key];
    final count = value is num && value.isFinite && value >= 0
        ? value.toInt()
        : null;
    final previous = _floorTrialLastFrames;
    _floorTrialLastFrames = count == null ? null : (count: count, key: key);
    if (!expected ||
        !atFloor ||
        _audioReserve ||
        _appliedTarget != target ||
        _appliedPause == true ||
        stats['video_worker_stalled'] == 1 ||
        count == null ||
        previous == null ||
        previous.key != key ||
        count < previous.count) {
      _floorTrialFrames = 0;
      return false;
    }
    _floorTrialFrames += count - previous.count;
    return _floorTrialFrames >= 2;
  }

  void _resetFloorFrames() {
    // The last pre-acknowledgement poll can precede more output at the former
    // rate. Establish a new counter baseline after the budget or gate change.
    _floorTrialLastFrames = null;
    _floorTrialFrames = 0;
  }

  void _resetVideoProgress() {
    _lastVideoTxFrames = null;
    _videoIdleSamples = 0;
  }

  bool _videoCanEarnRecovery(
    Map<String, dynamic> stats,
    bool expected,
    String key,
  ) {
    if (!expected) {
      _resetVideoProgress();
      return false;
    }
    if (stats['video_worker_stalled'] == 1) return false;
    // Older engines without this counter retain intent-based adaptation.
    if (!stats.containsKey(key)) return true;
    final frames = stats[key];
    if (frames is! num || !frames.isFinite || frames < 0) return false;
    final count = frames.toInt();
    final previous = _lastVideoTxFrames;
    final previousCount = previous != null && previous.key == key
        ? previous.count
        : 0;
    _videoIdleSamples = count > previousCount ? 0 : _videoIdleSamples + 1;
    _lastVideoTxFrames = (count: count, key: key);
    // A one-fps trial can straddle a stats poll. Two quiet samples tolerate
    // that jitter. A source with no admitted frames cannot earn a larger budget.
    return count > 0 && _videoIdleSamples < 3;
  }

  /// Feed one stats sample; returns the new target when the rung changed and
  /// null otherwise. `rttMs` of 0 means "unknown yet" and is not judged.
  ({int maxBitrateKbps, double maxFps})? onSample({
    DateTime? sampledAt,
    bool sourceBudgetPressured = false,
    bool filledJitterReserveConfirmed = false,
    bool quietPlayoutConfirmed = false,
    bool audioBufferDelayOnly = false,
    bool audioRtpLossCovered = false,
    bool preserveCadenceOnVideoLoss = false,
    bool relayCamera = false,
    bool directHandoverProbe = false,
    bool directRouteAudioFresh = false,
    bool allowDirectHandoverResume = false,
    bool sparseGroupAudioRecovery = false,
    bool sourceRecoveryProbeReady = false,
    bool sourceRecoveryProbeRequested = false,
    bool audioSoftLossBelowThreshold = false,
    bool audioSoftLossAllowsProbe = false,
    bool cachedAudioLossPrecedesProbe = false,
    ({num? localMs, num? peerMs})? audioDamageWindow,
    bool measuredVideoProgress = false,
    bool videoSendExpected = true,
    bool sendAudioExpected = true,
    bool receiveAudioExpected = false,
    bool requireAudioReceivePlayout = false,
    int? audioReceiveDelayMs,
    int? audioReceiveBufferedDelayMs,
    int? audioReceiveTargetDelayMs,
    bool audioReceiveTargetCoherent = true,
    bool audioInterrupted = false,
    bool peerAudioInterrupted = false,
    bool videoLossObserved = false,
    bool videoDeliveryQueuePressure = false,
    bool audioNetworkLossObserved = false,
    Duration? audioNetworkLossAge,
    bool smallAudioNetworkLoss = false,
    bool? nativeRepeatedAudioLoss,
    bool firstGroupLoss = false,
    bool firstGroupConcealment = false,
    bool audioConcealmentObserved = false,
    bool audioReceiveConcealmentObserved = false,
    bool? audioSendSoftLossSignificant,
    bool? audioReceiveSoftLossSignificant,
    bool videoNetworkLossObserved = false,
    bool audioRecoveryObserved = false,
    bool audioReceiveRecoveryObserved = false,
    required int rttMs,
    int? newerVideoProbeRttMs,
    required int txJitterMs,
    required int txLossPct,
    required int txDrops,
    int? audioTxDrops,
    bool feedbackAvailable = true,
    bool? anyAudioFeedbackAvailable,
    int? peerAudioDelayMs,
    int? peerCurrentAudioDelayMs,
    int? peerBufferedAudioDelayMs,
    int? peerTargetAudioDelayMs,
    bool peerAudioTargetCoherent = true,
    int? peerAudioSampleSequence,
    Duration? peerAudioReportAge,
    bool? peerAudioBufferGrowing,
    bool requirePeerAudioPlayout = false,
    bool missingAudioReceiverFeedback = false,
    bool requireAudioReceive = false,
    int? audioReceiveAgeMs,
    bool videoFloorApplied = true,
  }) {
    final playoutInterrupted = audioInterrupted || peerAudioInterrupted;
    final lossSampleAt = sampledAt ?? _elapsedNow();
    _growthAllowed = false;
    _growthSampleHealthy = false;
    _startupRampSampleHealthy = false;
    _deliveryRttProbeEligible = false;
    _deliveryJitterProbeEligible = false;
    _deliveryQuietPlayoutProbeEligible = false;
    _deliveryDirectRecoveryProbeEligible = false;
    _startupProbeBudget = null;
    _growthSampleTransient = false;
    _growthSampleAt = sampledAt;
    final freshPeerSample =
        peerAudioSampleSequence == null ||
        (_lastPeerSampleSequence == null ||
            peerAudioSampleSequence > _lastPeerSampleSequence!);
    if (peerAudioSampleSequence != null && peerAudioSampleSequence >= 0) {
      if (freshPeerSample) _lastPeerSampleSequence = peerAudioSampleSequence;
      if (atFloor && !_audioReserve && _appliedTarget == target) {
        _floorPeerSampleSequence ??= peerAudioSampleSequence;
      }
    }
    final recoveryPeerConfirmed =
        !requirePeerAudioPlayout ||
        peerAudioSampleSequence == null ||
        (_recoveryPeerBaseline != null &&
            peerAudioSampleSequence > _recoveryPeerBaseline! &&
            peerAudioSampleSequence == _lastPeerSampleSequence);
    final pausedPeerSequence = _pausedPeerSampleSequence;
    final peerPlayoutUpdatedWhilePaused =
        !requirePeerAudioPlayout ||
        pausedPeerSequence == null ||
        (peerAudioSampleSequence != null &&
            peerAudioSampleSequence > pausedPeerSequence &&
            peerAudioSampleSequence == _lastPeerSampleSequence);
    final hasCurrentPeerDelay =
        peerAudioDelayMs != null &&
        peerAudioDelayMs >= 0 &&
        peerAudioDelayMs <= 60000 &&
        peerCurrentAudioDelayMs != null &&
        peerCurrentAudioDelayMs >= 0 &&
        peerCurrentAudioDelayMs <= peerAudioDelayMs;
    final currentPeerDelay = hasCurrentPeerDelay
        ? peerCurrentAudioDelayMs
        : peerAudioDelayMs;
    int? validTargetDelay(int? value, int? measured) =>
        measured != null &&
            measured >= 0 &&
            measured <= 60000 &&
            value != null &&
            value >= 0 &&
            value <= 60000
        ? value
        : null;
    final receiveTarget = requireAudioReceivePlayout
        ? validTargetDelay(audioReceiveTargetDelayMs, audioReceiveDelayMs)
        : null;
    final peerTarget = requirePeerAudioPlayout
        ? validTargetDelay(peerTargetAudioDelayMs, currentPeerDelay)
        : null;
    final peerReserveTarget = hasCurrentPeerDelay && peerAudioTargetCoherent
        ? peerTarget
        : null;
    final receiveReserveTarget = audioReceiveTargetCoherent
        ? receiveTarget
        : null;
    final peerReserveCredit = CallAudioPlayoutReserve.creditMs(
      currentPeerDelay,
      peerReserveTarget,
      bufferedDelayMs: peerBufferedAudioDelayMs,
    );
    final receiveReserveCredit = CallAudioPlayoutReserve.creditMs(
      audioReceiveDelayMs,
      receiveReserveTarget,
      bufferedDelayMs: audioReceiveBufferedDelayMs,
    );
    final peerPressureDelay = CallAudioPlayoutReserve.pressureDelayMs(
      currentPeerDelay,
      peerReserveCredit,
    );
    final receivePressureDelay = CallAudioPlayoutReserve.pressureDelayMs(
      audioReceiveDelayMs,
      receiveReserveCredit,
    );
    bool playoutBelow(int limit) =>
        (!requirePeerAudioPlayout ||
            (peerPressureDelay != null && peerPressureDelay < limit)) &&
        (!requireAudioReceivePlayout ||
            (receivePressureDelay != null && receivePressureDelay < limit));
    final targetsRecovered =
        CallAudioPlayoutReserve.targetAllowsGrowth(
          receiveTarget,
          receiveReserveCredit,
          recoverMs: playoutRecoverMs,
        ) &&
        CallAudioPlayoutReserve.targetAllowsGrowth(
          peerTarget,
          peerReserveCredit,
          recoverMs: playoutRecoverMs,
        );
    // Requested targets may withhold producer growth, but are not measured
    // buffer occupancy. A target alone cannot substantiate a video reduction.
    final receiveBufferPressure = _receiveBuffer.observe(
      requireAudioReceivePlayout ? audioReceiveDelayMs : null,
      sampledAt: sampledAt,
      targetDelayMs: receiveReserveTarget,
      bufferedDelayMs: audioReceiveBufferedDelayMs,
    );
    final peerBufferPressure = _peerBuffer.observe(
      requirePeerAudioPlayout ? currentPeerDelay : null,
      targetDelayMs: peerReserveTarget,
      bufferedDelayMs: peerBufferedAudioDelayMs,
      sequence: peerAudioSampleSequence,
      sampledAt: sampledAt,
      measuredGrowing: requirePeerAudioPlayout && hasCurrentPeerDelay
          ? peerAudioBufferGrowing
          : null,
    );
    final usePlayout = requirePeerAudioPlayout || requireAudioReceivePlayout;
    final bufferPressure = receiveBufferPressure || peerBufferPressure;
    // A cached peer verdict holds pressure, including at the hard ceiling.
    // Only a new report or independent local pressure can advance a cut.
    // Otherwise one over-ceiling peer sample can spend several video rungs
    // or pause the floor on consecutive local polls.
    final pressureSampleCanAdvance =
        !usePlayout || receiveBufferPressure || freshPeerSample;
    _bufferPressure = bufferPressure;
    // The growth gate needs a distinct observation in every build mode.
    _bufferObservationSequence++;
    _bufferInputs = _captureAdaptationDiagnostics
        ? {
            'source_budget_pressured': sourceBudgetPressured,
            'observation': _bufferObservationSequence,
            'level_before': _level,
            'receive_required': requireAudioReceivePlayout,
            'receive_ms': audioReceiveDelayMs,
            'receive_target_ms': receiveTarget,
            'receive_window_ms': _receiveBuffer.diagnosticSamples,
            'receive_pressure': receiveBufferPressure,
            'peer_required': requirePeerAudioPlayout,
            'peer_peak_ms': peerAudioDelayMs,
            'peer_current_ms': currentPeerDelay,
            'peer_target_ms': peerTarget,
            'peer_sequence': peerAudioSampleSequence,
            'peer_fresh': freshPeerSample,
            'recovery_peer_baseline': _recoveryPeerBaseline,
            'recovery_peer_confirmed': recoveryPeerConfirmed,
            'peer_growing': peerAudioBufferGrowing,
            'peer_window_ms': _peerBuffer.diagnosticSamples,
            'peer_pressure': peerBufferPressure,
            'pressure_can_advance': pressureSampleCanAdvance,
            'audio_buffer_delay_only': audioBufferDelayOnly,
            'targets_recovered': targetsRecovered,
            'feedback_available': feedbackAvailable,
            'rtt_ms': rttMs,
            'tx_jitter_ms': txJitterMs,
            'tx_loss_pct': txLossPct,
          }
        : null;

    final peerTrialMeasured =
        peerAudioSampleSequence == null ||
        _floorPeerSampleSequence == null ||
        peerAudioSampleSequence > _floorPeerSampleSequence!;
    int? measuredQueue(int? buffered, int? current) =>
        buffered != null &&
            buffered >= 0 &&
            current != null &&
            buffered <= current
        ? buffered
        : null;
    final receiveQueue = measuredQueue(
      audioReceiveBufferedDelayMs,
      audioReceiveDelayMs,
    );
    final peerQueue = hasCurrentPeerDelay
        ? measuredQueue(peerBufferedAudioDelayMs, currentPeerDelay)
        : null;
    final verifiedDuplexQueues =
        audioSoftLossBelowThreshold &&
        requireAudioReceivePlayout &&
        requirePeerAudioPlayout &&
        audioReceiveTargetCoherent &&
        peerAudioTargetCoherent &&
        receiveQueue != null &&
        peerQueue != null &&
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence > 0;
    final recentAudio =
        audioReceiveAgeMs != null &&
        audioReceiveAgeMs >= 0 &&
        audioReceiveAgeMs < audioReceivePauseMs;
    // At the applied sparse floor, use real queue measurements when present.
    // Composite pressure still guards growth. On verified duplex audio a
    // subsecond estimate by itself cannot establish a full camera pause.
    final floorReceiveDelay = receiveQueue ?? audioReceiveDelayMs;
    final floorPeerDelay = peerQueue ?? currentPeerDelay;
    final measuredFloor = atFloor && !_audioReserve && videoFloorApplied;
    final floorReceivePressure = _floorReceiveBuffer.observe(
      measuredFloor && requireAudioReceivePlayout ? floorReceiveDelay : null,
      sampledAt: sampledAt,
      targetDelayMs: receiveReserveTarget,
      bufferedDelayMs: audioReceiveBufferedDelayMs,
    );
    final floorPeerPressure = _floorPeerBuffer.observe(
      measuredFloor && peerTrialMeasured && requirePeerAudioPlayout
          ? floorPeerDelay
          : null,
      sequence: peerAudioSampleSequence,
      sampledAt: sampledAt,
      targetDelayMs: peerReserveTarget,
      bufferedDelayMs: peerBufferedAudioDelayMs,
    );
    // Keep the original full trend for cuts and growth admission. For a
    // below-ceiling pause, additionally prove that the applied floor itself
    // failed: a peer's measured verdict may still include the previous rung.
    // The window's hard ceiling remains immediate, even before six samples.
    final receiveBufferCeiling =
        receivePressureDelay != null && receivePressureDelay >= playoutDegradeMs;
    final peerBufferCeiling =
        peerPressureDelay != null && peerPressureDelay >= playoutDegradeMs;
    final recentDuplexPlayout =
        verifiedDuplexQueues && recentAudio && rttMs < severeRttMs;
    bool floorCeiling(int? pressure, int? buffered, int credit) {
      if (pressure == null || pressure < playoutDegradeMs) return false;
      return !recentDuplexPlayout ||
          pressure >= audioReceivePauseMs ||
          (buffered ?? 0) >= playoutDegradeMs + credit;
    }

    final floorReceiveCeiling = floorCeiling(
      receivePressureDelay,
      receiveQueue,
      receiveReserveCredit,
    );
    final floorPeerCeiling = floorCeiling(
      peerPressureDelay,
      peerQueue,
      peerReserveCredit,
    );
    final floorReceiveFailure =
        receiveBufferPressure && (floorReceivePressure || floorReceiveCeiling);
    final floorPeerFailure =
        peerBufferPressure &&
        peerTrialMeasured &&
        (floorPeerPressure || floorPeerCeiling);
    final floorBufferFailure =
        !audioBufferDelayOnly && (floorReceiveFailure || floorPeerFailure);
    final newDrops = _lastTxDrops != null && txDrops > _lastTxDrops!;
    _lastTxDrops = txDrops;
    final newAudioDrops =
        audioTxDrops != null &&
        _lastAudioTxDrops != null &&
        audioTxDrops > _lastAudioTxDrops!;
    _lastAudioTxDrops = audioTxDrops;
    // Concealment or completed catch-up at a recovered buffer can be a single
    // short impairment. Hold growth briefly; require another fresh event in
    // the time window before cutting video. Actual interruption and growing
    // or capped buffers retain their independent protection paths.
    if (_lastTransientSendExpected != sendAudioExpected) {
      _transientLoss.reset();
      _networkAudioLoss.reset();
      _lastTransientSendExpected = sendAudioExpected;
    }
    final repeatedTransientLoss = _transientLoss.observe(
      audioConcealmentObserved ||
          audioRecoveryObserved ||
          audioSendSoftLossSignificant == true,
      sampledAt: lossSampleAt,
    );
    final receiveExpected =
        receiveAudioExpected ||
        requireAudioReceive ||
        requireAudioReceivePlayout;
    if (_lastTransientReceiveExpected != receiveExpected) {
      _receiveTransientLoss.reset();
      _lastTransientReceiveExpected = receiveExpected;
    }
    final repeatedReceiveLoss = _receiveTransientLoss.observe(
      receiveExpected &&
          (audioReceiveConcealmentObserved ||
              audioReceiveRecoveryObserved ||
              audioReceiveSoftLossSignificant == true),
      sampledAt: lossSampleAt,
    );
    final repeatFromPolls = _networkAudioLoss.observe(
      audioNetworkLossObserved && sendAudioExpected,
      sampledAt: lossSampleAt,
      eventAge: audioNetworkLossAge,
    );
    final repeatedNetworkLoss = nativeRepeatedAudioLoss ?? repeatFromPolls;
    final receiveGood =
        !requireAudioReceive ||
        (audioReceiveAgeMs != null &&
            audioReceiveAgeMs >= 0 &&
            audioReceiveAgeMs < audioReceiveRecoverMs);
    final bufferGrowing =
        _receiveBuffer.growing == true || _peerBuffer.growing == true;
    // A small RTCP loss report can describe a packet NetEq already covered.
    // With measured playout in every active direction, hold growth on the
    // first event and cut on repetition or independent audio damage.
    final coveredAudioRtpLoss =
        audioNetworkLossObserved &&
        audioRtpLossCovered &&
        !newAudioDrops &&
        !playoutInterrupted;
    final isolatedNetworkLoss =
        coveredAudioRtpLoss ||
        audioNetworkLossObserved &&
        sendAudioExpected &&
        !repeatedNetworkLoss &&
        !newAudioDrops &&
        !playoutInterrupted &&
        feedbackAvailable &&
        smallAudioNetworkLoss &&
        rttMs > 0 &&
        rttMs < severeRttMs &&
        requirePeerAudioPlayout &&
        peerAudioTargetCoherent &&
        hasCurrentPeerDelay &&
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence > 0 &&
        peerAudioSampleSequence == _lastPeerSampleSequence &&
        (!receiveExpected ||
            (requireAudioReceive && requireAudioReceivePlayout)) &&
        receiveGood &&
        targetsRecovered &&
        !bufferPressure &&
        !bufferGrowing &&
        playoutBelow(playoutRecoverMs);
    final transientGrowthHeld =
        _transientLoss.holdingGrowth ||
        _receiveTransientLoss.holdingGrowth ||
        _networkAudioLoss.holdingGrowth;
    final qualifiedSendLoss = audioSendSoftLossSignificant == null
        ? repeatedTransientLoss
        : sendAudioExpected && audioSendSoftLossSignificant;
    final qualifiedReceiveLoss =
        receiveExpected &&
        (audioReceiveSoftLossSignificant ?? repeatedReceiveLoss);
    final hardAudioLoss =
        newAudioDrops ||
        playoutInterrupted ||
        (audioNetworkLossObserved && !isolatedNetworkLoss);
    final significantAudioLoss =
        hardAudioLoss || qualifiedSendLoss || qualifiedReceiveLoss;
    final freshAudioLoss = significantAudioLoss || isolatedNetworkLoss;
    final videoFailure =
        videoLossObserved ||
        videoNetworkLossObserved ||
        videoDeliveryQueuePressure;
    final freshMediaLoss = freshAudioLoss || videoFailure;
    if (_lastVideoCutAt != null && lossSampleAt.isBefore(_lastVideoCutAt!)) {
      _lastVideoCutAt = null;
    }
    final softCutReady =
        _lastVideoCutAt == null ||
        lossSampleAt.difference(_lastVideoCutAt!) >= softVideoTrial;
    // Pending RTP and receiver reports can still describe the larger source
    // while its acknowledged reduction drains. Those observations hold
    // growth, but must not halve the source on every stats poll. Measured
    // audio failure and buffer pressure retain their immediate protection.
    final videoCutHeld =
        _delivery.supported && _delivery.draining(lossSampleAt);
    final hardMediaLoss = hardAudioLoss || (!videoCutHeld && videoFailure);
    final repeatedSoftLoss = qualifiedSendLoss || qualifiedReceiveLoss;
    final videoStepLoss = hardMediaLoss || (repeatedSoftLoss && softCutReady);
    _bufferInputs?.addAll({
      'audio_rtp_drop': newAudioDrops,
      'video_rtp_drop': videoLossObserved,
      'video_delivery_queue_pressure': videoDeliveryQueuePressure,
      'audio_interruption': playoutInterrupted,
      'audio_network_loss': audioNetworkLossObserved,
      'audio_network_loss_isolated': isolatedNetworkLoss,
      'audio_peer_concealment': audioConcealmentObserved,
      'audio_local_concealment': audioReceiveConcealmentObserved,
      'video_network_loss': videoNetworkLossObserved,
      'video_cut_held_for_drain': videoCutHeld && videoFailure,
      'audio_latency_recovery':
          audioRecoveryObserved || audioReceiveRecoveryObserved,
      'audio_receiver_latency_recovery': audioReceiveRecoveryObserved,
      'soft_audio_loss_repeated': repeatedTransientLoss || repeatedReceiveLoss,
      'soft_audio_send_significant': audioSendSoftLossSignificant,
      'soft_audio_receive_significant': audioReceiveSoftLossSignificant,
      'soft_audio_growth_held': transientGrowthHeld,
      'soft_audio_cut_held':
          repeatedSoftLoss && !softCutReady && !hardMediaLoss,
    });

    final receiveOutage =
        (requireAudioReceive &&
            audioReceiveAgeMs != null &&
            audioReceiveAgeMs >= audioReceivePauseMs) ||
        (requireAudioReceivePlayout &&
            receivePressureDelay != null &&
            receivePressureDelay >= playoutDegradeMs);
    final peerPlayoutOutage =
        requirePeerAudioPlayout &&
        peerBufferPressure &&
        (!atFloor || peerTrialMeasured);
    // Missing measurements block growth; they do not prove buffer pressure.
    final audioUnproven =
        (requireAudioReceivePlayout && audioReceiveDelayMs == null) ||
        (requireAudioReceive &&
            (audioReceiveAgeMs == null || audioReceiveAgeMs < 0)) ||
        (requirePeerAudioPlayout && peerAudioDelayMs == null);
    // Missing/stale reports cannot earn growth or declare buffer pressure.
    final playoutBad = bufferPressure;
    if (_initialVideoTrialSamples == null &&
        !_reserveRecoveryTrial &&
        !feedbackAvailable &&
        !freshMediaLoss &&
        !newDrops &&
        !newAudioDrops &&
        !playoutBad &&
        !missingAudioReceiverFeedback &&
        !receiveOutage &&
        !playoutInterrupted &&
        !audioUnproven) {
      _badStreak = 0;
      _floorBadStreak = 0;
      _goodStreak = 0;
      _startupGoodStreak = 0;
      _resetAudioRecovery();
      _severeStreak = 0;
      return null;
    }

    if (rttMs > 0) _feedBaseline(rttMs);
    final baseline = rttBaselineMs;
    // Bufferbloat verdicts are relative to the call's own floor. The absolute
    // rails still gate ordinary recovery; a fully measured high-baseline path
    // may separately earn the bounded decoder probes below.
    final rttBad =
        rttMs > 0 &&
        (rttMs >= absoluteRttDegradeMs ||
            (baseline != null && rttMs >= baseline + bloatDegradeMs));
    final rttGood =
        rttMs == 0 ||
        (rttMs < 250 &&
            (baseline == null || rttMs <= baseline + bloatRecoverMs));

    // With both microphones intentionally off, this is video RTP packet
    // jitter, not an audio playout measurement. Sparse VP8 frames produced
    // 50–110 ms jitter on a loss-free 11 ms path, cutting the camera to one
    // fps and preventing its recovery. Let video delivery/loss, RTT and the
    // acknowledged source ramp establish headroom in that mode. Any expected
    // audio direction retains the existing jitter guard.
    final audioExpected =
        sendAudioExpected ||
        receiveAudioExpected ||
        requireAudioReceive ||
        requireAudioReceivePlayout ||
        requirePeerAudioPlayout;
    final jitterBad = audioExpected && txJitterMs >= 80;
    final jitterGood = !audioExpected || txJitterMs < 40;

    final networkBad =
        txLossPct >= 5 || jitterBad || rttBad || newDrops || newAudioDrops;
    // With measured playout support, RTT/loss/gaps may withhold growth but
    // a growing/capped buffer or fresh media loss can reduce video.
    // Video-only and legacy calls retain their transport-based ladder.
    final playoutRequiresCut = bufferPressure && !audioBufferDelayOnly;
    final bad = (usePlayout ? playoutRequiresCut : networkBad) || videoStepLoss;
    final audioPlayoutUsable =
        !audioBufferDelayOnly &&
        feedbackAvailable &&
        rttMs > 0 &&
        txLossPct <= 1 &&
        !freshAudioLoss &&
        !bufferPressure &&
        !missingAudioReceiverFeedback &&
        !audioUnproven &&
        !playoutInterrupted &&
        receiveGood;
    final audioPlayoutReady = targetsRecovered && audioPlayoutUsable;
    final belowRecoveryDelay = playoutBelow(playoutRecoverMs);
    final audioPlayoutHealthy = audioPlayoutReady && belowRecoveryDelay;
    final audioHealthyApartFromRtt = audioPlayoutHealthy && jitterGood;
    final audioWithinRecoveryLimits = audioHealthyApartFromRtt && rttGood;
    final recoveredAudio = audioWithinRecoveryLimits && !bufferGrowing;
    final audioGood = recoveredAudio && !transientGrowthHeld;
    // An unconfirmed rise and a completed isolated impairment pause growth
    // without erasing earned healthy credit or restarting the applied ramp.
    // The current sample earns no credit. Confirmed pressure, real loss and
    // unproven audio still reset recovery normally.
    // A measured healthy audio path may hold between the RTT recovery and
    // degradation rails. It earns no growth while RTT is marginal, but does
    // not prove an audio failure that needs another twelve healthy samples.
    // Every expected audio direction must have measured playout; legacy,
    // unknown, congested and idle producers retain the ordinary reset.
    final measuredPlayoutPathUsable =
        audioPlayoutUsable &&
        usePlayout &&
        (!sendAudioExpected || requirePeerAudioPlayout) &&
        (!receiveAudioExpected || requireAudioReceivePlayout) &&
        !bufferGrowing &&
        !newDrops &&
        !freshMediaLoss &&
        !sourceBudgetPressured &&
        videoSendExpected &&
        measuredVideoProgress;
    final measuredPlayoutPathReady =
        targetsRecovered && measuredPlayoutPathUsable;
    final measuredPlayoutPathHealthy =
        measuredPlayoutPathReady && belowRecoveryDelay;
    final measuredAudioPathHealthy = measuredPlayoutPathHealthy && jitterGood;
    final rttGrowthHold = measuredAudioPathHealthy && !rttGood && !rttBad;
    // A stable long path can cross 400 ms with healthy playout in both
    // directions. Withhold ordinary growth, but let causal decoder ACKs test
    // headroom at the existing 25% gain. Require RTT near this route's own
    // floor: a new queue above a previously short path still blocks probes.
    // Multi-second RTT, unproven audio and real impairments remain failures.
    final highBaselineRttWarning =
        rttMs >= absoluteRttDegradeMs &&
        rttMs < severeRttMs &&
        baseline != null &&
        rttMs <= baseline + bloatRecoverMs;
    final relativeRttWarning =
        measuredAudioPathHealthy &&
        rttBad &&
        (rttMs < absoluteRttDegradeMs || highBaselineRttWarning);
    // A cached RTT warning must not pin a proven decoder path at one FPS.
    // Only the delivery model may spend this limited probe: it still needs
    // fresh causal decoder progress after the last native budget ACK. Keep
    // repair holds and every measured audio/loss/buffer guard in force.
    // Transmit jitter and a confirmed filled playout reserve may coexist
    // with stable audio. Allow only the existing bounded probe backed by
    // fresh decoder ACKs. Loss, queue growth and source pressure still win.
    final filledReserveProbe =
        filledJitterReserveConfirmed &&
        !belowRecoveryDelay &&
        peerReserveCredit > 0 &&
        receiveReserveCredit > 0 &&
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence == _lastPeerSampleSequence;
    final newerVideoProbe =
        measuredPlayoutPathReady &&
        (measuredAudioPathHealthy || filledReserveProbe) &&
        newerVideoProbeRttMs != null &&
        newerVideoProbeRttMs > 0 &&
        newerVideoProbeRttMs < 250 &&
        baseline != null &&
        baseline < absoluteRttDegradeMs &&
        newerVideoProbeRttMs <= baseline + bloatRecoverMs;
    _deliveryRttProbeEligible =
        _delivery.supported &&
        (rttGrowthHold || relativeRttWarning || newerVideoProbe) &&
        !transientGrowthHeld &&
        txLossPct == 0;
    _deliveryJitterProbeEligible =
        _delivery.supported &&
        measuredPlayoutPathReady &&
        (filledReserveProbe ||
            (belowRecoveryDelay &&
                (peerReserveCredit > 0 || receiveReserveCredit > 0) &&
                !jitterGood)) &&
        (rttGood || highBaselineRttWarning) &&
        !transientGrowthHeld &&
        txLossPct == 0;
    // A conservative audio target can outlast the queue that raised it.
    // Trial only the next decoder-acknowledged rung after measured recovery.
    _deliveryQuietPlayoutProbeEligible =
        _delivery.supported &&
        quietPlayoutConfirmed &&
        !targetsRecovered &&
        measuredPlayoutPathUsable &&
        requirePeerAudioPlayout &&
        requireAudioReceivePlayout &&
        playoutBelow(quietPlayoutProbeDelayMs) &&
        rttGood &&
        !_networkAudioLoss.holdingGrowth &&
        txLossPct == 0;
    // Both a sparse relay and a newly confirmed direct route can probe a
    // bounded camera budget. Each step still needs a causal decoder ACK.
    final startupBudget = directHandoverProbe
        ? _directHandoverBudget
        : relayCamera
        ? _relayStartupBudget
        : null;
    final appliedVideo = _appliedTarget;
    if (directRouteAudioFresh &&
        (freshAudioLoss ||
            bufferPressure ||
            sourceBudgetPressured ||
            !verifiedDuplexQueues)) {
      _directRecoveryPeerThrough = _lastPeerSampleSequence;
    }
    // Audio feedback and the decoder ACK are delivered independently.
    // A recent report may fund one accepted step after the ACK arrives.
    // Failed native applications leave that report available for retry.
    final peerAvailableForRecovery =
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence == _lastPeerSampleSequence &&
        peerAudioSampleSequence > (_directRecoveryPeerThrough ?? 0) &&
        (peerAudioReportAge == null
            ? freshPeerSample
            : peerAudioReportAge >= Duration.zero &&
                  peerAudioReportAge < _directRecoveryAudioReportLifetime);
    // A cut moves the delivery model out of startup. A fresh decoder ACK
    // and quiet queues on the confirmed direct route can fund a small ramp
    // again, even while the requested audio reserve remains high.
    _deliveryDirectRecoveryProbeEligible =
        directRouteAudioFresh &&
        _delivery.supported &&
        _delivery.phase != CallVideoDeliveryPhase.startup &&
        appliedVideo != null &&
        appliedVideo.maxFps < _directRecoveryBudget.maxFps &&
        appliedVideo.maxBitrateKbps <= _directRecoveryBudget.maxBitrateKbps &&
        measuredPlayoutPathUsable &&
        verifiedDuplexQueues &&
        peerAvailableForRecovery &&
        receiveQueue - receiveReserveCredit < playoutRecoverMs &&
        peerQueue - peerReserveCredit < playoutRecoverMs &&
        playoutBelow(quietPlayoutProbeDelayMs) &&
        rttGood &&
        !transientGrowthHeld &&
        txLossPct == 0;
    _directRecoveryAudioReportAge = peerAudioReportAge;
    if (startupBudget != null &&
        _delivery.supported &&
        _delivery.phase == CallVideoDeliveryPhase.startup &&
        appliedVideo != null &&
        appliedVideo.maxFps < startupBudget.maxFps &&
        appliedVideo.maxBitrateKbps <= startupBudget.maxBitrateKbps &&
        measuredPlayoutPathUsable &&
        (targetsRecovered ||
            quietPlayoutConfirmed ||
            (directHandoverProbe && belowRecoveryDelay)) &&
        requirePeerAudioPlayout &&
        requireAudioReceivePlayout &&
        audioSoftLossAllowsProbe &&
        playoutBelow(quietPlayoutProbeDelayMs) &&
        baseline != null &&
        rttMs < absoluteRttDegradeMs &&
        rttMs <= baseline + bloatRecoverMs &&
        !transientGrowthHeld &&
        txLossPct == 0) {
      _startupProbeBudget = startupBudget;
    }
    _growthSampleTransient =
        rttGrowthHold ||
        (audioWithinRecoveryLimits &&
            (transientGrowthHeld || bufferGrowing) &&
            !newDrops &&
            !freshMediaLoss &&
            videoSendExpected);
    _bufferInputs?.addAll({
      'buffer_growth_pending': bufferGrowing && !bufferPressure,
      'rtt_growth_hold': rttGrowthHold,
      'newer_video_rtt_for_probe': newerVideoProbe && _deliveryRttProbeEligible,
      'jitter_probe_eligible': _deliveryJitterProbeEligible,
      'quiet_playout_probe_eligible': _deliveryQuietPlayoutProbeEligible,
      'relative_rtt_warning': relativeRttWarning,
      'high_baseline_rtt_warning':
          measuredAudioPathHealthy && highBaselineRttWarning,
      'audio_within_recovery_limits': audioWithinRecoveryLimits,
      'video_recovery_eligible': videoSendExpected,
      'audio_receive_age_ms': audioReceiveAgeMs,
      'audio_receiver_feedback_missing': missingAudioReceiverFeedback,
    });
    // Audio alone cannot prove there is headroom for a larger video source.
    // Keep the measured rung while capture is off; healthy audio may still
    // release a protection pause, so an enabled sender can try its sparse floor.
    final good = audioGood && !newDrops && !freshMediaLoss && videoSendExpected;
    if ((networkBad && !relativeRttWarning) ||
        receiveOutage ||
        peerPlayoutOutage ||
        freshMediaLoss) {
      _startupRecovery = false;
      _startupGoodStreak = 0;
    }
    final startupGood =
        (receiveTarget == null || receiveTarget < 100) &&
        (peerTarget == null || peerTarget < 100) &&
        _startupRecovery &&
        good &&
        measuredVideoProgress &&
        rttMs > 0 &&
        rttMs <= 60 &&
        txLossPct == 0 &&
        txJitterMs < 20 &&
        requireAudioReceivePlayout &&
        audioReceiveDelayMs != null &&
        audioReceiveDelayMs < 100 &&
        requirePeerAudioPlayout &&
        currentPeerDelay != null &&
        currentPeerDelay < 100;
    // Local stats measure video progress and audio health every second. A
    // peer report must additionally confirm that period, using the same
    // per-rung baseline as ordinary recovery. Three local observations need
    // not wait for three slower peer reports. A cached report alone cannot
    // fund a rung, and an unapplied ramp resets both observation streaks.
    if (!startupGood) {
      _startupGoodStreak = 0;
    } else {
      _startupGoodStreak++;
    }
    // A healthy measured playout can earn the one-fps probe even on a route
    // whose RTT/jitter does not permit a larger video budget. Those network
    // estimates still govern growth; they must not latch a video pause after
    // both receivers recovered. A growth verdict below the recovery rails
    // must not hold already paused video indefinitely: release only the
    // sparse floor, whose own trial window can establish a new failure.
    // Larger budgets still require !bufferPressure through audioGood.
    // Without actual playout measurements retain the older network-based
    // recovery, including freshness/report checks.
    // Native duration windows distinguish a short repaired impairment from
    // significant speech damage. Use the same qualification on resume as on
    // cuts; otherwise tiny fresh events can latch an already paused source
    // indefinitely. Unknown/legacy duration measurements retain event-based
    // protection. Raw events still hold all growth above the sparse trial.
    final sendRepairAllowsProbe =
        audioSendSoftLossSignificant == false ||
        (!audioConcealmentObserved && !audioRecoveryObserved);
    final receiveRepairAllowsProbe =
        audioReceiveSoftLossSignificant == false ||
        (!audioReceiveConcealmentObserved && !audioReceiveRecoveryObserved);

    final measuredPlayoutReady =
        (requirePeerAudioPlayout || requireAudioReceivePlayout) &&
        feedbackAvailable &&
        !audioUnproven &&
        !playoutInterrupted &&
        !freshAudioLoss &&
        sendRepairAllowsProbe &&
        receiveRepairAllowsProbe &&
        receiveGood &&
        rttMs < severeRttMs;
    // The latest RTCP percentage can still describe the loss that preceded
    // the pause. A measured small loss may coexist with the sparse probe
    // once its event hold has expired and both receivers have recovered.
    final probeLossAcceptable =
        txLossPct == 0 || (txLossPct == 1 && smallAudioNetworkLoss);
    // A verified high reserve can reopen the paused source at the floor.
    // Measured small trims may coexist with this trial. Ordinary growth
    // and a recent RTP loss still observe their full holds.
    final filledReserveRecovery =
        filledReserveProbe &&
        !sourceBudgetPressured &&
        !bufferPressure &&
        !bufferGrowing &&
        (!transientGrowthHeld ||
            (audioSoftLossBelowThreshold &&
                !_networkAudioLoss.holdingGrowth)) &&
        rttMs > 0 &&
        probeLossAcceptable;
    // Each group receiver has already accounted for its own verified reserve.
    // This path can only reopen the existing one-fps floor. The ordinary
    // growth gates above still use the stricter playout limit.
    final sparseGroupRecovery =
        sparseGroupAudioRecovery &&
        atFloor &&
        requirePeerAudioPlayout &&
        requireAudioReceivePlayout &&
        peerAudioSampleSequence != null &&
        peerAudioSampleSequence == _lastPeerSampleSequence &&
        playoutBelow(CallAudioPlayoutReserve.sparseGroupRecoveryMs) &&
        !bufferPressure &&
        !bufferGrowing &&
        !transientGrowthHeld &&
        audioSoftLossBelowThreshold &&
        !newDrops &&
        !newAudioDrops &&
        rttMs > 0 &&
        txLossPct == 0;
    // Transport lag can exceed the strict growth rail while both actual
    // playout queues remain small. Confirm the separation from current
    // receiver measurements before admitting the one-fps floor.
    final sparsePlayoutReady =
        _appliedPause == true &&
        verifiedDuplexQueues &&
        feedbackAvailable &&
        !audioUnproven &&
        !freshAudioLoss &&
        sendRepairAllowsProbe &&
        receiveRepairAllowsProbe &&
        !sourceBudgetPressured &&
        peerPlayoutUpdatedWhilePaused &&
        rttMs < severeRttMs &&
        receiveQueue - receiveReserveCredit < quietPlayoutProbeDelayMs &&
        peerQueue - peerReserveCredit < quietPlayoutProbeDelayMs &&
        playoutBelow(audioReceivePauseMs);
    final upstreamLagOnlyRecovery =
        sparsePlayoutReady && receiveGood && !belowRecoveryDelay;
    final measuredPlayoutHealthy =
        measuredPlayoutReady &&
        (belowRecoveryDelay ||
            filledReserveRecovery ||
            upstreamLagOnlyRecovery ||
            (sparseGroupRecovery && freshPeerSample));
    // The rebound audio sender report may take several seconds to receive
    // its first RTCP echo. During that gap, current duplex playout and the
    // new route's peer report can pay for the existing one-fps trial.
    final handoverPlayoutReady =
        allowDirectHandoverResume &&
        _appliedPause == true &&
        rttMs == 0 &&
        requirePeerAudioPlayout &&
        requireAudioReceivePlayout &&
        hasCurrentPeerDelay &&
        !audioUnproven &&
        !bufferPressure &&
        !bufferGrowing &&
        !sourceBudgetPressured &&
        !freshAudioLoss &&
        sendRepairAllowsProbe &&
        receiveRepairAllowsProbe &&
        audioSoftLossBelowThreshold &&
        playoutBelow(quietPlayoutProbeDelayMs);
    final handoverPlayoutRecovered = handoverPlayoutReady && receiveGood;
    // The node can accept one small lossy trial while the app is still
    // collecting evidence for ordinary growth. Keep the same audio checks
    // and the existing sparse floor throughout the trial.
    final measuredTrialReserve =
        atFloor &&
        sourceBudgetPressured &&
        requirePeerAudioPlayout &&
        requireAudioReceivePlayout &&
        measuredPlayoutReady &&
        peerReserveCredit > 0 &&
        receiveReserveCredit > 0 &&
        !bufferGrowing &&
        (audioSoftLossBelowThreshold || audioSoftLossAllowsProbe) &&
        !_networkAudioLoss.holdingGrowth &&
        rttMs > 0 &&
        (probeLossAcceptable || cachedAudioLossPrecedesProbe);
    final earlyReserveRecovery =
        measuredTrialReserve && sourceRecoveryProbeReady && !bufferPressure;
    final canHoldLocalTrialBoundary =
        !_audioRecoveryBoundaryHeld &&
        receiveBufferPressure &&
        !peerBufferPressure &&
        receivePressureDelay != null &&
        receivePressureDelay >= playoutDegradeMs &&
        receivePressureDelay < playoutDegradeMs + _probeRecoveryBoundaryMs;
    final canWaitForTrialRenewal =
        _audioRecoveryBoundaryHeld &&
        !_reserveRecoveryRenewalWaited &&
        !bufferPressure &&
        sourceRecoveryProbeRequested;
    if (_reserveRecoveryTrial) {
      if (!sourceBudgetPressured && measuredPlayoutHealthy) {
        _reserveRecoveryTrial = false;
      } else if (!earlyReserveRecovery && !measuredPlayoutHealthy) {
        if (_appliedTarget == target &&
            _appliedTarget?.maxFps == 1 &&
            _appliedPause == false &&
            measuredTrialReserve) {
          final canHoldPeerTrialBoundary =
              !_audioRecoveryBoundaryHeld &&
              peerBufferPressure &&
              !receiveBufferPressure &&
              freshPeerSample &&
              peerAudioSampleSequence != null &&
              peerAudioSampleSequence > 0 &&
              peerPressureDelay != null &&
              peerPressureDelay >= playoutDegradeMs &&
              peerPressureDelay < playoutDegradeMs + _probeRecoveryBoundaryMs;
          // Preserve the applied floor through one near-limit sample.
          // The node still receives pressure and can revoke admission. The
          // encoder need not have produced its first frames for this wait.
          if (canHoldLocalTrialBoundary || canHoldPeerTrialBoundary) {
            _audioRecoveryBoundaryHeld = true;
            return target;
          }
          // A recovered sample can request renewal after the old permit
          // expired. Let that request complete before cycling the encoder.
          if (canWaitForTrialRenewal) {
            _reserveRecoveryRenewalWaited = true;
            return target;
          }
        }
        _reserveRecoveryTrial = false;
        _pauseForAudio(
          () => {
            DiagnosticMetric.videoPauseRecoveryTrialFailed,
            if (playoutInterrupted)
              DiagnosticMetric.videoPauseAudioInterruption,
            if (audioInterrupted)
              DiagnosticMetric.videoPauseLocalAudioInterruption,
            if (peerAudioInterrupted)
              DiagnosticMetric.videoPausePeerAudioInterruption,
            if (!sourceRecoveryProbeReady)
              DiagnosticMetric.videoPauseRecoveryProbeUnavailable,
            if (!measuredPlayoutReady)
              DiagnosticMetric.videoPauseRecoveryPlayoutUnverified,
            if (!belowRecoveryDelay)
              DiagnosticMetric.videoPauseRecoveryHeadroomInsufficient,
            if (receiveBufferPressure || _receiveBuffer.growing == true)
              receiveBufferCeiling
                  ? DiagnosticMetric.videoPauseLocalBufferCeiling
                  : DiagnosticMetric.videoPauseLocalBufferGrowth,
            if (peerBufferPressure || _peerBuffer.growing == true)
              peerBufferCeiling
                  ? DiagnosticMetric.videoPausePeerBufferCeiling
                  : DiagnosticMetric.videoPausePeerBufferGrowth,
          },
          receivePressureDelay: receivePressureDelay,
          peerPressureDelay: peerPressureDelay,
          audioDamageWindow: audioDamageWindow,
        );
        _goodStreak = 0;
        _resetAudioRecovery();
        return target;
      }
    }
    // After the native pause ACK, delayed video loss reports describe
    // earlier traffic. Only the audio path can earn this sparse probe.
    final mayRecover =
        _audioReserve &&
        !freshAudioLoss &&
        (_appliedPause == true || !videoFailure) &&
        (audioTxDrops != null || !newDrops);
    final useEarlyReserve = _appliedPause == true && earlyReserveRecovery;
    // A single short receive gap can straddle the stats poll, including in
    // Opus DTX. It earns no credit. Preserve the earlier healthy observation
    // until the next sample verifies playout. A second gap or a measured
    // impairment clears the streak through the ordinary reset below.
    final heldForBriefReceiveGap =
        mayRecover &&
        (handoverPlayoutReady || sparsePlayoutReady) &&
        !receiveGood &&
        recentAudio &&
        _audioRecoveryStreak > 0 &&
        !_audioRecoveryBoundaryHeld;
    final pendingProbeHeadroom = playoutBelow(
      playoutDegradeMs - _pendingProbeHeadroomMs,
    );
    if (mayRecover &&
        (measuredPlayoutHealthy ||
            audioGood ||
            useEarlyReserve ||
            handoverPlayoutRecovered)) {
      if (useEarlyReserve &&
          _audioRecoveryStartedPending &&
          !pendingProbeHeadroom) {
        // Keep the samples collected after transport admission. The earlier
        // sample could have preceded another packet-sized rise in the reserve.
        _audioRecoveryStreak--;
        _audioRecoveryStartedPending = false;
      }
      _audioRecoveryStreak++;
      final resumeAfter =
          measuredPlayoutHealthy || useEarlyReserve || handoverPlayoutRecovered
          ? probeResumeAfter
          : recoverAfter;
      // Local audio can earn recovery while the peer's next report is in
      // flight. A report already seen when the pause took effect cannot
      // confirm that the other direction recovered.
      if (_audioRecoveryStreak >= resumeAfter &&
          peerPlayoutUpdatedWhilePaused) {
        if (_appliedPause == true) {
          _recordVideoPauseRecovery(
            handoverProbe: handoverPlayoutRecovered,
            streak: _audioRecoveryStreak,
            upstreamLagOnly: upstreamLagOnlyRecovery,
          );
        }
        _releaseAudioHold();
        _reserveRecoveryTrial =
            useEarlyReserve && !measuredPlayoutHealthy && !audioGood;
        return target;
      }
    } else if (heldForBriefReceiveGap) {
      _audioRecoveryBoundaryHeld = true;
    } else if (mayRecover &&
        _appliedPause == true &&
        measuredTrialReserve &&
        _audioRecoveryStreak > (_audioRecoveryStartedPending ? 1 : 0) &&
        (canHoldLocalTrialBoundary || canWaitForTrialRenewal)) {
      // Keep previously earned observations through one marginal local
      // sample and one renewal poll. Neither counts toward recovery;
      // unpausing still requires a new healthy sample with a fresh receipt.
      _audioRecoveryBoundaryHeld = true;
      _reserveRecoveryRenewalWaited = canWaitForTrialRenewal;
    } else if (mayRecover &&
        _appliedPause == true &&
        measuredTrialReserve &&
        !bufferPressure &&
        pendingProbeHeadroom &&
        sourceRecoveryProbeRequested) {
      // Start measuring audio recovery while the first source permit is in
      // flight. A pending request can seed one sample; it cannot extend the
      // streak or release the native pause without a fresh receipt.
      _resetAudioRecovery();
      _audioRecoveryStreak = 1;
      _audioRecoveryStartedPending = true;
    } else if (mayRecover &&
        measuredPlayoutReady &&
        !bufferPressure &&
        !bufferGrowing &&
        _audioRecoveryStreak > 0 &&
        !_audioRecoveryBoundaryHeld &&
        playoutBelow(playoutRecoverMs + _probeRecoveryBoundaryMs)) {
      // One marginal sample can preserve prior clean measurements. It
      // earns no credit and a second one resets the streak. All three
      // healthy samples are still required before retrying one fps.
      _audioRecoveryBoundaryHeld = true;
    } else if (!(mayRecover && measuredPlayoutReady && sparseGroupRecovery)) {
      // RTCP can arrive less often than the local sampling interval. Keep
      // prior credit on a cached report only while local audio stays clean.
      _resetAudioRecovery();
    }
    if (_audioReserve && _appliedPause == true) {
      _recordVideoPauseRecovery(
        handoverProbe: handoverPlayoutRecovered,
        streak: _audioRecoveryStreak,
        awaitingFeedback: !feedbackAvailable || rttMs == 0,
        awaitingPeer: !peerPlayoutUpdatedWhilePaused,
        audioUnverified: !receiveGood || audioUnproven,
        audioFailure: freshAudioLoss,
        bufferPressure: bufferPressure || bufferGrowing,
        headroomInsufficient: !belowRecoveryDelay,
        sourcePressure: sourceBudgetPressured,
        heldForReceiveGap: heldForBriefReceiveGap,
        upstreamLagOnly: upstreamLagOnlyRecovery,
      );
    }

    final sustainedNetworkFailure =
        !usePlayout &&
        !measuredPlayoutHealthy &&
        sendAudioExpected &&
        (anyAudioFeedbackAvailable ?? feedbackAvailable) &&
        (txLossPct >= 5 || txJitterMs >= 80 || rttMs >= severeRttMs);
    // Independent first reports can arrive on successive polls while the
    // room fills. Keep reducing quality, but do not count these as a run of
    // failures that stops the shared camera. Other evidence still wins.
    final initialGroupEvent =
        (audioNetworkLossObserved || audioConcealmentObserved) &&
        (!audioNetworkLossObserved || firstGroupLoss) &&
        (!audioConcealmentObserved || firstGroupConcealment) &&
        !newAudioDrops &&
        !playoutInterrupted &&
        !audioRecoveryObserved &&
        !qualifiedReceiveLoss &&
        audioSendSoftLossSignificant != true;
    final measuredAudioFailure =
        (significantAudioLoss && !initialGroupEvent) ||
        (usePlayout
            ? floorBufferFailure
            : receiveOutage || peerPlayoutOutage || sustainedNetworkFailure);
    if (atFloor && videoFloorApplied && measuredAudioFailure) {
      if (pressureSampleCanAdvance || significantAudioLoss) _severeStreak++;
    } else {
      _severeStreak = 0;
    }
    if (supportsLowRateVideo &&
        (sendAudioExpected ||
            requireAudioReceive ||
            requireAudioReceivePlayout) &&
        !_audioReserve &&
        _severeStreak >= degradeAfter) {
      _pauseForAudio(
        () => {
          if (newAudioDrops) DiagnosticMetric.videoPauseAudioTransmitDrop,
          if (playoutInterrupted) DiagnosticMetric.videoPauseAudioInterruption,
          if (audioInterrupted)
            DiagnosticMetric.videoPauseLocalAudioInterruption,
          if (peerAudioInterrupted)
            DiagnosticMetric.videoPausePeerAudioInterruption,
          if (audioNetworkLossObserved && !isolatedNetworkLoss)
            DiagnosticMetric.videoPauseAudioRtpLoss,
          if (qualifiedSendLoss) DiagnosticMetric.videoPausePeerAudioDamage,
          if (qualifiedReceiveLoss) DiagnosticMetric.videoPauseLocalAudioDamage,
          if (usePlayout && floorReceiveFailure)
            floorReceiveCeiling
                ? DiagnosticMetric.videoPauseLocalBufferCeiling
                : DiagnosticMetric.videoPauseLocalBufferGrowth,
          if (usePlayout ? floorPeerFailure : peerPlayoutOutage)
            (usePlayout ? floorPeerCeiling : peerBufferCeiling)
                ? DiagnosticMetric.videoPausePeerBufferCeiling
                : DiagnosticMetric.videoPausePeerBufferGrowth,
          if (!usePlayout && receiveOutage)
            DiagnosticMetric.videoPauseIncomingAudioGap,
          if (sustainedNetworkFailure) ...{
            if (txLossPct >= 5) DiagnosticMetric.videoPauseTransmitLoss,
            if (txJitterMs >= 80) DiagnosticMetric.videoPauseTransmitJitter,
            if (rttMs >= severeRttMs) DiagnosticMetric.videoPauseRoundTripDelay,
          },
        },
        receivePressureDelay: usePlayout ? receivePressureDelay : null,
        peerPressureDelay: usePlayout ? peerPressureDelay : null,
        audioDamageWindow: audioDamageWindow,
      );
      _goodStreak = 0;
      _resetAudioRecovery();
      return target;
    }

    void cutVideo({required bool afterRepeatedPressure}) {
      final previousFps = _appliedTarget?.maxFps;
      _cutVideo(
        preserveCadence:
            preserveCadenceOnVideoLoss &&
            !afterRepeatedPressure &&
            !significantAudioLoss,
      );
      _lastVideoCutAt = lossSampleAt;
      if (kDiagnosticReportEnabled) {
        diagnosticJournal.record(
          DiagnosticEvent.videoBudgetCut,
          values: {
            DiagnosticMetric.videoAppliedFps: ?previousFps,
            DiagnosticMetric.videoConfiguredFps: target.maxFps,
            DiagnosticMetric.audioLocalDamageWindowMs:
                ?audioDamageWindow?.localMs,
            DiagnosticMetric.audioPeerDamageWindowMs:
                ?audioDamageWindow?.peerMs,
            if (playoutInterrupted)
              DiagnosticMetric.videoCutAudioInterruption: 1,
            if (newAudioDrops) DiagnosticMetric.videoCutAudioAdmission: 1,
            if (audioNetworkLossObserved && !isolatedNetworkLoss)
              DiagnosticMetric.videoCutAudioRtpLoss: 1,
            if (repeatedSoftLoss && softCutReady)
              DiagnosticMetric.videoCutAudioDamage: 1,
            if (!videoCutHeld && videoFailure) ...{
              DiagnosticMetric.videoCutVideoRtpLoss: 1,
              if (videoLossObserved)
                DiagnosticMetric.videoCutVideoSourceDrop: 1,
              if (videoNetworkLossObserved)
                DiagnosticMetric.videoCutVideoReceiverLoss: 1,
              if (videoDeliveryQueuePressure)
                DiagnosticMetric.videoCutVideoQueuePressure: 1,
            },
            if (afterRepeatedPressure && playoutRequiresCut)
              DiagnosticMetric.videoCutAudioBuffer: 1,
            if (afterRepeatedPressure && !usePlayout && networkBad)
              DiagnosticMetric.videoCutTransportPressure: 1,
          },
        );
      }
    }

    if (_initialVideoTrialSamples case final remaining?) {
      final audioConfirmed =
          !audioExpected ||
          (feedbackAvailable &&
              !audioUnproven &&
              receiveGood &&
              (!sendAudioExpected || hasCurrentPeerDelay));
      if (audioConfirmed || significantAudioLoss) {
        _initialVideoTrialSamples = null;
      } else if (remaining > 1) {
        _initialVideoTrialSamples = remaining - 1;
      } else {
        _initialVideoTrialSamples = null;
        final previousFps = _appliedTarget?.maxFps;
        final previousBudget = targetForStart;
        _deliveryTarget = null;
        _deliveryProbe = false;
        // Late audio feedback cannot justify the initial video budget, but
        // silence from the reports alone is not a measured audio failure.
        // Hold the penultimate rung until normal playout or loss takes over.
        final waitingLevel = ladder.length - 2;
        if (_level < waitingLevel) _level = waitingLevel;
        if (_delivery.supported) {
          final waitingBudget = target;
          _deliveryTarget = (
            maxBitrateKbps: math.min(
              waitingBudget.maxBitrateKbps,
              previousBudget.maxBitrateKbps,
            ),
            maxFps: math.min(waitingBudget.maxFps, previousBudget.maxFps),
          );
          _setDeliveryLevel();
        }
        if (kDiagnosticReportEnabled) {
          diagnosticJournal.record(
            DiagnosticEvent.videoBudgetCut,
            values: {
              DiagnosticMetric.videoAppliedFps: ?previousFps,
              DiagnosticMetric.videoConfiguredFps: target.maxFps,
              DiagnosticMetric.videoCutAudioUnverified: 1,
            },
          );
        }
        return target;
      }
    }

    if (videoStepLoss && _level < ladder.length - 1) {
      // A new RTP admission failure, peer loss report or audio interruption is
      // source congestion evidence. Consume its event once; a retained count,
      // estimated loss percentage or intentionally skipped camera frame is
      // not another failure on the next one-second poll.
      _goodStreak = 0;
      _badStreak = 0;
      _floorBadStreak = 0;
      cutVideo(afterRepeatedPressure: false);
      return target;
    }
    if (bad) {
      _goodStreak = 0;
      if (!pressureSampleCanAdvance && !freshMediaLoss) return null;
      _badStreak++;
      if (_badStreak >= degradeAfter && _level < ladder.length - 1) {
        _badStreak = 0;
        cutVideo(afterRepeatedPressure: true);
        // A rung was still available, so the floor streak restarts: the new
        // rung has not been given its chance yet.
        _floorBadStreak = 0;
        return target;
      }
      // Out of rungs. THIS is the state the ladder had no way to report, and
      // the one the link was actually in while it kept sending.
      if (atFloor) {
        // Unknown playout reserves bandwidth but cannot substantiate a
        // user-facing claim that the link fails to carry video.
        if (usePlayout ? floorBufferFailure : networkBad) {
          if (++_floorBadStreak >= adviseAfter) {
            _advice = CallVideoAdvice.suggestDisable;
          }
        } else {
          _floorBadStreak = 0;
        }
      }
      return null;
    }
    _badStreak = 0;
    _floorBadStreak = 0;
    if (sourceBudgetPressured) {
      // The shared endpoint budget still yields bandwidth to audio. Raising
      // video here only creates local drops, NACKs and another quality cut.
      // Earn new growth evidence after that hold clears; the sparse floor
      // and prompt audio protection above retain their existing behavior.
      if (!_growthSampleTransient) _goodStreak = 0;
      _startupGoodStreak = 0;
      return null;
    }
    if (!good) {
      // Marginal sample: hold the rung, restart the recovery clock.
      if (!_growthSampleTransient) _goodStreak = 0;
      return null;
    }
    _growthSampleHealthy = true;
    if (_delivery.supported) return null;
    if (_rampNeedsRecovery) {
      if (_appliedTarget != null &&
          _appliedTarget != target &&
          ++_rampRecoverySamples < recoverAfter) {
        return null;
      }
      _rampNeedsRecovery = false;
      _rampRecoverySamples = 0;
    }
    _growthAllowed = true;
    _startupRampSampleHealthy = startupGood;
    // A recovery rung is earned by the traffic that actually ran, not by an
    // unapplied request. Continue its ramp before banking another promotion.
    if ((_appliedTarget != null || _restartTarget != null) &&
        _appliedTarget != target) {
      _goodStreak = 0;
      _startupGoodStreak = 0;
      return null;
    }
    _goodStreak++;
    if (_audioReserve &&
        _goodStreak >= recoverAfter &&
        peerPlayoutUpdatedWhilePaused) {
      _audioReserve = false;
      _severeStreak = 0;
      _goodStreak = 0;
      return target;
    }
    if (((recoveryPeerConfirmed && _goodStreak >= recoverAfter) ||
            (recoveryPeerConfirmed &&
                _startupGoodStreak >= startupRecoverAfter)) &&
        _level > 0) {
      _goodStreak = 0;
      _startupGoodStreak = 0;
      _level--;
      // Climbing off the floor is the only thing that withdraws the advice:
      // the link has demonstrably carried more than the floor asked of it.
      _advice = CallVideoAdvice.keep;
      return target;
    }
    return null;
  }

  void _releaseAudioHold() {
    _reserveRecoveryTrial = false;
    if (_audioReserve) {
      _deliveryTarget = null;
      _deliveryProbe = false;
      _level = ladder.length - 1;
      _startupRecovery = false;
    }
    _audioReserve = false;
    _goodStreak = 0;
    _startupGoodStreak = 0;
    _resetAudioRecovery();
    _severeStreak = 0;
    _mutedRecoveryStreak = 0;
    _mutedProbeStreak = 0;
    // The retained floor budget needs no new retune on resume. Start its
    // measurement window here even when applyPendingTarget is a no-op.
    _floorPeerSampleSequence = _lastPeerSampleSequence;
    _floorReceiveBuffer.reset();
    _floorPeerBuffer.reset();
  }

  int? _nativeReceiveDelay(Map<String, dynamic> stats) {
    return CallAudioReceiveActivity.nativePlayoutDelay(stats);
  }
}
