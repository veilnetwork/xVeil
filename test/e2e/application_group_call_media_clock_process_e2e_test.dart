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
  int? sentFrames,
  int? sendPaused,
  String? pauseCauses,
  int? queueMs,
  int? pressureMs,
  int? arrivalExcessMs,
  int? videoBytes,
  int? keyframes,
  int? decoded,
  int? delivered,
});

void main() {
  final gate = E2eGate.read();
  final environment = Platform.environment;
  final synthetic =
      Platform.isMacOS &&
      environment['XVEIL_E2E_SYNTHETIC_MEDIA'] == '1' &&
      environment['VEIL_MEDIA_TEST_VIDEO'] == '1';

  Future<Map?> call(ProcessDevice device) async =>
      (await device.checked('/group_call_state'))['call'] as Map?;
  _MediaSample media(Map? call, String peer) {
    final plane = call?['mediaPlane'] as Map?;
    final stats = plane?['nativeStats'] as Map?;
    final video = (stats?['video_receivers'] as Map?)?[peer] as Map?;
    final receiver = (stats?['audio_receivers'] as Map?)?[peer] as Map?;
    return (
      epoch: plane?['mediaEpoch'] as int?,
      audioPackets: receiver?['audio_rx_pkts'] as int? ?? 0,
      playoutSamples: receiver?['audio_output_emitted_samples'] as int? ?? 0,
      audioAgeMs: receiver?['audio_rx_native_age_ms'] as int?,
      lastFrameMs: (plane?['videoRxElapsedMs'] as Map?)?[peer] as int?,
      hardwareFree: stats?['camera_capturing'] == -1,
      videoBytes: video?['bytes'] as int?,
      keyframes: video?['keyframes'] as int?,
      decoded: video?['decoded'] as int?,
      delivered: video?['delivered'] as int?,
      sentFrames: stats?['video_tx_frames'] as int?,
      sendPaused: stats?['video_send_paused'] as int?,
      pauseCauses: stats?['video_pause_causes']?.toString(),
      queueMs: receiver?['audio_delay_ms'] as int?,
      pressureMs: receiver?['audio_pressure_delay_ms'] as int?,
      arrivalExcessMs: receiver?['audio_rtp_arrival_excess_ms'] as int?,
    );
  }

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
          progressEvery: const Duration(seconds: 5),
          timeout: Duration(seconds: initialA == null ? 35 : 12),
        );
      }

      await checkProgress(
        'both endpoints decode video and play synthetic audio',
      );
      initialA = media(await call(a), cId).epoch!;
      initialC = media(await call(c), aId).epoch!;
      // Drift against the recent RTP arrival floor used to pause the whole
      // room even with both clocks held steady. Exercise a full history window
      // and require fresh frames in both directions before changing clocks.
      final steady = Stopwatch()..start();
      while (steady.elapsed < const Duration(seconds: 45)) {
        beforeA = media(await call(a), cId);
        beforeC = media(await call(c), aId);
        await checkProgress('continuous group media before clock changes');
      }
      E2eLog.line('GROUP_CALL_STEADY_MEDIA_PASS');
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
  Future<void> checkGroupMedia(int size) async {
    final paths = size * (size - 1);
    final fleet = await ProcessFleet.start(
      gate,
      labels: ['A', 'B', 'C', if (size == 4) 'D'],
    );
    addTearDown(fleet.dispose);
    addTearDown(() async {
      var totalRefused = 0;
      for (final relay in fleet.cluster.nodes) {
        final lines = await File(relay.logPath).readAsLines();
        final refused = lines
            .where((line) => line.contains('PerLinkFull'))
            .length;
        totalRefused += refused;
        E2eLog.line('GROUP_CALL_RELAY ${relay.label} PerLinkFull=$refused');
      }
      expect(totalRefused, 0, reason: 'Group call exhausted relay link slots');
    });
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

    final b = fleet.b;
    final bId = (await base.deviceInfo(b))['identity'] as String;
    await base.introduceProcesses(a, b);
    await base.introduceProcesses(b, c);
    await a.checked(
      '/group_op',
      query: {
        'group': group,
        'op': 'addMember',
        'target': bId,
        'role': 'member',
      },
    );
    final people = {a: aId, b: bId, c: cId};
    final fourth = fleet.devices['D'];
    if (fourth != null) {
      final id = (await base.deviceInfo(fourth))['identity'] as String;
      for (final peer in people.keys) {
        await base.introduceProcesses(peer, fourth);
      }
      await a.checked(
        '/group_op',
        query: {
          'group': group,
          'op': 'addMember',
          'target': id,
          'role': 'member',
        },
      );
      people[fourth] = id;
    }
    for (final d in people.keys) {
      await waitUntil(() async {
        final r = await d.call('/group_state', query: {'group': group});
        return r['members'] == size &&
            (r['localKeyEpochs'] as List).contains(r['epoch']);
      }, what: 'membership');
    }
    // A busy inbox immediately before joining used to exhaust relay slots.
    if (fourth != null) {
      final bodies = {for (final d in people.keys) 'msg-${d.label}'};
      for (final d in people.keys) {
        await d.checked(
          '/group_post',
          query: {'group': group, 'text': 'msg-${d.label}'},
        );
      }
      for (final d in people.keys) {
        await waitUntil(() async {
          final state = await d.checked(
            '/group_state',
            query: {'group': group},
          );
          return (state['bodies'] as List).toSet().containsAll(bodies);
        }, what: 'all group messages at ${d.label}');
      }
      await call(fourth);
    }
    await call(b);
    await call(c);
    await a.checked(
      '/group_call_start',
      query: {'group': group, 'media': 'video'},
    );
    for (final d in [b, c, ?fourth]) {
      await waitUntil(
        () async => (await call(d))?['status'] == 'ringing',
        timeout: Duration(seconds: 20),
        what: 'ring ${d.label}',
      );
      await d.checked('/group_call_join');
    }
    // A separate deadline per listener can hide a slow direction.
    // Poll all participants in the same round and record first delivery
    // before waiting for sustained progress.
    final startup = Stopwatch()..start();
    final firstFrames = <String, int>{};
    final pending = <String, String>{};
    await waitUntil(
      () async {
        pending.clear();
        for (final d in people.keys) {
          final r = await call(d);
          if ((r?['participants'] as List?)?.length != size) {
            pending[d.label] = 'incomplete roster';
          }
          for (final p in people.keys) {
            if (p == d) continue;
            final path = '${p.label}->${d.label}';
            final sample = media(r, people[p]!);
            if (sample.lastFrameMs != null) {
              firstFrames.putIfAbsent(path, () => startup.elapsedMilliseconds);
            }
            if (!sample.hardwareFree ||
                sample.audioPackets <= 5 ||
                sample.playoutSamples == 0 ||
                sample.lastFrameMs == null) {
              pending[path] = sample.toString();
            }
          }
        }
        return pending.isEmpty;
      },
      what: 'all $paths group media paths start',
      describe: () => 'firstFramesMs=$firstFrames pending=$pending',
      progressEvery: const Duration(seconds: 5),
      timeout: const Duration(seconds: 15),
    );
    E2eLog.line('GROUP_CALL_FIRST_FRAMES_MS $firstFrames');
    // Sample every direction even if one receiver is stuck. Starting a new
    // deadline only after the slowest leg moves hides stalls across rounds.
    final elapsed = Stopwatch()..start();
    final previous = <String, _MediaSample>{};
    final changedAt = <String, int>{};
    final longest = <String, int>{};
    do {
      final calls = {for (final d in people.keys) d: await call(d)};
      final ms = elapsed.elapsedMilliseconds;
      for (final d in people.keys) {
        for (final p in people.keys) {
          if (p == d) continue;
          final path = '${p.label}->${d.label}';
          final now = media(calls[d], people[p]!);
          final prev = previous[path];
          final metrics = {
            'source':
                (media(calls[p], people[d]!).sentFrames ?? 0) >
                (previous['source $path']?.sentFrames ?? 0),
            'ingress': (now.videoBytes ?? 0) > (prev?.videoBytes ?? 0),
            'decode': (now.decoded ?? 0) > (prev?.decoded ?? 0),
            'delivery': (now.delivered ?? 0) > (prev?.delivered ?? 0),
            'video':
                now.lastFrameMs != null &&
                now.lastFrameMs! > (prev?.lastFrameMs ?? 0),
            'playout': now.playoutSamples > (prev?.playoutSamples ?? 0),
            'audio': now.audioPackets > (prev?.audioPackets ?? 0),
          };
          for (final entry in metrics.entries) {
            final key = '$path ${entry.key}';
            final gap = ms - (changedAt[key] ?? 0);
            if (gap > (longest[entry.key] ?? 0)) longest[entry.key] = gap;
            if (entry.value && gap > 3000) {
              E2eLog.line('GROUP_CALL_SLOW $key gapMs=$gap');
            }
            if (gap > 8000) {
              fail(
                '$key stalled for ${gap}ms $prev -> $now '
                'source=${media(calls[p], people[d]!)}',
              );
            }
            if (entry.value) changedAt[key] = ms;
          }
          previous['source $path'] = media(calls[p], people[d]!);
          previous[path] = now;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    } while (elapsed.elapsed < const Duration(seconds: 55));
    E2eLog.line('GROUP_CALL_MAX_OBSERVED_GAPS_MS $longest');
    await a.checked('/group_call_end');
  }

  for (final size in [3, 4]) {
    test(
      size == 3
          ? 'three participants keep all six audio and video paths moving'
          : 'four participants keep all twelve media paths moving after group chat',
      () => checkGroupMedia(size),
      skip: gate.mediaSkip == false && synthetic
          ? false
          : 'requires the native synthetic media stand on macOS',
    );
  }
}
