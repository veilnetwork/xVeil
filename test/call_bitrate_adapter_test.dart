import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/state/call_audio_source_pressure.dart';
import 'package:xveil/state/call_bitrate_adapter.dart';

void main() {
  final times = Expando<DateTime>();
  DateTime nextTime(CallBitrateAdapter adapter) =>
      times[adapter] = (times[adapter] ?? DateTime(2026, 10, 19)).add(
        const Duration(seconds: 1),
      );
  test('pressured direct group video accounts for each outgoing copy', () {
    final adapter = CallBitrateAdapter(
      baseBitrateKbps: 150,
      baseFps: 15,
      initialLevel: 0,
    );
    void constrain(int peers) => adapter.constrainSource(
      floor: false,
      paused: false,
      pressuredDirectPeers: peers,
    );
    final full = adapter.target;
    expect(full, (maxBitrateKbps: 150, maxFps: 15.0));
    constrain(1);
    expect(adapter.target, full);
    adapter.applyPendingTarget((_) => true);
    constrain(2);
    final reduced = adapter.target;
    expect(reduced, (maxBitrateKbps: 98, maxFps: 15.0));
    expect(adapter.applyPendingTarget((_) => false), isFalse);
    expect(adapter.acknowledgedTarget, full);
    expect(adapter.applyPendingTarget((_) => true), isTrue);
    expect(adapter.acknowledgedTarget, reduced);
    constrain(3);
    expect(adapter.target.maxBitrateKbps, lessThan(reduced.maxBitrateKbps));
    constrain(0);
    expect(adapter.target, full);
    // Releasing pressure alone cannot earn a larger encoder budget.
    expect(adapter.applyPendingTarget((_) => true), isNull);
    expect(adapter.acknowledgedTarget, reduced);
    adapter.constrainSource(floor: true, paused: false, pressuredDirectPeers: 3);
    expect(adapter.target.maxFps, 1);
    expect(adapter.target.maxBitrateKbps, lessThan(reduced.maxBitrateKbps));
  });

  test('two 25 fps copies leave space for a late frame under pressure', () {
    final adapter = CallBitrateAdapter(
      baseBitrateKbps: 150,
      baseFps: 25,
      initialLevel: 0,
    )..constrainSource(floor: false, paused: false, pressuredDirectPeers: 2);
    expect(adapter.target, (maxBitrateKbps: 96, maxFps: 25.0));
    final encodedBytes = adapter.target.maxBitrateKbps * 1000 ~/ (8 * 25);
    expect((encodedBytes + 200) * 2 * 6, lessThanOrEqualTo(8192));
  });

  test('released source constraint grows from acknowledged reduced output', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 0,
      supportsLowRateVideo: true,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    a.constrainSource(floor: true, paused: false);
    a.applyPendingTarget((_) => true);
    final floor = a.acknowledgedTarget!;
    expect(floor.maxFps, 1);
    expect(floor.maxBitrateKbps, 15);
    a.constrainSource(floor: true, paused: true);
    expect(a.applyPendingPause((_) => false), isFalse);
    expect(a.acknowledgedPause, isFalse);
    expect(a.applyPendingPause((_) => true), isTrue);
    a.constrainSource(floor: false, paused: false);
    var previous = floor;
    for (var n = 1; n <= 20; n++) {
      a.onNativeStats(
        {
          'worker_stalled': 0,
          'video_worker_stalled': 0,
          'audio_feedback_reports': 1,
          'video_feedback_reports': 1,
          'rtt_ms': 80,
          'tx_loss_pct': 0,
          'tx_jitter_ms': 10,
          'audio_rx_pkts': n * 100,
          'audio_rx_native_age_ms': 10,
          'audio_delay_ms': 60,
          'tx_drops': 0,
        },
        sampledAt: DateTime(2026, 10, 19).add(Duration(seconds: n)),
        receiveAudioExpected: true,
        requireAudioReceivePlayout: true,
        peerAudioDelayMs: 60,
        peerCurrentAudioDelayMs: 60,
        peerAudioSampleSequence: n,
        requirePeerAudioPlayout: true,
        expectedAudioFeedbackReports: 1,
        expectedVideoFeedbackReports: 1,
      );
      a.applyPendingTarget((_) => true);
      final current = a.acknowledgedTarget!;
      final step = (previous.maxBitrateKbps * 1.1).floor();
      expect(
        current.maxBitrateKbps,
        lessThanOrEqualTo(
          step > previous.maxBitrateKbps ? step : previous.maxBitrateKbps + 1,
        ),
      );
      expect(current.maxFps, lessThanOrEqualTo(previous.maxFps + 1));
      previous = current;
    }
    expect(previous.maxBitrateKbps, greaterThan(floor.maxBitrateKbps));
    expect(previous.maxBitrateKbps, lessThan(a.target.maxBitrateKbps));
  });

  CallBitrateAdapter direct({int level = 0, bool lowRate = true}) =>
      CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 60,
        initialLevel: level,
        supportsLowRateVideo: lowRate,
      );

  Map<String, Object> healthy({int drops = 0, int? audioDrops = 0}) => {
    'worker_stalled': 0,
    'video_worker_stalled': 0,
    'audio_feedback_reports': 1,
    'video_feedback_reports': 1,
    'video_feedback_rtt_ms': 80,
    'video_feedback_jitter_ms': 10,
    'rtt_ms': 80,
    'tx_jitter_ms': 10,
    'tx_loss_pct': 0,
    'audio_rx_pkts': 100,
    'audio_rx_native_age_ms': 10,
    'audio_delay_ms': 60,
    'tx_drops': drops,
    'audio_tx_rtp_drops': ?audioDrops,
  };

  void apply(CallBitrateAdapter a) {
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
  }

  void native(
    CallBitrateAdapter a, {
    Map<String, dynamic>? stats,
    int? peerDelay = 60,
    int? currentPeerDelay,
    int? peerTargetDelay,
    int? peerSequence,
    bool? peerBufferGrowing,
    bool interrupted = false,
    bool peerInterrupted = false,
    bool recovered = false,
    bool send = true,
    bool receive = true,
    bool video = true,
    int? audioReceivers,
    int? videoReceivers,
    bool filledJitterReserveConfirmed = false,
    bool sparseGroupAudioRecovery = false,
    bool sourceBudgetPressured = false,
    bool sourceRecoveryProbeReady = false,
    bool sourceRecoveryProbeRequested = false,
  }) {
    apply(a);
    a.onNativeStats(
      stats ?? healthy(),
      sampledAt: nextTime(a),
      filledJitterReserveConfirmed: filledJitterReserveConfirmed,
      sparseGroupAudioRecovery: sparseGroupAudioRecovery,
      sourceBudgetPressured: sourceBudgetPressured,
      sourceRecoveryProbeReady: sourceRecoveryProbeReady,
      sourceRecoveryProbeRequested: sourceRecoveryProbeRequested,
      videoSendExpected: video,
      sendAudioExpected: send,
      receiveAudioExpected: receive,
      requireAudioReceivePlayout: receive,
      requirePeerAudioPlayout: send,
      peerAudioDelayMs: peerDelay,
      peerCurrentAudioDelayMs: currentPeerDelay,
      peerTargetAudioDelayMs: peerTargetDelay,
      peerAudioSampleSequence: peerSequence,
      peerAudioBufferGrowing: peerBufferGrowing,
      audioInterrupted: interrupted,
      peerAudioInterrupted: peerInterrupted,
      audioRecoveryObserved: recovered,
      expectedAudioFeedbackReports: audioReceivers,
      expectedVideoFeedbackReports: videoReceivers,
    );
    apply(a);
  }

  void good(CallBitrateAdapter a, [int n = 1]) {
    for (var i = 0; i < n; i++) {
      a.onSample(
        sampledAt: nextTime(a),
        rttMs: 80,
        txJitterMs: 10,
        txLossPct: 0,
        txDrops: 0,
      );
    }
  }

  void poor(CallBitrateAdapter a, [int n = 1]) {
    for (var i = 0; i < n; i++) {
      a.onSample(
        sampledAt: nextTime(a),
        rttMs: 80,
        txJitterMs: 10,
        txLossPct: 12,
        txDrops: 0,
      );
    }
  }

  for (final restart in [false, true]) {
    test('direct fanout limits the applied cadence, restart=$restart', () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 150,
        baseFps: 15,
        initialLevel: 0,
      )..constrainSource(floor: true, paused: false);
      apply(a);
      expect(a.acknowledgedTarget, (maxBitrateKbps: 10, maxFps: 1.0));
      if (restart) a.invalidateAppliedState();
      // The room expands while the encoder is still at its one-fps floor.
      const peers = 5;
      a.constrainSource(
        floor: false,
        paused: false,
        pressuredDirectPeers: peers,
      );
      expect(a.target.maxFps, 15);
      expect(a.targetForStart.maxBitrateKbps, 4);
      expect(a.applyPendingTarget((_) => false), isFalse);
      expect(a.acknowledgedTarget?.maxBitrateKbps, restart ? isNull : 10);
      apply(a);
      expect(a.acknowledgedTarget, (maxBitrateKbps: 4, maxFps: 1.0));
      for (var n = 1; n <= 35; n++) {
        native(
          a,
          stats: {
            ...healthy(),
            'audio_feedback_reports': peers,
            'video_feedback_reports': peers,
          },
          audioReceivers: peers,
          videoReceivers: peers,
          peerSequence: n,
          currentPeerDelay: 60,
        );
        final actual = a.acknowledgedTarget!;
        final frames = (actual.maxFps / 5).ceil() + 1;
        final payload = (actual.maxBitrateKbps * 1000 / (8 * actual.maxFps))
            .ceil();
        expect(
          (payload + 200) * peers * frames,
          lessThanOrEqualTo(8192),
          reason: 'step $n: $actual',
        );
      }
      expect(a.acknowledgedTarget!.maxFps, greaterThan(5));
    });
  }

  test('first reports from separate listeners cannot stop group video', () {
    final a = direct(level: 4);
    apply(a);
    void event({required bool first}) {
      a.onSample(
        sampledAt: nextTime(a),
        rttMs: 80,
        txJitterMs: 10,
        txLossPct: 3,
        txDrops: 0,
        audioNetworkLossObserved: true,
        firstGroupLoss: first,
        audioConcealmentObserved: true,
        firstGroupConcealment: first,
      );
    }

    for (var i = 0; i < 3; i++) {
      event(first: true);
      expect(a.audioReserve, isFalse);
    }
    event(first: false);
    event(first: false);
    expect(a.audioReserve, isTrue);
  });

  test(
    'a stale bystander cannot turn measured small repairs into an outage',
    () {
      for (final (measured, damage, pause) in [
        (1, 10, false),
        (0, 10, true),
        (1, 600, true),
      ]) {
        final a = direct(level: 4);
        for (var n = 1; n <= 4; n++) {
          native(
            a,
            peerSequence: n,
            stats: {
              ...healthy(),
              'audio_rx_pkts': n * 100,
              'audio_peer_concealment_report_us': n * 1000000,
              'audio_peer_soft_loss_duration_supported': 0,
              'audio_peer_soft_loss_window_ms': damage,
              'audio_peer_soft_loss_report_us': 0,
              'group_measured_concealment': measured,
            },
          );
        }
        expect(
          a.audioReserve,
          pause,
          reason: 'measured=$measured damage=$damage',
        );
      }
    },
  );

  test('acknowledged native pause preserves the usable video ceiling', () {
    final a = direct(level: 4);
    apply(a);
    final floor = a.acknowledgedTarget;
    poor(a, 2);
    expect(a.audioReserve, isTrue);
    expect(a.debugPauseCauses, contains('videoPauseTransmitLoss'));
    expect(a.applyPendingPause((_) => false), isFalse);
    // A library without a working pause still needs the sparse fallback.
    expect(a.target, (maxBitrateKbps: 1, maxFps: 0.02));
    expect(a.applyPendingPause((_) => true), isTrue);
    expect(a.target, floor);
    expect(
      a.applyPendingTarget((_) => throw StateError('unneeded retune')),
      isNull,
    );
    good(a, CallBitrateAdapter.recoverAfter);
    expect(a.audioReserve, isFalse);
    expect(a.debugPauseCauses, isEmpty);
    expect(
      a.applyPendingTarget((_) => throw StateError('unneeded retune')),
      isNull,
    );
    expect(a.applyPendingPause((_) => true), isTrue);
    expect(a.acknowledgedTarget, floor);
  });

  test('diagnostics retain the pause decision and record native refusals', () {
    diagnosticJournal.clear();
    addTearDown(diagnosticJournal.clear);
    final adapter = direct(level: 4);
    apply(adapter);
    poor(adapter, 2);
    expect(adapter.audioReserve, isTrue);
    expect(adapter.applyPendingPause((_) => false), isFalse);
    expect(adapter.applyPendingPause((_) => true), isTrue);
    adapter.prepareVideoSend(const {}, sendAudioExpected: false);
    expect(adapter.applyPendingPause((_) => true), isTrue);
    final events = diagnosticJournal.toJson()['events'] as List;
    expect(
      events
          .where((row) => row['event'] == 'videoPauseApply')
          .map((row) => row['values'] as Map)
          .where((values) => values['videoSendPaused'] == 1)
          .map((values) => values['success']),
      [0, 1],
    );
    for (var i = 0; i < diagnosticJournal.capacity; i++) {
      diagnosticJournal.record(DiagnosticEvent.transportSent);
    }
    final retained = diagnosticJournal.toJson()['last_evidence'] as Map;
    expect((retained['videoPauseDecision'] as Map)['values'], {
      'videoPauseTransmitLoss': 1,
    });
    expect((retained['videoPauseApply'] as Map)['values'], {
      'videoSendPaused': 1,
      'success': 1,
      'videoPauseTransmitLoss': 1,
    });
    expect((retained['videoResumeApply'] as Map)['values'], {
      'videoSendPaused': 0,
      'success': 1,
    });
  }, skip: !kDiagnosticReportEnabled);

  const videoCutCauses = [
    DiagnosticMetric.videoCutVideoSourceDrop,
    DiagnosticMetric.videoCutVideoReceiverLoss,
    DiagnosticMetric.videoCutVideoQueuePressure,
  ];
  for (final cause in videoCutCauses) {
    test('video cut reports ${cause.name}', () {
      diagnosticJournal.clear();
      addTearDown(diagnosticJournal.clear);
      final adapter = direct();
      apply(adapter);
      final target = adapter.onSample(
        sampledAt: nextTime(adapter),
        rttMs: 80,
        txJitterMs: 0,
        txLossPct: 0,
        txDrops: 0,
        videoLossObserved: cause == DiagnosticMetric.videoCutVideoSourceDrop,
        videoNetworkLossObserved:
            cause == DiagnosticMetric.videoCutVideoReceiverLoss,
        videoDeliveryQueuePressure:
            cause == DiagnosticMetric.videoCutVideoQueuePressure,
      );
      expect(target, isNotNull);
      final retained = diagnosticJournal.toJson()['last_evidence'] as Map;
      final values = (retained['videoBudgetCut'] as Map)['values'] as Map;
      expect(values['videoCutVideoRtpLoss'], 1);
      expect(
        videoCutCauses.where((metric) => values[metric.name] == 1),
        [cause],
      );
    }, skip: !kDiagnosticReportEnabled);
  }

  test('diagnostics distinguish buffer growth from a reached ceiling', () {
    diagnosticJournal.clear();
    addTearDown(diagnosticJournal.clear);
    final adapter = direct(level: 4);
    apply(adapter);
    for (var i = 0; i < 11; i++) {
      final delay = 70 + 20 * i;
      adapter.onSample(
        sampledAt: nextTime(adapter),
        rttMs: 80,
        txJitterMs: 10,
        txLossPct: 0,
        txDrops: 0,
        requirePeerAudioPlayout: true,
        peerAudioSampleSequence: i + 1,
        peerAudioDelayMs: delay,
        peerCurrentAudioDelayMs: delay,
        peerAudioBufferGrowing: true,
      );
    }
    expect(adapter.audioReserve, isTrue);
    final retained = diagnosticJournal.toJson()['last_evidence'] as Map;
    final values = (retained['videoPauseDecision'] as Map)['values'] as Map;
    expect(values['videoPausePeerBufferGrowth'], 1);
    expect(values, isNot(contains('videoPausePeerBufferCeiling')));
    expect(values['videoPausePeerAudioPressureDelayMs'], lessThan(300));
  }, skip: !kDiagnosticReportEnabled);

  for (final (local, peer) in [(true, false), (false, true)]) {
    test('diagnostics preserve which playout interrupted (local=$local)', () {
      diagnosticJournal.clear();
      addTearDown(diagnosticJournal.clear);
      final adapter = direct(level: 4);
      final stats = {
        ...healthy(),
        'audio_local_soft_loss_window_ms': 100,
        'audio_peer_soft_loss_window_ms': 200,
      };
      native(adapter, stats: stats, interrupted: local, peerInterrupted: peer);
      native(adapter, stats: stats, interrupted: local, peerInterrupted: peer);
      expect(adapter.audioReserve, isTrue);
      final retained = diagnosticJournal.toJson()['last_evidence'] as Map;
      final values = (retained['videoPauseDecision'] as Map)['values'] as Map;
      expect(values['videoPauseAudioInterruption'], 1);
      expect(values['videoPauseLocalAudioInterruption'], local ? 1 : null);
      expect(values['videoPausePeerAudioInterruption'], peer ? 1 : null);
      expect(values['audioLocalDamageWindowMs'], 100);
      expect(values['audioPeerDamageWindowMs'], 200);
    }, skip: !kDiagnosticReportEnabled);
  }

  test(
    'late pause acknowledgement restores the floor while video is closed',
    () {
      final a = direct(level: 4);
      apply(a);
      final floor = a.acknowledgedTarget;
      poor(a, 2);
      expect(a.applyPendingPause((_) => false), isFalse);
      expect(a.applyPendingTarget((_) => true), isTrue);
      expect(a.acknowledgedTarget, (maxBitrateKbps: 1, maxFps: 0.02));
      expect(a.applyPendingPause((_) => true), isTrue);
      expect(a.applyPendingTarget((_) => true), isTrue);
      expect(a.acknowledgedTarget, floor);
      expect(a.acknowledgedPause, isTrue);
      a.invalidateAppliedState();
      expect(a.acknowledgedPause, isNull);
      expect(a.target, (maxBitrateKbps: 1, maxFps: 0.02));
    },
  );

  test('video stays paused until the worker accepts a usable recovery budget', () {
    final a = direct(level: 4);
    apply(a);
    final floor = a.acknowledgedTarget;
    poor(a, 2);
    expect(a.applyPendingPause((_) => false), isFalse);
    expect(a.applyPendingTarget((_) => true), isTrue);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 1, maxFps: 0.02));
    expect(a.applyPendingPause((_) => true), isTrue);
    expect(a.applyPendingTarget((_) => false), isFalse);

    good(a, CallBitrateAdapter.recoverAfter);
    expect(a.audioReserve, isFalse);
    final pauseCommands = <bool>[];
    bool applyPause(bool paused) {
      pauseCommands.add(paused);
      return true;
    }

    expect(a.applyPendingPause(applyPause), isNull);
    expect(a.acknowledgedPause, isTrue);
    expect(a.applyPendingTarget((_) => false), isFalse);
    expect(a.applyPendingPause(applyPause), isNull);
    expect(pauseCommands, isEmpty);
    expect(a.applyPendingTarget((_) => true), isTrue);
    expect(a.acknowledgedTarget, floor);
    expect(a.applyPendingPause(applyPause), isTrue);
    expect(pauseCommands, [false]);
    expect(a.acknowledgedPause, isFalse);
  });

  test('isolated short holds cannot starve acknowledged video recovery', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 150,
      baseFps: 15,
      initialLevel: 3,
      supportsLowRateVideo: true,
    );
    a.constrainSource(floor: true, paused: false);
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    a.constrainSource(floor: false, paused: false);
    var previous = a.acknowledgedTarget!;
    var witness = 0;
    for (var n = 1; n <= 180; n++) {
      // The capture contains isolated reports separated by nine seconds.
      // Each briefly yields sources; no pair qualifies repeated audio damage.
      final phase = n % 9;
      if (phase == 0) witness++;
      a.onNativeStats(
        {
          ...healthy(),
          'audio_peer_concealment_report_us': witness,
          'video_tx_frames': n * 10,
        },
        sampledAt: DateTime(2026, 10, 20).add(Duration(seconds: n)),
        sourceBudgetPressured: phase <= 2 && witness > 0,
        receiveAudioExpected: true,
        requireAudioReceivePlayout: true,
        requirePeerAudioPlayout: true,
        peerAudioDelayMs: 90,
        peerCurrentAudioDelayMs: 90,
        peerAudioSampleSequence: n,
      );
      a.applyPendingTarget((_) => true);
      final current = a.acknowledgedTarget!;
      if (phase <= 2 && witness > 0) {
        expect(current, previous, reason: 'short hold cannot spend growth');
      } else {
        expect(
          current.maxBitrateKbps,
          lessThanOrEqualTo(
            previous.maxBitrateKbps >= 150
                ? 150
                : (previous.maxBitrateKbps * 1.1).floor().clamp(
                    previous.maxBitrateKbps + 1,
                    150,
                  ),
          ),
        );
        expect(current.maxFps, lessThanOrEqualTo(previous.maxFps + 1));
      }
      previous = current;
    }
    expect(
      a.level,
      0,
      reason: 'isolated holds cannot erase all earned healthy credit',
    );
    expect(a.acknowledgedTarget, (maxBitrateKbps: 150, maxFps: 15.0));
  });

  for (final incoming in [false, true]) {
    test(
      'unconfirmed buffer rise holds earned recovery incoming=$incoming',
      () {
        final a = direct(level: 3);
        apply(a);
        var sequence = 0;
        void sample(int delay, {bool growing = false}) {
          native(
            a,
            stats: {...healthy(), 'audio_delay_ms': incoming ? delay : 50},
            peerDelay: incoming ? 50 : delay,
            currentPeerDelay: incoming ? 50 : delay,
            peerBufferGrowing: incoming ? false : growing,
            peerSequence: ++sequence,
          );
        }

        for (var n = 0; n < (incoming ? 9 : 11); n++) {
          sample(50);
        }
        final before = a.acknowledgedTarget!;
        if (incoming) {
          // The native six-sample window sees a short rise, not three seconds
          // of continuing growth. Its newest sample then drains immediately.
          sample(100);
          sample(105);
        }
        sample(110, growing: true);
        expect(a.audioBufferPressure, isFalse);
        expect(
          a.acknowledgedTarget,
          before,
          reason: 'no growth during the rise',
        );
        expect(a.level, 3);
        sample(50);
        expect(
          a.level,
          2,
          reason: 'the short rise did not erase eleven good samples',
        );
        final after = a.acknowledgedTarget!;
        expect(
          after.maxBitrateKbps,
          lessThanOrEqualTo((before.maxBitrateKbps * 1.1).floor()),
        );
        expect(after.maxFps, lessThanOrEqualTo(before.maxFps + 1));
      },
    );
  }

  test(
    'cached rising report cannot earn growth or confirm continuing damage',
    () {
      final a = direct(level: 3);
      for (var n = 1; n <= 11; n++) {
        native(
          a,
          currentPeerDelay: 60,
          peerSequence: n,
          peerBufferGrowing: false,
        );
      }
      final before = a.acknowledgedTarget;
      for (var n = 0; n < 6; n++) {
        native(
          a,
          peerDelay: 110,
          currentPeerDelay: 110,
          peerSequence: 12,
          peerBufferGrowing: true,
        );
        expect(a.acknowledgedTarget, before);
        expect(a.level, 3);
        expect(a.audioBufferPressure, isFalse);
      }
      native(
        a,
        currentPeerDelay: 60,
        peerSequence: 13,
        peerBufferGrowing: false,
      );
      expect(a.level, 2, reason: 'the hold earned no samples and erased none');
    },
  );

  test(
    'confirmed continuing growth still clears earned recovery and cuts video',
    () {
      final a = direct(level: 3);
      for (var n = 1; n <= 11; n++) {
        native(
          a,
          currentPeerDelay: 60,
          peerSequence: n,
          peerBufferGrowing: false,
        );
      }
      for (var n = 12; n <= 16; n++) {
        native(
          a,
          peerDelay: 110 + n - 12,
          currentPeerDelay: 110 + n - 12,
          peerSequence: n,
          peerBufferGrowing: true,
        );
      }
      expect(a.audioBufferPressure, isTrue);
      expect(a.level, 4);
      for (var n = 17; n < 28; n++) {
        native(
          a,
          currentPeerDelay: 60,
          peerSequence: n,
          peerBufferGrowing: false,
        );
        expect(
          a.level,
          4,
          reason: 'real pressure erased the previous recovery credit',
        );
      }
      native(
        a,
        currentPeerDelay: 60,
        peerSequence: 28,
        peerBufferGrowing: false,
      );
      expect(a.level, 3);
    },
  );

  for (final incoming in [false, true]) {
    test(
      'duration evidence keeps repeated small damage at its video rung incoming=$incoming',
      () {
        final a = direct();
        Map<String, Object> stats(int event, {int significant = 0}) => {
          ...healthy(),
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': incoming ? significant : 0,
          'audio_peer_soft_loss_report_us': incoming ? 0 : significant,
          incoming
                  ? 'audio_local_concealment_report_us'
                  : 'audio_peer_concealment_report_us':
              event,
        };
        native(a, stats: stats(100), send: !incoming);
        native(a, stats: stats(200), send: !incoming);
        expect(
          a.level,
          0,
          reason: 'two small events do not prove significant damage',
        );
        native(a, stats: stats(300, significant: 1000), send: !incoming);
        expect(
          a.level,
          2,
          reason: 'measured damage protects audio immediately',
        );
        for (var n = 0; n < 7; n++) {
          native(a, stats: stats(300, significant: 1000), send: !incoming);
          expect(
            a.level,
            2,
            reason: 'cached duration witness cannot cut again',
          );
        }
        native(
          a,
          stats: stats(300, significant: 1000),
          send: !incoming,
          interrupted: true,
        );
        expect(
          a.level,
          4,
          reason: 'duration accounting cannot mask an audio interruption',
        );
      },
    );
  }

  test(
    'partial duration diagnostics retain conservative legacy protection',
    () {
      final a = direct();
      for (final event in [100, 200]) {
        native(
          a,
          stats: {
            ...healthy(),
            'audio_peer_soft_loss_duration_supported': 1,
            'audio_peer_concealment_report_us': event,
          },
        );
      }
      expect(
        a.level,
        2,
        reason: 'missing duration witness is unknown rather than healthy',
      );
    },
  );

  test(
    'duration witnesses while receive is disabled or stalled cannot replay',
    () {
      for (final stalled in [false, true]) {
        final a = direct();
        Map<String, Object> stats(int witness, int worker) => {
          ...healthy(),
          'worker_stalled': worker,
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': witness,
          'audio_peer_soft_loss_report_us': 0,
        };
        native(a, stats: stats(1000, stalled ? 1 : 0), receive: stalled);
        native(a, stats: stats(1000, 0));
        expect(a.level, 0);
        native(a, stats: stats(2000, 0));
        expect(a.level, 2);
      }
    },
  );

  test(
    'local catch-up duration cannot be reclassified as unknown outgoing damage',
    () {
      final a = direct();
      final stats = {
        ...healthy(),
        'audio_soft_loss_duration_supported': 1,
        'audio_peer_soft_loss_duration_supported': 0,
        'audio_local_soft_loss_report_us': 0,
        'audio_peer_soft_loss_report_us': 0,
      };
      native(a, stats: stats, recovered: true);
      native(a, stats: stats, recovered: true);
      expect(a.level, 0);
      native(a, stats: {...stats, 'audio_peer_recovery_report_us': 100});
      native(a, stats: {...stats, 'audio_peer_recovery_report_us': 200});
      expect(
        a.level,
        2,
        reason: 'unknown peer damage still uses legacy protection',
      );
    },
  );

  test(
    'incoming damage remains actionable without optional packet-age diagnostics',
    () {
      for (final durationKnown in [false, true]) {
        final a = direct();
        final base = healthy()..remove('audio_rx_native_age_ms');
        for (var n = 1; n <= 2; n++) {
          a.onNativeStats(
            {
              ...base,
              if (durationKnown) ...{
                'audio_soft_loss_duration_supported': 1,
                'audio_peer_soft_loss_duration_supported': 1,
                'audio_local_soft_loss_report_us': 1000,
                'audio_peer_soft_loss_report_us': 0,
              },
            },
            sampledAt: DateTime(2026, 10, 20).add(Duration(seconds: n)),
            receiveAudioExpected: true,
            audioRecoveryObserved: true,
          );
        }
        expect(
          a.level,
          2,
          reason:
              'receiving expectation and packet-age capability are independent',
        );
      }
    },
  );

  test(
    'isolated concealment at recorded 94/62-ms buffers holds the video rung',
    () {
      final a = direct(level: 2);
      apply(a);
      final before = a.acknowledgedTarget;
      a.onNativeStats(
        {
          ...healthy(),
          'audio_delay_ms': 94,
          'audio_peer_concealment_report_us': 100,
        },
        sampledAt: DateTime(2026, 10, 19, 12),
        receiveAudioExpected: true,
        requireAudioReceivePlayout: true,
        requirePeerAudioPlayout: true,
        peerAudioDelayMs: 62,
        peerCurrentAudioDelayMs: 62,
        peerAudioSampleSequence: 1,
      );
      expect(a.level, 2);
      expect(a.audioReserve, isFalse);
      expect(a.acknowledgedTarget, before);
      expect(
        a.bufferDiagnostics['latest'],
        containsPair('soft_audio_loss_repeated', false),
      );
    },
  );

  test(
    'isolated decoded loss holds its rung, repeated fresh loss cuts once',
    () {
      final a = direct();
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 1000});
      expect(a.level, 0);
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 1000});
      expect(a.level, 0);
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 0});
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 900});
      expect(a.level, 0);
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 2000});
      expect(a.level, 2);
    },
  );

  for (final incoming in [false, true]) {
    test(
      'short audio events must repeat on the same route incoming=$incoming',
      () {
        final a = direct();
        void report(int epoch, int witness) => native(
          a,
          stats: {
            ...healthy(),
            'audio_rtt_route_epoch': epoch,
            'video_rtt_route_epoch': epoch,
            'audio_delay_ms': 520,
            'audio_jb_target_ms': 500,
            if (incoming)
              'audio_local_concealment_report_us': witness
            else
              'audio_peer_concealment_report_us': witness,
          },
          send: !incoming,
          peerDelay: 520,
          currentPeerDelay: 520,
          peerTargetDelay: 500,
        );

        report(0, 100);
        expect(a.level, 0);
        report(1, 100); // The same report can still be visible after rebinding.
        report(1, 200);
        expect(a.level, 0);
        expect(a.audioReserve, isFalse);
        report(1, 300);
        expect(a.level, 2);
      },
    );
  }

  test('timing fallback does not join separated audio impairment episodes', () {
    // This domain deliberately differs from UTC by years; all local policy
    // timestamps must still refer to one endpoint elapsed clock.
    var elapsed = DateTime.utc(2016, 10, 19);
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 0,
      elapsedNow: () => elapsed,
    );
    void report(int us, int second) {
      elapsed = DateTime.utc(2016, 10, 19).add(Duration(seconds: second));
      a.onNativeStats({
        ...healthy(),
        'audio_peer_concealment_report_us': us,
      });
    }
    report(100, 0);
    report(100, 1);
    report(101, 7);
    expect(a.level, 0, reason: 'the first observation has expired');
    report(102, 8);
    expect(a.level, 2, reason: 'two fresh observations confirm loss');
  });

  test('expired concealment does not combine with a new episode', () {
    final a = direct();
    final start = DateTime(2026, 10, 19);
    void report(int us, int second) => a.onNativeStats({
      ...healthy(),
      'audio_peer_concealment_report_us': us,
    }, sampledAt: start.add(Duration(seconds: second)));
    report(100, 0);
    report(100, 1);
    report(0, 2);
    report(90, 3);
    report(101, 7);
    expect(a.level, 0);
    report(102, 8);
    expect(a.level, 2);
    report(102, 9);
    expect(a.level, 2);
    a.invalidateAppliedState();
    report(200, 10);
    expect(a.level, 2, reason: 'replacement cannot join the old episode');
  });

  test(
    'peer decoded loss while audio sending is off cannot replay at resume',
    () {
      final a = direct();
      native(
        a,
        send: false,
        stats: {...healthy(), 'audio_peer_recovery_report_us': 1000},
      );
      expect(a.level, 0);
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 1000});
      expect(a.level, 0);
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 2000});
      expect(a.level, 0);
      native(a, stats: {...healthy(), 'audio_peer_recovery_report_us': 3000});
      expect(a.level, 2);
    },
  );

  test(
    'transport estimates without actual RTP loss cannot cut stable buffers',
    () {
      final a = direct();
      for (var i = 0; i < 60; i++) {
        native(
          a,
          stats: {
            ...healthy(drops: i * 20),
            'rtt_ms': 2500,
            'tx_jitter_ms': 100,
            'tx_loss_pct': 15,
            'audio_delay_ms': 150,
            'audio_rx_native_age_ms': 1500,
          },
          peerDelay: 150,
          peerSequence: i,
        );
      }
      expect(a.level, 0);
      expect(a.audioReserve, isFalse);
    },
  );

  for (final rtt in [120, 220]) {
    test('video recovery with measured stable audio at $rtt ms RTT', () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 15,
        initialLevel: 2,
        supportsLowRateVideo: true,
      );
      var frames = 0;
      native(
        a,
        stats: {...healthy(), 'rtt_ms': 20, 'video_tx_frames': ++frames},
        peerSequence: 0,
      );
      for (var n = 1; n <= 75; n++) {
        native(
          a,
          stats: {...healthy(), 'rtt_ms': rtt, 'video_tx_frames': ++frames},
          peerSequence: 1 + n ~/ 5,
        );
        expect(a.audioReserve, isFalse);
      }
      if (rtt == 120) {
        expect(
          a.level,
          0,
          reason:
              'stable 120ms RTT must not pin usable audio/video at the low rung',
        );
        expect(a.acknowledgedTarget?.maxFps, 15);
      } else {
        expect(
          a.level,
          2,
          reason:
              'an RTT queue beyond the recovery margin still withholds growth',
        );
      }
    });
  }

  for (final muteAfterFirst in [false, true]) {
    test(
      'incoming concealment protects video with microphone muted=$muteAfterFirst',
      () {
        final a = direct();
        native(
          a,
          stats: {...healthy(), 'audio_local_concealment_report_us': 100},
        );
        expect(a.level, 0, reason: 'one incoming event only holds growth');
        native(
          a,
          stats: {...healthy(), 'audio_local_concealment_report_us': 100},
        );
        native(
          a,
          stats: {...healthy(), 'audio_local_concealment_report_us': 200},
          send: !muteAfterFirst,
        );
        expect(
          a.level,
          2,
          reason: 'repeated incoming damage yields local video',
        );
        for (var n = 0; n < 3; n++) {
          native(
            a,
            stats: {...healthy(), 'audio_local_concealment_report_us': 200},
            send: !muteAfterFirst,
          );
          expect(
            a.level,
            2,
            reason: 'cached event is not fresh incoming damage',
          );
        }
      },
    );
  }

  test('incoming events while receive is off or stalled cannot replay', () {
    for (final stalled in [false, true]) {
      final a = direct();
      native(
        a,
        stats: {
          ...healthy(),
          'worker_stalled': stalled ? 1 : 0,
          'audio_local_concealment_report_us': 100,
        },
        receive: stalled,
      );
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 100},
      );
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 200},
      );
      expect(a.level, 0, reason: 'resume has only one fresh receive event');
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 201},
      );
      expect(a.level, 2);
    }
  });

  test('recorded 63-to-109ms spike and brief 250ms excursions hold video', () {
    for (final peerDirection in [false, true]) {
      final a = direct();
      for (final delay in [
        63,
        63,
        77,
        99,
        99,
        109,
        99,
        90,
        73,
        73,
        73,
        250,
        73,
        73,
        73,
      ]) {
        native(
          a,
          stats: {...healthy(), 'audio_delay_ms': peerDirection ? 60 : delay},
          peerDelay: peerDirection ? delay : 60,
        );
        expect(a.level, 0);
        expect(a.audioReserve, isFalse);
      }
    }
  });

  test(
    'a growing receive buffer cuts two rungs before reaching the ceiling',
    () {
      final a = direct();
      for (final delay in [20, 40, 60, 80, 100, 120, 140, 160, 180]) {
        native(a, stats: {...healthy(), 'audio_delay_ms': delay});
        expect(a.level, 0);
      }
      native(a, stats: {...healthy(), 'audio_delay_ms': 200});
      expect(a.level, 2);
      expect(a.audioReserve, isFalse);
    },
  );

  for (final lane in ['audio', 'video']) {
    test('fresh $lane network loss cuts once with healthy measured audio', () {
      final a = direct();
      native(a, stats: {...healthy(), '${lane}_loss_report_us': 100});
      expect(a.level, 2);
      for (var i = 0; i < 6; i++) {
        native(a, stats: {...healthy(), '${lane}_loss_report_us': 100});
      }
      expect(a.level, 2, reason: 'cached report cannot renew loss');
      native(a, stats: {...healthy(), '${lane}_loss_report_us': 0});
      native(a, stats: {...healthy(), '${lane}_loss_report_us': 50});
      expect(a.level, 2, reason: 'expiry/room removal cannot replay loss');
      native(a, stats: {...healthy(), '${lane}_loss_report_us': 101});
      expect(a.level, 4);
      expect(a.audioReserve, isFalse);
    });
    test('fresh $lane RTP loss cuts once despite healthy buffers', () {
      final a = direct();
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 7});
      expect(a.level, 0, reason: 'historical loss starts the baseline');
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 8});
      expect(a.level, 2);
      for (var i = 0; i < 6; i++) {
        native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 8});
      }
      expect(a.level, 2, reason: 'a cached count is not repeated loss');
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 0});
      expect(a.level, 2, reason: 'counter reset is not a new loss');
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 1});
      expect(a.level, 4);
      expect(a.audioReserve, isFalse);
    });
    test('replacement engine starts a new $lane loss baseline', () {
      final a = direct();
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 1});
      a.invalidateAppliedState();
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 10});
      expect(a.level, 0, reason: 'replacement snapshot is not a new event');
      native(a, stats: {...healthy(), '${lane}_tx_rtp_drops': 11});
      expect(a.level, 2);
    });
  }
  test('temporary video RR gap waits for native persistence evidence', () {
    final a = direct();
    native(
      a,
      stats: {
        ...healthy(),
        'video_loss_report_us': 100,
        'video_persistent_loss_report_us': 0,
      },
    );
    expect(a.level, 0);
    native(
      a,
      stats: {
        ...healthy(),
        'video_loss_report_us': 100,
        'video_persistent_loss_report_us': 200,
      },
    );
    expect(a.level, 2);
    native(
      a,
      stats: {
        ...healthy(),
        'video_loss_report_us': 300,
        'video_persistent_loss_report_us': 200,
      },
    );
    expect(a.level, 2, reason: 'raw and cached reports cannot renew a cut');
    native(
      a,
      stats: {
        ...healthy(),
        'video_loss_report_us': 300,
        'video_persistent_loss_report_us': 0,
      },
    );
    expect(a.level, 2);
  });
  test(
    'peer concealment repeats before cutting and never fabricates network loss',
    () {
      final a = direct();
      a.onNativeStats({...healthy(), 'audio_peer_concealment_report_us': 100});
      expect(a.level, 0);
      final diagnostic = a.bufferDiagnostics['latest'] as Map;
      expect(diagnostic['audio_peer_concealment'], isTrue);
      expect(diagnostic['audio_network_loss'], isFalse);
      a.onNativeStats({...healthy(), 'audio_peer_concealment_report_us': 100});
      expect(a.level, 0);
      a.onNativeStats({
        ...healthy(),
        'audio_peer_concealment_report_us': 200,
      }, sendAudioExpected: false);
      a.onNativeStats({...healthy(), 'audio_peer_concealment_report_us': 200});
      expect(a.level, 0, reason: 'muted event was already consumed');
      a.onNativeStats({...healthy(), 'audio_peer_concealment_report_us': 300});
      expect(a.level, 0, reason: 'mute transition starts a new episode');
      a.onNativeStats({...healthy(), 'audio_peer_concealment_report_us': 400});
      expect(a.level, 2);
    },
  );

  test('ongoing fresh audio network loss cannot earn video resume', () {
    final a = direct();
    for (var i = 0; i < 4; i++) {
      native(a, interrupted: true);
    }
    expect(a.audioReserve, isTrue);
    for (var i = 1; i <= CallBitrateAdapter.recoverAfter + 1; i++) {
      native(a, stats: {...healthy(), 'audio_loss_report_us': i});
      expect(a.audioReserve, isTrue);
    }
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
      native(a, stats: {...healthy(), 'audio_loss_report_us': 100});
    }
    expect(a.audioReserve, isTrue, reason: 'first new report resets recovery');
    native(a, stats: {...healthy(), 'audio_loss_report_us': 100});
    expect(a.audioReserve, isFalse);
  });
  test('isolated low audio RTP loss holds video with healthy playout', () {
    final a = direct();
    void report(int witness) => native(
      a,
      stats: {
        ...healthy(),
        'audio_loss_report_us': witness,
        'tx_loss_pct': 0,
        'audio_loss_report_fraction': 1,
      },
      currentPeerDelay: 60,
      peerSequence: witness,
    );

    report(1);
    expect(a.level, 0);
    report(1);
    expect(a.level, 0, reason: 'a cached report is the same loss event');
    for (var i = 0; i < 6; i++) {
      report(1);
    }
    report(2);
    expect(a.level, 0, reason: 'a distant loss starts a new observation');
    report(3);
    expect(a.level, 2, reason: 'repeated loss still cuts video');
  });

  test('measured audio damage still cuts video on the first RTP report', () {
    for (final (fraction, delay, interrupted) in [
      (51, 60, false),
      (3, 60, false),
      (null, 60, false),
      (2, 350, false),
      (2, 60, true),
    ]) {
      final a = direct();
      native(
        a,
        stats: {
          ...healthy(),
          'audio_loss_report_us': 1,
          'tx_loss_pct': 0,
          'audio_loss_report_fraction': ?fraction,
        },
        peerDelay: delay,
        currentPeerDelay: delay,
        peerSequence: 1,
        interrupted: interrupted,
      );
      expect(a.level, 2, reason: '$fraction/256 / $delay ms / $interrupted');
    }
  });

  test('two mild loss reports between polls still reduce video', () {
    final a = direct();
    final stats = {
      ...healthy(),
      'audio_loss_report_us': 5000000,
      'audio_previous_loss_report_us': 4500000,
      'audio_loss_report_fraction': 1,
    };
    native(a, stats: stats, currentPeerDelay: 60, peerSequence: 1);
    expect(a.level, 2);
    native(a, stats: stats, currentPeerDelay: 60, peerSequence: 2);
    expect(a.level, 2, reason: 'the cached pair cannot cut again');
  });

  test('quiet measured audio separates two distant small RTP losses', () {
    for (final (previousUs, damage, fraction, age, interrupted, expected) in [
      (1000000, 0, 1, 422, false, 0),
      (2600000, 0, 1, 422, false, 0),
      (2601000, 0, 1, 422, false, 2),
      (5400000, 0, 1, 422, false, 2),
      (1000000, 300, 1, 422, false, 2),
      (1000000, null, 1, 422, false, 2),
      (1000000, 0, 3, 422, false, 2),
      (1000000, 0, 1, null, false, 2),
      (1000000, 0, 1, 422, true, 2),
    ]) {
      final a = direct();
      native(
        a,
        stats: {
          ...healthy(),
          'audio_loss_report_us': 6000000,
          'audio_previous_loss_report_us': previousUs,
          'audio_loss_report_age_ms': ?age,
          'audio_loss_report_fraction': fraction,
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_report_us': 0,
          'audio_soft_loss_probe_start_age_ms': 3822,
          'audio_local_soft_loss_probe_ms': 0,
          'audio_peer_soft_loss_probe_ms': ?damage,
        },
        currentPeerDelay: 60,
        peerSequence: 1,
        interrupted: interrupted,
      );
      expect(a.level, expected, reason: 'previous report at $previousUs');
    }
  });

  test('fresh RTCP loss protects the floor with an older peer', () {
    final a = direct();
    for (var i = 1; i <= 4; i++) {
      apply(a);
      a.onNativeStats({...healthy(), 'audio_loss_report_us': i});
    }
    expect(a.level, 4);
    expect(a.audioReserve, isTrue);
  });

  test(
    'only repeated catch-up cuts video and then measures the sparse floor',
    () {
      final a = direct();
      native(a, recovered: true);
      expect(a.level, 0);
      native(a, recovered: true);
      expect(a.level, 2);
      for (var second = 3; second <= 8; second++) {
        native(a, recovered: true);
      }
      expect(a.level, 4);
      expect(a.audioReserve, isFalse);
      native(a);
      native(a, recovered: true);
      expect(
        a.audioReserve,
        isFalse,
        reason: 'a healthy sample breaks the streak',
      );
      native(a, recovered: true);
      expect(
        a.audioReserve,
        isTrue,
        reason: 'repeated decoded discards show the floor still harms audio',
      );
    },
  );
  test('ongoing decoded catch-up cannot resume paused video', () {
    final a = direct(level: 4);
    native(a, recovered: true);
    native(a, recovered: true);
    native(a, recovered: true);
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter + 2; i++) {
      native(a, recovered: true);
      expect(a.audioReserve, isTrue);
    }
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a);
    }
    expect(a.audioReserve, isFalse);
  });

  test('subthreshold measured audio damage releases only the sparse trial', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.audioReserve, isTrue);
    for (var i = 1; i <= CallBitrateAdapter.probeResumeAfter; i++) {
      native(
        a,
        recovered: true,
        stats: {
          ...healthy(),
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_report_us': 0,
          'audio_local_concealment_report_us': i,
          'audio_peer_concealment_report_us': i,
        },
      );
      expect(a.audioReserve, i < CallBitrateAdapter.probeResumeAfter);
    }
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
    for (var i = 4; i <= 30; i++) {
      native(
        a,
        recovered: true,
        stats: {
          ...healthy(),
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_report_us': 0,
          'audio_local_concealment_report_us': i,
          'audio_peer_concealment_report_us': i,
          'video_tx_frames': i,
        },
      );
      expect(a.audioReserve, isFalse);
      expect(
        a.acknowledgedTarget!.maxFps,
        1,
        reason: 'small damage still holds growth',
      );
    }
  });

  test('partial duration support cannot clear opposite audio damage', () {
    for (final supported in ['local', 'peer']) {
      final a = direct(level: 4);
      native(a, peerDelay: 300);
      native(a, peerDelay: 300);
      for (var i = 1; i <= 10; i++) {
        native(
          a,
          recovered: true,
          stats: {
            ...healthy(),
            'audio_soft_loss_duration_supported': supported == 'local' ? 1 : 0,
            'audio_peer_soft_loss_duration_supported': supported == 'peer'
                ? 1
                : 0,
            'audio_local_soft_loss_report_us': 0,
            'audio_peer_soft_loss_report_us': 0,
            'audio_local_concealment_report_us': i,
            'audio_peer_concealment_report_us': i,
          },
        );
        expect(a.audioReserve, isTrue, reason: supported);
      }
    }
  });

  test(
    'qualified damage cannot clear a sparse pause with duration support',
    () {
      for (final incoming in [false, true]) {
        final a = direct(level: 4);
        native(a, peerDelay: 300);
        native(a, peerDelay: 300);
        for (var i = 1; i <= 10; i++) {
          native(
            a,
            stats: {
              ...healthy(),
              'audio_soft_loss_duration_supported': 1,
              'audio_peer_soft_loss_duration_supported': 1,
              'audio_local_soft_loss_report_us': incoming ? i : 0,
              'audio_peer_soft_loss_report_us': incoming ? 0 : i,
            },
          );
          expect(a.audioReserve, isTrue, reason: 'incoming=$incoming');
        }
      }
    },
  );

  test(
    'a burst of soft audio recovery gives each reduced video rung a trial',
    () {
      final a = direct();
      native(a, recovered: true);
      native(a, recovered: true);
      expect(a.level, 2);
      for (var second = 3; second < 8; second++) {
        native(a, recovered: true);
        expect(a.level, 2, reason: 'a short burst must not cascade to one fps');
        expect(a.audioReserve, isFalse);
      }
      native(a, recovered: true);
      expect(
        a.level,
        4,
        reason: 'continued damage still reduces video further',
      );
      expect(a.audioReserve, isFalse);
      native(a, recovered: true);
      expect(a.audioReserve, isFalse);
      native(a, recovered: true);
      expect(
        a.audioReserve,
        isTrue,
        reason: 'damage at the applied floor still pauses video',
      );
    },
  );

  test(
    'opposite-direction soft events cannot double-cut the same video trial',
    () {
      final a = direct();
      native(a, recovered: true);
      native(a, recovered: true);
      expect(a.level, 2);
      native(
        a,
        send: false,
        stats: {...healthy(), 'audio_local_concealment_report_us': 100},
      );
      native(
        a,
        send: false,
        stats: {...healthy(), 'audio_local_concealment_report_us': 200},
      );
      expect(a.level, 2);
      expect(a.audioReserve, isFalse);
    },
  );

  test('hard audio loss bypasses the soft video trial immediately', () {
    final a = direct();
    native(a, recovered: true);
    native(a, recovered: true);
    expect(a.level, 2);
    native(a, stats: {...healthy(), 'audio_loss_report_us': 100});
    expect(a.level, 4);
    native(a, stats: {...healthy(), 'audio_loss_report_us': 200});
    native(a, stats: {...healthy(), 'audio_loss_report_us': 300});
    expect(a.audioReserve, isTrue);
  });

  test('a capped buffer bypasses the soft video trial', () {
    final a = direct();
    native(a, recovered: true);
    native(a, recovered: true);
    expect(a.level, 2);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.level, 4);
  });
  test(
    'an explicit unknown incoming age cannot cut video using buffer stats',
    () {
      final a = direct();
      void sample(int age, int delay) => native(
        a,
        stats: {
          ...healthy(),
          'audio_rx_native_age_ms': age,
          'audio_delay_ms': delay,
          'audio_jb_target_ms': 500,
        },
      );

      sample(20, 520);
      expect(a.audioBufferPressure, isFalse);
      for (var i = 0; i < 4; i++) {
        sample(-1, 720);
      }
      expect(a.audioBufferPressure, isFalse);
      expect(a.level, 0);
      expect(a.audioReserve, isFalse);

      sample(20, 720);
      expect(a.level, 0);
      sample(20, 720);
      expect(a.audioBufferPressure, isTrue);
      expect(a.level, 2);
    },
  );

  test('healthy decoded audio retries one fps before another small trim', () {
    final a = direct(level: 4);
    var frames = 1;
    while (!a.audioReserve && frames <= 8) {
      native(
        a,
        recovered: true,
        stats: {...healthy(), 'video_tx_frames': frames++},
      );
    }
    expect(a.audioReserve, isTrue);
    // The stand showed another small trim after six healthy seconds. A
    // twelve-second hold never let this sender try its floor in that gap.
    for (var i = 0; i < 2; i++) {
      native(a, stats: {...healthy(), 'video_tx_frames': frames});
      expect(a.audioReserve, isTrue);
    }
    native(a, stats: {...healthy(), 'video_tx_frames': frames});
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1.0);
    expect(a.atFloor, isTrue);
    // Resuming the floor is separate from earning a larger video budget.
    for (var i = 0; i < 11; i++) {
      native(a, stats: {...healthy(), 'video_tx_frames': ++frames});
      expect(a.atFloor, isTrue);
    }
    native(a, stats: {...healthy(), 'video_tx_frames': ++frames});
    expect(a.level, 3);
  });

  test('expired RTP age cannot make a filled reserve look overloaded', () {
    final a = direct();
    void sample(int age, int delay) => native(
      a,
      stats: {
        ...healthy(),
        'audio_rx_native_age_ms': age,
        'audio_delay_ms': delay,
        'audio_jb_target_ms': 500,
      },
    );

    sample(400, 520); // Ordinary Opus DTX gap.
    expect(a.audioBufferPressure, isFalse);
    sample(1000, 0); // Measured gap. Playout has drained.
    expect(a.audioBufferPressure, isFalse);
    sample(3001, 520);
    expect(a.audioBufferPressure, isFalse);
    sample(4001, 520);
    expect(a.level, 0);
    expect(a.audioReserve, isFalse);

    sample(5001, 720);
    expect(a.audioBufferPressure, isTrue);
    sample(6001, 720);
    expect(a.level, 2);
  });

  test(
    'fresh local discards need actual floor frames but not a new peer report',
    () {
      final a = direct(level: 4);
      for (var i = 0; i < 5; i++) {
        native(
          a,
          peerSequence: 1,
          recovered: true,
          stats: {...healthy(), 'video_tx_frames': 1},
        );
      }
      expect(a.audioReserve, isFalse);
      native(
        a,
        peerSequence: 1,
        recovered: true,
        stats: {...healthy(), 'video_tx_frames': 2},
      );
      expect(a.audioReserve, isFalse);
      native(
        a,
        peerSequence: 1,
        recovered: true,
        stats: {...healthy(), 'video_tx_frames': 3},
      );
      expect(
        a.audioReserve,
        isFalse,
        reason: 'first proven failed floor sample',
      );
      native(
        a,
        peerSequence: 1,
        recovered: true,
        stats: {...healthy(), 'video_tx_frames': 4},
      );
      expect(a.audioReserve, isTrue);
    },
  );
  test(
    'fresh audio interruptions reduce video, then protect a failing floor',
    () {
      final a = direct();
      native(a, interrupted: true);
      expect(a.level, 2);
      native(a, interrupted: true);
      expect(a.level, 4);
      native(a, interrupted: true);
      native(a, interrupted: true);
      expect(a.audioReserve, isTrue);
    },
  );
  test('RTP loss while camera is off is not a new video failure on resume', () {
    final a = direct();
    native(a, stats: {...healthy(), 'video_tx_rtp_drops': 0}, video: false);
    native(a, stats: {...healthy(), 'video_tx_rtp_drops': 10}, video: false);
    native(a, stats: {...healthy(), 'video_tx_rtp_drops': 10});
    expect(a.level, 0);
  });

  test('growth is measured independently for the two audio directions', () {
    final a = direct();
    for (var i = 0; i < 10; i++) {
      native(
        a,
        stats: {...healthy(), 'audio_delay_ms': 240 - i * 20},
        peerDelay: 20 + i * 20,
        peerSequence: i,
      );
    }
    expect(a.level, 2);
  });

  test('a recovered peer buffer cannot cut video using an older rise', () {
    final a = direct();
    final delays = [52, 52, 52, 90, 93, 73, 73];
    for (var i = 0; i < delays.length; i++) {
      native(a, peerDelay: delays[i], peerSequence: i);
    }
    expect(a.level, 0);
    expect(a.audioReserve, isFalse);
  });

  test('a draining audio sample cannot falsely fail the one-fps trial', () {
    final a = direct(level: 4);
    for (final delay in [80, 80, 88, 101, 128, 110, 130]) {
      native(
        a,
        stats: {...healthy(), 'audio_delay_ms': delay},
        peerDelay: 123,
        currentPeerDelay: 123,
        peerSequence: 1,
      );
    }
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1.0);
    expect(
      a.audioBufferPressure,
      isFalse,
      reason: 'a brief subsequent rise still needs confirmation',
    );
  });

  for (final level in [0, 4]) {
    test('a capped peer report is counted once at video level $level', () {
      final a = direct(level: level);
      var frames = 0;
      void sample(int sequence, int delay) => native(
        a,
        stats: {...healthy(), 'video_tx_frames': ++frames},
        peerDelay: delay,
        currentPeerDelay: delay,
        peerTargetDelay: 500,
        peerSequence: sequence,
        peerBufferGrowing: false,
      );

      for (var i = 0; i < 3; i++) {
        sample(1, 520);
      }
      sample(2, 720);
      expect(a.audioBufferPressure, isTrue);
      for (var i = 0; i < 4; i++) {
        sample(2, 720);
      }
      expect(a.level, level);
      expect(a.audioReserve, isFalse);

      sample(3, 520);
      expect(a.audioBufferPressure, isFalse);
      sample(4, 720);
      expect(a.level, level);
      expect(a.audioReserve, isFalse);
      sample(5, 720);
      expect(a.level, level == 0 ? 2 : level);
      expect(a.audioReserve, level == 4);
    });

    test('cached peer growth cannot repeat a video cut at level $level', () {
      final a = direct(level: level);
      var frames = 0;
      void sample(int sequence, int delay) => native(
        a,
        stats: {...healthy(), 'video_tx_frames': ++frames},
        peerDelay: delay,
        peerSequence: sequence,
      );
      for (var i = 0; i < 6; i++) {
        sample(i, 60);
      }
      for (var n = 0; n < 9; n++) {
        sample(6 + n, 20 + n * 20);
      }
      expect(a.audioBufferPressure, isTrue);
      for (var i = 0; i < 5; i++) {
        sample(14, 180);
      }
      expect(a.audioBufferPressure, isTrue, reason: 'pressure is retained');
      expect(a.level, level, reason: 'one report is not several bad samples');
      expect(a.audioReserve, isFalse);
      expect(a.videoAdvice, CallVideoAdvice.keep);
      sample(15, 200);
      if (level == 0) {
        expect(
          a.level,
          2,
          reason: 'a fresh growth sample still cuts two rungs',
        );
      } else {
        expect(
          a.audioReserve,
          isTrue,
          reason: 'fresh failure of the floor pauses',
        );
      }
    });
  }

  test('fresh local growth still pauses with a cached healthy peer', () {
    final a = direct(level: 4);
    for (final delay in [20, 40, 60, 80, 100, 120, 140, 160, 180, 200]) {
      native(
        a,
        stats: {...healthy(), 'audio_delay_ms': delay},
        peerSequence: 1,
      );
    }
    expect(a.audioReserve, isTrue);
  });

  test('pre-floor growth cannot prove the new one-fps trial failed', () {
    final a = direct();
    var frames = 0;
    var sequence = 0;
    void tick(int delay, {bool growing = true}) {
      apply(a);
      a.onNativeStats(
        {...healthy(), 'video_tx_frames': ++frames},
        receiveAudioExpected: true,
        requireAudioReceivePlayout: true,
        requirePeerAudioPlayout: true,
        peerAudioDelayMs: delay,
        peerCurrentAudioDelayMs: delay,
        peerAudioSampleSequence: ++sequence,
        peerAudioBufferGrowing: growing,
      );
      apply(a);
    }

    // The peer's six-sample trend still includes the higher sending rungs.
    for (final delay in [20, 40, 60, 80, 100, 120, 140]) {
      tick(delay);
    }
    expect(a.atFloor, isTrue);
    expect(a.audioReserve, isFalse);
    for (final delay in [110, 120, 120]) {
      tick(delay);
    }
    expect(
      a.audioBufferPressure,
      isTrue,
      reason: 'the old growth verdict still prevents a larger video budget',
    );
    expect(
      a.audioReserve,
      isFalse,
      reason: 'the trial needs its own window, not a higher-rung verdict',
    );
    expect(a.videoAdvice, CallVideoAdvice.keep);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      tick(120, growing: false);
    }
    expect(a.audioReserve, isFalse);
    expect(a.level, 3);
  });

  test(
    'bounded healthy audio can resume only a probe despite a growth verdict',
    () {
      final a = direct(level: 4);
      native(a, peerDelay: 300);
      native(a, peerDelay: 300);
      expect(a.audioReserve, isTrue);
      var sequence = 0;
      var frames = 0;
      void tick({required bool paused}) {
        apply(a);
        a.onNativeStats(
          {
            ...healthy(),
            'audio_delay_ms': 90,
            'video_tx_frames': paused ? frames : ++frames,
          },
          receiveAudioExpected: true,
          requireAudioReceivePlayout: true,
          requirePeerAudioPlayout: true,
          peerAudioDelayMs: 100,
          peerCurrentAudioDelayMs: 100,
          peerAudioSampleSequence: ++sequence,
          peerAudioBufferGrowing: true,
        );
        apply(a);
      }

      for (var i = 0; i < CallBitrateAdapter.probeResumeAfter - 1; i++) {
        tick(paused: true);
        expect(a.audioReserve, isTrue);
      }
      tick(paused: true);
      expect(a.audioReserve, isFalse);
      expect(a.target.maxFps, 1);
      for (var i = 0; i < 30; i++) {
        tick(paused: false);
        expect(a.audioReserve, isFalse);
        expect(
          a.level,
          4,
          reason: 'the growth verdict still forbids a larger video budget',
        );
      }
    },
  );

  for (final direction in ['local', 'peer']) {
    test('a filled $direction jitter reserve carries into the floor trial', () {
      final a = direct(level: 2);
      var sequence = 0;
      void tick(int delay) => native(
        a,
        stats: {
          ...healthy(),
          'video_tx_frames': ++sequence,
          if (direction == 'local') 'audio_delay_ms': delay,
          if (direction == 'local') 'audio_jb_target_ms': 500,
        },
        peerDelay: direction == 'peer' ? delay : 60,
        currentPeerDelay: direction == 'peer' ? delay : 60,
        peerTargetDelay: direction == 'peer' ? 500 : null,
        peerSequence: sequence,
      );

      // Raw delay is growing while higher rungs are still active. It stays
      // below the emergency ceiling once accounting for the actual reserve.
      for (var delay = 430; delay <= 592; delay += 18) {
        tick(delay);
      }
      expect(a.atFloor, isTrue);
      for (final delay in [610, 628, 646]) {
        tick(delay);
        expect(a.audioBufferPressure, isTrue);
        expect(a.audioReserve, isFalse, reason: 'floor has just started');
      }
      for (var i = 0; i < 10; i++) {
        tick(520);
        expect(a.audioReserve, isFalse);
      }

      for (var i = 0; i < CallBitrateAdapter.degradeAfter; i++) {
        tick(720);
      }
      expect(a.audioReserve, isTrue, reason: 'excess delay still pauses video');
    });

    test('new $direction growth during the floor trial still pauses video', () {
      final a = direct(level: 4);
      var frames = 0;
      var sequence = 0;
      void tick(int delay, {bool growing = false}) {
        apply(a);
        a.onNativeStats(
          {
            ...healthy(),
            'video_tx_frames': ++frames,
            'audio_delay_ms': direction == 'local' ? delay : 60,
          },
          receiveAudioExpected: true,
          requireAudioReceivePlayout: true,
          requirePeerAudioPlayout: true,
          peerAudioDelayMs: direction == 'peer' ? delay : 60,
          peerCurrentAudioDelayMs: direction == 'peer' ? delay : 60,
          peerAudioSampleSequence: ++sequence,
          peerAudioBufferGrowing: direction == 'peer' && growing,
        );
        apply(a);
      }

      for (var i = 0; i < 4; i++) {
        tick(60);
      }
      expect(a.atFloor, isTrue);
      for (final delay in [
        20,
        40,
        60,
        80,
        100,
        120,
        140,
        160,
        180,
        200,
        220,
        240,
      ]) {
        tick(delay, growing: true);
      }
      expect(
        a.audioReserve,
        isTrue,
        reason: 'confirmed trial-only growth protects audio below the ceiling',
      );
    });
  }

  test(
    'startup counts healthy local video samples and one new peer report per rung',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      var frames = 0;
      void tick(int sequence) => native(
        a,
        peerSequence: sequence,
        stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': ++frames},
      );

      // Health is measured every second; peer reports arrive every five.
      for (var second = 0; second < 5; second++) {
        tick(10);
        expect(a.level, 4, reason: 'a cached report cannot confirm startup');
      }
      tick(11);
      expect(
        a.level,
        3,
        reason: 'one new report confirms the already measured healthy period',
      );
      final firstRung = a.target;
      for (var second = 0; second < 45; second++) {
        tick(11);
        expect(a.level, 3, reason: 'the same report cannot fund another rung');
      }
      expect(a.acknowledgedTarget, firstRung);
      tick(12);
      expect(
        a.level,
        2,
        reason: 'a new report confirms the applied first rung',
      );
    },
  );

  test(
    'a new peer report cannot skip the healthy startup observation period',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      var frames = 0;
      void tick(int sequence) => native(
        a,
        peerSequence: sequence,
        stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': ++frames},
      );
      tick(10);
      tick(11);
      expect(
        a.level,
        4,
        reason: 'a fresh report is not three healthy measurements',
      );
      tick(11);
      expect(a.level, 3, reason: 'the new report confirms the measured period');
    },
  );

  test('a marginal RTT hold preserves the measured pending video ramp', () {
    final a = direct(level: 3);
    var frames = 0, sequence = 0;
    void tick(int rtt) => native(
      a,
      peerSequence: ++sequence,
      stats: {...healthy(), 'rtt_ms': rtt, 'video_tx_frames': ++frames},
    );
    for (var second = 0; second < CallBitrateAdapter.recoverAfter; second++) {
      tick(13);
    }
    expect(a.level, 2);
    final before = a.acknowledgedTarget!;
    expect(
      before,
      isNot(a.target),
      reason: 'a measured native ramp is pending',
    );
    // Replay the observed 156 ms RTT against a 13 ms baseline. Both audio
    // buffers remain at 60 ms, without loss or receive gaps.
    for (var second = 0; second < 5; second++) {
      tick(156);
      expect(
        a.acknowledgedTarget,
        before,
        reason: 'the RTT hold earns no growth',
      );
      expect(a.level, 2);
    }
    tick(13);
    final resumed = a.acknowledgedTarget!;
    expect(
      resumed.maxBitrateKbps,
      greaterThan(before.maxBitrateKbps),
      reason: 'a cleared RTT hold needs no extra twelve-sample recovery',
    );
    expect(
      resumed.maxBitrateKbps,
      lessThanOrEqualTo((before.maxBitrateKbps * 1.1).floor()),
    );
    expect(resumed.maxFps, lessThanOrEqualTo(before.maxFps + 1));
  });

  for (final failure in [
    'congested RTT',
    'missing peer',
    'audio buffer',
    'source pressure',
    'stalled worker',
    'audio packet drop',
  ]) {
    test('RTT grace cannot bypass $failure', () {
      final a = direct(level: 3);
      var frames = 0, sequence = 0;
      void tick({bool failing = false, bool marginal = false}) {
        apply(a);
        a.onNativeStats(
          {
            ...healthy(),
            'rtt_ms': !failing
                ? (marginal ? 156 : 13)
                : failure == 'congested RTT'
                ? 170
                : 156,
            'video_tx_frames': ++frames,
            if (failing && failure == 'audio buffer') 'audio_delay_ms': 200,
            if (failing && failure == 'stalled worker') 'worker_stalled': 1,
            if (failing && failure == 'audio packet drop')
              'audio_tx_rtp_drops': 1,
          },
          sampledAt: nextTime(a),
          sourceBudgetPressured: failing && failure == 'source pressure',
          receiveAudioExpected: true,
          requireAudioReceivePlayout: true,
          requirePeerAudioPlayout: true,
          peerAudioDelayMs: failing && failure == 'missing peer' ? null : 60,
          peerAudioSampleSequence: ++sequence,
        );
        apply(a);
      }

      for (var second = 0; second < CallBitrateAdapter.recoverAfter; second++) {
        tick();
      }
      expect(a.level, 2);
      final before = a.acknowledgedTarget!;
      tick(failing: true);
      expect(
        (a.bufferDiagnostics['latest'] as Map)['rtt_growth_hold'],
        isNot(true),
      );
      // Later healthy playout during an RTT hold cannot erase a recovery
      // debt already established by this failure.
      tick(marginal: true);
      tick();
      expect(
        a.acknowledgedTarget!.maxBitrateKbps,
        lessThanOrEqualTo(before.maxBitrateKbps),
      );
      expect(a.acknowledgedTarget!.maxFps, lessThanOrEqualTo(before.maxFps));
    });
  }

  test(
    'healthy startup quickly leaves one fps and recovers through bounded steps',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      var frames = 0;
      for (var i = 0; i < 90; i++) {
        native(
          a,
          stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': ++frames},
        );
        final actual = a.targetForStart;
        if (i == 3) expect(actual.maxFps, greaterThan(1));
        if (i == 29) expect(actual.maxFps, greaterThanOrEqualTo(6));
      }
      expect(a.target, (maxBitrateKbps: 900, maxFps: 30.0));
      expect(a.targetForStart, a.target);
    },
  );

  for (final fps in [30, 60]) {
    test(
      'healthy $fps fps startup funds frames and reaches full output in 40s',
      () {
        final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: fps);
        apply(a);
        var before = a.acknowledgedTarget!;
        for (var second = 1; second <= 40; second++) {
          native(
            a,
            // The reference call exchanges peer reports every five seconds.
            peerSequence: 10 + second ~/ 5,
            stats: {...healthy(), 'rtt_ms': 10, 'video_tx_frames': second},
          );
          final output = a.acknowledgedTarget!;
          expect(output.maxFps - before.maxFps, lessThanOrEqualTo(fps / 10));
          expect(
            output.maxBitrateKbps - before.maxBitrateKbps,
            lessThanOrEqualTo(90),
          );
          expect(
            output.maxBitrateKbps,
            greaterThanOrEqualTo((900 * output.maxFps / fps).floor()),
            reason: 'increasing cadence must fund the additional frames',
          );
          before = output;
        }
        expect(a.acknowledgedTarget, (
          maxBitrateKbps: 900,
          maxFps: fps.toDouble(),
        ));
      },
    );
  }

  for (final hold in ['RTT', 'local playout', 'peer playout']) {
    test('startup uses the ordinary ramp with higher $hold', () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
      var second = 0;
      void tick({bool held = false}) => native(
        a,
        peerSequence: ++second,
        peerDelay: held && hold == 'peer playout' ? 120 : 60,
        stats: {
          ...healthy(),
          'rtt_ms': held && hold == 'RTT' ? 80 : 10,
          'audio_delay_ms': held && hold == 'local playout' ? 120 : 60,
          'video_tx_frames': second,
        },
      );
      for (var i = 0; i < 4; i++) {
        tick();
      }
      final before = a.acknowledgedTarget!;
      tick(held: true);
      final after = a.acknowledgedTarget!;
      expect(after.maxFps, lessThanOrEqualTo(before.maxFps + 1));
      expect(
        after.maxBitrateKbps,
        lessThanOrEqualTo((before.maxBitrateKbps * 1.1).floor()),
      );
    });
  }

  test('legacy startup retains integer cadence and the ordinary byte ramp', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      supportsLowRateVideo: false,
    );
    apply(a);
    var before = a.acknowledgedTarget!;
    for (var second = 1; second <= 40; second++) {
      native(
        a,
        peerSequence: second,
        stats: {...healthy(), 'rtt_ms': 10, 'video_tx_frames': second},
      );
      final after = a.acknowledgedTarget!;
      expect(after.maxFps, after.maxFps.roundToDouble());
      expect(after.maxFps, lessThanOrEqualTo(before.maxFps + 1));
      expect(
        after.maxBitrateKbps,
        lessThanOrEqualTo((before.maxBitrateKbps * 1.1).floor()),
      );
      before = after;
    }
  });

  test('busy startup and repeated application cannot spend extra growth', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
    for (var second = 1; second <= 3; second++) {
      native(
        a,
        peerSequence: second,
        stats: {...healthy(), 'rtt_ms': 10, 'video_tx_frames': second},
      );
    }
    final before = a.acknowledgedTarget;
    a.onNativeStats(
      {...healthy(), 'rtt_ms': 10, 'video_tx_frames': 4},
      sampledAt: nextTime(a),
      receiveAudioExpected: true,
      requireAudioReceivePlayout: true,
      requirePeerAudioPlayout: true,
      peerAudioDelayMs: 60,
      peerAudioSampleSequence: 4,
    );
    ({int maxBitrateKbps, double maxFps})? rejected;
    expect(
      a.applyPendingTarget((v) {
        rejected = v;
        return false;
      }),
      isFalse,
    );
    expect(a.acknowledgedTarget, before);
    expect(
      a.applyPendingTarget((v) {
        expect(v, rejected);
        return true;
      }),
      isTrue,
    );
    final accepted = a.acknowledgedTarget;
    expect(accepted, isNot(before));
    expect(a.applyPendingTarget((_) => throw StateError('extra step')), isNull);
    expect(a.acknowledgedTarget, accepted);
  });

  for (final startup in [false, true]) {
    test(
      'cached peer audio cannot earn ${startup ? 'startup' : 'normal'} video growth',
      () {
        final a = CallBitrateAdapter(
          baseBitrateKbps: 900,
          baseFps: 30,
          initialLevel: startup ? null : 3,
        );
        final initialLevel = a.level;
        var frames = 0;
        void tick(int sequence) => native(
          a,
          peerSequence: sequence,
          stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': ++frames},
        );

        tick(10);
        for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
          tick(10);
        }
        tick(9);
        expect(
          a.level,
          initialLevel,
          reason: 'polling a cached or older report is not new audio evidence',
        );

        if (!startup) {
          tick(11);
          expect(
            a.level,
            initialLevel - 1,
            reason: 'a new report confirms the existing healthy period',
          );
          for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
            tick(11);
          }
          expect(
            a.level,
            initialLevel - 1,
            reason: 'one report cannot confirm two budget increases',
          );
          tick(12);
          expect(
            a.level,
            initialLevel - 1,
            reason: 'unapplied ramp steps do not bank another recovery rung',
          );
          for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
            tick(12);
          }
          tick(13);
          expect(
            a.level,
            initialLevel - 2,
            reason: 'a fresh report confirms healthy traffic after the ramp',
          );
          return;
        }
        final reports = CallBitrateAdapter.startupRecoverAfter;
        for (var i = 1; i < reports; i++) {
          tick(10 + i);
          // Real peer reports arrive less frequently than local stats polls.
          // Healthy cached polls must not erase the fresh-report streak either.
          if (i < reports - 1) tick(10 + i);
        }
        expect(
          a.level,
          initialLevel - 1,
          reason: 'distinct healthy reports still permit video growth',
        );
      },
    );
  }

  test(
    'a fresh peer report during a short hold confirms recovery after it drains',
    () {
      final a = direct(level: 2);
      var frames = 0;
      void tick(int sequence, {bool event = false}) => native(
        a,
        peerSequence: sequence,
        stats: {
          ...healthy(),
          'video_tx_frames': ++frames,
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_report_us': 0,
          'audio_peer_concealment_report_us': event ? 100 : 0,
        },
      );
      tick(10);
      for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
        tick(10);
      }
      expect(a.level, 2, reason: 'one cached report cannot establish recovery');
      tick(12, event: true);
      for (var i = 0; i < 2; i++) {
        tick(12);
        expect(
          a.level,
          2,
          reason: 'the original three-second hold remains effective',
        );
      }
      tick(11);
      expect(a.level, 2, reason: 'an older report cannot confirm growth');
      tick(12);
      expect(
        a.level,
        1,
        reason:
            'a current distinct report and earned healthy time survive the short hold',
      );
      for (var i = 0; i < 60; i++) {
        tick(12);
      }
      expect(
        a.level,
        1,
        reason: 'one report cannot confirm a second promotion',
      );
    },
  );

  for (final startup in [false, true]) {
    for (final restartedSequence in [false, true]) {
      test(
        '${startup ? 'startup' : 'normal'} growth remeasures a replacement engine with ${restartedSequence ? 'restarted' : 'continuing'} peer sequence',
        () {
          final a = CallBitrateAdapter(
            baseBitrateKbps: 900,
            baseFps: 30,
            initialLevel: startup ? null : 3,
          );
          final initialLevel = a.level;
          final reports = startup
              ? CallBitrateAdapter.startupRecoverAfter
              : CallBitrateAdapter.recoverAfter;
          var frames = 0;
          void tick(int sequence) => native(
            a,
            peerSequence: sequence,
            stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': ++frames},
          );

          for (var i = 0; i < reports - 1; i++) {
            tick(100 + i);
          }
          expect(a.level, initialLevel);
          a.invalidateAppliedState();
          final first = restartedSequence ? 1 : 300;
          tick(first);
          expect(
            a.level,
            initialLevel,
            reason: 'old engine health cannot earn the new engine an upshift',
          );
          for (var i = 1; i < reports; i++) {
            tick(first + i);
          }
          expect(
            a.level,
            initialLevel - 1,
            reason: 'new engine reports establish their own healthy streak',
          );
        },
      );
    }
  }

  test('startup needs consecutive fresh low delay measurements', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    var frames = 0;
    void tick({int? peer = 60}) => native(
      a,
      peerDelay: peer,
      stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': ++frames},
    );
    tick();
    tick();
    tick(peer: null);
    tick();
    tick();
    expect(a.level, 4);
    tick();
    expect(a.level, 3);
  });

  test(
    'a relative RTT warning remeasures healthy startup without retiring it',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      var frames = 0, sequence = 0;
      void tick(int rtt) => native(
        a,
        peerSequence: ++sequence,
        stats: {...healthy(), 'rtt_ms': rtt, 'video_tx_frames': ++frames},
      );
      tick(16);
      final floor = a.acknowledgedTarget;
      tick(200);
      expect(a.level, 4);
      expect(
        a.acknowledgedTarget,
        floor,
        reason: 'a warning earns no video growth',
      );
      // The warning must reset startup credit, then let a newly measured
      // healthy period and a new peer report earn the bounded first step.
      tick(16);
      tick(16);
      expect(a.level, 4);
      tick(16);
      expect(
        a.level,
        3,
        reason: 'RTT alone cannot permanently retire measured healthy startup',
      );
    },
  );

  for (final failure in [
    'absolute RTT',
    'loss',
    'buffer',
    'missing peer',
    'source pressure',
    'legacy peer',
  ]) {
    test('a relative RTT warning cannot bypass $failure during startup', () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      var frames = 0, sequence = 0;
      void tick({bool failing = false}) {
        apply(a);
        a.onNativeStats(
          {
            ...healthy(),
            'rtt_ms': !failing
                ? 16
                : failure == 'absolute RTT'
                ? 400
                : 200,
            'video_tx_frames': ++frames,
            if (failing && failure == 'loss') 'tx_loss_pct': 8,
            if (failing && failure == 'buffer') 'audio_delay_ms': 200,
          },
          sampledAt: nextTime(a),
          sourceBudgetPressured: failing && failure == 'source pressure',
          receiveAudioExpected: true,
          requireAudioReceivePlayout: true,
          requirePeerAudioPlayout: !(failing && failure == 'legacy peer'),
          peerAudioDelayMs: failing && failure == 'missing peer' ? null : 60,
          peerAudioSampleSequence: ++sequence,
        );
        apply(a);
      }

      tick();
      tick(failing: true);
      expect(
        (a.bufferDiagnostics['latest'] as Map)['relative_rtt_warning'],
        isNot(true),
      );
      for (var n = 0; n < CallBitrateAdapter.startupRecoverAfter; n++) {
        tick();
      }
      expect(
        a.level,
        4,
        reason: 'the RTT exception cannot restore fast startup after $failure',
      );
    });
  }

  test(
    'a relative RTT warning still remeasures an already pending native ramp',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      var frames = 0, sequence = 0;
      void tick(int rtt) => native(
        a,
        peerSequence: ++sequence,
        stats: {...healthy(), 'rtt_ms': rtt, 'video_tx_frames': ++frames},
      );
      for (var n = 0; n < CallBitrateAdapter.startupRecoverAfter; n++) {
        tick(16);
      }
      expect(a.level, 3);
      final before = a.acknowledgedTarget!;
      expect(before, isNot(a.target));
      tick(200);
      expect(a.acknowledgedTarget, before);
      for (var n = 0; n < CallBitrateAdapter.recoverAfter - 1; n++) {
        tick(16);
        expect(
          a.acknowledgedTarget,
          before,
          reason: 'a relative warning resets the pending-ramp credit',
        );
      }
      tick(16);
      expect(
        a.acknowledgedTarget!.maxBitrateKbps,
        greaterThan(before.maxBitrateKbps),
      );
      expect(
        a.acknowledgedTarget!.maxFps,
        lessThanOrEqualTo(before.maxFps + 1),
      );
    },
  );

  test('measured startup congestion retains slow recovery afterward', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    native(
      a,
      stats: {
        ...healthy(),
        'rtt_ms': 40,
        'tx_loss_pct': 8,
        'video_tx_frames': 1,
      },
    );
    for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
      native(a, stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': i + 2});
    }
    expect(a.level, 4);
    native(a, stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': 20});
    expect(a.level, 3);
  });

  test(
    'higher playout latency cannot accelerate startup on a low RTT link',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
      for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
        native(
          a,
          peerDelay: 140,
          stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': i + 1},
        );
      }
      expect(a.level, 4);
      native(
        a,
        peerDelay: 140,
        stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': 20},
      );
      expect(a.level, 3);
    },
  );

  test(
    'restored video policy retains slow recovery even on a healthy link',
    () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 30,
        initialLevel: 3,
      );
      for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
        native(
          a,
          stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': i + 1},
        );
      }
      expect(a.level, 3);
      native(a, stats: {...healthy(), 'rtt_ms': 40, 'video_tx_frames': 20});
      expect(a.level, 2);
    },
  );

  test('decreasing cadence cannot enlarge the mean frame byte budget', () {
    for (final fps in [15, 30, 60]) {
      for (var level = 0; level < CallBitrateAdapter.ladder.length; level++) {
        final a = CallBitrateAdapter(
          baseBitrateKbps: 900,
          baseFps: fps,
          initialLevel: level,
        );
        final t = a.target;
        expect(t.maxBitrateKbps / t.maxFps, lessThanOrEqualTo(900 / fps));
        expect(t.maxFps, greaterThanOrEqualTo(1));
      }
    }
  });

  test(
    'a healthy capped camera can use its full byte budget at 30 fps',
    () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 60,
        videoFpsCeiling: 30,
        initialLevel: 1,
      );
      // Do not make an unqualified direct startup more aggressive.
      expect(a.target, (maxBitrateKbps: 450, maxFps: 30.0));
      good(a, CallBitrateAdapter.recoverAfter);
      expect(a.level, 0);
      expect(a.target, (maxBitrateKbps: 900, maxFps: 30.0));
      // Congestion-driven cadence reductions retain the old burst limit.
      poor(a, 2);
      expect(a.target, (maxBitrateKbps: 225, maxFps: 15.0));
    },
  );

  test('sparse relay cadence does not retain a 270-kbit burst budget', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 15,
      initialLevel: 3,
    );
    expect(a.target, (maxBitrateKbps: 90, maxFps: 1.5));
    final full = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 15,
      initialLevel: 0,
    );
    expect(full.target, (maxBitrateKbps: 900, maxFps: 15.0));
  });

  test('audio-only measurements cannot earn a larger video source', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    for (var i = 0; i < 120; i++) {
      native(a, video: false);
    }
    expect(a.target, (maxBitrateKbps: 30, maxFps: 1.0));
    for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
      native(a);
    }
    expect(a.target, (maxBitrateKbps: 30, maxFps: 1.0));
    native(a);
    expect(a.target, (maxBitrateKbps: 90, maxFps: 3.0));
  });

  test('turning capture off breaks an unfinished recovery streak', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 30,
      initialLevel: 3,
    );
    for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
      native(a);
    }
    for (var i = 0; i < 30; i++) {
      native(a, video: false);
    }
    expect(a.target.maxBitrateKbps, 90);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
      native(a);
    }
    expect(a.target.maxBitrateKbps, 90);
    native(a);
    expect(a.target.maxBitrateKbps, 225);
  });

  test('capture intent and historical frames cannot prove video headroom', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    for (final frames in [0, 10]) {
      for (var i = 0; i < 30; i++) {
        native(a, stats: {...healthy(), 'video_tx_frames': frames});
      }
      expect(a.target.maxBitrateKbps, 30);
    }
    for (var i = 0; i < CallBitrateAdapter.recoverAfter - 1; i++) {
      native(a, stats: {...healthy(), 'video_tx_frames': 11 + i});
    }
    expect(a.target.maxBitrateKbps, 30);
    native(a, stats: {...healthy(), 'video_tx_frames': 30});
    expect(a.target.maxBitrateKbps, 90);
  });

  test('video recovery requires frame markers admitted to transport', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    void sample(int attempts, int admitted) => native(
      a,
      stats: {
        ...healthy(),
        'video_tx_frames': attempts,
        'video_tx_admitted_frame_markers': admitted,
      },
    );

    for (var i = 0; i < 30; i++) {
      sample(i + 11, 10);
    }
    expect(a.target.maxBitrateKbps, 30);

    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      sample(41 + i, 11 + i ~/ 2);
    }
    expect(a.target.maxBitrateKbps, 90);
  });

  test('one-fps polling jitter still earns sustained video recovery', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a, stats: {...healthy(), 'video_tx_frames': 1 + i ~/ 2});
    }
    expect(a.target.maxBitrateKbps, 90);
  });

  test(
    'fresh incoming concealment cannot count toward resuming paused video',
    () {
      final a = direct();
      poor(a, 6);
      expect(a.audioReserve, isTrue);
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 100},
      );
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 100},
      );
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 100},
      );
      expect(a.audioReserve, isTrue);
      native(
        a,
        stats: {...healthy(), 'audio_local_concealment_report_us': 100},
      );
      expect(a.audioReserve, isFalse);
    },
  );

  test('healthy audio releases a protection pause while capture is off', () {
    for (final audioDrops in [null, 0]) {
      final a = direct();
      poor(a, 6);
      expect(a.audioReserve, isTrue);
      for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
        native(
          a,
          video: false,
          stats: {...healthy(), 'audio_tx_rtp_drops': audioDrops},
        );
      }
      expect(a.audioReserve, isFalse);
      expect(a.target, (maxBitrateKbps: 15, maxFps: 1.0));
      for (var i = 0; i < 30; i++) {
        native(a, video: false);
      }
      expect(a.target.maxBitrateKbps, 15);
    }
  });

  test('degrades two levels, trials one fps, then pauses failing audio', () {
    final a = direct();
    poor(a);
    expect(a.target, (maxBitrateKbps: 900, maxFps: 60.0));
    poor(a);
    expect(a.target, (maxBitrateKbps: 225, maxFps: 15.0));
    expect(a.audioReserve, isFalse);
    poor(a, 2);
    expect(a.target, (maxBitrateKbps: 15, maxFps: 1.0));
    expect(a.audioReserve, isFalse, reason: 'the minimum must be tried first');
    poor(a);
    expect(a.audioReserve, isFalse);
    poor(a);
    expect(a.audioReserve, isTrue);
  });

  test('recovery resumes at one fps and grows one level at a time', () {
    final a = direct();
    poor(a, 6);
    expect(a.audioReserve, isTrue);
    good(a, CallBitrateAdapter.recoverAfter - 1);
    expect(a.audioReserve, isTrue);
    good(a);
    expect(a.target, (maxBitrateKbps: 15, maxFps: 1.0));
    expect(a.audioReserve, isFalse);
    good(a, CallBitrateAdapter.recoverAfter);
    expect(a.target, (maxBitrateKbps: 90, maxFps: 6.0));
    good(a, CallBitrateAdapter.recoverAfter);
    expect(a.target, (maxBitrateKbps: 225, maxFps: 15.0));
    good(a, CallBitrateAdapter.recoverAfter);
    expect(a.target, (maxBitrateKbps: 450, maxFps: 30.0));
    good(a, CallBitrateAdapter.recoverAfter);
    expect(a.target, (maxBitrateKbps: 900, maxFps: 60.0));
  });

  test('a short burst does not cut video or earn an improvement', () {
    final a = direct();
    poor(a);
    good(a);
    expect(a.level, 0);
    poor(a, 2);
    expect(a.level, 2);
    good(a, CallBitrateAdapter.recoverAfter - 1);
    poor(a);
    good(a, CallBitrateAdapter.recoverAfter - 1);
    expect(a.level, 2);
    good(a);
    expect(a.level, 1);
  });

  for (final base in [30, 45, 150, 900]) {
    for (final fps in [1, 15, 60]) {
      test('one-fps floor and route ceiling hold for $base kbit/$fps fps', () {
        final a = CallBitrateAdapter(baseBitrateKbps: base, baseFps: fps);
        expect(a.target.maxFps, 1.0);
        for (var i = 0; i < 60; i++) {
          a.onNativeStats({'audio_feedback_reports': 0});
          expect(a.audioReserve, isFalse);
          expect(a.target.maxFps, 1.0);
        }
        for (var i = 0; i < CallBitrateAdapter.recoverAfter * 4; i++) {
          good(a);
          expect(a.target.maxBitrateKbps, inInclusiveRange(1, base));
          expect(a.target.maxFps, inInclusiveRange(1, fps));
        }
        expect(a.target.maxFps, fps.toDouble());
        expect(a.target.maxBitrateKbps, base);
      });
    }
  }

  test('unknown startup audio permits one fps without inventing health', () {
    final a = direct();
    a.prepareVideoSend(
      const {},
      requireAudioReceivePlayout: true,
      receiveAudioExpected: true,
      requirePeerAudioPlayout: true,
    );
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1.0);
    for (var i = 0; i < 60; i++) {
      native(a, stats: {'audio_feedback_reports': 0}, peerDelay: null);
    }
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1.0);
    expect(a.videoAdvice, CallVideoAdvice.keep);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a);
    }
    expect(a.level, 3);
  });

  test('stale measurements hold earned video without claiming an outage', () {
    final a = direct();
    for (var i = 0; i < 60; i++) {
      native(a, stats: {'audio_feedback_reports': 0}, peerDelay: null);
    }
    expect(a.target.maxFps, 60.0);
    expect(a.audioReserve, isFalse);
    expect(a.videoAdvice, CallVideoAdvice.keep);
  });

  test('an unmeasured RTT cannot earn growth even with a report', () {
    final a = direct(level: 4);
    for (var i = 0; i < 60; i++) {
      a.onNativeStats({'audio_feedback_reports': 1, 'rtt_ms': 0});
    }
    expect(a.level, 4);
    expect(a.audioReserve, isFalse);
  });

  for (final failure in ['receive buffer', 'peer buffer']) {
    test('$failure reduces video before pausing at the applied floor', () {
      final a = direct();
      void bad() => native(
        a,
        stats: {
          ...healthy(),
          if (failure == 'receive buffer') 'audio_delay_ms': 450,
          if (failure == 'RTP outage') 'audio_rx_native_age_ms': 1500,
        },
        peerDelay: failure == 'peer buffer' ? 450 : 60,
        interrupted: failure == 'interruption',
      );
      bad();
      expect(a.level, 0);
      bad();
      expect(a.level, 2);
      bad();
      bad();
      expect(a.level, 4);
      expect(a.target.maxFps, 1.0);
      expect(a.audioReserve, isFalse);
      bad();
      expect(a.audioReserve, isFalse);
      bad();
      expect(a.audioReserve, isTrue);
    });
  }

  test('buffer hysteresis tolerates 180ms but recovers below 160ms', () {
    final a = direct(level: 4);
    for (var i = 0; i < 20; i++) {
      native(a, stats: {...healthy(), 'audio_jb_ms': 180});
    }
    expect(a.audioReserve, isFalse);
    expect(a.level, 4, reason: 'a marginal buffer does not earn more video');
    native(a, stats: {...healthy(), 'audio_delay_ms': 53, 'audio_jb_ms': 310});
    native(a, stats: {...healthy(), 'audio_delay_ms': 53, 'audio_jb_ms': 310});
    expect(
      a.audioReserve,
      isTrue,
      reason: 'use the current buffer, not a filtered value',
    );
    for (var i = 0; i < 20; i++) {
      native(a, stats: {...healthy(), 'audio_jb_ms': 170});
    }
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a, stats: {...healthy(), 'audio_jb_ms': 150});
    }
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1.0);
  });

  test('a busy native floor cannot be counted as a completed trial', () {
    final a = direct();
    apply(a);
    for (var i = 0; i < 30; i++) {
      a.onNativeStats(
        healthy(),
        requirePeerAudioPlayout: true,
        peerAudioDelayMs: 450,
      );
      a.applyPendingTarget((_) => false);
    }
    expect(a.level, 4);
    expect(a.audioReserve, isFalse);
    a.applyPendingTarget((_) => true);
    a.onNativeStats(
      healthy(),
      requirePeerAudioPlayout: true,
      peerAudioDelayMs: 450,
    );
    expect(a.audioReserve, isFalse);
    a.onNativeStats(
      healthy(),
      requirePeerAudioPlayout: true,
      peerAudioDelayMs: 450,
    );
    expect(a.audioReserve, isTrue);
  });

  test('an old peak cannot reduce video when the current buffer recovered', () {
    final a = direct();
    for (var i = 0; i < 20; i++) {
      native(
        a,
        stats: {...healthy(), 'video_tx_frames': i + 1},
        peerDelay: 209,
        currentPeerDelay: 100,
        peerSequence: i + 1,
      );
    }
    expect(a.level, 0);
    expect(a.audioReserve, isFalse);
    expect(a.videoAdvice, CallVideoAdvice.keep);
    expect(a.target.maxFps, 60);
  });

  test('pretrial peer report cannot be reused to claim the floor failed', () {
    final a = direct();
    var frames = 0;
    void sample(int sequence) => native(
      a,
      stats: {...healthy(), 'video_tx_frames': ++frames},
      peerDelay: 300,
      currentPeerDelay: 300,
      peerSequence: sequence,
    );
    for (var sequence = 10; sequence <= 13; sequence++) {
      sample(sequence);
    }
    expect(a.atFloor, isTrue);
    for (var i = 0; i < 10; i++) {
      sample(13);
    }
    expect(a.audioReserve, isFalse);
    sample(14);
    expect(a.audioReserve, isFalse);
    sample(15);
    expect(
      a.audioReserve,
      isTrue,
      reason: 'confirmed failure after the actual trial still pauses',
    );
  });

  test(
    'busy floor application records readiness only when the budget is accepted',
    () {
      final a = direct();
      apply(a);
      void sample(int frames, int sequence) {
        a.onNativeStats(
          {...healthy(), 'video_tx_frames': frames},
          requirePeerAudioPlayout: true,
          peerAudioDelayMs: 300,
          peerCurrentAudioDelayMs: 300,
          peerAudioSampleSequence: sequence,
          requireAudioReceivePlayout: true,
          receiveAudioExpected: true,
        );
      }

      for (var i = 1; i <= 5; i++) {
        sample(i, i + 9);
        a.applyPendingTarget((_) => false);
      }
      expect(a.atFloor, isTrue);
      expect(a.audioReserve, isFalse);
      expect(a.applyPendingTarget((_) => true), isTrue);
      sample(6, 14);
      sample(7, 14);
      expect(
        a.audioReserve,
        isFalse,
        reason: 'the report arrived before successful application',
      );
      sample(8, 15);
      expect(a.audioReserve, isFalse);
      sample(9, 16);
      expect(a.audioReserve, isTrue);
    },
  );

  test('current recovery resumes and grows video despite a drained peak', () {
    final a = direct(level: 4);
    for (var i = 0; i < 6; i++) {
      native(
        a,
        stats: {...healthy(), 'video_tx_frames': i + 1},
        peerDelay: 300,
        currentPeerDelay: 300,
        peerSequence: i + 1,
      );
    }
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(
        a,
        stats: {...healthy(), 'video_tx_frames': 6},
        peerDelay: 300,
        currentPeerDelay: 100,
        peerSequence: 7 + i,
      );
    }
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1);
    for (var i = 0; i < 20; i++) {
      native(
        a,
        stats: {...healthy(), 'video_tx_frames': 7 + i},
        peerDelay: 300,
        currentPeerDelay: 100,
        peerSequence: 20 + i,
      );
    }
    expect(
      a.target.maxFps,
      greaterThan(1),
      reason: 'fresh healthy buffers can earn growth after a peak drains',
    );
  });

  test('secondary losses alone never pause known healthy audio', () {
    final a = direct();
    for (var i = 0; i < 60; i++) {
      native(a, stats: healthy(drops: i * 20));
    }
    expect(a.level, 0);
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 60.0);
  });

  test('a floor trial requires newly sent frames, not an applied budget', () {
    final a = direct(level: 4);
    void sample(int frames) => native(
      a,
      stats: {...healthy(), 'video_tx_frames': frames},
      peerDelay: 450,
    );
    for (var i = 0; i < 20; i++) {
      sample(100);
    }
    expect(a.audioReserve, isFalse, reason: 'old frames are not a trial');
    sample(101);
    sample(101);
    expect(a.audioReserve, isFalse, reason: 'only one new frame was sent');
    sample(102);
    expect(a.audioReserve, isFalse);
    sample(102);
    expect(a.audioReserve, isTrue);

    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a, stats: {...healthy(), 'video_tx_frames': 102});
    }
    expect(a.audioReserve, isFalse);
    for (var i = 0; i < 20; i++) {
      sample(102);
    }
    expect(a.audioReserve, isFalse, reason: 'a resumed probe needs new frames');
    sample(103);
    sample(104);
    sample(104);
    expect(a.audioReserve, isTrue);
  });

  test('rejected video markers do not count towards a floor trial', () {
    final a = direct(level: 4);
    void sample(int attempts, int admitted) => native(
      a,
      stats: {
        ...healthy(),
        'video_tx_frames': attempts,
        'video_tx_admitted_frame_markers': admitted,
      },
      interrupted: true,
    );
    for (var attempts = 10; attempts <= 15; attempts++) {
      sample(attempts, 5);
    }
    expect(a.audioReserve, isFalse);
    sample(16, 6);
    sample(17, 7);
    expect(a.audioReserve, isFalse);
    sample(18, 7);
    expect(a.audioReserve, isTrue);
  });

  test('frames sent before the floor acknowledgement cannot fund a pause', () {
    final a = direct(level: 3);
    native(a, stats: {...healthy(), 'video_tx_frames': 100});
    native(a, stats: {...healthy(), 'video_tx_frames': 101}, interrupted: true);
    expect(a.atFloor, isTrue);

    // The encoder can send more frames at the previous rate between the
    // last stats snapshot and accepting the new one-fps budget.
    apply(a);
    expect(a.acknowledgedTarget?.maxFps, 1);
    void interrupted(int frames) => native(
      a,
      stats: {...healthy(), 'video_tx_frames': frames},
      interrupted: true,
    );

    interrupted(105);
    interrupted(105);
    expect(a.audioReserve, isFalse);
    interrupted(106);
    interrupted(107);
    expect(a.audioReserve, isFalse);
    interrupted(108);
    expect(a.audioReserve, isTrue);
  });

  test('engine replacement invalidates the measured floor trial', () {
    final a = direct(level: 4);
    for (final frames in [10, 11, 12]) {
      native(
        a,
        stats: {...healthy(), 'video_tx_frames': frames},
        peerDelay: 450,
      );
    }
    a.invalidateAppliedState();
    for (var i = 0; i < 20; i++) {
      native(a, stats: {...healthy(), 'video_tx_frames': 12}, peerDelay: 450);
    }
    expect(a.audioReserve, isFalse);
  });

  test('recovered playout resumes a probe on a high RTT and jitter route', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
      native(
        a,
        stats: {
          ...healthy(),
          'rtt_ms': 600,
          'tx_jitter_ms': 100,
          'tx_loss_pct': 7,
        },
      );
      expect(a.audioReserve, i < CallBitrateAdapter.probeResumeAfter - 1);
    }
    expect(a.target.maxFps, 1.0);
    for (var i = 0; i < 30; i++) {
      native(
        a,
        stats: {
          ...healthy(),
          'rtt_ms': 600,
          'tx_jitter_ms': 100,
          'tx_loss_pct': 7,
        },
      );
    }
    expect(a.atFloor, isTrue, reason: 'a probe does not grant video headroom');
    expect(a.audioReserve, isFalse);
  });

  test(
    'probe recovery still requires both measured playouts and no outages',
    () {
      for (final failure in ['peer', 'receive', 'missing', 'severe RTT']) {
        final a = direct(level: 4);
        native(a, peerDelay: 300);
        native(a, peerDelay: 300);
        for (var i = 0; i < 30; i++) {
          native(
            a,
            stats: {
              ...healthy(),
              'rtt_ms': failure == 'severe RTT' ? 2000 : 600,
              if (failure == 'receive') 'audio_delay_ms': 170,
            },
            peerDelay: failure == 'peer'
                ? 170
                : (failure == 'missing' ? null : 60),
          );
        }
        expect(a.audioReserve, isTrue, reason: failure);
      }
    },
  );

  test('healthy audio may resume a trial despite secondary losses', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter - 1; i++) {
      native(a, stats: healthy(drops: i * 20));
    }
    expect(a.audioReserve, isTrue);
    native(a, stats: healthy(drops: 1000));
    expect(a.audioReserve, isFalse);
    expect(a.atFloor, isTrue);
  });

  for (final muted in [false, true]) {
    for (final acknowledged in [false, true]) {
      test('paused video recovery with late video losses '
          'muted=$muted acknowledged=$acknowledged', () {
        final a = direct(level: 4);
        var sample = 0;
        void tick({int? videoLoss, int? sourceDrops, bool audioLoss = false}) {
          a.applyPendingTarget((_) => true);
          a.applyPendingPause((pause) => !pause || acknowledged);
          a.onNativeStats(
            {
              ...healthy(),
              'video_tx_source_rtp_drops': sourceDrops ?? 0,
              'video_persistent_loss_report_us': videoLoss ?? 0,
              'audio_delay_ms': 520,
              'audio_jb_target_ms': 500,
              if (muted) 'video_feedback_reports': 0,
            },
            sampledAt: nextTime(a),
            sendAudioExpected: !muted,
            receiveAudioExpected: true,
            requireAudioReceivePlayout: true,
            requirePeerAudioPlayout: !muted,
            peerAudioDelayMs: !muted && sample < 2 ? 720 : 520,
            peerCurrentAudioDelayMs: !muted && sample < 2 ? 720 : 520,
            peerTargetAudioDelayMs: 500,
            audioInterrupted: (muted && sample < 2) || audioLoss,
          );
          sample++;
        }

        tick();
        tick();
        expect(a.audioReserve, isTrue);
        // A real audio interruption during the pause restarts recovery.
        tick();
        expect(a.acknowledgedPause, acknowledged);
        tick(audioLoss: true);
        final needed = muted
            ? CallBitrateAdapter.recoverAfter
            : CallBitrateAdapter.probeResumeAfter;
        for (var n = 1; n <= needed; n++) {
          tick(videoLoss: n, sourceDrops: n);
          expect(
            a.audioReserve,
            !acknowledged || n < needed,
            reason: '$n healthy audio samples with late video feedback',
          );
        }
        if (acknowledged) {
          expect(a.target.maxFps, 1);
          a.applyPendingTarget((_) => true);
          expect(a.applyPendingPause((paused) => !paused), isTrue);
          expect(a.acknowledgedPause, isFalse);
        }
      });
    }
  }

  test('missing measurement breaks a consecutive recovery streak', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter - 1; i++) {
      native(a);
    }
    native(a, stats: {'audio_feedback_reports': 0}, peerDelay: null);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter - 1; i++) {
      native(a);
    }
    expect(a.audioReserve, isTrue);
    native(a);
    expect(a.audioReserve, isFalse);
  });

  test('paused video needs a peer playout report received after the pause', () {
    final a = direct(level: 4);
    native(a, peerSequence: 10);
    for (var i = 0; i < CallBitrateAdapter.degradeAfter; i++) {
      native(a, peerSequence: 10, interrupted: true);
    }
    expect(a.acknowledgedPause, isTrue);

    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a, peerSequence: i.isEven ? 10 : 9);
      expect(a.acknowledgedPause, isTrue);
    }

    native(a, peerSequence: 11);
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget?.maxFps, 1);
  });

  test('a confirmed stable reserve can resume paused video at the floor', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.audioReserve, isTrue);
    void observe(int sequence, {bool confirmed = true, bool held = false}) =>
        native(
          a,
          stats: {
            ...healthy(),
            'audio_delay_ms': 591,
            'audio_jb_target_ms': 450,
          },
          peerDelay: 591,
          currentPeerDelay: 589,
          peerTargetDelay: 450,
          peerSequence: sequence,
          peerBufferGrowing: false,
          filledJitterReserveConfirmed: confirmed,
          sourceBudgetPressured: held,
        );

    for (var n = 1; n <= 3; n++) {
      observe(n, confirmed: false);
      expect(a.audioReserve, isTrue);
    }
    for (var n = 4; n <= 6; n++) {
      observe(n, held: true);
      expect(a.audioReserve, isTrue);
    }
    observe(7);
    observe(8);
    expect(a.acknowledgedPause, isTrue);
    expect(a.audioReserve, isTrue);
    observe(9);
    expect(a.audioReserve, isFalse);
    expect(a.acknowledgedTarget?.maxFps, 1.0);
    expect(a.acknowledgedPause, isFalse);
  });

  test('filled group reserves reopen only the sparse video floor', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.audioReserve, isTrue);

    void observe(int sequence, {bool ready = true, int lossMs = 0}) {
      native(
        a,
        stats: {
          ...healthy(),
          'audio_feedback_reports': 2,
          'audio_delay_ms': 182,
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_report_us': 0,
          'audio_local_soft_loss_window_ms': lossMs,
          'audio_peer_soft_loss_window_ms': 0,
        },
        peerDelay: 184,
        currentPeerDelay: 184,
        peerSequence: sequence,
        audioReceivers: 2,
        sparseGroupAudioRecovery: ready,
        sourceBudgetPressured: true,
      );
    }

    for (var n = 1; n <= 3; n++) {
      observe(n, ready: false);
    }
    expect(a.audioReserve, isTrue);
    for (var n = 4; n <= 6; n++) {
      observe(n, lossMs: 600);
    }
    expect(a.audioReserve, isTrue);
    for (var n = 0; n < 3; n++) {
      observe(7);
    }
    expect(a.audioReserve, isTrue, reason: 'repeated report earns no credit');
    observe(8);
    observe(8);
    expect(a.audioReserve, isTrue);
    observe(9);
    expect(a.acknowledgedPause, isFalse);
    for (var n = 11; n <= 30; n++) {
      observe(n);
    }
    expect(a.acknowledgedTarget?.maxFps, 1);
  });

  test('paused video retries at one fps after confirmed 645-ms playout', () {
    final a = direct(level: 4);
    final source = CallAudioSourcePressure(singlePeerPlayout: true);
    void observe(int sequence, int delay, {bool interrupted = false}) {
      final stats = {
        ...healthy(),
        'audio_delay_ms': delay,
        'audio_jb_target_ms': 500,
        'audio_rtt_route_epoch': 0,
        'audio_soft_loss_duration_supported': 1,
        'audio_peer_soft_loss_duration_supported': 1,
        'audio_local_soft_loss_report_us': 0,
        'audio_peer_soft_loss_report_us': 0,
      };
      final now = (times[a] ?? DateTime(2026, 10, 19)).add(
        const Duration(seconds: 1),
      );
      final pressured = source.observe(
        nativeStats: stats,
        sampledAt: now,
        sendExpected: true,
        receiveExpected: true,
        requirePeerPlayout: true,
        peerDelayMs: delay,
        peerCurrentDelayMs: delay,
        peerTargetDelayMs: 500,
        peerSampleSequence: sequence,
        peerBufferGrowing: false,
        receiveDelayMs: delay,
        receiveTargetDelayMs: 500,
        receiveAgeMs: 10,
        interrupted: interrupted,
        audioTxDrops: 0,
      );
      native(
        a,
        stats: stats,
        peerDelay: delay,
        currentPeerDelay: delay,
        peerTargetDelay: 500,
        peerSequence: sequence,
        peerBufferGrowing: false,
        interrupted: interrupted,
        filledJitterReserveConfirmed: source.filledJitterReserveConfirmed,
        sourceBudgetPressured:
            pressured == true || source.waitingForReserveConfirmation,
      );
    }

    observe(1, 720, interrupted: true);
    observe(2, 720, interrupted: true);
    expect(a.acknowledgedPause, isTrue);
    for (var n = 0; n < 4; n++) {
      observe(3, 645);
      expect(a.acknowledgedPause, isTrue);
    }
    expect(source.waitingForReserveConfirmation, isTrue);
    observe(4, 645);
    expect(a.acknowledgedPause, isTrue);
    observe(5, 645);
    expect(a.acknowledgedPause, isTrue);
    observe(6, 645);
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
  });

  test('a confirmed high reserve can retry the floor through small trims', () {
    for (final duration in [80, 600, null]) {
      final a = direct(level: 4);
      native(a, peerDelay: 300);
      native(a, peerDelay: 300);
      expect(a.acknowledgedPause, isTrue);

      for (var n = 1; n <= 3; n++) {
        native(
          a,
          stats: {
            ...healthy(),
            'audio_delay_ms': 713,
            'audio_jb_target_ms': 500,
            'audio_soft_loss_duration_supported': 1,
            'audio_peer_soft_loss_duration_supported': 1,
            'audio_local_soft_loss_report_us': 0,
            'audio_peer_soft_loss_report_us': 0,
            'audio_local_soft_loss_window_ms': duration,
            'audio_peer_soft_loss_window_ms': 40,
          },
          peerDelay: 713,
          currentPeerDelay: 713,
          peerTargetDelay: 500,
          peerSequence: n,
          peerBufferGrowing: false,
          recovered: true,
          filledJitterReserveConfirmed: true,
        );
        expect(a.acknowledgedPause, duration != 80 || n < 3);
      }
      if (duration == 80) {
        expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
      }
    }
  });

  test('a fresh transport probe reopens paused video at the floor', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.acknowledgedPause, isTrue);
    var sequence = 0;
    void observe({
      bool permit = true,
      bool interrupted = false,
      bool requested = false,
      int delay = 710,
      int? recentPeerDamage,
    }) => native(
      a,
      stats: {
        ...healthy(),
        'audio_delay_ms': delay,
        'audio_jb_target_ms': 500,
        'rtt_ms': 850,
        'video_tx_frames': 0,
        'audio_soft_loss_duration_supported': 1,
        'audio_peer_soft_loss_duration_supported': 1,
        'audio_local_soft_loss_report_us': 0,
        'audio_peer_soft_loss_report_us': 0,
        'audio_local_soft_loss_window_ms': 40,
        'audio_peer_soft_loss_window_ms': recentPeerDamage == null ? 80 : 900,
        if (recentPeerDamage != null) ...{
          'audio_local_soft_loss_probe_ms': 20,
          'audio_peer_soft_loss_probe_ms': recentPeerDamage,
        },
      },
      peerDelay: delay,
      currentPeerDelay: delay,
      peerTargetDelay: 500,
      peerSequence: ++sequence,
      peerBufferGrowing: false,
      interrupted: interrupted,
      sourceRecoveryProbeReady: permit,
      sourceRecoveryProbeRequested: requested,
      sourceBudgetPressured: true,
    );

    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter - 1; i++) {
      observe();
      expect(a.acknowledgedPause, isTrue);
    }
    observe(permit: false);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
      observe();
    }
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));

    observe(interrupted: true);
    expect(a.acknowledgedPause, isTrue);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
      observe();
    }
    expect(a.acknowledgedPause, isFalse);
    observe(permit: false);
    expect(a.acknowledgedPause, isTrue);

    // An outstanding request can overlap the first healthy measurement but
    // cannot pile up credit or unpause without a fresh transport receipt.
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
      observe(permit: false, requested: true, delay: 690);
      expect(a.acknowledgedPause, isTrue);
    }
    observe(delay: 690);
    expect(a.acknowledgedPause, isTrue);
    observe(delay: 690);
    expect(a.acknowledgedPause, isFalse);

    observe(interrupted: true);
    expect(a.acknowledgedPause, isTrue);
    observe(permit: false, requested: true, delay: 690);
    observe(permit: false, requested: true, interrupted: true, delay: 690);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter - 1; i++) {
      observe(delay: 690);
      expect(a.acknowledgedPause, isTrue);
    }
    observe();
    expect(a.acknowledgedPause, isFalse);

    observe(interrupted: true);
    expect(a.acknowledgedPause, isTrue);
    observe(permit: false, requested: true, delay: 690);
    observe(delay: 690);
    observe(delay: 705);
    expect(a.acknowledgedPause, isTrue);
    observe(delay: 690);
    expect(a.acknowledgedPause, isFalse);

    observe(interrupted: true);
    expect(a.acknowledgedPause, isTrue);
    for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
      observe(recentPeerDamage: 300);
      expect(a.acknowledgedPause, isTrue);
    }
    for (var i = 1; i <= CallBitrateAdapter.probeResumeAfter; i++) {
      observe(recentPeerDamage: 299);
      expect(a.acknowledgedPause, i < CallBitrateAdapter.probeResumeAfter);
    }
    expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
    observe(recentPeerDamage: 300);
    expect(a.acknowledgedPause, isTrue);
  });

  test('floor recovery tolerates one marginal buffer sample', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.acknowledgedPause, isTrue);

    var sequence = 0;
    void observe(
      int delay, {
      int peer = 700,
      bool interrupted = false,
      bool requestingRenewal = false,
      int? sentFrames,
    }) => native(
      a,
      stats: {
        ...healthy(),
        'audio_delay_ms': delay,
        'audio_jb_target_ms': 500,
        'video_tx_frames': ?sentFrames,
        'audio_soft_loss_duration_supported': 1,
        'audio_peer_soft_loss_duration_supported': 1,
        'audio_local_soft_loss_report_us': 0,
        'audio_peer_soft_loss_report_us': 0,
        'audio_local_soft_loss_window_ms': 15,
        'audio_peer_soft_loss_window_ms': 28,
      },
      peerDelay: peer,
      currentPeerDelay: peer,
      peerTargetDelay: 500,
      peerSequence: ++sequence,
      peerBufferGrowing: false,
      interrupted: interrupted,
      sourceRecoveryProbeReady:
          delay < 720 && peer < 720 && !interrupted && !requestingRenewal,
      sourceRecoveryProbeRequested: requestingRenewal,
      sourceBudgetPressured: true,
    );

    void reopen() {
      for (var i = 0; i < CallBitrateAdapter.probeResumeAfter; i++) {
        observe(700);
      }
      expect(a.acknowledgedPause, isFalse);
    }

    // A local 723-ms reading revokes the transport permit while the camera
    // is still paused. Wait for ordinary audio and a new receipt, without
    // erasing the two observations already backed by the previous permit.
    observe(683);
    observe(703);
    observe(723);
    expect(a.audioBufferPressure, isTrue);
    expect(a.acknowledgedPause, isTrue);
    observe(683, requestingRenewal: true);
    expect(a.acknowledgedPause, isTrue);
    observe(703);
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
    // A near-limit reading just after resuming does not restart the pause
    // before the new floor has had time to produce its first two frames.
    observe(723, sentFrames: 1);
    expect(a.acknowledgedPause, isFalse);
    observe(683, requestingRenewal: true, sentFrames: 1);
    expect(a.acknowledgedPause, isFalse);
    observe(683, sentFrames: 1);
    expect(a.acknowledgedPause, isFalse);

    // A second boundary hit, significant pressure or a genuine interruption
    // must discard the old observations while the camera is still paused.
    for (final gap in [
      () => observe(724),
      () => observe(725),
      () => observe(723, peer: 720),
      () => observe(723, interrupted: true),
      () {
        observe(683, requestingRenewal: true);
        observe(703, requestingRenewal: true);
      },
    ]) {
      observe(725, interrupted: true);
      expect(a.acknowledgedPause, isTrue);
      observe(683);
      observe(703);
      observe(723);
      gap();
      observe(703);
      expect(a.acknowledgedPause, isTrue);
      observe(683);
      expect(a.acknowledgedPause, isTrue);
      observe(683);
      expect(a.acknowledgedPause, isFalse);
    }

    observe(721);
    expect(a.audioBufferPressure, isTrue);
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
    observe(700, requestingRenewal: true);
    expect(a.audioBufferPressure, isFalse);
    expect(a.acknowledgedPause, isFalse);
    observe(700);
    expect(a.acknowledgedPause, isFalse);
    observe(721);
    expect(a.acknowledgedPause, isFalse);
    observe(721);
    expect(a.acknowledgedPause, isTrue);

    reopen();
    observe(721);
    observe(700, requestingRenewal: true);
    expect(a.acknowledgedPause, isFalse);
    observe(700, requestingRenewal: true);
    expect(a.acknowledgedPause, isTrue);

    // A single near-limit report from the peer has the same recovery path
    // as a local sample. Transport still withdraws the current permit.
    reopen();
    observe(692, peer: 723);
    expect(a.audioBufferPressure, isTrue);
    expect(a.acknowledgedPause, isFalse);
    observe(712, peer: 696, requestingRenewal: true);
    expect(a.acknowledgedPause, isFalse);
    observe(684, peer: 696);
    expect(a.acknowledgedPause, isFalse);
    observe(700, peer: 722);
    expect(a.acknowledgedPause, isFalse);
    observe(700, peer: 722);
    expect(a.acknowledgedPause, isTrue);

    reopen();
    observe(722);
    expect(a.acknowledgedPause, isFalse);
    observe(673, peer: 722);
    expect(a.acknowledgedPause, isTrue);
    reopen();
    observe(700, peer: 725);
    expect(a.acknowledgedPause, isTrue);
    reopen();
    observe(700, peer: 722, interrupted: true);
    expect(a.acknowledgedPause, isTrue);

    reopen();
    observe(725);
    expect(a.acknowledgedPause, isTrue);
    reopen();
    observe(721, peer: 720);
    expect(a.acknowledgedPause, isTrue);
    reopen();
    observe(721, interrupted: true);
    expect(a.acknowledgedPause, isTrue);
  });

  test('a cached small RTP loss can coexist with the sparse recovery probe', () {
    for (final (fraction, transportProbe) in [
      (2, true),
      (2, false),
      (3, true),
      (null, true),
    ]) {
      final a = direct(level: 4);
      native(a, peerDelay: 300);
      native(a, peerDelay: 300);
      expect(a.acknowledgedPause, isTrue);
      var sequence = 0;
      void observe(int witness) => native(
        a,
        stats: {
          ...healthy(),
          'audio_delay_ms': 690,
          'audio_jb_target_ms': 500,
          'tx_loss_pct': 1,
          'audio_loss_report_us': witness,
          'audio_loss_report_fraction': fraction,
          'audio_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_report_us': 0,
          'audio_local_soft_loss_window_ms': 20,
          'audio_peer_soft_loss_window_ms': 30,
        },
        peerDelay: 690,
        currentPeerDelay: 690,
        peerTargetDelay: 500,
        peerSequence: ++sequence,
        peerBufferGrowing: false,
        filledJitterReserveConfirmed: !transportProbe,
        sourceRecoveryProbeReady: transportProbe,
        sourceBudgetPressured: transportProbe,
      );

      // A new loss witness and its three-second hold take priority.
      for (var n = 0; n < 3; n++) {
        observe(1);
        expect(a.acknowledgedPause, isTrue);
      }
      for (var n = 1; n <= CallBitrateAdapter.probeResumeAfter; n++) {
        observe(1);
        expect(
          a.acknowledgedPause,
          fraction != 2 || n < CallBitrateAdapter.probeResumeAfter,
        );
      }
      if (fraction == 2) {
        expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
        if (transportProbe) {
          observe(2);
          expect(a.acknowledgedPause, isTrue);
        }
      }
    }
  });

  test(
    'a quiet measured interval supersedes an older RTP loss for the floor probe',
    () {
      for (final (age, windowAge, recentDamage, transportPermit, clears) in [
        (3500, 3500, 299, true, true),
        (3499, 3500, 299, true, false),
        (3500, 2999, 299, true, false),
        (3500, 5001, 299, true, false),
        (5000, null, 299, true, true),
        (4999, null, 299, true, false),
        (null, 3500, 299, true, false),
        (3500, 3500, 300, true, false),
        (3500, 3500, null, true, false),
        (3500, 3500, 299, false, false),
      ]) {
        final a = direct(level: 4);
        native(a, peerDelay: 300);
        native(a, peerDelay: 300);
        expect(a.acknowledgedPause, isTrue);
        var sequence = 0;
        void observe(int witness, int? lossAge) => native(
          a,
          stats: {
            ...healthy(),
            'audio_delay_ms': 690,
            'audio_jb_target_ms': 500,
            'tx_loss_pct': 11,
            'audio_loss_report_us': witness,
            'audio_loss_report_age_ms': ?lossAge,
            'audio_soft_loss_probe_start_age_ms': ?windowAge,
            'audio_loss_report_fraction': 29,
            'audio_soft_loss_duration_supported': 1,
            'audio_peer_soft_loss_duration_supported': 1,
            'audio_local_soft_loss_report_us': 0,
            'audio_peer_soft_loss_report_us': 0,
            'audio_local_soft_loss_window_ms': 20,
            'audio_peer_soft_loss_window_ms': 30,
            if (recentDamage != null) ...{
              'audio_local_soft_loss_probe_ms': 14,
              'audio_peer_soft_loss_probe_ms': recentDamage,
            },
          },
          peerDelay: 690,
          currentPeerDelay: 690,
          peerTargetDelay: 500,
          peerSequence: ++sequence,
          peerBufferGrowing: false,
          filledJitterReserveConfirmed: !transportPermit,
          sourceRecoveryProbeReady: transportPermit,
          sourceBudgetPressured: transportPermit,
        );

        observe(1, 0);
        for (
          var waitingAge = 1000;
          waitingAge < (age ?? 5000);
          waitingAge += 1000
        ) {
          observe(1, waitingAge);
          expect(a.acknowledgedPause, isTrue);
        }
        for (var n = 1; n <= CallBitrateAdapter.probeResumeAfter; n++) {
          observe(1, age == null ? null : age + (n - 1) * 1000);
          expect(
            a.acknowledgedPause,
            !clears || n < CallBitrateAdapter.probeResumeAfter,
            reason:
                'loss age $age, window age $windowAge, damage $recentDamage, '
                'transport permit $transportPermit, sample $n',
          );
        }
        if (clears) {
          expect(a.acknowledgedTarget, (maxBitrateKbps: 15, maxFps: 1.0));
          for (var n = 0; n < CallBitrateAdapter.recoverAfter; n++) {
            observe(1, 8000 + n * 1000);
            expect(a.acknowledgedTarget!.maxBitrateKbps, lessThanOrEqualTo(15));
            expect(a.acknowledgedTarget!.maxFps, lessThanOrEqualTo(1));
          }
          observe(2, 0);
          expect(a.acknowledgedPause, isTrue);
        }
      }
    },
  );

  test('one near-threshold audio sample does not restart a video probe', () {
    CallBitrateAdapter paused() {
      final adapter = direct(level: 4);
      native(adapter, peerDelay: 300);
      native(adapter, peerDelay: 300);
      expect(adapter.audioReserve, isTrue);
      return adapter;
    }

    void sample(CallBitrateAdapter adapter, int delay) => native(
      adapter,
      stats: {...healthy(), 'audio_delay_ms': delay, 'rtt_ms': 600},
    );

    final a = paused();
    for (final delay in [158, 158, 162]) {
      sample(a, delay);
      expect(a.audioReserve, isTrue);
    }
    sample(a, 158);
    expect(a.audioReserve, isFalse);
    expect(a.target.maxFps, 1.0);

    final b = paused();
    for (final delay in [158, 158, 162, 162, 158]) {
      sample(b, delay);
      expect(b.audioReserve, isTrue);
    }
  });

  test('fresh primary drops protect audio even without buffer telemetry', () {
    final a = direct();
    for (var i = 0; i < 8; i++) {
      native(
        a,
        stats: {'audio_feedback_reports': 0, 'audio_tx_rtp_drops': i},
        peerDelay: null,
      );
    }
    expect(a.audioReserve, isTrue);
    expect(a.level, 4);
    expect(a.audioBufferPressure, isFalse);
    expect(a.rttBaselineMs, isNull);
  });

  test('missing and invalid primary counters still allow aggregate cuts', () {
    for (final audio in [null, -1]) {
      final a = direct();
      for (var i = 0; i < 3; i++) {
        a.onNativeStats(healthy(drops: i, audioDrops: audio));
      }
      expect(a.level, 2);
    }
  });

  test('switching report domains does not invent a new loss', () {
    final a = direct();
    a.onNativeStats(healthy(drops: 100));
    a.onNativeStats(healthy(drops: 100), sendAudioExpected: false);
    a.onNativeStats(healthy(drops: 100), sendAudioExpected: false);
    expect(a.level, 0);
    a.onNativeStats(healthy(drops: 101), sendAudioExpected: false);
    a.onNativeStats(healthy(drops: 102), sendAudioExpected: false);
    expect(a.level, 2);
  });

  test('video reports cannot prove expected outgoing audio healthy', () {
    final a = direct(level: 4);
    for (var i = 0; i < 60; i++) {
      a.onNativeStats({
        'audio_feedback_reports': 0,
        'video_feedback_reports': 1,
        'video_feedback_rtt_ms': 80,
      });
    }
    expect(a.level, 4);
    expect(a.audioReserve, isFalse);
  });

  test('muted sender needs actual incoming recovery, then video reports', () {
    final a = direct(level: 4);
    native(a, peerDelay: 300);
    native(a, peerDelay: 300);
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < 20; i++) {
      native(
        a,
        stats: {
          ...healthy(),
          'audio_delay_ms': 170,
          'video_feedback_reports': 0,
        },
        send: false,
      );
    }
    expect(a.audioReserve, isTrue);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(
        a,
        stats: {...healthy(), 'video_feedback_reports': 0},
        send: false,
      );
    }
    expect(a.audioReserve, isFalse);
    expect(a.level, 4);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(a, send: false);
    }
    expect(a.level, 3);
  });

  test(
    'muted sender can probe at one fps with measured quiet receive audio',
    () {
      final a = direct(level: 4);
      native(a, peerDelay: 714);
      native(a, peerDelay: 714);
      expect(a.acknowledgedPause, isTrue);

      void receive(int delayMs, {int? damageMs, bool recovered = false}) {
        native(
          a,
          stats: {
            ...healthy(),
            'video_tx_source_rtp_drops': 0,
            'video_feedback_reports': 0,
            'audio_delay_ms': delayMs,
            'audio_jb_target_ms': 60,
            if (damageMs != null) ...{
              'audio_soft_loss_duration_supported': 1,
              'audio_local_soft_loss_report_us': 0,
              'audio_local_soft_loss_window_ms': damageMs,
            },
          },
          send: false,
          recovered: recovered,
        );
      }

      // The remaining direction has low packet age, but its playout estimate
      // crosses the recovery rail before settling. The paused video path has
      // no current RTT or receiver reports.
      for (final delay in [213, 225, 229, 223, 156, 157, 165, 153, 165]) {
        receive(delay, damageMs: 0);
        expect(a.acknowledgedPause, isTrue);
      }
      receive(150, damageMs: 0);
      receive(152, damageMs: 0, recovered: true);
      receive(150, damageMs: 0);
      receive(153);
      receive(135, damageMs: 0);
      receive(148, damageMs: 600);
      expect(a.acknowledgedPause, isTrue);

      for (final delay in [148, 156]) {
        receive(delay, damageMs: 0);
        expect(a.acknowledgedPause, isTrue);
      }
      receive(156, damageMs: 0);
      expect(a.acknowledgedPause, isFalse);
      expect(a.acknowledgedTarget?.maxFps, 1);
    },
  );

  test(
    'both intentionally muted endpoints release an existing audio pause',
    () {
      final a = direct(level: 4);
      native(a, interrupted: true);
      native(a, interrupted: true);
      native(a, stats: {}, send: false, receive: false);
      expect(a.audioReserve, isFalse);
      expect(a.target.maxFps, 1.0);
    },
  );

  test('silent video recovers despite sparse-frame packet jitter', () {
    final a = direct(level: 4);
    // Recorded Mac/Android video-only RR values, with no RTP loss and low RTT.
    const jitter = [58, 111, 34, 67, 64, 52, 103, 93, 51, 26, 81, 54];
    for (final value in jitter) {
      native(
        a,
        stats: {
          ...healthy(),
          'audio_feedback_reports': 0,
          'video_feedback_rtt_ms': 11,
          'video_feedback_jitter_ms': value,
        },
        send: false,
        receive: false,
      );
    }
    expect(a.level, 3);
    expect(a.audioReserve, isFalse);
  });

  test('silent video packet jitter alone does not cut a working rung', () {
    final a = direct();
    for (var i = 0; i < 20; i++) {
      native(
        a,
        stats: {...healthy(), 'video_feedback_jitter_ms': 111},
        send: false,
        receive: false,
      );
    }
    expect(a.level, 0);
  });

  for (final failure in ['loss', 'RTT', 'missing report']) {
    test('silent video still respects $failure with high packet jitter', () {
      final a = direct(level: 4);
      for (var i = 0; i < 30; i++) {
        native(
          a,
          stats: {
            ...healthy(),
            'video_feedback_jitter_ms': 111,
            if (failure == 'loss') 'video_feedback_loss_pct': 6,
            if (failure == 'RTT') 'video_feedback_rtt_ms': 600,
            if (failure == 'missing report') 'video_feedback_reports': 0,
          },
          send: false,
          receive: false,
        );
      }
      expect(a.level, 4);
    });
  }

  for (final sending in [true, false]) {
    test(
      'one expected audio direction retains jitter recovery guard: $sending',
      () {
        final a = direct(level: 4);
        for (var i = 0; i < 30; i++) {
          native(
            a,
            stats: {
              ...healthy(),
              'tx_jitter_ms': 111,
              'video_feedback_jitter_ms': 111,
            },
            send: sending,
            receive: !sending,
          );
        }
        expect(a.level, 4);
      },
    );
  }

  test(
    'DTX, a muted peer and legacy receive telemetry do not prove outage',
    () {
      for (final age in [400, null]) {
        final a = direct(level: 4);
        for (var i = 0; i < 60; i++) {
          a.onNativeStats({
            ...healthy(),
            'audio_rx_native_age_ms': ?age,
          }, receiveAudioExpected: age != null);
        }
        expect(a.audioReserve, isFalse);
      }
      final a = direct();
      for (var i = 0; i < 10; i++) {
        a.onNativeStats({
          ...healthy(),
          'audio_rx_native_age_ms': 10000,
        }, receiveAudioExpected: false);
      }
      expect(a.audioReserve, isFalse);
    },
  );

  test(
    'partial room reports cannot earn growth or fabricate disable advice',
    () {
      final a = direct(level: 4);
      for (var i = 0; i < 60; i++) {
        native(a, audioReceivers: 2);
      }
      expect(a.level, 4);
      expect(a.audioReserve, isFalse);
      expect(a.videoAdvice, CallVideoAdvice.keep);
      for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
        native(
          a,
          stats: {...healthy(), 'audio_feedback_reports': 2},
          audioReceivers: 2,
        );
      }
      expect(a.level, 3);
    },
  );

  test('muted room needs video reports from every receiver to grow', () {
    final a = direct(level: 4);
    for (var i = 0; i < 30; i++) {
      native(a, send: false, receive: false, videoReceivers: 2);
    }
    expect(a.level, 4);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter; i++) {
      native(
        a,
        stats: {...healthy(), 'video_feedback_reports': 2},
        send: false,
        receive: false,
        videoReceivers: 2,
      );
    }
    expect(a.level, 3);
  });

  test('fresh bad partial room feedback still substantiates video advice', () {
    final a = direct();
    for (var i = 0; i < 60; i++) {
      native(
        a,
        stats: {...healthy(), 'tx_loss_pct': 12},
        peerDelay: 300,
        audioReceivers: 2,
      );
    }
    expect(a.atFloor, isTrue);
    expect(a.audioReserve, isTrue);
    expect(a.videoAdvice, CallVideoAdvice.suggestDisable);
  });

  test('RTT bloat lowers video and a changed baseline can recover', () {
    final a = direct();
    good(a, 10);
    for (var i = 0; i < 2; i++) {
      a.onSample(rttMs: 240, txJitterMs: 10, txLossPct: 0, txDrops: 0);
    }
    expect(a.level, 2);
    for (var i = 0; i < CallBitrateAdapter.minWindowSamples * 2 + 1; i++) {
      a.onSample(rttMs: 240, txJitterMs: 10, txLossPct: 0, txDrops: 0);
    }
    expect(a.rttBaselineMs, 240);
    for (var i = 0; i < CallBitrateAdapter.recoverAfter * 4; i++) {
      a.onSample(rttMs: 240, txJitterMs: 10, txLossPct: 0, txDrops: 0);
    }
    expect(a.level, 0);
  });

  test('marginal feedback does not earn growth', () {
    final a = direct();
    poor(a, 2);
    for (var i = 0; i < 100; i++) {
      a.onSample(rttMs: 100, txJitterMs: 60, txLossPct: 0, txDrops: 0);
    }
    expect(a.level, 2);
  });

  test('busy retunes retry only the latest requested budget', () {
    final a = direct();
    var actual = a.target;
    a.applyPendingTarget((t) {
      actual = t;
      return true;
    });
    poor(a, 2);
    expect(a.applyPendingTarget((_) => false), isFalse);
    expect(actual.maxFps, 60);
    poor(a, 2);
    expect(
      a.applyPendingTarget((t) {
        actual = t;
        return true;
      }),
      isTrue,
    );
    expect(actual, (maxBitrateKbps: 15, maxFps: 1.0));
    expect(a.applyPendingTarget((_) => throw StateError('duplicate')), isNull);
    a.invalidateAppliedTarget();
    expect(a.applyPendingTarget((_) => true), isTrue);
  });

  test(
    'busy pause and resume are retried, including after engine replacement',
    () {
      final a = direct(level: 4);
      apply(a);
      poor(a, 2);
      expect(a.applyPendingPause((_) => false), isFalse);
      final applied = <bool>[];
      expect(
        a.applyPendingPause((v) {
          applied.add(v);
          return true;
        }),
        isTrue,
      );
      for (var i = 0; i < 20; i++) {
        a.onNativeStats({'audio_feedback_reports': 0});
      }
      expect(a.audioReserve, isTrue);
      a.invalidateAppliedState();
      expect(
        a.applyPendingPause((v) {
          applied.add(v);
          return true;
        }),
        isTrue,
      );
      expect(a.applyPendingTarget((_) => true), isTrue);
      good(a, CallBitrateAdapter.recoverAfter);
      expect(a.applyPendingPause((_) => false), isFalse);
      expect(
        a.applyPendingPause((v) {
          applied.add(v);
          return true;
        }),
        isTrue,
      );
      expect(applied, [true, true, false]);
    },
  );

  for (final peerDirection in [false, true]) {
    for (final level in [0, 4]) {
      test('buffer growth must be measured on the current route '
          'peer=$peerDirection level=$level', () {
        final a = direct(level: level);
        var sequence = 0;

        void sample(int epoch, int delay, {bool freshPeer = true}) {
          if (freshPeer) sequence++;
          native(
            a,
            stats: {
              ...healthy(),
              'audio_rtt_route_epoch': epoch,
              'audio_delay_ms': peerDirection ? 60 : delay,
              if (!peerDirection) 'audio_jb_target_ms': 500,
            },
            peerDelay: peerDirection ? delay : 60,
            currentPeerDelay: peerDirection ? delay : 60,
            peerTargetDelay: peerDirection ? 500 : null,
            peerSequence: sequence,
          );
        }

        for (var delay = 420; delay <= 560; delay += 20) {
          sample(0, delay);
        }
        expect(a.audioBufferPressure, isFalse);
        expect(a.level, level);
        expect(a.audioReserve, isFalse);

        // The old trend was a sample short of confirming. A cached peer
        // report and this brief rise belong to different routes.
        sample(1, 560, freshPeer: false);
        for (final delay in [580, 600, 500]) {
          sample(1, delay);
          expect(a.audioBufferPressure, isFalse);
          expect(a.level, level);
          expect(a.audioReserve, isFalse);
        }

        // Prove that sustained growth above the reserve still protects
        // audio when enough fresh observations arrive on this route.
        for (var delay = 420; delay <= 600; delay += 20) {
          sample(1, delay);
        }
        expect(a.audioBufferPressure, isTrue);
        expect(a.level, level == 0 ? 2 : level);
        expect(a.audioReserve, level == 4);
      });
    }
  }

  test('route change does not give a cached peer report a second life', () {
    final a = direct(level: 4);
    void sample(int epoch, int sequence) => native(
      a,
      stats: {...healthy(), 'audio_rtt_route_epoch': epoch},
      peerDelay: 720,
      currentPeerDelay: 720,
      peerTargetDelay: 500,
      peerSequence: sequence,
    );

    sample(0, 8);
    expect(a.audioBufferPressure, isTrue);
    sample(1, 8);
    expect(a.audioBufferPressure, isFalse);
    sample(1, 7);
    expect(a.audioBufferPressure, isFalse);
    sample(1, 9);
    expect(a.audioBufferPressure, isTrue);
    expect(a.audioReserve, isFalse);
    sample(1, 10);
    expect(a.audioReserve, isTrue);
  });

  for (final replacement in [false, true]) {
    final boundary = replacement ? 'engine replacement' : 'route change';
    for (final level in [0, 4]) {
      test(
        'old buffer pressure cannot complete a video cut after $boundary at level $level',
        () {
          final a = direct(level: level);
          void sample(int epoch) => native(
            a,
            stats: {
              ...healthy(),
              'audio_rtt_route_epoch': epoch,
              'audio_delay_ms': 720,
              'audio_jb_target_ms': 500,
            },
          );

          sample(0);
          expect(a.level, level);
          expect(a.audioReserve, isFalse);
          if (replacement) a.invalidateAppliedState();
          final epoch = replacement ? 0 : 1;
          sample(epoch);
          expect(a.level, level);
          expect(a.audioReserve, isFalse);

          sample(epoch);
          expect(a.level, level == 0 ? 2 : level);
          expect(a.audioReserve, level == 4);
        },
      );
    }

    for (final muted in [false, true]) {
      test('video recovery earns new samples after $boundary muted=$muted', () {
        final a = direct(level: 4);
        native(
          a,
          stats: {...healthy(), 'audio_rtt_route_epoch': 0},
          peerDelay: 300,
        );
        native(
          a,
          stats: {...healthy(), 'audio_rtt_route_epoch': 0},
          peerDelay: 300,
        );
        expect(a.audioReserve, isTrue);
        final needed = muted
            ? CallBitrateAdapter.recoverAfter
            : CallBitrateAdapter.probeResumeAfter;
        void goodOn(int epoch) => native(
          a,
          stats: {
            ...healthy(),
            'audio_rtt_route_epoch': epoch,
            'video_rtt_route_epoch': epoch,
            // A paused video sender may have no current video RTCP. In the
            // muted case the incoming-audio fallback can still resume it.
            if (muted) 'video_feedback_reports': 0,
          },
          send: !muted,
        );

        for (var n = 1; n < needed; n++) {
          goodOn(0);
        }
        expect(a.audioReserve, isTrue);
        if (replacement) a.invalidateAppliedState();
        final epoch = replacement ? 0 : 1;
        for (var n = 1; n < needed; n++) {
          goodOn(epoch);
          expect(
            a.audioReserve,
            isTrue,
            reason: 'only $n samples on the new media path',
          );
        }
        goodOn(epoch);
        expect(a.audioReserve, isFalse);
      });
    }
  }

  test('older native retains integer budgets and never pretends to pause', () {
    final a = direct(lowRate: false);
    poor(a, 30);
    expect(a.target, (maxBitrateKbps: 30, maxFps: 1.0));
    expect(a.audioReserve, isFalse);
    final b = CallBitrateAdapter(
      baseBitrateKbps: 30,
      baseFps: 1,
      supportsLowRateVideo: false,
    );
    apply(b);
    good(b, CallBitrateAdapter.recoverAfter);
    expect(b.target, (maxBitrateKbps: 30, maxFps: 1.0));
    expect(b.applyPendingTarget((_) => throw StateError('duplicate')), isNull);
  });

  test('floor advice is latched until healthy growth', () {
    final a = direct();
    poor(a, 4);
    expect(a.atFloor, isTrue);
    expect(a.videoAdvice, CallVideoAdvice.keep);
    poor(a, CallBitrateAdapter.adviseAfter + 2);
    expect(a.videoAdvice, CallVideoAdvice.suggestDisable);
    good(a);
    expect(a.videoAdvice, CallVideoAdvice.suggestDisable);
    good(a, CallBitrateAdapter.recoverAfter * 2);
    expect(a.level, 3);
    expect(a.videoAdvice, CallVideoAdvice.keep);
  });

  test('a good floor sample resets advice without claiming full recovery', () {
    final a = direct(level: 4);
    poor(a, CallBitrateAdapter.adviseAfter - 1);
    good(a);
    poor(a, CallBitrateAdapter.adviseAfter - 1);
    expect(a.audioReserve, isTrue);
    expect(a.videoAdvice, CallVideoAdvice.keep);
    poor(a);
    expect(a.videoAdvice, CallVideoAdvice.suggestDisable);
  });

  test(
    'a stalled worker cannot earn video growth from stale healthy fields',
    () {
      for (final muted in [false, true]) {
        final a = direct(level: 4);
        for (var i = 0; i < 30; i++) {
          native(
            a,
            stats: {
              ...healthy(),
              'worker_stalled': 1,
              'video_worker_stalled': 1,
            },
            send: !muted,
          );
        }
        expect(a.level, 4);
        expect(
          a.audioReserve,
          isFalse,
          reason: 'staleness is not measured loss',
        );
      }
    },
  );

  test('resuming a primary counter starts a new baseline after mute', () {
    final a = direct();
    a.onNativeStats(healthy());
    a.onNativeStats(healthy(), sendAudioExpected: false);
    a.onNativeStats(healthy(audioDrops: 500));
    expect(a.level, 0);
    a.onNativeStats(healthy(audioDrops: 501));
    expect(a.level, 2);
    a.onNativeStats(healthy(audioDrops: 502));
    expect(a.level, 4);
  });
  test('requested buffer withholds growth without cutting measured video', () {
    final a = direct(level: 2);
    for (var n = 0; n < 30; n++) {
      native(a, stats: {...healthy(), 'audio_jb_target_ms': 220});
    }
    expect(a.level, 2);
    final b = direct();
    for (var n = 0; n < 30; n++) {
      native(b, stats: {...healthy(), 'audio_jb_target_ms': 199});
    }
    expect(b.level, 0);
  });
  test(
    'filled adaptive reserve does not cut healthy video or freeze recovery',
    () {
      for (final incoming in [false, true]) {
        final a = direct(), recovering = direct(level: 2);
        for (var n = 1; n <= 40; n++) {
          final stats = <String, dynamic>{
            ...healthy(),
            'audio_rx_pkts': n * 50,
            'video_tx_frames': n * 30,
            if (incoming) 'audio_delay_ms': 520,
            if (incoming) 'audio_jb_target_ms': 500,
          };
          for (final adapter in [a, recovering]) {
            native(
              adapter,
              stats: stats,
              peerDelay: incoming ? 60 : 520,
              currentPeerDelay: incoming ? null : 520,
              peerTargetDelay: incoming ? null : 500,
              peerSequence: n,
            );
          }
        }
        expect(a.level, 0);
        expect(a.audioReserve, isFalse);
        expect(recovering.level, lessThan(2));
      }
    },
  );
  test('video admission retains a measured filled reserve', () {
    final a = direct();
    a.prepareVideoSend(
      {...healthy(), 'audio_delay_ms': 320, 'audio_jb_target_ms': 260},
      receiveAudioExpected: true,
      requireAudioReceivePlayout: true,
      requirePeerAudioPlayout: true,
      peerAudioDelayMs: 320,
      peerCurrentAudioDelayMs: 320,
      peerTargetAudioDelayMs: 260,
    );
    expect(a.level, 0);
  });

  test('upstream age cannot fill the local jitter reserve', () {
    final a = direct();
    final stats = {
      ...healthy(),
      'audio_delay_ms': 205,
      'audio_pressure_delay_ms': 520,
      'audio_jb_target_ms': 500,
    };
    a.prepareVideoSend(
      stats,
      receiveAudioExpected: true,
      requireAudioReceivePlayout: true,
    );
    expect(a.atFloor, isTrue);

    final running = direct();
    native(running, stats: stats);
    expect(running.audioBufferPressure, isTrue);
  });

  test(
    'native target cannot credit an unrelated delay override or room maximum',
    () {
      final override = direct();
      for (var n = 1; n <= 20; n++) {
        apply(override);
        override.onNativeStats(
          {...healthy(), 'audio_jb_target_ms': 260},
          sampledAt: nextTime(override),
          receiveAudioExpected: true,
          requireAudioReceivePlayout: true,
          audioReceiveDelayMs: 320,
          peerAudioDelayMs: 60,
          peerAudioSampleSequence: n,
          requirePeerAudioPlayout: true,
        );
        apply(override);
      }
      expect(override.level, greaterThan(0));
      final room = direct();
      for (var n = 1; n <= 20; n++) {
        native(
          room,
          stats: {
            ...healthy(),
            'audio_feedback_reports': 2,
            'video_feedback_reports': 2,
          },
          peerDelay: 320,
          currentPeerDelay: 320,
          peerTargetDelay: 260,
          peerSequence: n,
          audioReceivers: 2,
          videoReceivers: 2,
        );
      }
      expect(room.level, greaterThan(0));
    },
  );
  test(
    'requested peer buffer withholds growth without changing actual delay',
    () {
      final a = direct(level: 2);
      for (var n = 0; n < 30; n++) {
        native(a, peerTargetDelay: 300, peerSequence: n);
      }
      expect(a.level, 2);
      final b = direct();
      for (var n = 0; n < 30; n++) {
        native(b, peerDelay: null, peerTargetDelay: 300, peerSequence: n);
      }
      expect(b.level, 0, reason: 'a target alone cannot validate absent audio');
      final c = direct();
      for (var n = 0; n < 30; n++) {
        native(
          c,
          stats: {
            ...healthy(),
            'audio_rx_native_age_ms': 4000,
            'audio_jb_target_ms': 300,
          },
        );
      }
      expect(c.level, 0, reason: 'stale receive targets are not new pressure');
    },
  );
}
