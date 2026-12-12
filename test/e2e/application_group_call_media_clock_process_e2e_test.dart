@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/clock_stand_cases.dart';
import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

typedef _MediaSample = ({
  int? epoch,
  int audioPackets,
  int playoutSamples,
  int? audioAgeMs,
  int? lastFrameMs,
  bool hardwareFree,
});

void main() {
  final gate = E2eGate.read();
  final environment = Platform.environment;
  final synthetic =
      Platform.isMacOS &&
      environment['XVEIL_E2E_SYNTHETIC_MEDIA'] == '1' &&
      environment['VEIL_MEDIA_TEST_VIDEO'] == '1';

  test(
    'native group audio and video survive active clock corrections',
    () async {
      final fleet = await ProcessFleet.start(
        gate,
        labels: ['A', 'C'],
        adjustableApplicationClock: true,
      );
      addTearDown(fleet.dispose);
      final a = fleet.a;
      final c = fleet.c;
      final aId = (await base.deviceInfo(a))['identity'] as String;
      final cId = (await base.deviceInfo(c))['identity'] as String;
      await base.introduceProcesses(a, c);
      final group =
          (await a.checked(
                '/group_create',
                query: {'name': 'Group media clock stand'},
              ))['groupId']
              as String;
      await a.checked(
        '/group_op',
        query: {
          'group': group,
          'op': 'addMember',
          'target': cId,
          'role': 'member',
        },
      );
      await waitUntil(() async {
        final state = await c.call('/group_state', query: {'group': group});
        return state['ok'] == true &&
            state['members'] == 2 &&
            (state['localKeyEpochs'] as List).contains(state['epoch']);
      }, what: 'the callee holds the group epoch key');

      Future<Map?> call(ProcessDevice device) async =>
          (await device.checked('/group_call_state'))['call'] as Map?;
      _MediaSample media(Map? call, String peer) {
        final plane = call?['mediaPlane'] as Map?;
        final stats = plane?['nativeStats'] as Map?;
        final receiver = (stats?['audio_receivers'] as Map?)?[peer] as Map?;
        return (
          epoch: plane?['mediaEpoch'] as int?,
          audioPackets: receiver?['audio_rx_pkts'] as int? ?? 0,
          playoutSamples:
              receiver?['audio_output_emitted_samples'] as int? ?? 0,
          audioAgeMs: receiver?['audio_rx_native_age_ms'] as int?,
          lastFrameMs: (plane?['videoRxElapsedMs'] as Map?)?[peer] as int?,
          hardwareFree: stats?['camera_capturing'] == -1,
        );
      }

      await c.setApplicationClockOffset(const Duration(days: 3650));
      await call(c);
      final started = await a.checked(
        '/group_call_start',
        query: {'group': group, 'media': 'video'},
      );
      final id = (started['call'] as Map)['callId'];
      await waitUntil(
        () async {
          final current = await call(c);
          return current?['callId'] == id && current?['status'] == 'ringing';
        },
        what: 'the native group video invitation rings',
        describe: () async =>
            'A=${(await call(a))?["status"]}, C=${(await call(c))?["status"]}',
        timeout: const Duration(seconds: 30),
      );
      await c.checked('/group_call_join');

      var beforeA = media(null, cId);
      var beforeC = media(null, aId);
      var lastObservation = 'no media sample yet';
      int? initialA, initialC;
      Future<void> checkProgress(String what) async {
        bool active(Map? current) =>
            current?['callId'] == id &&
            current?['status'] == 'active' &&
            (current?['participants'] as List).length == 2;
        bool advanced(
          _MediaSample current,
          _MediaSample before,
          int? initial,
        ) =>
            current.epoch != null &&
            (initial == null || current.epoch == initial) &&
            current.hardwareFree &&
            current.audioPackets > before.audioPackets + 5 &&
            current.playoutSamples > before.playoutSamples &&
            (current.audioAgeMs ?? -1) >= 0 &&
            current.audioAgeMs! < 1000 &&
            (current.lastFrameMs ?? 0) > (before.lastFrameMs ?? 0);
        await waitUntil(
          () async {
            final left = await call(a), right = await call(c);
            final afterA = media(left, cId), afterC = media(right, aId);
            lastObservation = jsonEncode({
              'A': '${left?['status']} $afterA',
              'C': '${right?['status']} $afterC',
            });
            return active(left) &&
                active(right) &&
                advanced(afterA, beforeA, initialA) &&
                advanced(afterC, beforeC, initialC);
          },
          what: what,
          describe: () => lastObservation,
          timeout: const Duration(seconds: 35),
        );
      }

      await checkProgress(
        'both endpoints decode video and play synthetic audio',
      );
      initialA = media(await call(a), cId).epoch!;
      initialC = media(await call(c), aId).epoch!;
      for (final seconds in clockStandOffsets) {
        await c.setApplicationClockOffset(Duration(seconds: seconds));
        beforeA = media(await call(a), cId);
        beforeC = media(await call(c), aId);
        await checkProgress('media advances at offset $seconds');
        E2eLog.line('GROUP_CALL_MEDIA_OFFSET_PASS seconds=$seconds');
      }
      final hangup = Stopwatch()..start();
      await a.checked('/group_call_end');
      await waitUntil(
        () async {
          final left = await call(a), right = await call(c);
          return left?['status'] == 'ended' &&
              right?['status'] == 'ended' &&
              left?['endReason'] == 'hangup' &&
              right?['endReason'] == 'hangup' &&
              media(left, cId).epoch == null &&
              media(right, aId).epoch == null;
        },
        what: 'the signed hangup stops both native engines',
        describe: () async {
          final left = await call(a), right = await call(c);
          return 'A=${left?["status"]}/${left?["endReason"]}, '
              'C=${right?["status"]}/${right?["endReason"]}';
        },
        timeout: const Duration(seconds: 10),
      );
      E2eLog.line(
        'GROUP_CALL_MEDIA_HANGUP_PASS elapsedMs=${hangup.elapsedMilliseconds}',
      );
    },
    skip: gate.mediaSkip == false && synthetic
        ? false
        : 'requires the native synthetic media stand on macOS',
  );
}
