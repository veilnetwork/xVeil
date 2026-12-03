import '../core/diagnostic_journal.dart';
import 'call_bitrate_adapter.dart';
import 'call_audio_playout_reserve.dart';
import 'call_audio_buffer_window.dart';
import 'call_rtcp_loss.dart';
import 'call_audio_transient_loss.dart';
import 'call_audio_soft_loss.dart';

/// Endpoint measurements for the shared source budget, including audio-only
/// calls. The node receives only a generic, expiring pressure observation.
class CallAudioSourcePressure {
  CallAudioSourcePressure({this.singlePeerPlayout = false});

  // Use the video ladder's buffer rails and sustained recovery. A retained
  // peak is not the current source pressure.
  static const int playoutDegradeMs = CallAudioBufferWindow.ceilingMs;
  static const int playoutRecoverMs = CallBitrateAdapter.playoutRecoverMs;
  // Match the transport's recovery-probe lease.
  static bool recoveryProbeIsFresh(DateTime sampledAt, DateTime now) =>
      !sampledAt.isAfter(now) &&
      now.difference(sampledAt) < const Duration(seconds: 2);

  final bool singlePeerPlayout;
  bool _pressured = true;
  int _healthy = 0;
  int _measuredHealthy = 0;
  final _fastReserveWindow = _FilledReserveWindow(
    CallBitrateAdapter.probeResumeAfter,
  );
  final _quietPlayoutWindow = _FilledReserveWindow(
    CallBitrateAdapter.probeResumeAfter,
  );
  final _sustainedReserveWindow = _FilledReserveWindow(
    CallBitrateAdapter.recoverAfter,
  );
  bool _hardRecoveryRequired = false;
  int _recoverySamples = CallBitrateAdapter.recoverAfter;
  int? _lastAudioDrops;
  bool? _measuredAudioPressure;
  DateTime? _growthHoldStartedAt;
  bool _filledJitterReserveConfirmed = false;
  bool _quietPlayoutConfirmed = false;
  bool _bufferDelayOnly = false;
  bool _handoverBufferHold = false;
  DateTime? _handoverPressureSince;
  DateTime? _upstreamLagSince;
  bool _audioRtpLossCovered = false;
  bool _reserveSupportsRecoveryProbe = false;
  bool _reserveGrowthHeld = false;
  bool _latestNetworkLossWasIsolated = false;

  /// Both receivers have a current stable reserve and source recovery has
  /// finished. The video adapter still needs its own decoder acknowledgments.
  bool get filledJitterReserveConfirmed => _filledJitterReserveConfirmed;

  /// Fresh measurements from both receivers allow a decoder-backed trial.
  bool get quietPlayoutConfirmed => _quietPlayoutConfirmed;

  /// Both audio directions are delivering below the damage threshold.
  /// Buffer delay may hold growth without reducing a proven video stream.
  bool get bufferDelayOnly => _bufferDelayOnly && !_quietPlayoutConfirmed;
  bool get handoverBufferHold => _handoverBufferHold;

  /// The current RTP loss report is within the measured receiver's reserve.
  bool get audioRtpLossCovered => _audioRtpLossCovered;

  /// Keep current admission, but earn no growth until this event's hold ends.
  /// Distinct from unknown measurements and from measured pressure.
  DateTime? get growthHoldStartedAt => _growthHoldStartedAt;

  /// Current measured state for video pixels, without the transport budget's
  /// cold/recovery latch. Unknown feedback cannot authorize source growth.
  bool? get measuredAudioPressure => _measuredAudioPressure;

  /// Keep the adapter's growth hold while a new peer sample is pending.
  /// Current healthy audio permits the older transport lease to expire.
  bool get waitingForReserveConfirmation =>
      _pressured &&
      (_fastReserveWindow.ready ||
          _sustainedReserveWindow.ready ||
          _reserveSupportsRecoveryProbe ||
          _reserveGrowthHeld);

  /// A stable measured reserve can permit a small trial before full recovery.
  bool get reserveSupportsRecoveryProbe => _reserveSupportsRecoveryProbe;
  final _rtcpLoss = CallRtcpLoss();
  final _peerRecoveryLoss = CallRtcpLoss();
  final _peerConcealment = CallRtcpLoss();
  final _localConcealment = CallRtcpLoss();
  final _softLoss = CallAudioSoftLoss();
  final _transientLoss = CallAudioTransientLoss();
  final _receiveTransientLoss = CallAudioTransientLoss();
  final _networkAudioLoss = CallAudioTransientLoss();
  int? _audioRouteEpoch;
  bool? _lastTransientSendExpected;
  bool? _lastTransientReceiveExpected;
  final _peerBuffer = CallAudioBufferWindow();
  final _receiveBuffer = CallAudioBufferWindow();

  /// Null means no source or no verdict: stop refreshing the node lease.
  /// False with [growthHoldStartedAt] requests a hold on growth.
  /// Freshness of peer and receive measurements is enforced by their trackers.
  bool? observe({
    DateTime? sampledAt,
    required bool sendExpected,
    required bool receiveExpected,
    required bool requirePeerPlayout,
    required int? peerDelayMs,
    int? peerCurrentDelayMs,
    int? peerBufferedDelayMs,
    int? peerTargetDelayMs,
    int? peerSampleSequence,
    bool? peerBufferGrowing,
    required int? receiveDelayMs,
    int? receiveBufferedDelayMs,
    int? receiveTargetDelayMs,
    required int? receiveAgeMs,
    required bool interrupted,
    required int? audioTxDrops,
    Object? audioLossReportUs,
    Object? peerAudioRecoveryReportUs,
    Object? peerAudioConcealmentReportUs,
    Object? localAudioConcealmentReportUs,
    bool recovered = false,
    bool useMeasuredAudioDamage = false,
    bool directHandoverSettling = false,
    bool directHandoverFreshAudio = false,
    bool? peerRecoveryObserved,
    Map<String, dynamic>? nativeStats,
  }) {
    final rtcpLoss = _rtcpLoss.observe(
      audioReportUs: audioLossReportUs,
      previousAudioReportUs: nativeStats?['audio_previous_loss_report_us'],
      audioExpected: sendExpected,
      videoExpected: false,
    );
    final networkLoss = rtcpLoss.audio;
    final peerRecovered = _peerRecoveryLoss
        .observe(
          audioReportUs: peerAudioRecoveryReportUs,
          audioExpected: sendExpected,
          videoExpected: false,
        )
        .audio;
    final peerRecoveredSignal = peerRecoveryObserved ?? peerRecovered;
    final concealed = _peerConcealment
        .observe(
          audioReportUs: peerAudioConcealmentReportUs,
          audioExpected: sendExpected,
          videoExpected: false,
        )
        .audio;
    final localConcealed = _localConcealment
        .observe(
          audioReportUs: localAudioConcealmentReportUs,
          audioExpected: receiveExpected,
          videoExpected: false,
        )
        .audio;
    final soft = _softLoss.observe(
      nativeStats,
      sending: sendExpected,
      receiving:
          receiveExpected &&
          (nativeStats == null || nativeStats['worker_stalled'] == 0),
    );
    final drops = audioTxDrops != null && audioTxDrops >= 0
        ? audioTxDrops
        : null;
    final newDrop =
        sendExpected &&
        drops != null &&
        _lastAudioDrops != null &&
        drops > _lastAudioDrops!;
    _lastAudioDrops = sendExpected ? drops : null;
    if (!sendExpected && !receiveExpected) {
      _reset(preserveReportWitnesses: true);
      // No audio to protect: stop the transport lease, but allow video to
      // recover through its own normal controller and fresh encode evidence.
      _measuredAudioPressure = false;
      return null;
    }
    bool valid(int? n) => n != null && n >= 0 && n <= 60000;
    // A current sample belongs to the same fresh, authenticated report as its
    // peak. It cannot make an absent/invalid report healthy or exceed the peak.
    // Older peers retain their peak-only behavior.
    final hasCurrentPeerDelay =
        valid(peerDelayMs) &&
        valid(peerCurrentDelayMs) &&
        peerCurrentDelayMs! <= peerDelayMs!;
    final peerDelay = hasCurrentPeerDelay ? peerCurrentDelayMs : peerDelayMs;
    final peerNeeded = sendExpected && requirePeerPlayout;
    final unknown =
        (peerNeeded && !valid(peerDelay)) ||
        (receiveExpected && (!valid(receiveDelayMs) || !valid(receiveAgeMs)));
    final peerTarget =
        peerNeeded && valid(peerDelay) && valid(peerTargetDelayMs)
        ? peerTargetDelayMs
        : null;
    final receiveTarget =
        receiveExpected && valid(receiveDelayMs) && valid(receiveTargetDelayMs)
        ? receiveTargetDelayMs
        : null;
    final peerCredit = hasCurrentPeerDelay
        ? CallAudioPlayoutReserve.creditMs(
            peerDelay,
            peerTarget,
            bufferedDelayMs: peerBufferedDelayMs,
          )
        : 0;
    final receiveCredit = CallAudioPlayoutReserve.creditMs(
      receiveDelayMs,
      receiveTarget,
      bufferedDelayMs: receiveBufferedDelayMs,
    );
    final peerPressureDelay = CallAudioPlayoutReserve.pressureDelayMs(
      peerDelay,
      peerCredit,
    );
    final receivePressureDelay = CallAudioPlayoutReserve.pressureDelayMs(
      receiveDelayMs,
      receiveCredit,
    );
    final routeEpoch = nativeStats?['audio_rtt_route_epoch'];
    final hasRouteEpoch = routeEpoch is int && routeEpoch >= 0;
    final routeChanged = hasRouteEpoch && routeEpoch != _audioRouteEpoch;
    if (routeChanged) {
      _transientLoss.reset();
      _receiveTransientLoss.reset();
      _networkAudioLoss.reset();
      _peerBuffer.reset(keepSequence: true);
      _receiveBuffer.reset();
      _upstreamLagSince = null;
      _audioRouteEpoch = routeEpoch;
    }
    final peerPressure = _peerBuffer.observe(
      peerNeeded ? peerDelay : null,
      sequence: peerSampleSequence,
      sampledAt: sampledAt,
      targetDelayMs: hasCurrentPeerDelay ? peerTarget : null,
      bufferedDelayMs: peerBufferedDelayMs,
      measuredGrowing: peerNeeded && hasCurrentPeerDelay
          ? peerBufferGrowing
          : null,
    );
    final receivePressure = _receiveBuffer.observe(
      receiveExpected ? receiveDelayMs : null,
      sampledAt: sampledAt,
      targetDelayMs: receiveTarget,
      bufferedDelayMs: receiveBufferedDelayMs,
    );
    if (_lastTransientSendExpected != sendExpected) {
      _transientLoss.reset();
      _networkAudioLoss.reset();
      _lastTransientSendExpected = sendExpected;
    }
    final softTransient =
        concealed ||
        recovered ||
        peerRecoveredSignal ||
        localConcealed ||
        soft.send == true ||
        soft.receive == true;
    final repeatedTransient = _transientLoss.observe(
      concealed || peerRecoveredSignal,
      sampledAt: sampledAt,
    );
    if (_lastTransientReceiveExpected != receiveExpected) {
      _receiveTransientLoss.reset();
      _lastTransientReceiveExpected = receiveExpected;
    }
    final repeatedReceiveLoss = _receiveTransientLoss.observe(
      localConcealed || (receiveExpected && recovered),
      sampledAt: sampledAt,
    );
    final repeatFromPolls = _networkAudioLoss.observe(
      singlePeerPlayout && networkLoss,
      sampledAt: sampledAt,
      eventAge: CallRtcpLoss.audioLossAge(nativeStats),
    );
    final repeatedNetworkLoss = rtcpLoss.repeatedAudio ?? repeatFromPolls;
    // Leave room for the requested reserve while it is filling. The request
    // alone does not prove an underrun or a growing measured queue, so it
    // cannot require hard-failure recovery once playout has settled.
    final reserveUnfilled =
        (peerTarget != null &&
            peerTarget >= playoutDegradeMs &&
            peerCredit == 0) ||
        (receiveTarget != null &&
            receiveTarget >= playoutDegradeMs &&
            receiveCredit == 0);
    // Buffer occupancy and the wanted reserve can grow on a jittery link
    // while speech is still played. Only fresh two-way measurements can
    // qualify this as a warning. A full second of backlog or missing packets
    // retains the ordinary protection.
    const delayLimitMs = CallBitrateAdapter.audioReceivePauseMs;
    final measuredDuplexAudio =
        useMeasuredAudioDamage &&
        singlePeerPlayout &&
        peerNeeded &&
        receiveExpected &&
        hasCurrentPeerDelay &&
        peerSampleSequence != null &&
        peerSampleSequence > 0 &&
        !unknown &&
        hasRouteEpoch &&
        !routeChanged &&
        nativeStats?['worker_stalled'] == 0 &&
        !newDrop &&
        !interrupted &&
        soft.send == false &&
        soft.receive == false &&
        CallAudioSoftLoss.bothWindowsBelowThreshold(nativeStats) == true;
    final measuredAudioAvailable =
        measuredDuplexAudio &&
        peerPressureDelay! < delayLimitMs &&
        receivePressureDelay! < delayLimitMs &&
        receiveAgeMs! < delayLimitMs;
    // The pressure estimate includes RTP age ahead of the decoder. A burst
    // can report seconds of lag while both playout queues remain small and
    // sound is still being delivered. Hold video briefly in this case, even
    // on relay. Persistent lag and actual audio failures still cut video.
    bool queueHasHeadroom(int? bufferedMs, int creditMs) {
      final delay = CallAudioPlayoutReserve.pressureDelayMs(bufferedMs, creditMs);
      return delay != null && delay < playoutRecoverMs;
    }

    final upstreamLag =
        sampledAt != null &&
        measuredDuplexAudio &&
        receiveAgeMs! < CallBitrateAdapter.audioReceiveRecoverMs &&
        (peerPressureDelay! >= delayLimitMs ||
            receivePressureDelay! >= delayLimitMs) &&
        queueHasHeadroom(peerBufferedDelayMs, peerCredit) &&
        queueHasHeadroom(receiveBufferedDelayMs, receiveCredit);
    _upstreamLagSince = upstreamLag ? _upstreamLagSince ?? sampledAt : null;
    final briefUpstreamLag =
        upstreamLag &&
        !networkLoss &&
        !sampledAt.isBefore(_upstreamLagSince!) &&
        sampledAt.difference(_upstreamLagSince!) < const Duration(seconds: 2);
    final bufferWarning = peerPressure || receivePressure || reserveUnfilled;
    // ACK and playout reports can straddle a direct handover. Let a brief
    // buffer-only spike settle while the native audio counters still show
    // delivery. Sustained pressure and actual audio failures retain priority.
    final settlingPressure =
        directHandoverSettling &&
        sampledAt != null &&
        (peerPressure || receivePressure);
    _handoverPressureSince = settlingPressure
        ? _handoverPressureSince ?? sampledAt
        : null;
    _handoverBufferHold =
        settlingPressure &&
        !sampledAt.isBefore(_handoverPressureSince!) &&
        sampledAt.difference(_handoverPressureSince!) <
            const Duration(seconds: 2) &&
        useMeasuredAudioDamage &&
        singlePeerPlayout &&
        peerNeeded &&
        receiveExpected &&
        hasRouteEpoch &&
        nativeStats?['worker_stalled'] == 0 &&
        !newDrop &&
        !interrupted &&
        !networkLoss &&
        soft.send == false &&
        soft.receive == false &&
        CallAudioSoftLoss.bothWindowsBelowThreshold(nativeStats) == true &&
        receiveAgeMs != null &&
        receiveAgeMs >= 0 &&
        receiveAgeMs < CallBitrateAdapter.audioReceiveRecoverMs &&
        receivePressureDelay != null &&
        receivePressureDelay < delayLimitMs &&
        (peerPressureDelay == null || peerPressureDelay < delayLimitMs);
    _bufferDelayOnly =
        bufferWarning &&
        (briefUpstreamLag ||
            (settlingPressure ? _handoverBufferHold : measuredAudioAvailable));
    final hardPlayoutFailure =
        newDrop ||
        interrupted ||
        ((peerPressure || receivePressure) && !_bufferDelayOnly);
    final actualPlayoutStable =
        !hardPlayoutFailure &&
        nativeStats?['worker_stalled'] != 1 &&
        _peerBuffer.growing != true &&
        _receiveBuffer.growing != true &&
        !unknown &&
        (!receiveExpected ||
            receiveAgeMs! < CallBitrateAdapter.audioReceiveRecoverMs);
    final playoutStable =
        actualPlayoutStable &&
        CallAudioPlayoutReserve.targetAllowsGrowth(
          peerTarget,
          peerCredit,
          recoverMs: playoutRecoverMs,
        ) &&
        CallAudioPlayoutReserve.targetAllowsGrowth(
          receiveTarget,
          receiveCredit,
          recoverMs: playoutRecoverMs,
        );
    final playoutHealthy =
        playoutStable &&
        (!peerNeeded ||
            (peerPressureDelay != null &&
                peerPressureDelay < playoutRecoverMs)) &&
        (!receiveExpected ||
            (receivePressureDelay != null &&
                receivePressureDelay < playoutRecoverMs));
    final rttMs = nativeStats?['rtt_ms'];
    // An authenticated current report in a direct call can confirm that a
    // small loss already played through. Preserve the existing source credit.
    _audioRtpLossCovered =
        networkLoss &&
        measuredAudioAvailable &&
        CallRtcpLoss.withinAudioDamageBudget(
          nativeStats?['audio_loss_report_fraction'],
        );
    final isolatedNetworkLoss =
        _audioRtpLossCovered ||
        singlePeerPlayout &&
        networkLoss &&
        CallRtcpLoss.isSmallAudioLoss(
          nativeStats?['audio_loss_report_fraction'],
        ) &&
        (!repeatedNetworkLoss ||
            CallAudioSoftLoss.lossPrecedesProbe(nativeStats, previous: true)) &&
        rttMs is num &&
        rttMs > 0 &&
        rttMs < CallBitrateAdapter.severeRttMs &&
        peerNeeded &&
        hasCurrentPeerDelay &&
        peerSampleSequence != null &&
        peerSampleSequence > 0 &&
        playoutHealthy;
    if (networkLoss) _latestNetworkLossWasIsolated = isolatedNetworkLoss;
    final hardBad = hardPlayoutFailure || (networkLoss && !isolatedNetworkLoss);
    final measuredFailure =
        hardBad ||
        (soft.send ?? repeatedTransient) ||
        (soft.receive ?? repeatedReceiveLoss);
    final fullyMeasured =
        nativeStats?['worker_stalled'] == 0 &&
        (!sendExpected || soft.send != null) &&
        (!receiveExpected || soft.receive != null);
    final playoutMeasured =
        actualPlayoutStable &&
        singlePeerPlayout &&
        peerNeeded &&
        hasCurrentPeerDelay &&
        receiveExpected &&
        fullyMeasured &&
        sampledAt != null &&
        hasRouteEpoch &&
        !routeChanged &&
        peerBufferGrowing == false &&
        peerSampleSequence != null &&
        peerSampleSequence > 0;
    final measuredRttUsable =
        rttMs is num && rttMs > 0 && rttMs < CallBitrateAdapter.severeRttMs;
    final reserveMeasured =
        playoutMeasured &&
        measuredRttUsable &&
        playoutStable &&
        peerCredit > 0 &&
        receiveCredit > 0;
    const fastReservePressureMs = CallBitrateAdapter.quietPlayoutProbeDelayMs;
    final damageBelowThreshold = CallAudioSoftLoss.bothWindowsBelowThreshold(
      nativeStats,
    );
    final belowDamageThreshold =
        damageBelowThreshold == true && !_networkAudioLoss.holdingGrowth;
    // A requested target can remain high after both actual queues recover.
    // Require a quiet measured window and a newer peer report before allowing
    // the video decoder to test headroom under those conditions.
    final quietPlayout =
        playoutMeasured &&
        (measuredRttUsable || (rttMs == 0 && directHandoverFreshAudio)) &&
        !measuredFailure &&
        belowDamageThreshold &&
        peerTarget != null &&
        peerTarget <= CallAudioPlayoutReserve.maximumTargetMs &&
        receiveTarget != null &&
        receiveTarget <= CallAudioPlayoutReserve.maximumTargetMs &&
        (playoutHealthy ||
            (peerPressureDelay! < fastReservePressureMs &&
                receivePressureDelay! < fastReservePressureMs));
    final quietConfirmed = _quietPlayoutWindow.observe(
      quietPlayout ? sampledAt : null,
      peerSampleSequence,
    );
    _quietPlayoutConfirmed = quietConfirmed;
    final bad =
        measuredFailure ||
        (reserveUnfilled && !quietConfirmed && !_bufferDelayOnly);
    final fastReserve =
        reserveMeasured &&
        peerPressureDelay! < fastReservePressureMs &&
        receivePressureDelay! < fastReservePressureMs;
    // A full reserve can stabilize between the fast recovery and pressure
    // rails after an interruption. Require a proven local trend and the
    // full recovery window before letting this higher plateau probe.
    final sustainedReserve =
        reserveMeasured &&
        _receiveBuffer.growing == false &&
        peerPressureDelay! < playoutDegradeMs &&
        receivePressureDelay! < playoutDegradeMs;
    final measuredHealthy = playoutHealthy && !bad;
    final transient = softTransient || isolatedNetworkLoss;
    final durationKnown =
        nativeStats != null &&
        (!(concealed || peerRecoveredSignal || soft.send == true) ||
            soft.send != null) &&
        (!(localConcealed || recovered || soft.receive == true) ||
            soft.receive != null);
    final good = (measuredHealthy || (fastReserve && !bad)) && !transient;
    final measuredSmallTransient =
        measuredHealthy && durationKnown && transient;
    final shortHold =
        durationKnown &&
        (_transientLoss.holdingGrowth ||
            _receiveTransientLoss.holdingGrowth ||
            _networkAudioLoss.holdingGrowth);
    // The encoder also needs the confirmed recovery. Otherwise a stable
    // playout reserve can permit more FPS while pixel recovery sees no audio
    // evidence. Keep transient holds and new measured pressure authoritative.
    final encoderAudioHealthy =
        (measuredHealthy && (!transient || durationKnown)) ||
        (useMeasuredAudioDamage && quietConfirmed && !shortHold);
    // A requested reserve can hold growth until it fills. Only an observed
    // fault may shrink encoded frames on a measured two-party media route.
    final encoderPressure = useMeasuredAudioDamage && singlePeerPlayout
        ? measuredFailure
        : bad;
    _measuredAudioPressure = encoderPressure
        ? true
        : (encoderAudioHealthy ? false : null);
    if (kDiagnosticReportEnabled &&
        useMeasuredAudioDamage &&
        singlePeerPlayout &&
        (encoderPressure || (reserveUnfilled && !encoderAudioHealthy))) {
      diagnosticJournal.record(
        DiagnosticEvent.videoEncoderAudioDecision,
        values: {
          DiagnosticMetric.videoAudioFeedbackState: encoderPressure ? 1 : -1,
          if (reserveUnfilled) DiagnosticMetric.videoEncoderReserveUnfilled: 1,
          if (newDrop) DiagnosticMetric.videoCutAudioAdmission: 1,
          if (interrupted) DiagnosticMetric.videoCutAudioInterruption: 1,
          if (networkLoss && !isolatedNetworkLoss)
            DiagnosticMetric.videoCutAudioRtpLoss: 1,
          if ((soft.send ?? repeatedTransient) ||
              (soft.receive ?? repeatedReceiveLoss))
            DiagnosticMetric.videoCutAudioDamage: 1,
          if ((peerPressure || receivePressure) && !_bufferDelayOnly)
            DiagnosticMetric.videoCutAudioBuffer: 1,
        },
        minInterval: const Duration(seconds: 2),
      );
    }
    _growthHoldStartedAt = null;
    if (measuredHealthy && durationKnown && shortHold) {
      for (final tracker in [
        _transientLoss,
        _receiveTransientLoss,
        _networkAudioLoss,
      ]) {
        final event = tracker.holdingGrowth ? tracker.lastEventAt : null;
        if (event != null &&
            (_growthHoldStartedAt == null ||
                event.isAfter(_growthHoldStartedAt!))) {
          _growthHoldStartedAt = event;
        }
      }
    }
    // Both recovery paths require continuous measurements and another
    // authenticated peer snapshot. When the longer path has explicit
    // subthreshold damage totals from both endpoints, those totals carry
    // more information than repeatedly counting small concealment or trims.
    // Keep the pause for recent RTP loss and the event-only fallback.
    final assessReserve = (_hardRecoveryRequired || !playoutHealthy) && !bad;
    final fastConfirmed = _fastReserveWindow.observe(
      assessReserve && fastReserve && good && !shortHold ? sampledAt : null,
      peerSampleSequence,
    );
    final hold = (transient || shortHold) && !belowDamageThreshold;
    final sustainedConfirmed = _sustainedReserveWindow.observe(
      assessReserve &&
              sustainedReserve &&
              damageBelowThreshold != false &&
              (!hold || durationKnown)
          ? sampledAt
          : null,
      peerSampleSequence,
      hold: hold,
    );
    if (bad) {
      _hardRecoveryRequired |= hardBad;
      _recoverySamples = CallBitrateAdapter.recoverAfter;
      _pressured = true;
      _healthy = 0;
      _measuredHealthy = 0;
    } else if (transient && !durationKnown) {
      if (!_pressured) {
        // Catch-up already restored the queue. Briefly yield our producers,
        // without shortening any still-active genuine congestion recovery.
        _recoverySamples = CallBitrateAdapter.startupRecoverAfter;
        _healthy = 0;
      }
      _healthy = 0;
      _measuredHealthy = 0;
      _pressured = true;
    } else if (good || sustainedConfirmed || quietConfirmed) {
      _healthy = good ? _healthy + 1 : 0;
      if (playoutHealthy && fullyMeasured) {
        if (_measuredHealthy < CallBitrateAdapter.probeResumeAfter) {
          ++_measuredHealthy;
        }
      } else {
        _measuredHealthy = 0;
      }
      // Starting or recovering from a measured short soft impairment need
      // not advertise another twelve seconds of congestion after audio is
      // healthy. Earn a bounded source trial from three complete observations;
      // hard failures retain the full recovery unless the resumed receivers
      // independently confirm the measured adaptive reserves above.
      final measuredRecovery =
          (!_hardRecoveryRequired &&
              _measuredHealthy >= CallBitrateAdapter.probeResumeAfter) ||
          fastConfirmed;
      if (quietConfirmed ||
          sustainedConfirmed ||
          (!shortHold &&
              ((playoutHealthy && _healthy >= _recoverySamples) ||
                  measuredRecovery))) {
        _pressured = false;
        _hardRecoveryRequired = false;
      }
    } else if (!measuredSmallTransient) {
      _healthy = 0;
      _measuredHealthy = 0;
    }
    // Unknown/marginal measurements cannot authorize producer growth, but
    // must not renew a congestion lease after measured pressure has cleared.
    // A true node report contracts shared transport flight and source budgets;
    // it is stronger than the video ladder's brief growth hold. Known small
    // damage must not repeatedly halve transport credit while audio is healthy.
    // Once both filled reserves are stable and current damage is below the
    // measured threshold, let the old lease expire while counting recovery
    // samples. The video adapter still holds growth and the node earns no
    // fresh healthy credit until the full window and peer confirmation.
    final reserveQualifies =
        _pressured &&
        assessReserve &&
        sustainedReserve &&
        CallAudioSoftLoss.allowsRecoveryProbe(nativeStats);
    _reserveSupportsRecoveryProbe =
        reserveQualifies && !_networkAudioLoss.holdingGrowth;
    // A brief RTP loss can suspend a reserve probe without becoming
    // pressure again. Keep the adapter's recovery latch and submit the
    // original growth hold to transport, which preserves existing credit.
    _reserveGrowthHeld =
        reserveQualifies &&
        _networkAudioLoss.holdingGrowth &&
        _latestNetworkLossWasIsolated &&
        _growthHoldStartedAt != null;
    _filledJitterReserveConfirmed =
        !_pressured &&
        ((fastReserve && good && !shortHold) || sustainedConfirmed);
    if (quietConfirmed) {
      _growthHoldStartedAt = null;
      return false;
    }
    if (_reserveGrowthHeld) return false;
    if ((_bufferDelayOnly && !bad) || waitingForReserveConfirmation) return null;
    return _pressured
        ? true
        : (good || sustainedConfirmed || measuredSmallTransient ? false : null);
  }

  void reset() => _reset();

  void _reset({bool preserveReportWitnesses = false}) {
    _measuredAudioPressure = null;
    _filledJitterReserveConfirmed = false;
    _quietPlayoutConfirmed = false;
    _bufferDelayOnly = false;
    _handoverBufferHold = false;
    _handoverPressureSince = null;
    _upstreamLagSince = null;
    _audioRtpLossCovered = false;
    _reserveSupportsRecoveryProbe = false;
    _reserveGrowthHeld = false;
    _latestNetworkLossWasIsolated = false;
    _growthHoldStartedAt = null;
    _pressured = true;
    _healthy = 0;
    _measuredHealthy = 0;
    _fastReserveWindow.reset();
    _quietPlayoutWindow.reset();
    _sustainedReserveWindow.reset();
    _hardRecoveryRequired = false;
    _recoverySamples = CallBitrateAdapter.recoverAfter;
    _lastAudioDrops = null;
    _transientLoss.reset();
    _receiveTransientLoss.reset();
    _networkAudioLoss.reset();
    _audioRouteEpoch = null;
    _lastTransientSendExpected = null;
    _lastTransientReceiveExpected = null;
    _peerRecoveryLoss.reset();
    // Keep consuming this witness while both directions are muted, including
    // samples where its freshness TTL expires. Resume cannot replay it.
    if (!preserveReportWitnesses) {
      _rtcpLoss.reset();
      _peerConcealment.reset();
      _localConcealment.reset();
      _softLoss.reset();
    }
    _peerBuffer.reset();
    _receiveBuffer.reset();
  }
}

class _FilledReserveWindow {
  _FilledReserveWindow(this.requiredSamples);

  final int requiredSamples;
  int _samples = 0;
  int? _peerBaseline;
  DateTime? _lastSample;

  bool get ready => _samples >= requiredSamples;

  bool observe(DateTime? at, int? peerSequence, {bool hold = false}) {
    if (at == null || peerSequence == null) {
      reset();
      return false;
    }
    final previous = _lastSample;
    if (previous != null &&
        (!at.isAfter(previous) ||
            at.difference(previous) > CallAudioBufferWindow.sampleLifetime)) {
      reset();
    }
    _lastSample = at;
    if (hold) return false;
    if (!ready) ++_samples;
    _peerBaseline ??= peerSequence;
    return ready && peerSequence > _peerBaseline!;
  }

  void reset() {
    _samples = 0;
    _peerBaseline = null;
    _lastSample = null;
  }
}
