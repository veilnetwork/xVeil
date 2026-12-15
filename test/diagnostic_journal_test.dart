import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/core/diagnostic_space_discovery.dart';
import 'package:veil_flutter/veil_ffi.dart' show VeilException;
import 'package:xveil/state/call_bitrate_adapter.dart';

class _PrivateValue {
  @override
  String toString() => throw StateError('must never stringify private data');
}

void main() {
  test('group call calendar mismatch remains available after busy traffic', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.record(
      DiagnosticEvent.groupCallCalendarMismatch,
      values: {DiagnosticMetric.code: 1},
    );
    journal.record(DiagnosticEvent.transportSent);
    final value =
        (journal.toJson()['last_evidence'] as Map)['groupCallCalendarMismatch']
            as Map;
    expect(value['values'], {'code': 1});
  });

  test('system clock is sampled only for an explicit diagnostic export', () {
    final journal = DiagnosticJournal(enabled: true)
      ..record(DiagnosticEvent.transportSent);
    expect(journal.toJson(), isNot(contains('system_clock')));
    final before = DateTime.now();
    final report = journal.toJson(includeSystemClock: true);
    final after = DateTime.now();
    final clock = report['system_clock'] as Map;
    expect(clock.keys, {'unix_seconds', 'utc_offset_minutes'});
    expect(
      clock['unix_seconds'],
      inInclusiveRange(
        before.millisecondsSinceEpoch ~/ 1000,
        after.millisecondsSinceEpoch ~/ 1000,
      ),
    );
    expect(clock['utc_offset_minutes'], after.timeZoneOffset.inMinutes);
    expect((report['events'] as List).single, {
      'elapsed_ms': isA<int>(),
      'event': 'transportSent',
      'values': <String, Object>{},
    });
    expect(
      DiagnosticJournal(enabled: false).toJson(includeSystemClock: true),
      isNot(contains('system_clock')),
    );
  });

  test('call alert outcome survives dismissal and busy transport', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.record(
      DiagnosticEvent.callAlertWindowQuery,
      values: {
        DiagnosticMetric.code: 1,
        DiagnosticMetric.background: 1,
        DiagnosticMetric.success: 0,
      },
    );
    journal.record(
      DiagnosticEvent.callAlert,
      values: {DiagnosticMetric.state: 1, DiagnosticMetric.success: 1},
    );
    journal.record(
      DiagnosticEvent.callAlertDismissed,
      values: {DiagnosticMetric.state: 2},
    );
    journal.record(DiagnosticEvent.transportSent);
    final report = journal.toJson();
    expect(
      ((report['last_evidence'] as Map)['callAlertWindowQuery']
          as Map)['values'],
      {'code': 1, 'background': 1, 'success': 0},
    );
    expect(((report['last_evidence'] as Map)['callAlert'] as Map)['values'], {
      'state': 1,
      'success': 1,
    });
    expect(
      (report['last_evidence'] as Map).containsKey('callAlertDismissed'),
      isFalse,
    );
    journal.clear();
    expect(journal.toJson()['last_evidence'], isEmpty);
    final disabled = DiagnosticJournal(enabled: false);
    disabled.record(DiagnosticEvent.callAlert);
    disabled.record(DiagnosticEvent.callAlertWindowQuery);
    expect(disabled.toJson()['last_evidence'], isEmpty);
  });

  test(
    'file serve stall retains only stage and cause through busy traffic',
    () {
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      journal.recordFileServeStall(
        FileServeStallStage.payload,
        FileServeStallCause.waitingForCredit,
      );
      journal.record(DiagnosticEvent.transportSent);
      final retained = journal.toJson()['last_evidence'] as Map;
      expect((retained['fileServeStalled'] as Map)['values'], {
        'state': FileServeStallStage.payload.index,
        'code': FileServeStallCause.waitingForCredit.index,
      });
    },
  );

  test('file pull route recovery retains only decision and verified bytes', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.recordFilePullRouteRecovery(
      retryDirect: true,
      timedOut: false,
      verifiedBytes: 4194304,
    );
    journal.record(DiagnosticEvent.transportSent);
    final retained = journal.toJson()['last_evidence'] as Map;
    expect((retained['filePullRouteRecovery'] as Map)['values'], {
      'state': 1,
      'code': 0,
      'fileRxBytes': 4194304,
    });
    journal.recordFilePullRouteRecovery(
      retryDirect: false,
      timedOut: true,
      verifiedBytes: 0,
    );
    expect(
      ((journal.toJson()['last_evidence'] as Map)['filePullRouteRecovery']
          as Map)['values'],
      {'state': 0, 'code': 1, 'fileRxBytes': 0},
    );
  });

  test('public search evidence has stages without query or error text', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    final cases = <Object, SpaceDiscoveryFailureKind>{
      VeilException('no embedded node running for this identity'):
          SpaceDiscoveryFailureKind.nodeUnavailable,
      VeilException('PRIVATE_QUERY PRIVATE_PATH PRIVATE_ID'):
          SpaceDiscoveryFailureKind.nativeCall,
      const FormatException('PRIVATE_QUERY'):
          SpaceDiscoveryFailureKind.invalidData,
      StateError('PRIVATE_PATH'): SpaceDiscoveryFailureKind.localState,
      ArgumentError('PRIVATE_ID'): SpaceDiscoveryFailureKind.binding,
      _PrivateValue(): SpaceDiscoveryFailureKind.other,
    };
    for (final stage in SpaceDiscoveryFailureStage.values) {
      for (final entry in cases.entries) {
        recordSpaceDiscoveryFailure(entry.key, stage: stage, journal: journal);
        journal.record(DiagnosticEvent.transportSent);
        final report = journal.toJson();
        final evidence =
            (report['last_evidence'] as Map)['spaceDiscoveryFailed'] as Map;
        expect(evidence['values'], {
          'state': stage.index,
          'code': entry.value.index,
          'success': 0,
        });
        expect(jsonEncode(report), isNot(contains('PRIVATE_')));
      }
    }
    final disabled = DiagnosticJournal(enabled: false);
    recordSpaceDiscoveryFailure(
      _PrivateValue(),
      stage: SpaceDiscoveryFailureStage.routeResolve,
      journal: disabled,
    );
    expect(disabled.toJson()['events'], isEmpty);
  });

  test(
    'desktop preview evidence separates empty capture from read refusal and survives traffic',
    () {
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      journal.recordDesktopVideoPreview(
        cameraExpected: true,
        framePumpRunning: true,
        frames: 0,
        localReadErrors: 0,
        remoteReadErrors: 3,
      );
      journal.record(DiagnosticEvent.transportSent);
      Map values() =>
          ((journal.toJson()['last_evidence'] as Map)['videoPreview']
                  as Map)['values']
              as Map;
      expect(values(), {
        'enabled': 1,
        'state': 1,
        'localPreviewFrames': 0,
        'localPreviewReadErrors': 0,
        'remotePreviewReadErrors': 3,
      });
      journal.recordDesktopVideoPreview(
        cameraExpected: true,
        framePumpRunning: true,
        frames: 12,
        localReadErrors: 1,
        remoteReadErrors: 3,
        lastFrameAgeMs: 27,
      );
      expect(values()['localPreviewFrames'], 12);
      expect(values()['localPreviewReadErrors'], 1);
      expect(values()['localPreviewAgeMs'], 27);
      journal.recordDesktopVideoPreview(
        cameraExpected: false,
        framePumpRunning: false,
        frames: -1,
        localReadErrors: 1 << 60,
        remoteReadErrors: -5,
        lastFrameAgeMs: -1,
      );
      expect(values(), {
        'enabled': 0,
        'state': 0,
        'localPreviewFrames': 0,
        'localPreviewReadErrors': 1000000000,
        'remotePreviewReadErrors': 0,
      });
      journal.recordDesktopVideoPreview(
        cameraExpected: false,
        framePumpRunning: true,
        frames: 1,
        localReadErrors: 0,
        remoteReadErrors: 0,
        lastFrameAgeMs: 1 << 60,
      );
      expect(values()['localPreviewAgeMs'], 600000);
      journal.clear();
      expect(journal.toJson()['last_evidence'], isEmpty);
      final disabled = DiagnosticJournal(enabled: false);
      disabled.recordDesktopVideoPreview(
        cameraExpected: true,
        framePumpRunning: true,
        frames: 2,
        localReadErrors: 1,
        remoteReadErrors: 0,
      );
      expect(disabled.toJson()['events'], isEmpty);
      expect(disabled.toJson()['last_evidence'], isEmpty);
      expect(disabled.toJson()['counts'], isEmpty);
    },
  );

  test('Android camera preview records only bounded configuration', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 2);
    journal.recordAndroidCameraPreview(
      backend: AndroidCameraPreviewBackend.camera2,
      lens: AndroidCameraPreviewLens.front,
      quarterTurns: 3,
      extraMirror: false,
    );
    journal.recordAndroidCameraPreview(
      backend: AndroidCameraPreviewBackend.cameraX,
      lens: AndroidCameraPreviewLens.back,
    );
    final first = {
      'previewBackend': 0,
      'previewLens': 1,
      'previewQuarterTurns': 3,
      'previewExtraMirror': 0,
    };
    final second = {'previewBackend': 1, 'previewLens': 2};
    expect((journal.toJson()['events'] as List).map((e) => e['values']), [
      first,
      second,
    ]);
    journal.record(DiagnosticEvent.transportReceived);
    journal.record(DiagnosticEvent.transportReceived);
    final evidence = journal.toJson()['last_evidence'] as Map;
    expect(evidence['androidCameraPreview']['values'], second);
    journal.recordAndroidCameraPreview(
      backend: AndroidCameraPreviewBackend.camera2,
      lens: AndroidCameraPreviewLens.unknown,
      quarterTurns: 4,
    );
    expect((journal.toJson()['events'] as List).last['values'], {
      'previewBackend': 0,
      'previewLens': 0,
    });
  });

  test('camera capture evidence accepts only bounded native state', () {
    for (final state in <Object?>[-1, 0, 1, 2, -2, 0.0, '0', _PrivateValue()]) {
      final journal = DiagnosticJournal(enabled: true);
      journal.recordMediaStats({
        'camera_capturing': state,
        'camera_device_id': _PrivateValue(),
        'camera_driver_path': _PrivateValue(),
      });
      final evidence = journal.toJson()['last_evidence'] as Map;
      final values = (evidence['mediaSample'] as Map)['values'] as Map;
      expect(
        values,
        state is int && state >= -1 && state <= 1
            ? {'cameraCapturing': state}
            : isEmpty,
      );
    }
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.record(
      DiagnosticEvent.cameraStopped,
      values: {DiagnosticMetric.cameraCapturing: 0},
    );
    journal.record(DiagnosticEvent.transportSent);
    expect(
      ((journal.toJson()['last_evidence'] as Map)['cameraStopped']
          as Map)['values'],
      {'cameraCapturing': 0},
    );
  });

  test(
    'native camera evidence is bounded and retained after ring eviction',
    () {
      final stats = <String, dynamic>{
        'camera_capture_status': 7,
        'camera_capture_hresult': 0xc00d3ea2,
        'camera_capture_reads': 11,
        'camera_capture_samples': 10,
        'camera_capture_frames': 8,
        'camera_capture_dropped': 2,
        'camera_device_id': _PrivateValue(),
        'camera_driver_path': _PrivateValue(),
        'camera_hresult_text': _PrivateValue(),
      };
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      journal.recordCameraStart(
        success: false,
        origin: CameraStartOrigin.callStart,
        stats: stats,
      );
      journal.recordCameraStopped(stats);
      journal.recordMediaStats(stats);
      journal.record(DiagnosticEvent.transportSent);
      final evidence = journal.toJson()['last_evidence'] as Map;
      final expected = {
        'cameraCaptureStatus': 7,
        'cameraCaptureHresult': 0xc00d3ea2,
        'cameraCaptureReads': 11,
        'cameraCaptureSamples': 10,
        'cameraCaptureFrames': 8,
        'cameraCaptureDropped': 2,
      };
      expect((evidence['cameraStart'] as Map)['values'], {
        'success': 0,
        'origin': CameraStartOrigin.callStart.index,
        ...expected,
      });
      expect((evidence['cameraStopped'] as Map)['values'], {
        'cameraCapturing': 0,
        ...expected,
      });
      expect((evidence['mediaSample'] as Map)['values'], expected);
      final limits = {
        'camera_capture_status': (-1, 10),
        'camera_capture_hresult': (-1, 0xffffffff),
        for (final field in ['reads', 'samples', 'frames', 'dropped'])
          'camera_capture_$field': (0, 1000000000),
      };
      for (final entry in limits.entries) {
        for (final value in <Object?>[
          entry.value.$1 - 1,
          entry.value.$2 + 1,
          0.0,
          '0',
          _PrivateValue(),
        ]) {
          final invalid = DiagnosticJournal(enabled: true);
          invalid.recordCameraStart(
            success: false,
            origin: CameraStartOrigin.callStart,
            stats: {entry.key: value},
          );
          expect(
            ((invalid.toJson()['last_evidence'] as Map)['cameraStart']
                as Map)['values'],
            {'success': 0, 'origin': CameraStartOrigin.callStart.index},
          );
        }
      }
      final disabled = DiagnosticJournal(enabled: false);
      disabled.recordCameraStart(
        success: false,
        origin: CameraStartOrigin.callStart,
        stats: stats,
      );
      disabled.recordCameraStopped(stats);
      disabled.recordMediaStats(stats);
      expect(disabled.toJson()['last_evidence'], isEmpty);
      expect(disabled.toJson()['events'], isEmpty);
    },
  );

  test('camera start evidence retains only source stage and outcome', () {
    for (final origin in CameraStartOrigin.values) {
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      journal.recordCameraStart(success: false, origin: origin);
      journal.record(DiagnosticEvent.transportSent);
      final evidence = journal.toJson()['last_evidence'] as Map;
      expect((evidence['cameraStart'] as Map)['values'], {
        'success': 0,
        'origin': origin.index,
      });
      journal.recordCameraStart(success: true, origin: origin);
      expect(
        ((journal.toJson()['last_evidence'] as Map)['cameraStart']
            as Map)['values'],
        {'success': 1, 'origin': origin.index},
      );
    }
    final disabled = DiagnosticJournal(enabled: false);
    disabled.recordCameraStart(
      success: false,
      origin: CameraStartOrigin.callStart,
    );
    expect(disabled.toJson()['events'], isEmpty);
    expect(disabled.toJson()['counts'], isEmpty);
    expect(disabled.toJson()['last_evidence'], isEmpty);
  });

  test('call phases survive busy media events until the report is copied', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 2);
    for (final phase in [1, 2, 3]) {
      journal.record(
        DiagnosticEvent.callState,
        values: {DiagnosticMetric.state: phase, DiagnosticMetric.direction: 0},
      );
    }
    for (var i = 0; i < 50; i++) {
      journal.record(DiagnosticEvent.transportSent);
    }
    final report = journal.toJson();
    final evidence = [
      ...report['events'] as List,
      ...?report['call_state_history'] as List?,
    ];
    final phases = evidence
        .where((row) => (row as Map)['event'] == 'callState')
        .map((row) => ((row as Map)['values'] as Map)['state']);
    expect(
      phases,
      [1, 2, 3],
      reason:
          'a later Settings export must distinguish waiting for an answer from active media',
    );
  });

  test('retained call state history is bounded and exported as copies', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    for (var i = 0; i < 50; i++) {
      journal.record(
        DiagnosticEvent.callState,
        values: {DiagnosticMetric.state: i % 4},
      );
    }
    final history = journal.toJson()['call_state_history'] as List;
    expect(history, hasLength(12));
    expect(history.map((e) => ((e as Map)['values'] as Map)['state']), [
      for (var i = 38; i < 50; i++) i % 4,
    ]);
    ((history.first as Map)['values'] as Map)['state'] = 999;
    history.clear();
    final again = journal.toJson()['call_state_history'] as List;
    expect(again, hasLength(12));
    expect(((again.first as Map)['values'] as Map)['state'], 2);
    expect(journal.toJson()['events'] as List, hasLength(1));
  });

  test('clearing or disabling diagnostics leaves no retained call history', () {
    final disabled = DiagnosticJournal(enabled: false);
    disabled.record(DiagnosticEvent.callState);
    expect(disabled.toJson().containsKey('call_state_history'), isFalse);
    final journal = DiagnosticJournal(enabled: true);
    journal.record(DiagnosticEvent.callState);
    journal.clear();
    expect(journal.toJson().containsKey('call_state_history'), isFalse);
    expect(journal.toJson()['counts'], isEmpty);
  });

  test('handover evidence retains only coarse state and outcome', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.record(
      DiagnosticEvent.networkChange,
      values: {
        DiagnosticMetric.state: 2,
        DiagnosticMetric.success: 1,
        DiagnosticMetric.durationMs: 7,
      },
    );
    journal.record(DiagnosticEvent.transportSent);
    final evidence = journal.toJson()['last_evidence'] as Map;
    expect((evidence['networkChange'] as Map)['values'], {
      'state': 2,
      'success': 1,
      'durationMs': 7,
    });
  });

  test('permission evidence keeps only pending/denied/granted categories', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.recordMediaPermission(video: false);
    final pending = (journal.toJson()['events'] as List).single as Map;
    expect(pending['values'], {'state': -1});
    journal.recordMediaPermission(video: false, granted: true);
    journal.recordMediaPermission(video: true, granted: false);
    journal.record(DiagnosticEvent.transportSent);
    final evidence = journal.toJson()['last_evidence'] as Map;
    expect((evidence['microphonePermission'] as Map)['values'], {'state': 1});
    expect((evidence['cameraPermission'] as Map)['values'], {'state': 0});
  });

  test(
    'receiver reserve exports only a bounded integer, without raw fields',
    () {
      for (final value in <Object?>[
        -1,
        0,
        260,
        400,
        60000,
        -2,
        60001,
        260.0,
        true,
        'private-target',
      ]) {
        final journal = DiagnosticJournal(enabled: true);
        journal.recordMediaStats({
          'audio_jb_target_ms': value,
          'device': 'private-device',
        });
        final row = (journal.toJson()['events'] as List).single as Map;
        expect(
          row['values'],
          value is int && value >= -1 && value <= 60000
              ? {'audioTargetDelayMs': value}
              : isEmpty,
        );
        expect(jsonEncode(journal.toJson()), isNot(contains('private-')));
      }
    },
  );

  test('disabled permission instrumentation retains nothing', () {
    final journal = DiagnosticJournal(enabled: false);
    journal.recordMediaPermission(video: false, granted: true);
    journal.recordMediaPermission(video: true, granted: false);
    expect(journal.toJson()['events'], isEmpty);
    expect(journal.toJson()['last_evidence'], isEmpty);
  });
  test(
    'APM evidence uses bounded native states, never preference defaults',
    () {
      for (final fixture in <(Map<String, dynamic>, Map<String, int>)>[
        (
          {
            'audio_aec_enabled': 1,
            'audio_ns_enabled': 0,
            'audio_agc_enabled': 1,
          },
          {'audioAecEnabled': 1, 'audioNsEnabled': 0, 'audioAgcEnabled': 1},
        ),
        (
          {
            'audio_aec_enabled': -1,
            'audio_ns_enabled': -1,
            'audio_agc_enabled': -1,
          },
          {'audioAecEnabled': -1, 'audioNsEnabled': -1, 'audioAgcEnabled': -1},
        ),
        ({}, {}), // An older engine does not prove enabled OR disabled.
        (
          {
            'audio_aec_enabled': true,
            'audio_ns_enabled': 1.0,
            'audio_agc_enabled': 2,
          },
          {},
        ),
        (
          {
            'audio_aec_enabled': 'private-canary',
            'audio_ns_enabled': -2,
            'audio_agc_enabled': double.nan,
            'device': 'private-canary',
          },
          {},
        ),
      ]) {
        final journal = DiagnosticJournal(enabled: true, capacity: 1);
        journal.recordAudioStart(success: true, stats: fixture.$1);
        journal.recordMediaStats(fixture.$1);
        journal.record(DiagnosticEvent.transportSent);
        final evidence = journal.toJson()['last_evidence'] as Map;
        expect((evidence['audioStart'] as Map)['values'], {
          'success': 1,
          ...fixture.$2,
        });
        expect((evidence['mediaSample'] as Map)['values'], fixture.$2);
        expect(jsonEncode(journal.toJson()), isNot(contains('private-canary')));
      }
    },
  );
  test(
    'operator circuit DHT and TCP correlation never enters anonymous reports',
    () {
      final journal = DiagnosticJournal(enabled: true);
      final native = <String, Object?>{
        'audio_rx_pkts': 12,
        'token': 'private-circuit-token',
        'prefix': 'private-envelope-prefix',
        'origin_cid': 123456789,
        'data_seq': 987654321,
        'circuit_trace': _PrivateValue(),
        'raw_log': 'anonymity.circuit.trace.egress private-log-line',
        'opaque_sha256': 'private-forward-digest',
        'opaque_source_trace':
            'ipc.opaque_source operation=787201 private-source-log',
        'sealed_sha256': 'private-sealed-digest',
        'record_sha256': 'private-ordered-record-digest',
        'child_local': 314159265,
        'ordered_record_trace':
            'transport.ordered_record stage=flushed private-record-log',
        'opaque_record_link': _PrivateValue(),
        'queue_admission_trace':
            'delivery.opaque_trace stage=queue_admission outcome=missing private-queue-log',
        'queue_outcome': _PrivateValue(),
        'registration': 60131466,
        'queue_dequeue_trace':
            'delivery.opaque_trace stage=queue_dequeued registration=60131466',
        'queue_state_trace':
            'delivery.opaque_trace stage=queue_state state=receiver_dropped registration=60131466',
        'qtag': 'private-dht-query-fingerprint',
        'walk_tag': 'private-dht-walk-fingerprint',
        'op': 314159265,
        'lookup': 271828182,
        'local': 'private-node-prefix',
        'dht_trace': _PrivateValue(),
        'duplicate_trace':
            'dht.query.duplicate_drop local=private-node walk_tag=private-walk',
        'process_duplicates': 123456789,
        'tcp_handshake_trace': _PrivateValue(),
        'tcp_attempt_group': _PrivateValue(),
        'tcp_connect_context': _PrivateValue(),
        'connect_context': 310000001,
        'peer_slot': 310000002,
        'tcp_connect_started_us': 310000003,
        'transport_connect_context':
            'transport.connect.context context=310000001 peer_slot=310000002',
        'attempt': 223606797,
        'candidate': 'private-handshake-backup',
        'handshake_selection':
            'tcp_handshake outcome=selected attempt=223606797 candidate=private-backup',
        'tcp_trace': 'transport.tcp_trace.handshake private-tcp-snapshot',
        'tcp_kernel_progress':
            'transport.tcp_trace.kernel_progress sent_bytes=424242421 acked_bytes=424242422 received_bytes=424242423',
        'sent_bytes': 424242421,
        'acked_bytes': 424242422,
        'received_bytes': 424242423,
        'tcp_notsent_lowat': _PrivateValue(),
        'ordered_tcp_binding': 'tcp_ordered_binding private-socket-binding',
        'connection': 161803398,
        'local_port': 45678,
        'peer_port': 45679,
        'written_bytes': 141421356,
        'read_bytes': 173205080,
        'ranges': [
          {'sid': 'private-stream', 'offset': 123456789},
        ],
      };
      journal.recordMediaStats(native);
      journal.recordBackgroundState(native);
      journal.recordVideoDelivery(native);
      final report = jsonEncode(journal.toJson());
      expect(report, contains('audioRxPackets'));
      for (final forbidden in [
        'private-',
        'circuit_trace',
        'origin_cid',
        'data_seq',
        '123456789',
        '987654321',
        'trace.egress',
        'opaque_sha256',
        'opaque_source_trace',
        'operation=787201',
        'sealed_sha256',
        'record_sha256',
        'child_local',
        'ordered_record_trace',
        'ordered_record',
        'opaque_record_link',
        'queue_admission_trace',
        'stage=queue_admission',
        'outcome=missing',
        'queue_outcome',
        '60131466',
        'queue_dequeue_trace',
        'queue_state_trace',
        'stage=queue_dequeued',
        'stage=queue_state',
        'qtag',
        'walk_tag',
        '314159265',
        '271828182',
        'dht_trace',
        'duplicate_trace',
        'duplicate_drop',
        'process_duplicates',
        'tcp_handshake_trace',
        'tcp_attempt_group',
        'tcp_connect_context',
        'connect_context',
        'peer_slot',
        'transport.connect.context',
        '310000001',
        '310000002',
        'tcp_connect_started_us',
        '310000003',
        'handshake_selection',
        '223606797',
        'tcp_trace',
        'tcp_kernel_progress',
        'sent_bytes',
        'acked_bytes',
        'received_bytes',
        'tcp_notsent_lowat',
        '424242421',
        '424242422',
        '424242423',
        'ordered_tcp_binding',
        'tcp_ordered_binding',
        '161803398',
        '45678',
        '45679',
        '141421356',
        '173205080',
        'local_port',
        'peer_port',
        'written_bytes',
        'read_bytes',
      ]) {
        expect(report, isNot(contains(forbidden)));
      }
    },
  );

  test('audio evidence is coarse, bounded and retained after the call', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    journal.recordMediaStats({
      'audio_input_level_band': 2,
      'audio_output_level_band': 4,
      'audio_capture_start_result': 0,
      'audio_playout_start_result': 1,
      'speaker_muted': 0,
      'audio_level': 12345,
      'total_input_energy': 123456789,
      'device_name': _PrivateValue(),
    });
    journal.record(DiagnosticEvent.transportReceived);
    final row =
        (journal.toJson()['last_evidence'] as Map)['mediaSample'] as Map;
    expect(row['values'], {
      'audioInputLevelBand': 2,
      'audioOutputLevelBand': 4,
      'audioCaptureStartResult': 0,
      'audioPlayoutStartResult': 1,
      'speakerMuted': 0,
    });
    expect(jsonEncode(journal.toJson()), isNot(contains('12345')));
    for (final value in <Object?>[
      -2,
      6,
      1793000000000,
      2.5,
      'secret',
      _PrivateValue(),
    ]) {
      final malformed = DiagnosticJournal(enabled: true);
      malformed.recordMediaStats({
        'audio_input_level_band': value,
        'audio_output_level_band': value,
      });
      expect(
        ((malformed.toJson()['events'] as List).single as Map)['values'],
        isEmpty,
      );
    }
  });
  test(
    'last call end survives traffic-ring eviction without retaining identifiers',
    () {
      final journal = DiagnosticJournal(enabled: true, capacity: 2);
      journal.record(
        DiagnosticEvent.callEnded,
        values: {DiagnosticMetric.endReason: 7, DiagnosticMetric.origin: 9},
      );
      for (var i = 0; i < 5; i++) {
        journal.record(DiagnosticEvent.transportReceived);
      }
      final report = journal.toJson();
      expect(
        (report['events'] as List).where(
          (e) => (e as Map)['event'] == 'callEnded',
        ),
        isEmpty,
      );
      expect(report['last_call_end'], isA<Map>());
      final last = report['last_call_end'] as Map;
      expect(last['values'], {'endReason': 7, 'origin': 9});
      (last['values'] as Map)['origin'] = 999;
      expect((journal.toJson()['last_call_end'] as Map)['values'], {
        'endReason': 7,
        'origin': 9,
      });
      journal.clear();
      expect(journal.toJson().containsKey('last_call_end'), isFalse);
    },
  );

  test('native snapshots export only explicit numeric fields', () {
    final journal = DiagnosticJournal(enabled: true);
    final snapshot = <String, dynamic>{
      'audio_tx_pkts': 41,
      'audio_rx_pkts': 23,
      'video_rx_deliver_fps': 29.5,
      'video_tx_frames': 7,
      'video_tx_admitted_frame_markers': 5,
      'video_tx_holds_75ms': 3,
      'video_rx_arrival_frames': 4,
      'video_rx_arrival_holds_75ms': 1,
      'video_rx_deliver_holds_75ms': 2,
      'max_fps': 30.0,
      'target_bitrate_bps': 100000,
      'video_encoder_target_bps': 83000,
      'video_encoder_input_frames': 34,
      'video_encoder_output_frames': 16,
      'video_encoder_drop_codec': 18,
      'video_encoder_cpu_fps_limit': 1,
      'video_encoder_limit_reason': 4,
      'video_source_sink_fps': 15,
      'video_frame_encoded_pixels': 57600,
      'video_frame_pixel_cap': 57600,
      'video_audio_feedback_state': -1,
      'video_audio_pixel_cuts': 2,
      'video_audio_pixel_recoveries': 1,
      'video_audio_rate_recoveries': 1,
      'video_audio_growth_holds': 3,
      'pacer_delay_ms': 14,
      'video_tx_rtp_drops': 4,
      'android420_submitted': 170,
      'android420_processed': 147,
      'android420_replaced': 23,
      'video_rx_deliver_frames': 3,
      'video_send_paused': 1,
      'audio_packetization_video_hold': 1,
      'audio_packetization_long_requested': 1,
      'audio_rx_native_age_ms': 520,
      'audio_rtp_lag_ms': 1108,
      'audio_rtp_arrival_excess_ms': 760,
      'audio_pressure_delay_ms': 1148,
      'audio_input_duration_ms': 29500,
      'audio_latency_recovery_count': 13,
      'audio_latency_discarded_ms': 280,
      'audio_latency_fallback_frames': 2,
      'audio_concealed_samples': 1440,
      'audio_silent_concealed_samples': 960,
      'audio_inserted_samples_for_deceleration': 960,
      'audio_removed_samples_for_acceleration': 480,
      'rtt_ms': -1,
      'audio_delay_ms': 'my private message',
      'jitter_ms': _PrivateValue(),
      'tx_drops': double.nan,
      'rx_drops': double.infinity,
      'tx_pkts': 1e30,
      'peer': '7084a345b55ef17031b793b96a9edca2c',
      'filename': '/Users/alice/secret.txt',
      'device': _PrivateValue(),
      'unknown_numeric_id': 12345678,
      'groups': {
        'private identity': {'audio_rx_pkts': 999},
      },
      'video_delivery_peers': {
        'private identity': {
          'frames': 99,
          'target_delay_ms': 260,
          'origin': 1793000000000000,
          'sample_us': 1793000001000000,
        },
      },
      'audio_receivers': {
        'private identity': {'audio_rx_pkts': 999},
      },
    };
    journal.recordMediaStats(snapshot);
    snapshot['audio_tx_pkts'] = 9999;
    final report = journal.toJson();
    final event = (report['events'] as List).single as Map;
    expect(event['values'], {
      'concealedSamples': 1440,
      'silentConcealedSamples': 960,
      'audioTxPackets': 41,
      'audioRxPackets': 23,
      'videoRxFps': 29.5,
      'videoTxFrames': 7,
      'videoAdmittedFrames': 5,
      'videoTxHolds75Ms': 3,
      'videoArrivalFrames': 4,
      'videoArrivalHolds75Ms': 1,
      'videoDeliveryHolds75Ms': 2,
      'videoConfiguredFps': 30.0,
      'videoConfiguredBitrateBps': 100000,
      'videoEncoderTargetBps': 83000,
      'videoEncoderInputFrames': 34,
      'videoEncoderOutputFrames': 16,
      'videoEncoderCodecDrops': 18,
      'videoEncoderCpuFpsLimit': 1,
      'videoSourceSinkFps': 15,
      'videoEncodedPixels': 57600,
      'videoFramePixelCap': 57600,
      'videoAudioFeedbackState': -1,
      'videoAudioPixelCuts': 2,
      'videoAudioPixelRecoveries': 1,
      'videoAudioRateRecoveries': 1,
      'videoAudioGrowthHolds': 3,
      'videoPacerDelayMs': 14,
      'videoRtpDrops': 4,
      'videoCaptureSubmittedFrames': 170,
      'videoCaptureProcessedFrames': 147,
      'videoCaptureReplacedFrames': 23,
      'videoRxFrames': 3,
      'videoSendPaused': 1,
      'audioPacketizationHold': 1,
      'audioLongPacketsRequested': 1,
      'audioReceiveAgeMs': 520,
      'audioRtpLagMs': 1108,
      'audioRtpArrivalExcessMs': 760,
      'audioPressureDelayMs': 1148,
      'audioInputDurationMs': 29500,
      'audioRecoveryCount': 13,
      'audioDiscardedMs': 280,
      'audioRecoveryFallbackFrames': 2,
      'audioInsertedSamples': 960,
      'audioAcceleratedSamples': 480,
      'rttMs': -1,
    });
    final json = jsonEncode(report);
    for (final private in [
      'private',
      '7084a345',
      'alice',
      'secret.txt',
      'unknown_numeric_id',
      '9999',
      'filename',
    ]) {
      expect(json, isNot(contains(private)));
    }
    // A report cannot mutate the retained evidence either.
    (event['values'] as Map)['audioTxPackets'] = 0;
    expect(
      ((journal.toJson()['events'] as List).single as Map)['values'],
      containsPair('audioTxPackets', 41),
    );
  });

  test('relay audio timing exports only bounded integer estimates', () {
    for (final invalid in [-2, 60001, 1.5, double.infinity, 'private value']) {
      final journal = DiagnosticJournal(enabled: true);
      journal.recordMediaStats({
        'audio_rtp_lag_ms': invalid,
        'audio_rtp_arrival_excess_ms': invalid,
        'audio_pressure_delay_ms': invalid,
        'audio_input_duration_ms': -1,
        'audio_jb_target_ms': 300,
      });
      final sample = (journal.toJson()['events'] as List).single as Map;
      expect(sample['values'], {'audioTargetDelayMs': 300});
    }
    final journal = DiagnosticJournal(enabled: true);
    journal.recordMediaStats({
      'audio_rtp_lag_ms': -1,
      'audio_rtp_arrival_excess_ms': -1,
      'audio_pressure_delay_ms': 60000,
      'audio_input_duration_ms': 1000000000,
    });
    final sample = (journal.toJson()['events'] as List).single as Map;
    expect(sample['values'], {
      'audioRtpLagMs': -1,
      'audioRtpArrivalExcessMs': -1,
      'audioPressureDelayMs': 60000,
      'audioInputDurationMs': 1000000000,
    });
  });

  test('disabled instrumentation retains no events or counters', () {
    final journal = DiagnosticJournal(enabled: false);
    journal.record(
      DiagnosticEvent.audioStart,
      values: {DiagnosticMetric.success: 1},
    );
    journal.recordMediaStats({'audio_rx_pkts': 23});
    journal.recordVideoDelivery({'phase': _PrivateValue()});
    expect(journal.toJson()['events'], isEmpty);
    expect(journal.toJson()['counts'], isEmpty);
  });

  test(
    'controller reports preserve bounded policy state without private data',
    () {
      final journal = DiagnosticJournal(enabled: true);
      final snapshot = <String, Object?>{
        'phase': 'probe',
        'supported': true,
        'probe_confirmed': false,
        'queue_pressure': true,
        'delivery_kbps': 125.5,
        'probe_interval_ms': 950,
        'source_epoch': 1793000000000000,
        'peer': 'private-peer-canary',
        'recent': _PrivateValue(),
        'video_delivery_peers': {'private-peer-canary': _PrivateValue()},
      };
      journal.recordVideoDelivery(
        snapshot,
        growthDecision: VideoGrowthDecision.awaitingDecoderProgress,
      );
      snapshot['probe_interval_ms'] = 3000;
      final event = (journal.toJson()['events'] as List).single as Map;
      expect(event['event'], 'videoDelivery');
      expect(event['values'], {
        'videoDeliveryPhase': 3,
        'videoGrowthDecision': 1,
        'videoDeliverySupported': 1,
        'videoDeliveryProbeConfirmed': 0,
        'videoDeliveryQueuePressure': 1,
        'videoDeliveryKbps': 125.5,
        'videoProbeIntervalMs': 950,
      });
      final exported = jsonEncode(journal.toJson());
      for (final private in [
        'private-peer-canary',
        'source_epoch',
        '1793000000',
        'recent',
      ]) {
        expect(exported, isNot(contains(private)));
      }
    },
  );

  test('malformed policy values cannot masquerade as report metrics', () {
    for (final value in <Object?>[
      null,
      _PrivateValue(),
      'private-canary',
      true,
      -1,
      949,
      3001,
      1793000000000,
      950.5,
      double.nan,
      double.infinity,
    ]) {
      final journal = DiagnosticJournal(enabled: true);
      journal.recordVideoDelivery({
        'phase': _PrivateValue(),
        'growth_decision': value,
        'supported': 1,
        'probe_confirmed': 'yes',
        'queue_pressure': {'private-peer': _PrivateValue()},
        'delivery_kbps': double.infinity,
        'probe_interval_ms': value,
      });
      expect(
        ((journal.toJson()['events'] as List).single as Map)['values'],
        isEmpty,
      );
    }
    for (final value in <Object?>[
      _PrivateValue(),
      'private-canary',
      -1,
      1000001,
      1793000000000,
      double.nan,
      double.infinity,
    ]) {
      final journal = DiagnosticJournal(enabled: true);
      journal.recordVideoDelivery({'delivery_kbps': value});
      expect(
        ((journal.toJson()['events'] as List).single as Map)['values'],
        isEmpty,
      );
    }
  });

  test('controller phase codes and timing boundaries are stable', () {
    const phases = ['startup', 'drain', 'cruise', 'probe'];
    for (var code = 0; code < phases.length; code++) {
      final journal = DiagnosticJournal(enabled: true);
      journal.recordVideoDelivery(
        {
          'phase': phases[code],
          'probe_interval_ms': code.isEven ? 950 : 3000,
          'quiet_playout_probe_eligible': code == 3,
          'relay_startup_probe_eligible': code == 0,
          'direct_handover_probe_eligible': code == 1,
          'direct_recovery_probe_eligible': code == 2,
        },
        appliedFps: 1.25,
        sourceBudgetPressured: false,
      );
      expect(((journal.toJson()['events'] as List).single as Map)['values'], {
        'videoDeliveryPhase': code,
        'videoProbeIntervalMs': code.isEven ? 950 : 3000,
        'videoAppliedFps': 1.25,
        'videoSourceBudgetPressured': 0,
        'videoQuietPlayoutProbeEligible': code == 3 ? 1 : 0,
        'videoRelayStartupProbeEligible': code == 0 ? 1 : 0,
        'videoDirectHandoverProbeEligible': code == 1 ? 1 : 0,
        'videoDirectRecoveryProbeEligible': code == 2 ? 1 : 0,
      });
    }
  });

  test('native and controller samples retain separate bounded cadences', () {
    final journal = DiagnosticJournal(enabled: true);
    final adapter = CallBitrateAdapter(baseBitrateKbps: 900, baseFps: 30);
    for (var n = 0; n < 1000; n++) {
      journal.recordMediaStats({'audio_rx_pkts': n});
      journal.recordVideoDelivery(adapter.videoDeliveryDiagnostics);
    }
    final report = journal.toJson();
    expect(report['counts'], {'mediaSample': 1000, 'videoDelivery': 1000});
    final events = report['events'] as List;
    expect(events, hasLength(2));
    expect(
      (events.last as Map)['values'],
      containsPair('videoProbeIntervalMs', 3000),
    );
  });

  test('bounded tail preserves aggregate counts and reports evictions', () {
    final journal = DiagnosticJournal(enabled: true, capacity: 2);
    for (var n = 0; n < 5; n++) {
      journal.record(
        DiagnosticEvent.transportFailed,
        values: {DiagnosticMetric.durationMs: n},
      );
    }
    final report = journal.toJson();
    expect(report['dropped_events'], 3);
    expect(report['counts'], {'transportFailed': 5});
    expect((report['events'] as List).map((e) => (e as Map)['values']), [
      {'durationMs': 3},
      {'durationMs': 4},
    ]);
    journal.clear();
    expect(journal.toJson()['counts'], isEmpty);
    expect(journal.toJson()['events'], isEmpty);
    expect(journal.toJson()['dropped_events'], 0);
  });

  test(
    'sampling retains errors and exact counts without a packet-sized log',
    () {
      final journal = DiagnosticJournal(enabled: true);
      for (var n = 0; n < 1000; n++) {
        journal.record(
          DiagnosticEvent.transportSent,
          minInterval: const Duration(days: 1),
        );
      }
      journal.record(DiagnosticEvent.transportFailed);
      expect(journal.toJson()['counts'], {
        'transportSent': 1000,
        'transportFailed': 1,
      });
      expect(journal.toJson()['events'] as List, hasLength(2));
    },
  );
}
