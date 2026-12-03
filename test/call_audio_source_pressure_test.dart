import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/state/call_audio_source_pressure.dart';
import 'package:xveil/state/call_peer_audio_playout.dart';
import 'package:xveil/domain/call_signal.dart';

void main() {
  final times = Expando<DateTime>();
  bool? sample(
    CallAudioSourcePressure policy, {
    bool send = true,
    bool receive = true,
    bool requirePeer = true,
    int? peer = 100,
    int? currentPeer,
    int? bufferedPeer,
    int? peerSequence,
    int? targetPeer,
    int? targetLocal,
    bool? peerGrowing,
    int? local = 100,
    int? bufferedLocal,
    int? age = 50,
    bool interrupted = false,
    int? drops = 0,
    Object? lossReportUs,
    Object? peerRecoveryReportUs,
    Object? concealmentReportUs,
    Object? localConcealmentReportUs,
    bool recovered = false,
    bool useMeasuredAudioDamage = false,
    bool directHandoverSettling = false,
    bool directHandoverFreshAudio = false,
    DateTime? at,
    Map<String, dynamic>? nativeStats,
  }) => policy.observe(
    nativeStats: nativeStats,
    sampledAt: times[policy] =
        at ??
        (times[policy] ?? DateTime(2026, 10, 19)).add(
          const Duration(seconds: 1),
        ),
    sendExpected: send,
    receiveExpected: receive,
    requirePeerPlayout: requirePeer,
    peerDelayMs: peer,
    peerCurrentDelayMs: currentPeer,
    peerBufferedDelayMs: bufferedPeer,
    peerSampleSequence: peerSequence,
    peerBufferGrowing: peerGrowing,
    peerTargetDelayMs: targetPeer,
    receiveTargetDelayMs: targetLocal,
    receiveDelayMs: local,
    receiveBufferedDelayMs: bufferedLocal,
    receiveAgeMs: age,
    interrupted: interrupted,
    audioTxDrops: drops,
    audioLossReportUs: lossReportUs,
    peerAudioRecoveryReportUs: peerRecoveryReportUs,
    peerAudioConcealmentReportUs: concealmentReportUs,
    localAudioConcealmentReportUs: localConcealmentReportUs,
    recovered: recovered,
    useMeasuredAudioDamage: useMeasuredAudioDamage,
    directHandoverSettling: directHandoverSettling,
    directHandoverFreshAudio: directHandoverFreshAudio,
  );

  void recover(
    CallAudioSourcePressure policy, {
    bool send = true,
    bool receive = true,
  }) {
    for (var i = 0; i < 11; i++) {
      expect(sample(policy, send: send, receive: receive), isTrue);
    }
    expect(sample(policy, send: send, receive: receive), isFalse);
  }

  const measured = <String, Object>{
    'worker_stalled': 0,
    'audio_soft_loss_duration_supported': 1,
    'audio_peer_soft_loss_duration_supported': 1,
    'audio_local_soft_loss_report_us': 0,
    'audio_peer_soft_loss_report_us': 0,
  };

  test(
    'fully measured healthy startup earns the bounded source trial in three samples',
    () {
      final policy = CallAudioSourcePressure();
      expect(sample(policy, nativeStats: measured), isTrue);
      expect(sample(policy, nativeStats: measured), isTrue);
      expect(sample(policy, nativeStats: measured), isFalse);
    },
  );

  test('partial measurements cannot contribute to fast source recovery', () {
    for (final partial in [
      {...measured, 'audio_peer_soft_loss_duration_supported': 0},
      {...measured, 'audio_soft_loss_duration_supported': 0},
      {...measured, 'worker_stalled': 1},
    ]) {
      final policy = CallAudioSourcePressure();
      for (var n = 0; n < 3; n++) {
        expect(sample(policy, nativeStats: partial), isTrue);
      }
      expect(sample(policy, nativeStats: measured), isTrue);
      expect(sample(policy, nativeStats: measured), isTrue);
      expect(sample(policy, nativeStats: measured), isFalse);
    }
  });

  test(
    'measured soft damage recovers promptly but cannot shorten hard failure recovery',
    () {
      final policy = CallAudioSourcePressure();
      recover(policy);
      final soft = {...measured, 'audio_peer_soft_loss_report_us': 1000};
      expect(sample(policy, nativeStats: soft), isTrue);
      expect(sample(policy, nativeStats: soft), isTrue);
      expect(sample(policy, nativeStats: soft), isTrue);
      expect(sample(policy, nativeStats: soft), isFalse);
      expect(sample(policy, nativeStats: soft, interrupted: true), isTrue);
      expect(
        sample(
          policy,
          nativeStats: {...soft, 'audio_peer_soft_loss_report_us': 2000},
        ),
        isTrue,
      );
      for (var n = 0; n < 11; n++) {
        expect(sample(policy, nativeStats: measured), isTrue);
      }
      expect(sample(policy, nativeStats: measured), isFalse);
    },
  );

  test(
    'pixel feedback distinguishes measured state from transport recovery',
    () {
      final policy = CallAudioSourcePressure();
      expect(sample(policy), isTrue); // Cold transport reservation remains.
      expect(policy.measuredAudioPressure, isFalse);
      expect(sample(policy, peer: null), isTrue);
      expect(policy.measuredAudioPressure, isNull);
      expect(sample(policy, local: 350), isTrue);
      expect(policy.measuredAudioPressure, isTrue);
      expect(sample(policy), isTrue); // Transport still earns its recovery.
      expect(policy.measuredAudioPressure, isFalse);
      expect(sample(policy, send: false, receive: false), isNull);
      expect(policy.measuredAudioPressure, isFalse);
    },
  );

  test(
    'filled measured reserves reopen the source trial after an interruption',
    () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      const stats = {...measured, 'rtt_ms': 420, 'audio_rtt_route_epoch': 0};
      bool? observe(int sequence, {bool interrupted = false, DateTime? at}) =>
          sample(
            policy,
            peer: 520,
            currentPeer: 520,
            peerSequence: sequence,
            peerGrowing: false,
            targetPeer: 500,
            local: 520,
            targetLocal: 500,
            interrupted: interrupted,
            at: at,
            nativeStats: stats,
          );

      expect(observe(10, interrupted: true), isTrue);
      expect(observe(11), isTrue);
      expect(observe(11), isTrue);
      expect(
        observe(11),
        isNull,
        reason: 'healthy audio stops renewing pressure without granting credit',
      );
      expect(policy.waitingForReserveConfirmation, isTrue);
      expect(observe(14), isFalse);
      expect(policy.waitingForReserveConfirmation, isFalse);

      expect(observe(15, interrupted: true), isTrue);
      expect(observe(16), isTrue);
      expect(observe(17, interrupted: true), isTrue);
      expect(observe(18), isTrue);
      expect(observe(19), isTrue);
      expect(observe(20), isFalse);

      expect(observe(21, interrupted: true), isTrue);
      expect(observe(22), isTrue);
      expect(observe(23), isTrue);
      final resume = times[policy]!.add(const Duration(seconds: 9));
      expect(observe(32, at: resume), isTrue);
      expect(observe(33, at: resume), isTrue);
      expect(observe(34), isTrue);
      expect(observe(35), isFalse);

      expect(observe(36, interrupted: true), isTrue);
      expect(observe(37), isTrue);
      expect(observe(37), isTrue);
      expect(observe(37), isNull);
      expect(policy.waitingForReserveConfirmation, isTrue);
      expect(observe(38, interrupted: true), isTrue);
      expect(policy.waitingForReserveConfirmation, isFalse);
    },
  );

  test(
    'unfilled or unverified reserves cannot accelerate recovery after interruption',
    () {
      const stats = {...measured, 'rtt_ms': 420, 'audio_rtt_route_epoch': 0};
      for (final missing in [
        'direction',
        'route',
        'feedback',
        'local reserve',
      ]) {
        final policy = CallAudioSourcePressure(singlePeerPlayout: true);
        expect(sample(policy, interrupted: true, nativeStats: stats), isTrue);
        for (var sequence = 1; sequence <= 5; sequence++) {
          expect(
            sample(
              policy,
              send: missing != 'direction',
              peer: 520,
              currentPeer: 520,
              peerSequence: sequence,
              peerGrowing: missing == 'feedback' ? null : false,
              targetPeer: 500,
              local: missing == 'local reserve' ? 100 : 520,
              targetLocal: 500,
              nativeStats: missing == 'route'
                  ? {...stats, 'audio_rtt_route_epoch': sequence}
                  : stats,
            ),
            isTrue,
            reason: missing,
          );
        }
      }
    },
  );

  for (final (delay, target) in [
    (570, 450),
    (591, 450),
    (645, 500),
    (659, 500),
  ]) {
    test(
      'steady $delay-ms reserve can recover source admission after interruption',
      () {
        final policy = CallAudioSourcePressure(singlePeerPlayout: true);
        const stats = {...measured, 'rtt_ms': 60, 'audio_rtt_route_epoch': 0};
        bool? observe(int sequence, {bool interrupted = false}) => sample(
          policy,
          peer: delay,
          currentPeer: delay - 2,
          peerSequence: sequence,
          peerGrowing: false,
          targetPeer: target,
          local: delay,
          targetLocal: target,
          interrupted: interrupted,
          nativeStats: stats,
        );

        expect(observe(10, interrupted: true), isTrue);
        expect(observe(11), isTrue);
        expect(observe(11), isTrue);
        expect(observe(11), isNull);
        expect(policy.waitingForReserveConfirmation, isTrue);
        expect(policy.filledJitterReserveConfirmed, isFalse);
        expect(observe(12), isFalse);
        expect(policy.waitingForReserveConfirmation, isFalse);
        expect(policy.filledJitterReserveConfirmed, isTrue);
        expect(observe(12), isFalse);
        expect(observe(13, interrupted: true), isTrue);
        expect(policy.filledJitterReserveConfirmed, isFalse);
      },
    );
  }

  test(
    'a confirmed high plateau recovers more slowly and still yields at the pressure rail',
    () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      const stats = {...measured, 'rtt_ms': 620, 'audio_rtt_route_epoch': 0};
      bool? observe(
        int sequence, {
        int delay = 705,
        bool interrupted = false,
      }) => sample(
        policy,
        peer: delay,
        currentPeer: delay,
        peerSequence: sequence,
        peerGrowing: false,
        targetPeer: 500,
        local: delay,
        targetLocal: 500,
        interrupted: interrupted,
        nativeStats: stats,
      );

      expect(observe(10, interrupted: true), isTrue);
      for (var n = 0; n < 20; n++) {
        // Polling the same peer report cannot confirm the plateau.
        expect(observe(11), isNot(isFalse));
        expect(policy.filledJitterReserveConfirmed, isFalse);
      }
      expect(policy.waitingForReserveConfirmation, isTrue);
      expect(observe(12), isFalse);
      expect(policy.filledJitterReserveConfirmed, isTrue);
      expect(policy.measuredAudioPressure, isNull);

      expect(observe(13, delay: 720), isTrue);
      expect(policy.filledJitterReserveConfirmed, isFalse);
      expect(policy.measuredAudioPressure, isTrue);
      for (var sequence = 14; sequence < 21; sequence++) {
        expect(observe(sequence), isNot(isFalse));
      }
      // Samples above the fast rail cannot be banked for the fast path.
      expect(observe(21, delay: 520), isNot(isFalse));
      expect(observe(22, delay: 520), isNot(isFalse));
      expect(observe(23, delay: 520), isFalse);
    },
  );

  test('an isolated measured impairment pauses evidence at a high plateau', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    const stats = {...measured, 'rtt_ms': 620, 'audio_rtt_route_epoch': 0};
    var sequence = 0;
    bool? observe({
      bool interrupted = false,
      bool recovered = false,
      int delay = 705,
    }) => sample(
      policy,
      peer: delay,
      currentPeer: delay,
      peerSequence: ++sequence,
      peerGrowing: false,
      targetPeer: 500,
      local: delay,
      targetLocal: 500,
      interrupted: interrupted,
      recovered: recovered,
      nativeStats: stats,
    );

    expect(observe(interrupted: true), isTrue);
    // Five samples establish the local trend. Ten subsequent usable
    // observations straddle the fast rail without earning its shortcut.
    for (var n = 1; n <= 14; n++) {
      expect(observe(delay: n.isEven ? 705 : 650), isTrue);
    }
    expect(observe(recovered: true), isTrue);
    expect(observe(), isTrue);
    expect(observe(), isTrue);
    expect(policy.filledJitterReserveConfirmed, isFalse);

    expect(observe(), isTrue);
    expect(observe(), isFalse);
    expect(policy.filledJitterReserveConfirmed, isTrue);
  });

  test(
    'a stable high reserve can recover through measured subthreshold trims',
    () {
      for (final (localDamage, peerDamage) in [
        (null, 80),
        (-1, 80),
        (double.nan, 80),
        (600, 80),
        (80, 600),
        (80, null),
        (599.5, 80),
      ]) {
        final policy = CallAudioSourcePressure(singlePeerPlayout: true);
        bool? observe(int n, {int report = 0, num? laterDamage}) => sample(
          policy,
          peer: 713,
          currentPeer: 713,
          peerSequence: 1 + n ~/ 5,
          peerGrowing: false,
          targetPeer: 500,
          local: 713,
          targetLocal: 500,
          interrupted: n == 0,
          recovered: n != 0 && n.isEven,
          nativeStats: {
            ...measured,
            'rtt_ms': 620,
            'audio_rtt_route_epoch': 0,
            'audio_local_soft_loss_report_us': report,
            'audio_local_soft_loss_window_ms': laterDamage ?? localDamage,
            'audio_peer_soft_loss_window_ms': peerDamage,
          },
        );

        expect(observe(0), isTrue);
        final verdicts = [for (var n = 1; n <= 23; n++) observe(n)];
        if (localDamage == 599.5) {
          expect(verdicts.take(15), everyElement(isNot(isFalse)));
          expect(verdicts.skip(15), everyElement(isFalse));
          expect(policy.filledJitterReserveConfirmed, isTrue);
          expect(observe(24, laterDamage: 600), isNull);
          expect(policy.filledJitterReserveConfirmed, isFalse);
          expect(observe(25, report: 4000), isTrue);
          expect(policy.filledJitterReserveConfirmed, isFalse);
          expect(policy.measuredAudioPressure, isTrue);
        } else {
          expect(
            verdicts,
            everyElement(isNot(isFalse)),
            reason: '$localDamage/$peerDamage',
          );
          expect(policy.filledJitterReserveConfirmed, isFalse);
        }
      }
    },
  );

  test('a measured steady reserve stops extending the pressure lease', () {
    for (final (peerDamage, peerProbe, localProbe, permitsProbe) in [
      (8, null, null, true),
      (600, null, null, false),
      (null, null, null, false),
      (900, 299, 6, true),
      (900, 300, 6, false),
      (900, 299, null, false),
    ]) {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      bool? observe({
        int sequence = 2,
        int delay = 705,
        int route = 0,
        bool interrupted = false,
      }) => sample(
        policy,
        peer: delay,
        currentPeer: delay,
        peerSequence: sequence,
        peerGrowing: false,
        targetPeer: 500,
        local: delay,
        targetLocal: 500,
        interrupted: interrupted,
        nativeStats: {
          ...measured,
          'rtt_ms': 620,
          'audio_rtt_route_epoch': route,
          'audio_local_soft_loss_window_ms': 0,
          'audio_peer_soft_loss_window_ms': peerDamage,
          'audio_local_soft_loss_probe_ms': localProbe,
          'audio_peer_soft_loss_probe_ms': peerProbe,
        },
      );

      expect(observe(sequence: 1, interrupted: true), isTrue);
      for (var n = 0; n < 4; n++) {
        expect(observe(), isTrue, reason: 'local trend is still warming');
      }
      expect(observe(), permitsProbe ? isNull : isTrue);
      expect(policy.waitingForReserveConfirmation, permitsProbe);
      expect(policy.reserveSupportsRecoveryProbe, permitsProbe);
      expect(policy.filledJitterReserveConfirmed, isFalse);
      if (peerDamage != 8) {
        if (permitsProbe) {
          for (var n = 0; n < 15; n++) {
            expect(observe(sequence: 3 + n), isNull);
            expect(policy.filledJitterReserveConfirmed, isFalse);
          }
        }
        continue;
      }

      for (var n = 0; n < 11; n++) {
        expect(
          observe(),
          isNull,
          reason: 'cached peer sample cannot reopen growth',
        );
      }
      expect(observe(sequence: 3), isFalse);
      expect(policy.filledJitterReserveConfirmed, isTrue);
      expect(policy.reserveSupportsRecoveryProbe, isFalse);
      expect(observe(sequence: 4, delay: 720), isTrue);
      expect(policy.waitingForReserveConfirmation, isFalse);
      expect(observe(sequence: 5, route: 1), isTrue);
    }
  });

  test('a small loss holds growth without renewing reserve pressure', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    var reportUs = 0;
    var previousUs = 0;
    var age = 0;
    bool? observe({bool interrupted = false}) => sample(
      policy,
      peer: 520,
      currentPeer: 516,
      peerSequence: 1,
      peerGrowing: false,
      targetPeer: 460,
      local: 508,
      targetLocal: 460,
      interrupted: interrupted,
      lossReportUs: reportUs,
      nativeStats: {
        ...measured,
        'rtt_ms': 328,
        'audio_rtt_route_epoch': 0,
        'audio_loss_report_us': reportUs,
        'audio_previous_loss_report_us': previousUs,
        'audio_loss_report_age_ms': age,
        'audio_loss_report_fraction': 2,
        'audio_local_soft_loss_window_ms': 54,
        'audio_peer_soft_loss_window_ms': 54,
        'audio_local_soft_loss_probe_ms': 54,
        'audio_peer_soft_loss_probe_ms': 54,
        'audio_soft_loss_probe_start_age_ms': 3500,
      },
    );

    expect(observe(interrupted: true), isTrue);
    for (var n = 0; n < 5; n++) {
      observe();
    }
    expect(observe(), isNull);
    expect(policy.reserveSupportsRecoveryProbe, isTrue);

    reportUs = 7463000;
    previousUs = 1000000;
    for (final nextAge in [542, 1542, 2542]) {
      age = nextAge;
      expect(observe(), isFalse);
      expect(policy.measuredAudioPressure, isFalse);
      expect(policy.waitingForReserveConfirmation, isTrue);
      expect(policy.reserveSupportsRecoveryProbe, isFalse);
      expect(policy.filledJitterReserveConfirmed, isFalse);
      expect(
        policy.growthHoldStartedAt,
        times[policy]!.subtract(Duration(milliseconds: nextAge)),
      );
    }
    age = 3542;
    expect(observe(), isNull);
    expect(policy.reserveSupportsRecoveryProbe, isTrue);
    expect(policy.growthHoldStartedAt, isNull);

    previousUs = reportUs;
    reportUs += 4000000;
    age = 500;
    expect(observe(interrupted: true), isTrue);
    expect(policy.measuredAudioPressure, isTrue);
    expect(policy.waitingForReserveConfirmation, isFalse);
    expect(policy.reserveSupportsRecoveryProbe, isFalse);
    expect(policy.growthHoldStartedAt, isNull);
  });

  test(
    'transport reserve margin requires corroborated playout on both ends',
    () {
      const stats = {...measured, 'rtt_ms': 60, 'audio_rtt_route_epoch': 0};
      for (final failure in [
        'stale sequence',
        'growing',
        'missing current',
        'stalled',
        'excess local above target',
        'excess above maximum target',
        'excess above target',
        'group call',
      ]) {
        final policy = CallAudioSourcePressure(
          singlePeerPlayout: failure != 'group call',
        );
        expect(sample(policy, interrupted: true, nativeStats: stats), isTrue);
        for (var sequence = 1; sequence <= 14; sequence++) {
          expect(
            sample(
              policy,
              peer: 570,
              currentPeer: failure == 'missing current' ? null : 568,
              peerSequence: failure == 'stale sequence' ? 1 : sequence,
              peerGrowing: failure == 'growing',
              targetPeer: failure == 'excess above target' ? 350 : 450,
              local: switch (failure) {
                'excess local above target' => 670,
                'excess above maximum target' => 720,
                _ => 570,
              },
              targetLocal: failure == 'excess above maximum target' ? 500 : 450,
              nativeStats: failure == 'stalled'
                  ? {...stats, 'worker_stalled': 1}
                  : stats,
            ),
            isNot(isFalse),
            reason: failure,
          );
        }
      }
    },
  );

  for (final peerDirection in [false, true]) {
    test('source pressure starts a new buffer trend after handover '
        'peer=$peerDirection', () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      var sequence = 0;

      bool? observe(
        int epoch,
        int delay, {
        bool freshPeer = true,
        DateTime? at,
      }) {
        if (freshPeer) sequence++;
        return sample(
          policy,
          peer: peerDirection ? delay : 60,
          currentPeer: peerDirection ? delay : 60,
          peerSequence: sequence,
          targetPeer: peerDirection ? 500 : null,
          local: peerDirection ? 60 : delay,
          targetLocal: peerDirection ? null : 500,
          nativeStats: {...measured, 'audio_rtt_route_epoch': epoch},
          at: at,
        );
      }

      expect(observe(0, 420), isTrue);
      expect(observe(0, 420), isTrue);
      expect(observe(0, 420), isFalse);
      final afterGap = times[policy]!.add(const Duration(seconds: 8));
      expect(observe(0, 420, at: afterGap), isFalse);
      for (var delay = 440; delay <= 560; delay += 20) {
        expect(observe(0, delay), isNot(true));
      }
      expect(observe(1, 560, freshPeer: false), isNot(true));
      for (final delay in [580, 600, 500]) {
        expect(observe(1, delay), isNot(true));
        expect(policy.measuredAudioPressure, isNot(true));
      }
      for (var delay = 420; delay <= 600; delay += 20) {
        observe(1, delay);
      }
      expect(policy.measuredAudioPressure, isTrue);
    });
  }

  test('known small damage holds growth with the original event time', () {
    final policy = CallAudioSourcePressure();
    final stats = <String, Object>{
      'worker_stalled': 0,
      'audio_soft_loss_duration_supported': 1,
      'audio_peer_soft_loss_duration_supported': 1,
      'audio_local_soft_loss_report_us': 0,
      'audio_peer_soft_loss_report_us': 0,
    };
    recover(policy);
    final first = times[policy]!.add(const Duration(seconds: 1));
    expect(
      sample(policy, concealmentReportUs: 100, nativeStats: stats),
      isFalse,
    );
    expect(policy.measuredAudioPressure, isFalse);
    expect(policy.growthHoldStartedAt, first);
    for (var i = 0; i < 2; i++) {
      expect(sample(policy, nativeStats: stats), isFalse);
      expect(
        policy.growthHoldStartedAt,
        first,
        reason: 'polling refreshes current health, not the hold event',
      );
    }
    expect(sample(policy, nativeStats: stats), isFalse);
    expect(policy.growthHoldStartedAt, isNull);
    expect(sample(policy, recovered: true, nativeStats: stats), isFalse);
    expect(policy.growthHoldStartedAt, times[policy]);
    sample(policy, local: null, nativeStats: stats);
    expect(
      policy.growthHoldStartedAt,
      isNull,
      reason: 'unknown audio cannot claim known current health',
    );
    sample(policy, local: 350, nativeStats: stats);
    expect(policy.measuredAudioPressure, isTrue);
    expect(policy.growthHoldStartedAt, isNull);
    sample(policy, send: false, receive: false);
    expect(policy.growthHoldStartedAt, isNull);
  });

  test(
    'measured small damage preserves sustained hard-failure recovery credit',
    () {
      final policy = CallAudioSourcePressure();
      Map<String, Object> stats([int pressure = 0]) => {
        'worker_stalled': 0,
        'audio_soft_loss_duration_supported': 1,
        'audio_peer_soft_loss_duration_supported': 1,
        'audio_local_soft_loss_report_us': 0,
        'audio_peer_soft_loss_report_us': pressure,
      };
      recover(policy);
      expect(
        sample(policy, concealmentReportUs: 100, nativeStats: stats()),
        isFalse,
      );
      expect(
        sample(policy, concealmentReportUs: 200, nativeStats: stats()),
        isFalse,
      );
      expect(sample(policy, nativeStats: stats()), isFalse);
      expect(sample(policy, nativeStats: stats()), isFalse);
      expect(sample(policy, nativeStats: stats()), isFalse);
      expect(
        sample(policy, nativeStats: stats(1000), interrupted: true),
        isTrue,
      );
      for (var n = 0; n < 8; n++) {
        expect(sample(policy, nativeStats: stats()), isTrue);
      }
      expect(
        sample(policy, concealmentReportUs: 300, nativeStats: stats()),
        isTrue,
      );
      for (var n = 0; n < 3; n++) {
        expect(sample(policy, nativeStats: stats()), isTrue);
      }
      expect(
        sample(policy, nativeStats: stats()),
        isFalse,
        reason: 'a small event did not erase eight healthy observations',
      );
    },
  );

  test(
    'known small incoming catch-up does not contract the transport window',
    () {
      final policy = CallAudioSourcePressure();
      final stats = <String, Object>{
        'worker_stalled': 0,
        'audio_soft_loss_duration_supported': 1,
        'audio_peer_soft_loss_duration_supported': 0,
        'audio_local_soft_loss_report_us': 0,
        'audio_peer_soft_loss_report_us': 0,
      };
      recover(policy);
      expect(sample(policy, recovered: true, nativeStats: stats), isFalse);
      expect(sample(policy, recovered: true, nativeStats: stats), isFalse);
      expect(sample(policy, nativeStats: stats), isFalse);
      expect(
        sample(
          policy,
          recovered: true,
          nativeStats: {...stats, 'worker_stalled': 1},
        ),
        isNull,
        reason: 'stalled audio measurements cannot authorize transport growth',
      );
      expect(sample(policy, nativeStats: stats), isFalse);
      expect(sample(policy, nativeStats: stats), isFalse);
      expect(
        sample(policy, recovered: true, nativeStats: stats, local: null),
        isNull,
        reason: 'known damage counters do not invent healthy missing feedback',
      );
    },
  );

  test('fresh peer audio loss restrains sources without a growing buffer', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, lossReportUs: 100), isTrue);
    for (var i = 0; i < 11; i++) {
      expect(sample(policy, lossReportUs: 100), isTrue);
    }
    expect(sample(policy, lossReportUs: 100), isFalse);
    expect(sample(policy, lossReportUs: 0), isFalse);
    expect(sample(policy, lossReportUs: 50), isFalse);
    expect(sample(policy, lossReportUs: 101), isTrue);
  });

  for (final incoming in [false, true]) {
    test(
      'source pressure counts short events on one route incoming=$incoming',
      () {
        final policy = CallAudioSourcePressure(singlePeerPlayout: true);
        void report(int epoch, int witness) => sample(
          policy,
          peer: 520,
          currentPeer: 520,
          targetPeer: 500,
          local: 520,
          targetLocal: 500,
          concealmentReportUs: incoming ? 0 : witness,
          localConcealmentReportUs: incoming ? witness : 0,
          nativeStats: {'worker_stalled': 0, 'audio_rtt_route_epoch': epoch},
        );

        report(0, 100);
        expect(policy.measuredAudioPressure, isNot(true));
        report(1, 100);
        report(1, 200);
        expect(policy.measuredAudioPressure, isNot(true));
        report(1, 300);
        expect(policy.measuredAudioPressure, isTrue);
      },
    );
  }

  test('a small isolated loss holds source growth without cutting credit', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    recover(policy);
    final start = times[policy]!.add(const Duration(seconds: 1));
    var sequence = 0;
    bool? report(int witness, {int epoch = 0}) => sample(
      policy,
      currentPeer: 100,
      peerSequence: ++sequence,
      lossReportUs: witness,
      nativeStats: {
        ...measured,
        'rtt_ms': 80,
        'audio_rtt_route_epoch': epoch,
        'tx_loss_pct': 0,
        'audio_loss_report_fraction': 2,
      },
    );
    expect(report(100), isFalse);
    expect(policy.measuredAudioPressure, isFalse);
    expect(policy.growthHoldStartedAt, start);
    expect(report(100), isFalse);
    expect(policy.growthHoldStartedAt, start);
    expect(report(101, epoch: 1), isFalse);
    expect(report(102, epoch: 1), isTrue);
    expect(policy.measuredAudioPressure, isTrue);
    expect(policy.growthHoldStartedAt, isNull);
  });

  test('a healthy newer report does not conceal a large source loss', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    recover(policy);
    expect(
      sample(
        policy,
        currentPeer: 100,
        peerSequence: 1,
        lossReportUs: 100,
        nativeStats: {
          ...measured,
          'rtt_ms': 80,
          'tx_loss_pct': 0,
          'audio_loss_report_fraction': 51,
        },
      ),
      isTrue,
    );
    expect(policy.measuredAudioPressure, isTrue);
    expect(policy.growthHoldStartedAt, isNull);
  });

  test('two mild RTCP reports seen in one sample protect source credit', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    recover(policy);
    expect(
      sample(
        policy,
        currentPeer: 100,
        peerSequence: 1,
        lossReportUs: 5000000,
        nativeStats: {
          ...measured,
          'rtt_ms': 80,
          'audio_previous_loss_report_us': 4500000,
          'audio_loss_report_fraction': 1,
        },
      ),
      isTrue,
    );
    expect(policy.measuredAudioPressure, isTrue);
  });

  test('quiet measured audio keeps source credit after a distant RTP loss', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    recover(policy);
    final at = times[policy]!.add(const Duration(seconds: 1));
    final verdict = sample(
      policy,
      currentPeer: 100,
      peerSequence: 1,
      lossReportUs: 6834505,
      nativeStats: {
        ...measured,
        'rtt_ms': 17,
        'audio_loss_report_us': 6834505,
        'audio_previous_loss_report_us': 1000000,
        'audio_loss_report_age_ms': 422,
        'audio_loss_report_fraction': 1,
        'audio_soft_loss_probe_start_age_ms': 3532,
        'audio_local_soft_loss_probe_ms': 0,
        'audio_peer_soft_loss_probe_ms': 0,
      },
    );
    expect(verdict, isFalse);
    expect(policy.measuredAudioPressure, isFalse);
    expect(
      policy.growthHoldStartedAt,
      at.subtract(const Duration(milliseconds: 422)),
    );
  });

  test('peer concealment yields sources once, including mute/resume', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, concealmentReportUs: 100), isTrue);
    for (var n = 0; n < 2; n++) {
      expect(sample(policy, concealmentReportUs: 100), isTrue);
    }
    expect(sample(policy, concealmentReportUs: 100), isFalse);
    sample(policy, send: false, concealmentReportUs: 200);
    expect(sample(policy, concealmentReportUs: 200), isFalse);
    sample(policy, send: false, receive: false, concealmentReportUs: 300);
    sample(policy, send: false, receive: false, concealmentReportUs: 0);
    recover(policy);
    expect(sample(policy, concealmentReportUs: 300), isFalse);
    expect(sample(policy, concealmentReportUs: 301), isTrue);
  });

  test('incoming concealment yields sources with the microphone muted', () {
    final policy = CallAudioSourcePressure();
    recover(policy, send: false);
    expect(sample(policy, send: false, localConcealmentReportUs: 100), isTrue);
    expect(sample(policy, send: false, localConcealmentReportUs: 100), isTrue);
    expect(sample(policy, send: false, localConcealmentReportUs: 100), isTrue);
    expect(sample(policy, send: false, localConcealmentReportUs: 100), isFalse);
    // A second event in the same receive episode needs sustained recovery,
    // even though sending was resumed between the two receive events.
    expect(sample(policy, localConcealmentReportUs: 200), isTrue);
    recover(policy);
    expect(sample(policy, localConcealmentReportUs: 200), isFalse);
  });

  test('incoming events while receive is off cannot replay on resume', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(
      sample(policy, receive: false, localConcealmentReportUs: 100),
      isFalse,
    );
    expect(sample(policy, localConcealmentReportUs: 100), isFalse);
    sample(policy, send: false, receive: false, localConcealmentReportUs: 200);
    sample(policy, send: false, receive: false, localConcealmentReportUs: 0);
    recover(policy);
    expect(sample(policy, localConcealmentReportUs: 200), isFalse);
    expect(sample(policy, localConcealmentReportUs: 201), isTrue);
    expect(
      sample(policy, receive: false, localConcealmentReportUs: 202),
      isTrue,
    );
    expect(sample(policy), isTrue);
    expect(sample(policy), isFalse);
    expect(sample(policy, localConcealmentReportUs: 202), isFalse);
    expect(sample(policy, localConcealmentReportUs: 203), isTrue);
    expect(sample(policy, localConcealmentReportUs: 203), isTrue);
    expect(sample(policy, localConcealmentReportUs: 203), isTrue);
    expect(sample(policy, localConcealmentReportUs: 203), isFalse);
  });

  test(
    'planned catch-up uses brief pressure without shortening genuine failure recovery',
    () {
      final policy = CallAudioSourcePressure();
      recover(policy);
      expect(sample(policy, recovered: true), isTrue);
      expect(sample(policy), isTrue);
      expect(sample(policy), isTrue);
      expect(sample(policy), isFalse);
      expect(sample(policy, interrupted: true), isTrue);
      expect(sample(policy, recovered: true), isTrue);
      recover(policy);
    },
  );

  test('peer catch-up yields briefly without renewing cached reports', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, peerRecoveryReportUs: 100), isTrue);
    expect(sample(policy, peerRecoveryReportUs: 100), isTrue);
    expect(sample(policy, peerRecoveryReportUs: 100), isTrue);
    expect(sample(policy, peerRecoveryReportUs: 100), isFalse);
    expect(sample(policy, peerRecoveryReportUs: 0), isFalse);
    expect(sample(policy, peerRecoveryReportUs: 90), isFalse);
    expect(sample(policy, peerRecoveryReportUs: 200), isTrue);
  });

  test(
    'a second fresh transient inside six seconds keeps sustained protection',
    () {
      final policy = CallAudioSourcePressure();
      recover(policy);
      expect(sample(policy, concealmentReportUs: 100), isTrue);
      expect(sample(policy, concealmentReportUs: 101), isTrue);
      recover(policy);
      // An expired episode only gets the short hold again.
      expect(sample(policy, concealmentReportUs: 102), isTrue);
      expect(sample(policy, concealmentReportUs: 102), isTrue);
      expect(sample(policy, concealmentReportUs: 102), isTrue);
      expect(sample(policy, concealmentReportUs: 102), isFalse);
    },
  );

  test('peer catch-up while not sending is consumed without later replay', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    sample(policy, send: false, peerRecoveryReportUs: 100);
    expect(sample(policy, peerRecoveryReportUs: 100), isFalse);
    expect(sample(policy, peerRecoveryReportUs: 200), isTrue);
  });

  test(
    'source budget consumes native trend and cannot ignore a capped current buffer',
    () {
      final policy = CallAudioSourcePressure();
      recover(policy, receive: false);
      bool? observe(int seq, int delay, bool growing) => policy.observe(
        sendExpected: true,
        receiveExpected: false,
        requirePeerPlayout: true,
        peerDelayMs: delay,
        peerCurrentDelayMs: delay,
        peerSampleSequence: seq,
        peerBufferGrowing: growing,
        receiveDelayMs: null,
        receiveAgeMs: null,
        interrupted: false,
        audioTxDrops: 0,
      );
      expect(observe(6, 100, true), isNull);
      expect(
        observe(6, 100, false),
        isNull,
        reason: 'cached report cannot confirm native pressure',
      );
      for (var n = 7; n <= 18; n++) {
        observe(n, 100, false);
      }
      expect(observe(19, 100, false), isFalse);
      expect(
        observe(20, 300, false),
        isTrue,
        reason: 'hard ceiling is independent of the hint',
      );
    },
  );

  test('audio-only source waits for sustained measured recovery', () {
    final policy = CallAudioSourcePressure();
    expect(sample(policy, peer: null), isTrue);
    recover(policy);
    expect(sample(policy, peer: 300), isTrue);
    recover(policy);
  });

  test('bounded playout oscillations leave competing sources admitted', () {
    for (final incoming in [false, true]) {
      for (final values in [
        [36, 56, 36, 36, 56, 56],
        [31, 1, 31, 31, 51, 51],
        [1, 19, 19, 19, 39, 39],
        [3, 3, 23, 3, 43, 43],
      ]) {
        final policy = CallAudioSourcePressure();
        recover(policy);
        for (var repeat = 0; repeat < 4; repeat++) {
          for (final delay in values) {
            expect(
              sample(
                policy,
                peer: incoming ? 100 : delay,
                local: incoming ? delay : 100,
              ),
              isFalse,
              reason: 'ordinary packet timing must not throttle video or DATA',
            );
          }
        }
      }
    }
  });

  test('source pressure follows sustained growth below the shared ceiling', () {
    for (final incoming in [false, true]) {
      final policy = CallAudioSourcePressure();
      recover(policy);
      for (final delay in [20, 40, 60, 80, 100, 120, 140, 160, 180]) {
        sample(
          policy,
          peer: incoming ? 100 : delay,
          local: incoming ? delay : 100,
        );
      }
      expect(
        sample(policy, peer: incoming ? 100 : 200, local: incoming ? 200 : 100),
        isTrue,
      );
      recover(policy);
    }
  });

  test('cached peer report cannot confirm source growth', () {
    final policy = CallAudioSourcePressure();
    recover(policy, receive: false);
    final start = DateTime(2026, 10, 20);
    bool? observe(int seq, int second, {bool growing = true}) => policy.observe(
      sampledAt: start.add(Duration(seconds: second)),
      sendExpected: true,
      receiveExpected: false,
      requirePeerPlayout: true,
      peerDelayMs: 100,
      peerCurrentDelayMs: 100,
      peerSampleSequence: seq,
      peerBufferGrowing: growing,
      receiveDelayMs: null,
      receiveAgeMs: null,
      interrupted: false,
      audioTxDrops: 0,
    );
    expect(observe(1, 0), isNull);
    for (var second = 1; second <= 3; second++) {
      expect(observe(1, second), isNull);
    }
    expect(observe(2, 3), isTrue);
    expect(observe(1, 4, growing: false), isTrue);
  });

  test(
    'recovered current playout releases pressure despite a retained peak',
    () {
      final policy = CallAudioSourcePressure();
      expect(sample(policy, peer: 300, currentPeer: 300), isTrue);
      for (var i = 0; i < 11; i++) {
        expect(sample(policy, peer: 300, currentPeer: 100), isTrue);
      }
      expect(sample(policy, peer: 300, currentPeer: 100), isFalse);
      expect(sample(policy, peer: 300, currentPeer: 160), isNull);
      // Local failures still override the healthy peer's current measurement.
      expect(sample(policy, peer: 300, currentPeer: 100, local: 180), isNull);
      expect(sample(policy, peer: 300, currentPeer: 100, drops: 1), isTrue);
    },
  );

  test('invalid or orphaned current measurements cannot hide pressure', () {
    for (final current in [-1, 301, 60001]) {
      final policy = CallAudioSourcePressure();
      for (var i = 0; i < 20; i++) {
        expect(sample(policy, peer: 300, currentPeer: current), isTrue);
      }
    }
    for (final peak in [null, -1, 60001]) {
      final policy = CallAudioSourcePressure();
      for (var i = 0; i < 20; i++) {
        expect(sample(policy, peer: peak, currentPeer: 100), isTrue);
      }
    }
  });

  test(
    'expired or replayed peer reports cannot keep source recovery alive',
    () {
      final policy = CallAudioSourcePressure();
      final tracker = CallPeerAudioPlayout();
      final now = DateTime(2026, 10, 13);
      final report = CallAudioPlayoutFeedback(
        sequence: 1,
        delayMs: 300,
        currentDelayMs: 100,
      );
      tracker.observe(report, now);
      for (var i = 0; i < 12; i++) {
        final at = now.add(Duration(seconds: i));
        expect(
          sample(
            policy,
            peer: tracker.delayMs(at),
            currentPeer: tracker.currentDelayMs(at),
          ),
          i < 11 ? isTrue : isFalse,
        );
      }
      final expired = now.add(
        CallPeerAudioPlayout.lifetime + const Duration(milliseconds: 1),
      );
      tracker.observe(report, expired);
      expect(
        sample(
          policy,
          peer: tracker.delayMs(expired),
          currentPeer: tracker.currentDelayMs(expired),
        ),
        isNull,
      );
    },
  );

  test('recovered latch cannot authorize growth with intermediate playout', () {
    for (final localDirection in [false, true]) {
      for (final delay in [160, 170, 180, 199]) {
        final policy = CallAudioSourcePressure();
        recover(policy);
        expect(
          sample(
            policy,
            peer: localDirection ? 100 : delay,
            local: localDirection ? delay : 100,
          ),
          isNull,
        );
        expect(sample(policy), isFalse);
        expect(sample(policy, peer: 300), isTrue);
        recover(policy);
      }
    }
  });

  test('intermediate receive age cannot authorize growth after recovery', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, age: 500), isNull);
    expect(sample(policy, age: 999), isNull);
    expect(sample(policy, age: 50), isFalse);
    // Muted/legacy directions still do not require unused measurements.
    expect(sample(policy, receive: false, local: null, age: null), isFalse);
    expect(sample(policy, send: false, peer: null), isFalse);
  });

  test('capped buffers throttle sources until sustained recovery', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, peer: 300), isTrue);
    for (var i = 0; i < 20; i++) {
      expect(sample(policy, peer: 180), isTrue);
    }
    recover(policy);
    expect(sample(policy, local: 300), isTrue);
  });

  test('fresh peer measurements cannot hide stalled or old local audio', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, local: null), isNull);
    expect(sample(policy, age: 1000), isNull);
    expect(sample(policy, age: null), isNull);
    expect(sample(policy, age: -1), isNull);
    expect(sample(policy), isFalse);
  });

  test(
    'missing feedback and intermediate delays restart the recovery streak',
    () {
      final policy = CallAudioSourcePressure();
      for (var i = 0; i < 11; i++) {
        sample(policy);
      }
      expect(sample(policy, peer: null), isTrue);
      for (var i = 0; i < 11; i++) {
        sample(policy);
      }
      expect(sample(policy, peer: 250), isTrue);
      recover(policy);
    },
  );

  test('fresh audio loss restrains other sources until sustained recovery', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, drops: 1), isTrue);
    for (var n = 0; n < 11; n++) {
      expect(sample(policy, drops: 1), isTrue);
    }
    expect(
      sample(policy, drops: 1),
      isFalse,
      reason: 'a cached drop count cannot renew pressure',
    );
    expect(sample(policy), isFalse, reason: 'counter reset is not loss');
    expect(sample(policy, interrupted: true), isTrue);
    recover(policy);
  });

  test('muted local mic still protects measured incoming audio', () {
    final policy = CallAudioSourcePressure();
    recover(policy, send: false);
    expect(sample(policy, send: false, peer: null), isFalse);
    expect(sample(policy, send: false, peer: null, local: 300), isTrue);
  });

  test(
    'muted remote capture does not require a nonexistent receive stream',
    () {
      final policy = CallAudioSourcePressure();
      recover(policy, receive: false);
      expect(sample(policy, receive: false, local: null, age: null), isFalse);
      expect(sample(policy, receive: false, peer: null), isNull);
    },
  );

  test('no expected audio stops the lease; a new source starts unproven', () {
    final policy = CallAudioSourcePressure();
    recover(policy);
    expect(sample(policy, send: false, receive: false), isNull);
    expect(sample(policy), isTrue);
    policy.reset();
    recover(policy);
  });

  test('legacy peer does not invent end-to-end measurements', () {
    final policy = CallAudioSourcePressure();
    for (var i = 0; i < 12; i++) {
      sample(policy, requirePeer: false, peer: null);
    }
    expect(sample(policy, requirePeer: false, peer: null), isFalse);
    expect(sample(policy, requirePeer: false, peer: null, local: null), isNull);
  });
  test('requested buffer ceiling restricts competing DATA until recovery', () {
    for (final incoming in [false, true]) {
      final policy = CallAudioSourcePressure();
      recover(policy);
      expect(
        sample(
          policy,
          targetPeer: incoming ? null : 320,
          targetLocal: incoming ? 320 : null,
        ),
        isTrue,
      );
      recover(policy);
      expect(sample(policy, targetPeer: 199, targetLocal: 199), isNull);
      expect(
        sample(policy, receive: false, peer: null, targetPeer: 300),
        isNull,
      );
    }
  });

  for (final incoming in [false, true]) {
    test('an unfilled reserve alone does not require hard recovery '
        'incoming=$incoming', () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      bool? observe({bool unfilled = false, bool interrupted = false}) =>
          sample(
            policy,
            peer: incoming ? 80 : 41,
            currentPeer: incoming ? 80 : 41,
            targetPeer: !incoming && unfilled ? 300 : 80,
            local: incoming ? 41 : 80,
            targetLocal: incoming && unfilled ? 300 : 80,
            interrupted: interrupted,
            nativeStats: measured,
          );

      // Startup stays restricted until actual playout confirms recovery.
      expect(observe(unfilled: true), isTrue);
      expect(observe(unfilled: true), isTrue);
      expect(observe(), isTrue);
      expect(observe(), isTrue);
      expect(observe(), isFalse);

      // A real interruption keeps the longer recovery even if the target
      // later exceeds and then falls back below the safety threshold.
      expect(observe(interrupted: true), isTrue);
      expect(observe(unfilled: true), isTrue);
      for (var i = 0; i < 11; i++) {
        expect(observe(), isTrue);
      }
      expect(observe(), isFalse);
    });
  }

  test('a filled adaptive reserve is not persistent source congestion', () {
    for (final incoming in [false, true]) {
      final policy = CallAudioSourcePressure();
      bool? verdict;
      for (var n = 0; n < 30; n++) {
        verdict = sample(
          policy,
          targetLocal: incoming ? 500 : null,
          local: incoming ? 520 : 100,
          targetPeer: incoming ? null : 500,
          peer: incoming ? 100 : 520,
          currentPeer: incoming ? null : 520,
        );
      }
      expect(verdict, isFalse);
      expect(policy.measuredAudioPressure, isFalse);
      expect(
        sample(
          policy,
          targetLocal: incoming ? 500 : null,
          local: incoming ? 720 : 100,
          targetPeer: incoming ? null : 500,
          peer: incoming ? 100 : 720,
          currentPeer: incoming ? null : 720,
        ),
        isTrue,
        reason: 'real excess above the reserve still yields producers',
      );
    }
  });

  for (final receiveDelay in [90, 305]) {
    test('measured quiet audio clears pressure at $receiveDelay ms', () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      bool? observe(int sequence, {bool interrupted = false}) => sample(
        policy,
        peer: 100,
        currentPeer: 100,
        targetPeer: 80,
        peerSequence: sequence,
        peerGrowing: false,
        local: receiveDelay,
        bufferedLocal: receiveDelay,
        targetLocal: 300,
        interrupted: interrupted,
        recovered: !interrupted,
        nativeStats: {
          ...measured,
          'audio_rtt_route_epoch': 1,
          'rtt_ms': 81,
          'audio_local_soft_loss_window_ms': 56.5,
          'audio_peer_soft_loss_window_ms': 93,
        },
      );

      expect(observe(1, interrupted: true), isTrue);
      for (var n = 0; n < 6; n++) {
        expect(observe(1), isNot(isFalse), reason: 'cached peer sample');
        expect(policy.quietPlayoutConfirmed, isFalse);
      }
      expect(observe(2), isFalse);
      expect(policy.quietPlayoutConfirmed, isTrue);
      expect(policy.waitingForReserveConfirmation, isFalse);
      expect(observe(3, interrupted: true), isTrue);
      expect(policy.quietPlayoutConfirmed, isFalse);
    });
  }

  test('confirmed steady duplex audio permits encoder resolution recovery', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    bool? observe(int sequence, {int route = 1, bool interrupted = false}) =>
        sample(
          policy,
          peer: 200,
          currentPeer: 200,
          targetPeer: 80,
          peerSequence: sequence,
          peerGrowing: false,
          local: 205,
          targetLocal: 80,
          interrupted: interrupted,
          useMeasuredAudioDamage: true,
          nativeStats: {
            ...measured,
            'audio_rtt_route_epoch': route,
            'rtt_ms': 180,
            'audio_local_soft_loss_window_ms': 50,
            'audio_peer_soft_loss_window_ms': 40,
          },
        );

    expect(observe(1, interrupted: true), isTrue);
    for (var n = 0; n < 6; n++) {
      observe(1);
      expect(policy.measuredAudioPressure, isNull, reason: 'cached report');
    }
    expect(observe(2), isFalse);
    expect(policy.quietPlayoutConfirmed, isTrue);
    expect(policy.measuredAudioPressure, isFalse);

    observe(3, route: 2);
    expect(policy.measuredAudioPressure, isNull);
    expect(observe(4, route: 2, interrupted: true), isTrue);
    expect(policy.measuredAudioPressure, isTrue);
  });

  test('quiet handover playout can release encoder pressure before RTT', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    void observe(int sequence, {bool freshRoute = true, bool damaged = false}) {
      sample(
        policy,
        peer: 200,
        currentPeer: 200,
        targetPeer: 500,
        peerSequence: sequence,
        peerGrowing: false,
        local: 205,
        targetLocal: 500,
        interrupted: damaged,
        useMeasuredAudioDamage: true,
        directHandoverFreshAudio: freshRoute,
        nativeStats: {
          ...measured,
          'audio_rtt_route_epoch': 2,
          'rtt_ms': 0,
          'audio_local_soft_loss_window_ms': damaged ? 600 : 0,
          'audio_peer_soft_loss_window_ms': 0,
        },
      );
    }

    observe(1, damaged: true);
    for (var n = 2; n <= 5; n++) {
      observe(n, freshRoute: false);
      expect(policy.quietPlayoutConfirmed, isFalse);
    }
    for (var n = 0; n < 4; n++) {
      observe(6);
      expect(policy.quietPlayoutConfirmed, isFalse);
    }
    observe(7);
    expect(policy.quietPlayoutConfirmed, isTrue);
    expect(policy.measuredAudioPressure, isFalse);
    expect(policy.reserveSupportsRecoveryProbe, isFalse);
    observe(8, damaged: true);
    expect(policy.measuredAudioPressure, isTrue);
  });

  test('an unfilled target withholds growth without cutting frame size', () {
    final policy = CallAudioSourcePressure(singlePeerPlayout: true);
    bool? observe(int sequence, int local) => sample(
      policy,
      peer: 90,
      currentPeer: 90,
      peerSequence: sequence,
      peerGrowing: false,
      local: local,
      targetLocal: 500,
      useMeasuredAudioDamage: true,
      nativeStats: {
        ...measured,
        'audio_rtt_route_epoch': 1,
        'rtt_ms': 75,
        'audio_local_soft_loss_window_ms': 0,
        'audio_peer_soft_loss_window_ms': 0,
      },
    );

    expect(observe(1, 100), isTrue);
    expect(policy.measuredAudioPressure, isNull);
    expect(observe(2, 1500), isTrue);
    expect(policy.measuredAudioPressure, isTrue);
  });

  test(
    'a direct handover holds brief buffer pressure and cuts sustained pressure',
    () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      const stats = {
        ...measured,
        'audio_rtt_route_epoch': 2,
        'rtt_ms': 100,
        'audio_local_soft_loss_window_ms': 0,
        'audio_peer_soft_loss_window_ms': 0,
      };
      bool? observe(int delay, {bool interrupted = false, int age = 50}) =>
          sample(
            policy,
            peer: null,
            local: delay,
            bufferedLocal: delay < 320 ? delay : 320,
            targetLocal: 500,
            age: age,
            interrupted: interrupted,
            directHandoverSettling: true,
            useMeasuredAudioDamage: true,
            nativeStats: stats,
          );

      expect(observe(559), isNull);
      expect(policy.handoverBufferHold, isTrue);
      expect(policy.measuredAudioPressure, isNull);
      expect(observe(570), isNull);
      expect(observe(580), isTrue);
      expect(policy.handoverBufferHold, isFalse);
      expect(policy.measuredAudioPressure, isTrue);

      observe(80);
      expect(observe(559), isNull);
      expect(observe(559, interrupted: true), isTrue);
      observe(80);
      expect(observe(1050, age: 1000), isTrue);
      expect(policy.handoverBufferHold, isFalse);
    },
  );

  test('verified direct audio can absorb a brief high buffer', () {
    for (final (local, age, lostMs, interrupted, expectedWarning) in [
      (446, 28, 104, false, true),
      (446, 28, 600, false, false),
      (446, 1000, 0, false, false),
      (1000, 28, 0, false, false),
      (446, 28, 0, true, false),
    ]) {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      bool? result;
      for (var n = 1; n <= 6; n++) {
        result = sample(
          policy,
          peer: 90,
          currentPeer: 90,
          peerSequence: n,
          peerGrowing: false,
          local: local,
          bufferedLocal: 90,
          targetLocal: 380,
          age: age,
          interrupted: interrupted,
          useMeasuredAudioDamage: true,
          nativeStats: {
            ...measured,
            'audio_rtt_route_epoch': 1,
            'rtt_ms': 74,
            'audio_local_soft_loss_window_ms': lostMs,
            'audio_peer_soft_loss_window_ms': 0,
          },
        );
      }
      expect(policy.bufferDelayOnly, expectedWarning);
      expect(policy.measuredAudioPressure, expectedWarning ? isNull : isTrue);
      expect(result, expectedWarning ? isNull : isTrue);
    }
  });

  for (final peerLag in [false, true]) {
    test('brief upstream lag holds video with small queues, peer=$peerLag', () {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      bool? observe(int sequence, int latency, {int buffered = 122}) => sample(
        policy,
        peer: peerLag ? latency : 90,
        currentPeer: peerLag ? latency : 90,
        bufferedPeer: peerLag ? buffered : 90,
        peerSequence: sequence,
        local: peerLag ? 90 : latency,
        bufferedLocal: peerLag ? 90 : buffered,
        age: 213,
        useMeasuredAudioDamage: true,
        nativeStats: {
          ...measured,
          'audio_rtt_route_epoch': 2,
          'rtt_ms': 79,
          'audio_local_soft_loss_window_ms': 0,
          'audio_peer_soft_loss_window_ms': 0,
        },
      );

      observe(1, 122);
      for (var sequence = 2; sequence <= 3; sequence++) {
        expect(observe(sequence, 3157), isNull);
        expect(policy.bufferDelayOnly, isTrue);
        expect(policy.measuredAudioPressure, isNull);
      }
      // Continued lag must still reduce video, even with no measured damage.
      expect(observe(4, 3157), isTrue);
      expect(policy.bufferDelayOnly, isFalse);
      expect(policy.measuredAudioPressure, isTrue);

      observe(5, 122);
      // A genuinely large queue gets normal protection on the first sample.
      expect(observe(6, 3157, buffered: 500), isTrue);
      expect(policy.bufferDelayOnly, isFalse);
      expect(policy.measuredAudioPressure, isTrue);
    });
  }

  test('repaired audio RTP loss uses the decoded damage limit', () {
    for (final (fraction, damage, covered) in [
      (25, 104, true),
      (26, 104, false),
      (25, 600, false),
    ]) {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      for (var n = 1; n <= 3; n++) {
        sample(
          policy,
          peer: 90,
          currentPeer: 90,
          peerSequence: n,
          peerGrowing: false,
          useMeasuredAudioDamage: true,
          lossReportUs: n == 3 ? 1000000 : 0,
          nativeStats: {
            ...measured,
            'audio_rtt_route_epoch': 1,
            'rtt_ms': 75,
            'audio_loss_report_fraction': fraction,
            'audio_local_soft_loss_window_ms': damage,
            'audio_peer_soft_loss_window_ms': 0,
          },
        );
      }
      expect(policy.audioRtpLossCovered, covered);
      expect(policy.measuredAudioPressure, !covered);
    }
  });

  test('upstream age cannot treat an unfilled reserve as healthy', () {
    for (final incoming in [false, true]) {
      final policy = CallAudioSourcePressure(singlePeerPlayout: true);
      expect(
        sample(
          policy,
          peer: incoming ? 100 : 520,
          currentPeer: incoming ? 100 : 520,
          bufferedPeer: incoming ? 100 : 205,
          targetPeer: incoming ? 80 : 500,
          local: incoming ? 520 : 100,
          bufferedLocal: incoming ? 205 : 100,
          targetLocal: incoming ? 500 : 80,
          nativeStats: measured,
        ),
        isTrue,
      );
      expect(policy.measuredAudioPressure, isTrue);
    }
  });

  test(
    'a target alone, unknown target or missing current cannot earn reserve credit',
    () {
      for (final fixture in [
        (100, 320, true),
        (520, 501, true),
        (320, 260, false),
      ]) {
        final policy = CallAudioSourcePressure();
        bool? result;
        for (var n = 0; n < 30; n++) {
          result = sample(
            policy,
            peer: fixture.$1,
            targetPeer: fixture.$2,
            currentPeer: fixture.$3 ? fixture.$1 : null,
          );
        }
        expect(result, isTrue);
      }
    },
  );

  test('fresh audio loss overrides a filled reserve', () {
    final policy = CallAudioSourcePressure();
    for (var n = 0; n < 30; n++) {
      sample(policy, peer: 320, currentPeer: 320, targetPeer: 260);
    }
    expect(
      sample(
        policy,
        peer: 320,
        currentPeer: 320,
        targetPeer: 260,
        lossReportUs: 1000,
      ),
      isTrue,
    );
  });
}
