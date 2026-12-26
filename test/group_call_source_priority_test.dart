import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/state/call_bitrate_adapter.dart';
import 'package:xveil/state/group_call_source_priority.dart';

DateTime at(int n) => DateTime(2026, 10, 19).add(Duration(seconds: n));
Map<String, dynamic> stats({
  int packets = 20,
  int sequence = 1,
  num fps = 1,
  bool paused = false,
  bool healthy = false,
}) => {
  'video_worker_stalled': 0,
  'video_tx_payload_pkts': packets,
  'max_fps': fps,
  'video_send_paused': paused ? 1 : 0,
  'worker_stalled': 0,
  'audio_config_valid': 1,
  'audio_tx_packet_duration_ms': 40,
  'audio_playout_sequence': sequence,
  'audio_playout_reports': 2,
  'audio_feedback_reports': 2,
  'audio_loss_report_us': 0,
  'tx_loss_pct': 0,
  'audio_tx_rtp_drops': 0,
  'audio_playout_ms': healthy ? 80 : 240,
};
void poll(
  GroupCallSourcePriority p,
  int n,
  Map<String, dynamic> s, {
  int audioMs = 40,
  bool video = true,
  bool sending = true,
  bool sparseAudioRecovery = false,
}) {
  final now = at(n);
  if (p.observe(
    s,
    now,
    videoExpected: video,
    appliedAudioMs: audioMs,
    expectedPeers: 2,
    audioSending: sending,
    sparseAudioRecovery: sparseAudioRecovery,
  )) {
    p.retryFloor(now);
  }
}

GroupCallSourcePriority pausedSource() {
  final p = GroupCallSourcePriority();
  p.requestYield(at(0));
  poll(p, 0, stats(packets: 18));
  p.acknowledgeFloor(at(0));
  poll(p, 1, stats(packets: 19));
  poll(p, 2, stats(packets: 20));
  p.requestYield(at(2));
  expect(p.paused, isTrue);
  return p;
}

void main() {
  test('direct copies share pressure across roster and camera changes', () {
    final priority = GroupCallSourcePriority();
    int budget(int ms, int peers, {bool? pressured}) {
      final now = at(0).add(Duration(milliseconds: ms));
      // Re-create the encoder as on a camera restart.
      final adapter = CallBitrateAdapter(
        baseBitrateKbps: 150,
        baseFps: 15,
        initialLevel: 0,
      );
      priority.constrainVideo(
        adapter,
        now: now,
        pressured: pressured,
        directPeers: peers,
      );
      return adapter.target.maxBitrateKbps;
    }

    expect(budget(0, 2), 150);
    priority.noteTransportPressure(at(0));
    expect(budget(0, 2), 98);
    priority.invalidate();
    expect(budget(1000, 1), 150);
    expect(budget(1500, 3), lessThan(98));
    expect(budget(1999, 2, pressured: false), 98);
    expect(budget(2000, 2), 150);
    // A current observation constrains even without an IPC submission.
    expect(budget(2200, 2, pressured: true), 98);
    expect(budget(2300, 2, pressured: false), 150);
  });

  test('only new pressure extends the shared video limit', () {
    final priority = GroupCallSourcePriority();
    priority.noteTransportPressure(at(0));
    priority.noteTransportPressure(at(1));
    expect(priority.transportPressureActive(at(2)), isTrue);
    expect(priority.transportPressureActive(at(3)), isFalse);
    priority.noteTransportPressure(at(5));
    expect(priority.transportPressureActive(at(4)), isFalse);
    expect(priority.transportPressureActive(at(5)), isFalse);
  });

  test('old loss and already played catch-up do not hold the floor retry', () {
    final p = pausedSource()..acknowledgePause(true, at(2));
    for (var n = 3; n <= 22; n++) {
      final sequence = n < 15 ? 1 : (n < 18 ? 2 : (n < 22 ? 3 : 4));
      poll(p, n, {
        ...stats(paused: true, sequence: sequence, healthy: true),
        'audio_loss_report_us': 42,
        'audio_loss_report_age_ms': 6000,
        'audio_peer_recovery_report_us': 55,
      }, sparseAudioRecovery: true);
      expect(p.paused, n < 22);
    }
    expect(p.floor, isTrue);
    for (var n = 23; n <= 34; n++) {
      poll(p, n, {
        ...stats(sequence: n, healthy: true),
        'audio_loss_report_us': 42,
        'audio_loss_report_age_ms': 7000,
        'audio_peer_recovery_report_us': 55,
      }, sparseAudioRecovery: true);
      expect(p.floor, isTrue);
    }
  });

  test('retain measured recovery while the last old report expires', () {
    for (final emittedFrames in [false, true]) {
      final p = pausedSource()..acknowledgePause(true, at(2));
      for (var n = 3; n <= 30; n++) {
        poll(p, n, {
          ...stats(
            packets: n > 22 ? n : 20,
            paused: p.paused,
            sequence: n,
            healthy: true,
          ),
          'audio_loss_report_us': 42,
          'audio_loss_report_age_ms': 8000,
          'audio_peer_recovery_report_us': 55,
          'video_tx_admitted_frame_markers': emittedFrames && n > 22 ? n : 20,
        }, sparseAudioRecovery: true);
        expect(p.floor, isTrue);
        if (n == 22) p.acknowledgeFloor(at(n));
      }
      expect(p.paused, isFalse);
      // An expired history and a fresh report still gate full recovery.
      poll(p, 31, {
        ...stats(packets: 31, sequence: 31, healthy: true),
        'video_tx_admitted_frame_markers': emittedFrames ? 31 : 20,
      }, sparseAudioRecovery: true);
      expect(p.floor, !emittedFrames);
    }
  });

  test('unknown loss age and fresh impairment still block the floor retry', () {
    for (final (lossAgeMs, newCatchUp, currentLoss) in [
      (null, false, 0),
      (5999, false, 0),
      (6000, true, 0),
      (6000, false, 1),
    ]) {
      final p = pausedSource()..acknowledgePause(true, at(2));
      for (var n = 3; n <= 22; n++) {
        final sequence = n < 15 ? 1 : (n < 18 ? 2 : (n < 22 ? 3 : 4));
        poll(p, n, {
          ...stats(paused: true, sequence: sequence, healthy: true),
          'audio_loss_report_us': 42,
          'audio_loss_report_age_ms': lossAgeMs,
          'audio_peer_recovery_report_us': newCatchUp && n >= 21 ? 60 : 55,
          'tx_loss_pct': currentLoss,
        }, sparseAudioRecovery: true);
      }
      expect(p.paused, isTrue);
    }
  });

  test('three fresh complete samples reopen a paused source at the floor', () {
    final p = pausedSource()..acknowledgePause(true, at(2));
    for (var n = 3; n <= 21; n++) {
      final sequence = n < 15 ? 1 : (n < 18 ? 2 : 3);
      poll(
        p,
        n,
        stats(paused: true, sequence: sequence, healthy: true),
        sparseAudioRecovery: true,
      );
      expect(p.paused, isTrue);
    }
    poll(
      p,
      22,
      stats(paused: true, sequence: 4, healthy: true),
      sparseAudioRecovery: true,
    );
    expect(p.paused, isFalse);
    expect(p.floor, isTrue);
    for (var n = 23; n < 27; n++) {
      poll(p, n, stats(sequence: n - 18, healthy: true));
      expect(p.floor, isTrue);
    }
    poll(p, 27, stats(sequence: 9, healthy: true));
    expect(p.floor, isFalse);
  });

  test('new audio drops require new local evidence before a floor retry', () {
    final p = pausedSource()..acknowledgePause(true, at(2));
    for (var n = 3; n <= 21; n++) {
      final sequence = n < 15 ? 1 : (n < 18 ? 2 : 3);
      poll(
        p,
        n,
        stats(paused: true, sequence: sequence, healthy: true),
        sparseAudioRecovery: true,
      );
    }
    for (var n = 22; n < 25; n++) {
      poll(p, n, {
        ...stats(paused: true, sequence: 4, healthy: true),
        'audio_tx_rtp_drops': 1,
      }, sparseAudioRecovery: true);
      expect(p.paused, isTrue);
    }
    poll(p, 25, {
      ...stats(paused: true, sequence: 5, healthy: true),
      'audio_tx_rtp_drops': 1,
    }, sparseAudioRecovery: true);
    expect(p.paused, isFalse);
    expect(p.floor, isTrue);

    p.acknowledgeFloor(at(25));
    for (var n = 26; n <= 27; n++) {
      poll(p, n, stats(packets: n));
      p.requestYield(at(n));
    }
    expect(p.paused, isTrue);
  });

  test('verified group reserve can release the independent source pause', () {
    final p = pausedSource()..acknowledgePause(true, at(2));
    Map<String, dynamic> reserved(int sequence) => {
      ...stats(paused: true, sequence: sequence),
      'audio_playout_ms': 604,
      'audio_playout_pressure_ms': 184,
    };
    for (var n = 3; n <= 22; n++) {
      poll(p, n, reserved(n));
    }
    expect(p.paused, isTrue);
    for (var n = 23; n < 30; n++) {
      poll(p, n, reserved(n), sparseAudioRecovery: true);
      expect(p.floor, isTrue);
    }
    poll(p, 30, reserved(30), sparseAudioRecovery: true);
    expect(p.paused, isFalse);
    expect(p.floor, isFalse);
  });

  test('a cached floor counter cannot justify pausing video', () {
    final p = GroupCallSourcePriority()..acknowledgeFloor(at(0));
    for (var n = 0; n <= 5; n++) {
      poll(p, n, stats());
    }
    p.requestYield(at(5));
    expect(p.floor, isTrue);
    expect(p.paused, isFalse);
    poll(p, 6, stats(packets: 21));
    p.requestYield(at(6));
    expect(p.paused, isFalse, reason: 'only one output progress sample');
    poll(p, 7, stats(packets: 22));
    p.requestYield(at(7));
    expect(p.paused, isTrue);
  });

  test('counter reset retires old floor evidence', () {
    final p = GroupCallSourcePriority()..acknowledgeFloor(at(0));
    for (var n = 0; n < 3; n++) {
      poll(p, n, stats(packets: 20 + n));
    }
    poll(p, 3, stats(packets: 1));
    p.requestYield(at(3));
    expect(p.paused, isFalse);
    poll(p, 4, stats(packets: 2));
    poll(p, 5, stats(packets: 3));
    p.requestYield(at(5));
    expect(p.paused, isFalse, reason: 'new stream has no acknowledged floor');
  });

  test('completed impairment keeps video running at its sparse floor', () {
    final p = GroupCallSourcePriority()..acknowledgeFloor(at(0));
    for (var n = 0; n < 12; n++) {
      poll(p, n, stats(packets: 20 + n, sequence: n + 1, healthy: true));
      p.requestYield(at(n), transient: true);
      expect(p.floor, isTrue);
      expect(
        p.paused,
        isFalse,
        reason: 'a fresh short impairment is not ongoing congestion',
      );
    }
    for (var n = 12; n <= 14; n++) {
      poll(p, n, {
        ...stats(packets: 20 + n, sequence: n + 1, healthy: true),
        'audio_peer_recovery_report_us':
            100, // already consumed, retained witness
      });
    }
    expect(p.floor, isFalse);
  });

  test('transient recovery requires fresh complete measured audio', () {
    final p = GroupCallSourcePriority()..requestYield(at(0), transient: true);
    for (var n = 1; n < 10; n++) {
      poll(p, n, stats(healthy: true));
    }
    expect(p.floor, isTrue, reason: 'cached reports cannot earn release');
    for (var n = 10; n < 15; n++) {
      poll(p, n, {
        ...stats(healthy: true, sequence: n),
        'audio_playout_reports': 1,
      });
    }
    expect(p.floor, isTrue, reason: 'one listener cannot prove room recovery');
    for (var n = 15; n < 18; n++) {
      poll(p, n, stats(healthy: true, sequence: n));
    }
    expect(p.floor, isFalse);
  });

  test('transient events neither shorten nor extend a genuine quiet hold', () {
    final p = pausedSource()..acknowledgePause(true, at(2));
    for (var n = 3; n < 10; n++) {
      poll(p, n, stats(paused: true, healthy: true, sequence: n));
    }
    p.requestYield(at(10), transient: true);
    for (var n = 10; n <= 21; n++) {
      poll(p, n, stats(paused: true, healthy: true, sequence: n));
      expect(
        p.paused,
        isTrue,
        reason: 'original genuine quiet interval not elapsed',
      );
    }
    poll(p, 22, stats(paused: true, healthy: true, sequence: 22));
    expect(
      p.paused,
      isFalse,
      reason: 'transient event did not restart the twenty-second hold',
    );
  });

  test('new congestion overrides a transient restriction', () {
    final p = GroupCallSourcePriority()..requestYield(at(0), transient: true);
    p.requestYield(at(2));
    for (var n = 3; n <= 21; n++) {
      poll(p, n, stats(healthy: true, sequence: n));
      expect(p.floor, isTrue);
    }
    poll(p, 22, stats(healthy: true, sequence: 22));
    expect(p.floor, isFalse);
  });

  test('one late loss report cannot turn a startup floor into a pause', () {
    final p = GroupCallSourcePriority()..acknowledgeFloor(at(0));
    for (var n = 0; n <= 3; n++) {
      poll(p, n, stats(packets: 20 + n));
    }
    p.requestYield(at(3), isolatedLoss: true);
    expect(p.floor, isTrue);
    expect(p.paused, isFalse);
    poll(p, 4, stats(packets: 24));
    p.requestYield(at(4));
    expect(p.paused, isTrue);
  });

  test('an already applied video floor is not requested a second time', () {
    final p = GroupCallSourcePriority()..acknowledgeFloor(at(0));
    poll(p, 0, stats(packets: 19));
    poll(p, 1, stats(packets: 20));
    poll(p, 2, stats(packets: 21));
    expect(p.floor, isFalse, reason: 'no audio pressure yet');
    p.requestYield(at(2));
    expect(p.paused, isTrue, reason: 'the measured floor already yielded');
  });

  test('a raised native cadence retires an earlier floor acknowledgement', () {
    final p = GroupCallSourcePriority()..acknowledgeFloor(at(0));
    poll(p, 1, stats());
    poll(p, 2, stats());
    poll(p, 3, stats(fps: 15));
    poll(p, 4, stats());
    poll(p, 5, stats());
    p.requestYield(at(5));
    expect(p.paused, isFalse);
  });

  test('future ACKs cannot start floor or quiet evidence early', () {
    final p = GroupCallSourcePriority()..requestYield(at(0));
    p.acknowledgeFloor(at(10));
    for (var n = 1; n < 5; n++) {
      poll(p, n, stats());
      p.requestYield(at(n));
    }
    expect(p.paused, isFalse);
    final q = pausedSource()..acknowledgePause(true, at(20));
    for (var n = 3; n < 10; n++) {
      poll(q, n, stats(paused: true));
    }
    expect(q.yielded, isFalse);
  });

  test(
    'a refused floor or contradictory native cadence cannot justify pause',
    () {
      final p = GroupCallSourcePriority()..requestYield(at(0));
      for (var n = 1; n < 4; n++) {
        poll(p, n, stats());
        p.requestYield(at(n));
      }
      expect(p.floor, isTrue);
      expect(p.paused, isFalse);
      p.acknowledgeFloor(at(4));
      for (var n = 5; n < 9; n++) {
        poll(p, n, stats(fps: 15));
        p.requestYield(at(n));
      }
      expect(p.paused, isFalse);
      expect(p.yielded, isFalse);
    },
  );

  test('pause ACK and actual quiet output precede long-packet permission', () {
    final p = pausedSource();
    poll(p, 3, stats(paused: true));
    poll(p, 6, stats(paused: true));
    expect(p.yielded, isFalse, reason: 'native flag alone is not our ACK');
    p.acknowledgePause(true, at(6));
    poll(p, 7, stats(packets: 22, paused: true));
    poll(p, 8, stats(packets: 23, paused: true));
    expect(p.yielded, isFalse, reason: 'old queued video still progresses');
    poll(p, 9, stats(packets: 23, paused: true));
    poll(p, 10, stats(packets: 23, paused: true));
    expect(p.yielded, isFalse);
    poll(p, 11, stats(packets: 23, paused: true));
    expect(p.yielded, isTrue);
    poll(p, 12, {
      ...stats(packets: 23, paused: true),
      'video_worker_stalled': 1,
    });
    expect(p.yielded, isFalse, reason: 'a cached worker cannot prove quiet');
  });

  test(
    'repeated timestamps and a clock rollback cannot bank a quiet interval',
    () {
      final p = pausedSource()..acknowledgePause(true, at(2));
      poll(p, 3, stats(paused: true));
      for (var n = 0; n < 10; n++) {
        poll(p, 3, stats(paused: true));
      }
      expect(p.yielded, isFalse);
      poll(p, 1, stats(paused: true));
      poll(p, 6, stats(paused: true));
      expect(
        p.yielded,
        isFalse,
        reason: 'clock correction retired acknowledgements',
      );
    },
  );

  test(
    'roster invalidation preserves restriction without old quiet credit',
    () {
      final p = pausedSource()..acknowledgePause(true, at(2));
      for (var n = 3; n < 7; n++) {
        poll(p, n, stats(paused: true));
      }
      expect(p.yielded, isTrue);
      p.invalidate();
      poll(p, 8, stats(paused: true));
      expect(p.paused, isTrue);
      expect(p.yielded, isFalse);
    },
  );

  test('long audio alone cannot pause a late video source', () {
    final p = GroupCallSourcePriority();
    poll(p, 0, stats(), video: false, audioMs: 60);
    for (var n = 1; n < 30; n++) {
      poll(p, n, {
        ...stats(sequence: n, healthy: true),
        'audio_tx_packet_duration_ms': 60,
      }, audioMs: 60);
      expect(p.floor, isFalse);
    }
  });

  test('video recovers without increasing the audio packet rate', () {
    final p = pausedSource()..acknowledgePause(true, at(2));
    for (var n = 3; n < 20; n++) {
      poll(p, n, {
        ...stats(sequence: n, paused: true),
        'audio_tx_packet_duration_ms': 60,
      }, audioMs: 60);
    }
    expect(p.paused, isTrue);
    for (var n = 20; n < 30; n++) {
      poll(p, n, {
        ...stats(sequence: n, healthy: true, paused: true),
        'audio_tx_packet_duration_ms': 60,
        'audio_playout_ms': 520,
        'audio_playout_pressure_ms': 100,
      }, audioMs: 60);
    }
    expect(p.paused, isFalse);
    poll(p, 30, {
      ...stats(sequence: 30, healthy: true),
      'audio_tx_packet_duration_ms': 60,
    }, audioMs: 60);
    expect(p.floor, isFalse, reason: 'steady 60-ms audio is not new pressure');
  });

  test(
    'only fresh complete recovered audio can release the video restriction',
    () {
      final p = pausedSource()..acknowledgePause(true, at(2));
      for (var n = 3; n < 25; n++) {
        poll(p, n, stats(paused: true, healthy: true));
      }
      expect(
        p.paused,
        isTrue,
        reason: 'cached peer reports do not earn recovery',
      );
      for (var n = 25; n < 33; n++) {
        poll(p, n, stats(paused: true, healthy: true, sequence: n));
      }
      expect(p.paused, isFalse);
      expect(p.floor, isFalse);
    },
  );

  test(
    'no local video or muted capture needs no extra secondary restriction',
    () {
      for (final video in [false, true]) {
        final p = pausedSource();
        poll(p, 3, stats(), video: video, sending: !video);
        expect(p.floor, isFalse);
        expect(p.yielded, isTrue);
      }
    },
  );
}
