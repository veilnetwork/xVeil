import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/state/call_audio_source_pressure.dart';
import 'package:xveil/state/call_bitrate_adapter.dart';

final _epoch = DateTime.utc(2026, 10, 25);

Map<String, dynamic> _decoder(int n) => {
  'origin': 1,
  'sample_us': n * 1000000,
  'arrival_us': n * 1000000 + 120000,
  'bytes': n * 1200,
  'frames': n,
  'timestamp': n * 90000,
  'sent_timestamp': n * 90000,
  'sent_bytes': n * 1200,
  'sent_timestamp_valid': true,
  'delay_ms': 60,
};

void _sample(
  CallBitrateAdapter a,
  int n, {
  int rtt = 295,
  int? receiveDelay = 60,
  int? receiveBufferedDelay,
  int? peerDelay = 60,
  int? peerCurrentDelay,
  int? peerBufferedDelay,
  int? peerSequence,
  Duration? peerReportAge,
  int receiveTarget = 60,
  int peerTarget = 60,
  bool peerGrowing = false,
  int loss = 0,
  int audioLoss = 0,
  int audioDrops = 0,
  bool sourcePressure = false,
  bool filledJitterReserveConfirmed = false,
  bool quietPlayoutConfirmed = false,
  bool audioBufferDelayOnly = false,
  bool handoverBufferHold = false,
  bool audioRtpLossCovered = false,
  bool preserveCadenceOnVideoLoss = false,
  bool allowResolutionProbe = false,
  bool relayCamera = false,
  bool videoExpected = true,
  bool interrupted = false,
  bool workerStalled = false,
  int expectedReceivers = 1,
  Map<String, dynamic>? decoder,
  bool apply = true,
  Map<String, dynamic> extra = const {},
}) {
  a.onNativeStats(
    {
      'worker_stalled': workerStalled ? 1 : 0,
      'video_worker_stalled': 0,
      'audio_feedback_reports': 1,
      'video_feedback_reports': 1,
      'rtt_ms': rtt,
      'tx_loss_pct': loss,
      'tx_jitter_ms': 10,
      'audio_rx_pkts': n * 10,
      'audio_rx_native_age_ms': 10,
      'audio_delay_ms': ?(receiveBufferedDelay ?? receiveDelay),
      if (receiveBufferedDelay != null) 'audio_pressure_delay_ms': receiveDelay,
      'audio_jb_target_ms': receiveTarget,
      'audio_tx_rtp_drops': audioDrops,
      'audio_loss_report_us': audioLoss,
      'audio_peer_soft_loss_duration_supported': 1,
      'audio_peer_soft_loss_report_us': 0,
      'audio_soft_loss_duration_supported': 1,
      'audio_local_soft_loss_report_us': 0,
      'video_tx_rtp_drops': 0,
      'tx_drops': 0,
      'video_tx_frames': n,
      'video_delivery_peers': {'p': decoder ?? _decoder(n)},
      ...extra,
    },
    sampledAt: _epoch.add(Duration(seconds: n)),
    sourceBudgetPressured: sourcePressure,
    filledJitterReserveConfirmed: filledJitterReserveConfirmed,
    quietPlayoutConfirmed: quietPlayoutConfirmed,
    audioBufferDelayOnly: audioBufferDelayOnly,
    handoverBufferHold: handoverBufferHold,
    audioRtpLossCovered: audioRtpLossCovered,
    preserveCadenceOnVideoLoss: preserveCadenceOnVideoLoss,
    allowResolutionProbe: allowResolutionProbe,
    relayCamera: relayCamera,
    videoSendExpected: videoExpected,
    requireAudioReceivePlayout: true,
    requirePeerAudioPlayout: true,
    receiveAudioExpected: true,
    audioReceiveDelayMs: receiveBufferedDelay == null ? receiveDelay : null,
    audioReceiveTargetDelayMs: receiveTarget,
    peerAudioDelayMs: peerDelay,
    peerCurrentAudioDelayMs: peerCurrentDelay ?? peerDelay,
    peerBufferedAudioDelayMs: peerBufferedDelay,
    peerTargetAudioDelayMs: peerTarget,
    peerAudioSampleSequence: peerSequence ?? n,
    peerAudioReportAge: peerReportAge,
    peerAudioBufferGrowing: peerGrowing,
    audioInterrupted: interrupted,
    expectedVideoFeedbackReports: expectedReceivers,
    expectedAudioFeedbackReports: expectedReceivers,
  );
  if (apply) a.applyPendingTarget((_) => true);
}

CallBitrateAdapter _started() {
  final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
  a.applyPendingTarget((_) => true);
  a.applyPendingPause((_) => true);
  _sample(a, 1, rtt: 100);
  _sample(a, 2, rtt: 100);
  expect(a.acknowledgedTarget, (maxBitrateKbps: 30, maxFps: 2.0));
  return a;
}

void main() {
  const quietAudio = {
    'audio_local_soft_loss_window_ms': 0,
    'audio_peer_soft_loss_window_ms': 0,
  };

  test('a direct route can recover cadence after a cut and audio refill', () {
    diagnosticJournal.clear();
    addTearDown(diagnosticJournal.clear);
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 3,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    void observe(
      int n, {
      int route = 1,
      int? peerSequence,
      Duration? peerReportAge,
      int videoDrops = 1,
      bool sourcePressure = false,
      bool interrupted = false,
      int? peerQueue = 90,
      Map<String, dynamic>? decoder,
      bool apply = true,
    }) => _sample(
      a,
      n,
      rtt: 91,
      receiveDelay: 89,
      receiveBufferedDelay: 89,
      peerDelay: 90,
      peerBufferedDelay: peerQueue,
      receiveTarget: 500,
      peerTarget: 500,
      peerSequence: peerSequence,
      peerReportAge: peerReportAge,
      sourcePressure: sourcePressure,
      interrupted: interrupted,
      decoder: decoder,
      apply: apply,
      extra: {
        ...quietAudio,
        'audio_rtt_route_epoch': route,
        'video_rtt_route_epoch': route,
        'video_tx_rtp_drops': videoDrops,
      },
    );

    observe(1, route: 0, videoDrops: 0);
    a.noteDirectHandover(_epoch.add(const Duration(seconds: 2)));
    observe(2, peerSequence: 1, videoDrops: 0);
    observe(3);
    const reduced = (maxBitrateKbps: 45, maxFps: 3.0);
    expect(a.acknowledgedTarget, reduced);

    for (var n = 4; n <= 14; n++) {
      observe(n, peerSequence: 3);
      expect(a.acknowledgedTarget, reduced);
    }
    observe(15, sourcePressure: true);
    observe(16, peerSequence: 15, peerReportAge: const Duration(seconds: 1));
    expect(a.acknowledgedTarget, reduced);
    observe(17, peerQueue: null);
    expect(a.acknowledgedTarget, reduced);
    observe(18);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 68, maxFps: 4.5));
    observe(19, peerReportAge: Duration.zero, decoder: _decoder(18));
    expect(a.acknowledgedTarget, (maxBitrateKbps: 68, maxFps: 4.5));
    observe(
      20,
      peerSequence: 19,
      peerReportAge: const Duration(seconds: 1),
      apply: false,
    );
    expect(a.applyPendingTarget((_) => false), isFalse);
    expect(a.applyPendingTarget((_) => true), isTrue);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 100, maxFps: 6.75));
    observe(
      21,
      peerSequence: 19,
      peerReportAge: const Duration(milliseconds: 1500),
    );
    expect(a.acknowledgedTarget, (maxBitrateKbps: 100, maxFps: 6.75));
    observe(22, peerReportAge: const Duration(seconds: 2));
    expect(a.acknowledgedTarget, (maxBitrateKbps: 100, maxFps: 6.75));
    observe(23, peerReportAge: Duration.zero);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 100, maxFps: 8.0));
    observe(24);
    expect(a.acknowledgedTarget!.maxFps, 8);
    observe(25, interrupted: true);
    expect(a.acknowledgedTarget!.maxFps, lessThan(8));
    if (kDiagnosticReportEnabled) {
      final events = diagnosticJournal.toJson()['events'] as List;
      expect(
        events
            .where((row) => row['event'] == 'videoDirectRecoveryProbe')
            .map((row) => (
              row['values']['videoConfiguredFps'],
              row['values']['videoDirectRecoveryPeerReportAgeMs'],
            )),
        [(4.5, null), (6.75, 1000), (8.0, 0)],
      );
    }
  });

  for (final peerLag in [false, true]) {
    test('subsecond lag alone does not pause verified audio, peer=$peerLag', () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 60,
        initialLevel: 4,
      );
      a.applyPendingTarget((_) => true);
      a.applyPendingPause((_) => true);
      void observe(int n, int buffered) {
        _sample(
          a,
          n,
          rtt: 138,
          receiveDelay: peerLag ? 123 : 758,
          receiveBufferedDelay: peerLag ? 123 : buffered,
          peerDelay: peerLag ? 758 : 123,
          peerBufferedDelay: peerLag ? buffered : 123,
          receiveTarget: 500,
          peerTarget: 500,
          relayCamera: true,
          extra: {...quietAudio, 'audio_rx_native_age_ms': 648},
        );
        a.applyPendingPause((_) => true);
      }

      for (var n = 1; n <= 8; n++) {
        observe(n, 181);
        expect(a.audioBufferPressure, isTrue);
        expect(a.acknowledgedTarget!.maxFps, 1);
        expect(a.acknowledgedPause, isFalse);
      }
      observe(9, 740);
      observe(10, 740);
      expect(a.acknowledgedPause, isTrue);
    });
  }

  test('sparse recovery tolerates one brief receive gap with quiet queues', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 4,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    void observe(int n, {int age = 213, int rtt = 138, bool failed = false}) {
      _sample(
        a,
        n,
        rtt: rtt,
        receiveDelay: 173,
        receiveBufferedDelay: 173,
        peerDelay: 758,
        peerBufferedDelay: 181,
        receiveTarget: 500,
        peerTarget: 500,
        relayCamera: true,
        interrupted: failed,
        extra: {...quietAudio, 'audio_rx_native_age_ms': age},
      );
      a.applyPendingPause((_) => true);
    }

    for (var n = 1; n <= 4; n++) {
      observe(n, failed: true);
    }
    expect(a.acknowledgedPause, isTrue);
    for (var n = 5; n <= 8; n++) {
      observe(n, rtt: 7913);
      expect(a.acknowledgedPause, isTrue);
    }
    observe(9);
    observe(10, age: 648);
    observe(11);
    expect(a.acknowledgedPause, isTrue);
    observe(12);
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget!.maxFps, 1);
  });

  test('upstream lag alone permits the one-fps trial after playout recovers', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 4,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    void observe(int n, int buffered, {bool interrupted = false}) {
      _sample(
        a,
        n,
        rtt: 80,
        receiveDelay: 520,
        receiveBufferedDelay: buffered,
        peerBufferedDelay: 60,
        audioBufferDelayOnly: !interrupted,
        interrupted: interrupted,
        extra: {
          'audio_local_soft_loss_window_ms': 0,
          'audio_peer_soft_loss_window_ms': 0,
        },
      );
      a.applyPendingPause((_) => true);
    }

    for (var n = 1; n <= 4; n++) {
      observe(n, 440, interrupted: true);
    }
    expect(a.acknowledgedPause, isTrue);
    for (var n = 5; n <= 8; n++) {
      observe(n, 440);
      expect(a.acknowledgedPause, isTrue);
    }
    observe(9, 100);
    observe(10, 100, interrupted: true);
    observe(11, 100);
    observe(12, 100);
    expect(a.acknowledgedPause, isTrue);
    observe(13, 100);
    expect(a.acknowledgedPause, isFalse);
    for (var n = 14; n <= 18; n++) {
      observe(n, 100);
      expect(a.acknowledgedTarget!.maxFps, 1);
    }
  });

  test('one decoder-acknowledged video step funds pixels before cadence', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 3,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    final initial = a.acknowledgedTarget!;

    void observe(int n, int decoded) => _sample(
      a,
      n,
      rtt: 80,
      allowResolutionProbe: true,
      decoder: _decoder(decoded),
      extra: {
        'video_audio_feedback_state': 0,
        'video_audio_pixel_cuts': 1,
        'video_frame_pixel_cap': 7200,
        'video_encoder_target_bps': 62000,
      },
    );

    for (var n = 1; n <= 6 && a.acknowledgedTarget == initial; n++) {
      observe(n, n);
    }
    final trial = a.acknowledgedTarget!;
    expect(trial.maxFps, initial.maxFps);
    expect(trial.maxBitrateKbps, greaterThan(initial.maxBitrateKbps));
    expect(
      trial.maxBitrateKbps,
      lessThanOrEqualTo((initial.maxBitrateKbps * 1.25).ceil()),
    );
    observe(7, 1);
    expect(a.acknowledgedTarget, trial);
    for (var n = 8; n <= 13 && a.acknowledgedTarget == trial; n++) {
      observe(n, n);
    }
    expect(a.acknowledgedTarget!.maxFps, greaterThan(trial.maxFps));
  });

  test('relay video ramps on fresh direct audio and decoder reports', () {
    final adapter = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      videoFpsCeiling: 30,
    );
    adapter.applyPendingTarget((_) => true);
    adapter.applyPendingPause((_) => true);
    void observe(int n, int route, int sequence, int decoded) => _sample(
      adapter,
      n,
      relayCamera: route == 1,
      peerSequence: sequence,
      decoder: {..._decoder(decoded), 'route_epoch': route},
      extra: {
        'audio_rtt_route_epoch': route,
        'video_rtt_route_epoch': route,
        'audio_local_soft_loss_window_ms': 0,
        'audio_peer_soft_loss_window_ms': 0,
      },
    );
    for (var n = 1; n <= 4; n++) {
      observe(n, 1, n, n);
    }
    const relay = (maxBitrateKbps: 100, maxFps: 8.0);
    expect(adapter.acknowledgedTarget, relay);
    adapter.noteDirectHandover(_epoch.add(const Duration(seconds: 5)));
    observe(5, 1, 5, 5); // Reports can still belong to the relay.
    observe(6, 2, 5, 6);
    observe(7, 2, 5, 7); // The decoder advanced, but audio is still cached.
    expect(adapter.acknowledgedTarget, relay);
    observe(8, 2, 6, 7);
    expect(adapter.acknowledgedTarget, (maxBitrateKbps: 200, maxFps: 16.0));
    observe(9, 2, 7, 7); // A rate change needs a fresh decoder acknowledgement.
    expect(adapter.acknowledgedTarget!.maxFps, 16);
  });

  void checkHandoverResumeWithoutRtt(int delay) {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 4,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    void observe(
      int n,
      int route,
      int sequence, {
      bool interrupted = false,
      int receiveAgeMs = 10,
    }) {
      _sample(
        a,
        n,
        rtt: route == 1 ? 80 : 0,
        relayCamera: route == 1,
        peerSequence: sequence,
        interrupted: interrupted,
        extra: {
          'audio_rtt_route_epoch': route,
          'video_rtt_route_epoch': route,
          'audio_feedback_reports': route == 1 ? 1 : 0,
          'video_feedback_reports': route == 1 ? 1 : 0,
          'audio_rx_native_age_ms': receiveAgeMs,
          'audio_local_soft_loss_window_ms': 0,
          'audio_peer_soft_loss_window_ms': 0,
        },
      );
      a.applyPendingPause((_) => true);
    }

    observe(1, 1, 7);
    for (var n = 2; n <= 4; n++) {
      observe(n, 1, n + 6, interrupted: true);
    }
    expect(a.acknowledgedPause, isTrue);
    a.noteDirectHandover(_epoch.add(const Duration(seconds: 5)));
    for (var n = 5; n <= 8 + delay; n++) {
      observe(n, 2, 10); // The only peer report is from the relay.
      expect(a.acknowledgedPause, isTrue);
    }
    observe(9 + delay, 2, 11);
    observe(10 + delay, 2, 11, interrupted: true);
    observe(11 + delay, 2, 12);
    observe(12 + delay, 2, 12, receiveAgeMs: 650);
    expect(a.acknowledgedPause, isTrue);
    observe(13 + delay, 2, 12);
    expect(a.acknowledgedPause, isTrue);
    observe(14 + delay, 2, 12);
    expect(a.acknowledgedPause, isFalse);
    expect(a.acknowledgedTarget!.maxFps, 1);
  }

  test(
    'a direct handover can reopen the sparse camera before an RTT echo',
    () => checkHandoverResumeWithoutRtt(0),
  );

  test(
    'a paused camera can reopen before an RTT echo after startup expires',
    () => checkHandoverResumeWithoutRtt(20),
  );

  test('late native resume opens a fresh decoder-acknowledged direct ramp', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 4,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    void observe(int n, int route, int decoded, {bool interrupted = false}) {
      _sample(
        a,
        n,
        rtt: 80,
        receiveTarget: 500,
        peerTarget: 500,
        relayCamera: route == 1,
        interrupted: interrupted,
        decoder: {..._decoder(decoded), 'route_epoch': route},
        extra: {
          'audio_rtt_route_epoch': route,
          'video_rtt_route_epoch': route,
          'audio_local_soft_loss_window_ms': 0,
          'audio_peer_soft_loss_window_ms': 0,
        },
      );
      a.applyPendingPause((_) => true);
    }

    observe(1, 1, 1);
    for (var n = 2; n <= 4; n++) {
      observe(n, 1, 1, interrupted: true);
    }
    expect(a.acknowledgedPause, isTrue);
    a.noteDirectHandover(_epoch.add(const Duration(seconds: 5)));
    for (var n = 5; n <= 24; n++) {
      observe(n, 2, 1, interrupted: true);
    }
    for (var n = 25; n <= 27; n++) {
      observe(n, 2, 1);
    }
    expect(a.acknowledgedPause, isFalse);
    observe(28, 2, 1);
    expect(a.acknowledgedTarget!.maxFps, 1);
    observe(29, 2, 29);
    expect(a.videoDeliveryDiagnostics['direct_handover_probe_eligible'], isTrue);
    expect(a.acknowledgedTarget!.maxFps, 2);
  });

  test('a resumed handover retains its bounded ramp until timing arrives', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 4,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    void observe(
      int n,
      int route,
      int decoded, {
      int rtt = 80,
      bool interrupted = false,
      bool apply = true,
    }) {
      _sample(
        a,
        n,
        rtt: rtt,
        receiveTarget: 500,
        peerTarget: 500,
        relayCamera: route == 1,
        interrupted: interrupted,
        decoder: {..._decoder(decoded), 'route_epoch': route},
        extra: {
          'audio_rtt_route_epoch': route,
          'video_rtt_route_epoch': route,
          'audio_feedback_reports': rtt == 0 ? 0 : 1,
          'audio_local_soft_loss_window_ms': 0,
          'audio_peer_soft_loss_window_ms': 0,
        },
        apply: apply,
      );
      a.applyPendingPause((_) => true);
    }

    observe(1, 1, 1);
    for (var n = 2; n <= 4; n++) {
      observe(n, 1, 1, interrupted: true);
    }
    expect(a.acknowledgedPause, isTrue);
    a.noteDirectHandover(_epoch.add(const Duration(seconds: 5)));
    for (var n = 5; n <= 24; n++) {
      observe(n, 2, 1, rtt: 0, interrupted: true);
    }
    for (var n = 25; n <= 27; n++) {
      observe(n, 2, 1, rtt: 0);
    }
    expect(a.acknowledgedPause, isFalse);
    for (var n = 28; n <= 45; n++) {
      observe(n, 2, n, rtt: 0);
      expect(a.acknowledgedTarget!.maxFps, 1);
    }
    observe(46, 2, 46, apply: false);
    expect(a.videoDeliveryDiagnostics['direct_handover_probe_eligible'], isTrue);
    expect(a.applyPendingTarget((_) => false), isFalse);
    expect(a.acknowledgedTarget!.maxFps, 1);
    observe(61, 2, 61);
    expect(a.acknowledgedTarget!.maxFps, 2);
    observe(62, 2, 61); // No decoder ACK beyond the applied probe.
    expect(a.acknowledgedTarget!.maxFps, 2);
    observe(63, 2, 63);
    expect(a.acknowledgedTarget!.maxFps, 4);
    observe(74, 2, 74);
    expect(a.videoDeliveryDiagnostics['direct_handover_probe_eligible'], isFalse);
  });

  test(
    'a handover buffer hold preserves cadence until actual audio failure',
    () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 60,
        initialLevel: 1,
      );
      a.applyPendingTarget((_) => true);
      a.applyPendingPause((_) => true);
      _sample(a, 1, extra: {'audio_rtt_route_epoch': 1});
      a.noteDirectHandover(_epoch.add(const Duration(seconds: 2)));
      for (var n = 2; n <= 3; n++) {
        _sample(
          a,
          n,
          receiveDelay: 559,
          peerSequence: 1,
          handoverBufferHold: true,
          extra: {'audio_rtt_route_epoch': 2},
        );
      }
      expect(a.acknowledgedTarget!.maxFps, 30);
      _sample(a, 4, interrupted: true, extra: {'audio_rtt_route_epoch': 2});
      expect(a.acknowledgedTarget!.maxFps, lessThan(30));
    },
  );

  test('relay camera starts with a bounded decoder-acknowledged ramp', () {
    final adapter = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
    adapter.applyPendingTarget((_) => true);
    adapter.applyPendingPause((_) => true);
    const audio = {
      'audio_local_soft_loss_window_ms': 0,
      'audio_peer_soft_loss_window_ms': 0,
    };

    _sample(adapter, 1, relayCamera: true, extra: audio);
    _sample(adapter, 2, relayCamera: true, decoder: _decoder(1), extra: audio);
    expect(adapter.acknowledgedTarget!.maxFps, 1);

    _sample(adapter, 3, relayCamera: true, extra: audio);
    expect(adapter.acknowledgedTarget!.maxFps, 2);
    _sample(adapter, 4, relayCamera: true, sourcePressure: true, extra: audio);
    expect(adapter.acknowledgedTarget!.maxFps, 2);
    _sample(adapter, 5, relayCamera: true, extra: audio);
    expect(adapter.acknowledgedTarget!.maxFps, 4);
    _sample(adapter, 6, relayCamera: true, extra: audio);
    expect(adapter.acknowledgedTarget, (maxBitrateKbps: 100, maxFps: 8.0));

    _sample(adapter, 7, relayCamera: true, interrupted: true, extra: audio);
    expect(adapter.acknowledgedTarget!.maxFps, lessThan(8));
  });

  for (final receiveDelay in [90, 305]) {
    test(
      'delivered video grows above the floor after audio recovers to $receiveDelay ms',
      () {
        final source = CallAudioSourcePressure(singlePeerPlayout: true);
        final adapter = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
        adapter.applyPendingTarget((_) => true);
        adapter.applyPendingPause((_) => true);
        const stats = {
          'audio_rtt_route_epoch': 1,
          'rtt_ms': 81,
          'worker_stalled': 0,
          'audio_soft_loss_duration_supported': 1,
          'audio_local_soft_loss_report_us': 0,
          'audio_peer_soft_loss_duration_supported': 1,
          'audio_peer_soft_loss_report_us': 0,
          'audio_local_soft_loss_window_ms': 56.5,
          'audio_peer_soft_loss_window_ms': 93,
        };

        for (var n = 1; n <= 8; n++) {
          final sequence = n < 7 ? 1 : 2;
          final pressure = source.observe(
            sampledAt: _epoch.add(Duration(seconds: n)),
            sendExpected: true,
            receiveExpected: true,
            requirePeerPlayout: true,
            peerDelayMs: 100,
            peerCurrentDelayMs: 100,
            peerTargetDelayMs: 80,
            peerSampleSequence: sequence,
            peerBufferGrowing: false,
            receiveDelayMs: receiveDelay,
            receiveTargetDelayMs: 300,
            receiveAgeMs: 10,
            interrupted: n == 1,
            recovered: n > 1,
            audioTxDrops: 0,
            nativeStats: stats,
          );
          _sample(
            adapter,
            n,
            receiveDelay: receiveDelay,
            receiveTarget: 300,
            peerDelay: 100,
            peerTarget: 80,
            peerSequence: sequence,
            sourcePressure:
                pressure == true || source.waitingForReserveConfirmation,
            quietPlayoutConfirmed: source.quietPlayoutConfirmed,
            extra: stats,
          );
          if (n < 7) expect(adapter.acknowledgedTarget?.maxFps, 1);
          if (receiveDelay == 90 && n == 7) {
            expect(
              adapter.acknowledgedTarget!.maxFps,
              inInclusiveRange(1, 1.25),
            );
          }
        }

        expect(adapter.acknowledgedTarget!.maxFps, greaterThan(1));
      },
    );
  }

  test('a direct trial keeps cadence through decoded audio buffer peaks', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 1,
    );
    a.prepareVideoSend(
      const {},
      requirePeerAudioPlayout: true,
      receiveAudioExpected: true,
      allowInitialVideoTrial: true,
    );
    const starting = (maxBitrateKbps: 450, maxFps: 30.0);
    expect(a.targetForStart, starting);
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    for (var n = 1; n <= 5; n++) {
      _sample(
        a,
        n,
        receiveDelay: 446,
        receiveTarget: 380,
        audioBufferDelayOnly: true,
      );
      expect(a.acknowledgedTarget, starting);
      expect(a.audioReserve, isFalse);
    }

    _sample(a, 6, receiveDelay: 446, interrupted: true);
    expect(a.acknowledgedTarget!.maxFps, lessThan(30));
  });

  test('covered audio loss holds video and video loss cuts bitrate first', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 1,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    _sample(a, 1, audioBufferDelayOnly: true);
    _sample(a, 2, audioLoss: 1000000, audioRtpLossCovered: true);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 450, maxFps: 30.0));

    _sample(
      a,
      3,
      preserveCadenceOnVideoLoss: true,
      extra: {'video_tx_rtp_drops': 1},
    );
    expect(a.acknowledgedTarget, (maxBitrateKbps: 225, maxFps: 30.0));

    _sample(a, 4, interrupted: true, preserveCadenceOnVideoLoss: true);
    expect(a.acknowledgedTarget!.maxFps, lessThan(30));
  });

  test('decoder-backed bitrate growth respects the active cadence ceiling', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      videoFpsCeiling: 30,
      initialLevel: 1,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);

    for (var n = 1; n <= 16; n++) {
      _sample(a, n, rtt: 100);
      expect(a.acknowledgedTarget!.maxFps, 30);
    }
    expect(a.acknowledgedTarget!.maxBitrateKbps, greaterThan(450));
  });

  test(
    'late audio feedback limits the direct trial without stalling video',
    () {
      final a = CallBitrateAdapter(
        baseBitrateKbps: 900,
        baseFps: 60,
        initialLevel: 1,
      );
      a.prepareVideoSend(
        const {},
        requirePeerAudioPlayout: true,
        allowInitialVideoTrial: true,
      );
      a.applyPendingTarget((_) => true);
      for (var n = 1; n <= 12; n++) {
        _sample(a, n, peerDelay: null, extra: {'audio_feedback_reports': 0});
        expect(
          a.acknowledgedTarget,
          n < 6
              ? (maxBitrateKbps: 450, maxFps: 30.0)
              : (maxBitrateKbps: 90, maxFps: 6.0),
        );
      }
      _sample(a, 13, peerDelay: null, interrupted: true);
      expect(a.acknowledgedTarget!.maxFps, lessThan(6));
    },
  );

  test('a direct trial starts sparse if audio is already interrupted', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      initialLevel: 1,
    );
    a.prepareVideoSend(
      const {},
      audioInterrupted: true,
      requirePeerAudioPlayout: true,
      allowInitialVideoTrial: true,
    );
    expect(a.targetForStart.maxFps, 1);
  });

  Map<String, dynamic> videoTiming() => {
    'rtt_ms': 0,
    'audio_feedback_reports': 0,
    'audio_rtt_route_epoch': 0,
    'video_rtt_route_epoch': 0,
    'video_feedback_rtt_ms': 12,
    'video_feedback_loss_pct': 0,
  };

  test('measured video RTT can fund startup before audio RR timing', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    for (var n = 1; n <= 8; n++) {
      _sample(a, n, extra: videoTiming());
    }
    expect(a.acknowledgedTarget!.maxFps, greaterThanOrEqualTo(30));
    expect(a.acknowledgedTarget!.maxBitrateKbps, lessThanOrEqualTo(900));
    expect(a.audioReserve, isFalse);
  });

  for (final condition in [
    'newer video RTT',
    'unknown report ages',
    'recent audio warning',
    'old video RTT',
    'severe audio RTT',
    'video still has high RTT',
    'unconfirmed filled reserve',
    'recent audio repair',
    'source pressure',
    'growing playout buffer',
    'no new decoder ACK',
    'different route epoch',
  ]) {
    test('post-jitter decoder probe with $condition', () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
      a.applyPendingTarget((_) => true);
      a.applyPendingPause((_) => true);
      for (var n = 1; n <= 5; n++) {
        _sample(
          a,
          n,
          rtt: n == 1 ? 13 : 679,
          receiveDelay: 590,
          receiveTarget: 450,
          peerDelay: 576,
          peerTarget: 450,
          filledJitterReserveConfirmed: true,
          decoder: condition == 'no new decoder ACK' ? _decoder(1) : null,
          extra: {'audio_rtt_route_epoch': 0, 'video_rtt_route_epoch': 0},
        );
      }
      final before = a.acknowledgedTarget!;
      expect(before.maxFps, 1);
      _sample(
        a,
        6,
        rtt: condition == 'severe audio RTT' ? 2000 : 679,
        receiveDelay: 590,
        receiveTarget: 450,
        peerDelay: 576,
        peerTarget: 450,
        filledJitterReserveConfirmed: condition != 'unconfirmed filled reserve',
        sourcePressure: condition == 'source pressure',
        peerGrowing: condition == 'growing playout buffer',
        decoder: condition == 'no new decoder ACK' ? _decoder(1) : null,
        extra: {
          'audio_rtt_route_epoch': 0,
          'video_rtt_route_epoch': condition == 'different route epoch' ? 1 : 0,
          'video_feedback_rtt_ms': condition == 'video still has high RTT'
              ? 520
              : 14,
          'video_feedback_loss_pct': 0,
          if (condition != 'unknown report ages') ...{
            'audio_feedback_age_ms': condition == 'recent audio warning'
                ? 500
                : 2322,
            'video_feedback_age_ms': condition == 'old video RTT' ? 1500 : 572,
          },
          if (condition == 'recent audio repair')
            'audio_local_concealment_report_us': 100,
        },
      );
      expect(
        a.acknowledgedTarget!.maxFps,
        condition == 'newer video RTT' ? 1.25 : 1,
      );
      expect(a.audioReserve, isFalse);
      final diagnostics = a.bufferDiagnostics['latest'] as Map;
      expect(
        diagnostics['rtt_ms'],
        condition == 'severe audio RTT' ? 2000 : 679,
      );
      if (condition == 'newer video RTT') {
        expect(diagnostics['newer_video_rtt_for_probe'], isTrue);
        _sample(
          a,
          7,
          rtt: 679,
          receiveDelay: 590,
          receiveTarget: 450,
          peerDelay: 576,
          peerTarget: 450,
          filledJitterReserveConfirmed: true,
          decoder: _decoder(6),
          extra: {
            'audio_rtt_route_epoch': 0,
            'video_rtt_route_epoch': 0,
            'video_feedback_rtt_ms': 14,
            'video_feedback_loss_pct': 0,
            'audio_feedback_age_ms': 3322,
            'video_feedback_age_ms': 572,
          },
        );
        expect(a.acknowledgedTarget!.maxFps, 1.25);
      }
    });
  }

  test(
    'a handover needs a new audio playout report before borrowing video RTT',
    () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
      a.applyPendingTarget((_) => true);
      a.applyPendingPause((_) => true);
      _sample(a, 1, extra: videoTiming());
      _sample(a, 2, extra: videoTiming());
      final before = a.acknowledgedTarget!;
      expect(before.maxFps, 2);
      final newRoute = {
        ...videoTiming(),
        'audio_rtt_route_epoch': 1,
        'video_rtt_route_epoch': 1,
      };
      for (var n = 3; n <= 6; n++) {
        _sample(a, n, peerSequence: 2, extra: newRoute);
        expect(
          a.acknowledgedTarget,
          before,
          reason: 'cached audio health belongs to the previous route',
        );
      }
      _sample(a, 7, peerSequence: 3, extra: newRoute);
      expect(a.acknowledgedTarget!.maxFps, greaterThan(before.maxFps));
      expect(
        a.acknowledgedTarget!.maxFps,
        lessThanOrEqualTo(before.maxFps * 2),
      );
      a.invalidateAppliedState();
      a.applyPendingTarget((_) => true);
      a.applyPendingPause((_) => true);
      _sample(a, 1, extra: videoTiming());
      _sample(a, 2, extra: videoTiming());
      expect(
        a.bufferDiagnostics['latest'],
        containsPair('video_timing_fallback', true),
        reason: 'a replacement engine must not inherit an old route baseline',
      );
    },
  );

  for (final fault in [
    'unknown video RTT',
    'missing video RR',
    'video worker stalled',
    'audio worker stalled',
    'missing route epoch',
    'different route epoch',
    'missing local playout',
    'missing peer playout',
    'receive outage',
    'local buffer pressure',
    'peer buffer pressure',
    'audio loss',
    'audio drops',
    'video loss',
    'audio jitter',
    'severe audio RTT',
    'peer buffer growing',
    'high peer target',
    'cached decoder ACK',
    'inconsistent peer current',
    'partial receiver reports',
    'missing decoder reports',
  ]) {
    test('video timing preserves the $fault guard', () {
      final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
      a.applyPendingTarget((_) => true);
      a.applyPendingPause((_) => true);
      for (var n = 1; n <= 4; n++) {
        _sample(
          a,
          n,
          receiveDelay: fault == 'missing local playout'
              ? null
              : fault == 'local buffer pressure'
              ? 500
              : 60,
          peerDelay: fault == 'missing peer playout'
              ? null
              : fault == 'peer buffer pressure'
              ? 500
              : 60,
          peerCurrentDelay: fault == 'inconsistent peer current' ? 900 : null,
          expectedReceivers: fault == 'partial receiver reports' ? 2 : 1,
          peerTarget: fault == 'high peer target' ? 500 : 60,
          peerGrowing: fault == 'peer buffer growing',
          audioLoss: fault == 'audio loss' ? n : 0,
          audioDrops: fault == 'audio drops' ? n : 0,
          decoder: fault == 'cached decoder ACK' ? _decoder(1) : null,
          extra: {
            ...videoTiming(),
            if (fault == 'partial receiver reports')
              'video_delivery_peers': {'p': _decoder(n), 'q': _decoder(n)},
            if (fault == 'missing decoder reports')
              'video_delivery_peers': <String, dynamic>{},
            if (fault == 'unknown video RTT') 'video_feedback_rtt_ms': 0,
            if (fault == 'missing video RR') 'video_feedback_reports': 0,
            if (fault == 'video worker stalled') 'video_worker_stalled': 1,
            if (fault == 'audio worker stalled') 'worker_stalled': 1,
            if (fault == 'missing route epoch') 'audio_rtt_route_epoch': null,
            if (fault == 'different route epoch') 'video_rtt_route_epoch': 1,
            if (fault == 'receive outage') 'audio_rx_native_age_ms': 1500,
            if (fault == 'video loss') 'video_feedback_loss_pct': 20,
            if (fault == 'audio jitter' || fault == 'severe audio RTT')
              'audio_feedback_reports': 1,
            if (fault == 'audio jitter') 'tx_jitter_ms': 90,
            if (fault == 'severe audio RTT') 'rtt_ms': 2000,
          },
        );
        expect(
          a.acknowledgedTarget!.maxFps,
          lessThanOrEqualTo(1),
          reason: fault,
        );
      }
    });
  }

  CallBitrateAdapter highBaseline() {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    _sample(a, 1, rtt: 420);
    _sample(a, 2, rtt: 420);
    return a;
  }

  test('a healthy high-baseline route earns bounded causal probes', () {
    final a = highBaseline();
    expect(a.acknowledgedTarget, (maxBitrateKbps: 19, maxFps: 1.25));
    _sample(a, 3, rtt: 450);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 24, maxFps: 1.5625));
    _sample(a, 4, rtt: 410);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 30, maxFps: 1.953125));
  });

  for (final failure in [
    'cached decoder',
    'unknown audio',
    'buffer growth',
    'loss',
    'queueing above baseline',
    'multi-second RTT',
  ]) {
    test('a high-baseline probe still refuses $failure', () {
      final a = highBaseline();
      final before = a.acknowledgedTarget!;
      for (var n = 3; n <= 7; n++) {
        _sample(
          a,
          n,
          rtt: failure == 'multi-second RTT'
              ? 2000
              : failure == 'queueing above baseline'
              ? 700
              : 420,
          peerDelay: failure == 'unknown audio' ? null : 60,
          peerGrowing: failure == 'buffer growth',
          loss: failure == 'loss' ? 1 : 0,
          decoder: failure == 'cached decoder' ? _decoder(2) : null,
        );
      }
      expect(a.acknowledgedTarget!.maxFps, lessThanOrEqualTo(before.maxFps));
      expect(
        a.acknowledgedTarget!.maxBitrateKbps,
        lessThanOrEqualTo(before.maxBitrateKbps),
      );
    });
  }

  test('a cautious sparse probe cannot double cadence from one FPS', () {
    final a = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 60);
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    _sample(a, 1, rtt: 100);
    _sample(a, 2);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 19, maxFps: 1.25));
  });

  test('engines without causal delivery telemetry retain their RTT gate', () {
    final a = CallBitrateAdapter(
      baseBitrateKbps: 900,
      baseFps: 60,
      supportsLowRateVideo: false,
    );
    a.applyPendingTarget((_) => true);
    a.applyPendingPause((_) => true);
    final before = a.acknowledgedTarget;
    _sample(a, 1, rtt: 100);
    for (var n = 2; n <= 7; n++) {
      _sample(a, n);
    }
    expect(a.acknowledgedTarget, before);
  });

  test('cautious RTT decoder probes preserve a live healthy audio path', () {
    final a = _started();
    _sample(a, 3);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));

    for (var n = 4; n <= 6; n++) {
      _sample(a, n, decoder: _decoder(3));
    }
    expect(
      a.acknowledgedTarget,
      (maxBitrateKbps: 38, maxFps: 2.5),
      reason: 'a timer and cached pre-probe frames cannot fund another probe',
    );
    _sample(a, 7);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 48, maxFps: 3.125));
    _sample(a, 8, rtt: 100);
    expect(
      a.acknowledgedTarget,
      (maxBitrateKbps: 96, maxFps: 6.25),
      reason: 'fresh healthy RTT restores the ordinary acknowledged startup',
    );
  });

  test('fresh causal RTT ACKs fund one bounded step per observation', () {
    final a = _started();
    _sample(a, 3);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));
    _sample(a, 4);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 48, maxFps: 3.125));
    _sample(a, 5);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 60, maxFps: 3.90625));
  });

  test('a confirmed filled jitter reserve permits bounded decoder probes', () {
    final a = _started();
    void observe(int n, {bool confirmed = true, int? decoderAt}) => _sample(
      a,
      n,
      rtt: 100,
      receiveDelay: 570,
      peerDelay: 570,
      receiveTarget: 450,
      peerTarget: 450,
      filledJitterReserveConfirmed: confirmed,
      decoder: _decoder(decoderAt ?? n),
    );

    for (var n = 3; n <= 9; n++) {
      observe(n, confirmed: false);
    }
    expect(a.acknowledgedTarget, (maxBitrateKbps: 30, maxFps: 2.0));
    observe(10);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));
    for (var n = 11; n <= 13; n++) {
      observe(n, decoderAt: 10);
      expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));
    }
    observe(14);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 48, maxFps: 3.125));
  });

  test('a quiet playout probe still yields to measured failures', () {
    for (final failure in ['growing', 'loss', 'interruption', 'source hold']) {
      final a = _started();
      for (var n = 3; n <= 8; n++) {
        _sample(
          a,
          n,
          rtt: 100,
          receiveDelay: 90,
          receiveTarget: 300,
          quietPlayoutConfirmed: true,
          peerGrowing: failure == 'growing',
          loss: failure == 'loss' ? 1 : 0,
          interrupted: failure == 'interruption',
          sourcePressure: failure == 'source hold',
        );
        expect(
          a.acknowledgedTarget!.maxFps,
          lessThanOrEqualTo(2),
          reason: failure,
        );
      }
    }
  });

  test('filled reserve probes await a newer peer report after handover', () {
    final a = _started();
    void observe(int n, int epoch, int sequence, {bool confirmed = true}) =>
        _sample(
          a,
          n,
          rtt: 100,
          receiveDelay: 570,
          peerDelay: 570,
          receiveTarget: 450,
          peerTarget: 450,
          peerSequence: sequence,
          filledJitterReserveConfirmed: confirmed,
          extra: {'audio_rtt_route_epoch': epoch},
        );

    for (var n = 3; n <= 9; n++) {
      observe(n, 0, n, confirmed: false);
    }
    observe(10, 0, 10);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));
    observe(11, 1, 10);
    observe(12, 1, 10);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));
    observe(13, 1, 11);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 48, maxFps: 3.125));
  });

  test('a filled reserve probe still yields to measured failures', () {
    for (final failure in ['growing', 'loss', 'interruption', 'source hold']) {
      final a = _started();
      for (var n = 3; n <= 8; n++) {
        _sample(
          a,
          n,
          rtt: 100,
          receiveDelay: 570,
          peerDelay: 570,
          receiveTarget: 450,
          peerTarget: 450,
          filledJitterReserveConfirmed: true,
          peerGrowing: failure == 'growing',
          loss: failure == 'loss' ? 1 : 0,
          interrupted: failure == 'interruption',
          sourcePressure: failure == 'source hold',
        );
        expect(
          a.acknowledgedTarget!.maxFps,
          lessThanOrEqualTo(2),
          reason: failure,
        );
      }
    }
  });

  test('a busy native worker cannot spend or bank a cautious probe', () {
    final a = _started();
    _sample(a, 3, apply: false);
    expect(a.applyPendingTarget((_) => false), isFalse);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 30, maxFps: 2.0));
    _sample(a, 4, peerDelay: null);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 30, maxFps: 2.0));
    _sample(a, 5);
    expect(a.acknowledgedTarget, (maxBitrateKbps: 38, maxFps: 2.5));
  });

  test('a rising local buffer withholds probes below the hard ceiling', () {
    final a = _started();
    final before = a.acknowledgedTarget;
    for (var n = 3; n <= 5; n++) {
      _sample(a, n, receiveDelay: 20 * n + 20, sourcePressure: true);
    }
    _sample(a, 6, receiveDelay: 140);
    expect(a.acknowledgedTarget, before);
    _sample(a, 7, receiveDelay: 150);
    expect(a.acknowledgedTarget, before);
  });

  test('a fresh receiver growth verdict withholds a cautious probe', () {
    final a = _started();
    final before = a.acknowledgedTarget!;
    for (var n = 3; n <= 7; n++) {
      _sample(a, n, peerGrowing: true);
      expect(a.acknowledgedTarget!.maxFps, lessThanOrEqualTo(before.maxFps));
    }
  });

  for (final failure in [
    'receive unknown',
    'peer unknown',
    'receive pressure',
    'peer pressure',
    'requested receive buffer',
    'requested peer buffer',
    'RTT failure',
    'reported loss',
    'fresh RTP loss',
    'audio admission drop',
    'source pressure',
    'camera off',
    'interruption',
    'worker stalled',
    'missing receiver',
    'cached decoder',
    'pre-probe decoder',
  ]) {
    test('RTT probe cannot bypass $failure', () {
      final a = _started();
      final before = a.acknowledgedTarget!;
      for (var n = 3; n <= 7; n++) {
        _sample(
          a,
          n,
          rtt: failure == 'RTT failure' ? 400 : 295,
          receiveDelay: failure == 'receive unknown'
              ? null
              : failure == 'receive pressure'
              ? 300
              : 60,
          peerDelay: failure == 'peer unknown'
              ? null
              : failure == 'peer pressure'
              ? 300
              : 60,
          receiveTarget: failure == 'requested receive buffer' ? 200 : 60,
          peerTarget: failure == 'requested peer buffer' ? 200 : 60,
          loss: failure == 'reported loss' ? 1 : 0,
          audioLoss: failure == 'fresh RTP loss' ? n * 1000000 : 0,
          audioDrops: failure == 'audio admission drop' ? n : 0,
          sourcePressure: failure == 'source pressure',
          videoExpected: failure != 'camera off',
          interrupted: failure == 'interruption',
          workerStalled: failure == 'worker stalled',
          expectedReceivers: failure == 'missing receiver' ? 2 : 1,
          decoder: failure == 'cached decoder'
              ? _decoder(2)
              : failure == 'pre-probe decoder'
              ? {..._decoder(n), 'timestamp': 2 * 90000}
              : null,
        );
      }
      expect(a.acknowledgedTarget!.maxFps, lessThanOrEqualTo(before.maxFps));
      expect(
        a.acknowledgedTarget!.maxBitrateKbps,
        lessThanOrEqualTo(before.maxBitrateKbps),
      );
    });
  }
}
