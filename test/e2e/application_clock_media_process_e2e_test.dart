@Timeout(Duration(minutes: 12))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/clock_stand_cases.dart';
import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();
  final env = Platform.environment;
  final synthetic =
      Platform.isMacOS &&
      gate.mediaDylib != null &&
      env['XVEIL_E2E_SYNTHETIC_MEDIA'] == '1' &&
      env['VEIL_MEDIA_TEST_VIDEO'] == '1';

  test(
    'live audio and video survive application clock corrections on both routes',
    () async {
      final f = await ProcessFleet.start(
        gate,
        labels: ['A', 'C'],
        adjustableApplicationClock: true,
      );
      addTearDown(f.dispose);
      final a = f.a, c = f.c;
      final ai = (await base.deviceInfo(a))['identity'] as String;
      final ci = (await base.deviceInfo(c))['identity'] as String;
      await base.introduceProcesses(a, c);

      Future<Map?> state(ProcessDevice device) async =>
          (await device.checked('/call_state'))['call'] as Map?;
      Map stats(Map? state) => state?['mediaStats'] as Map? ?? const {};
      int audio(Map? s) => stats(s)['audio_rx_pkts'] as int? ?? 0;
      int video(Map? s) => stats(s)['remote_frames'] as int? ?? 0;
      int? engine(Map? s) => stats(s)['media_epoch'] as int?;
      bool audioFresh(Map? s) {
        final age = stats(s)['audio_rx_native_age_ms'];
        return stats(s)['worker_stalled'] == 0 &&
            age is int &&
            age >= 0 &&
            age < 1000;
      }

      Future<String> describe() async => jsonEncode([
        for (final d in [a, c])
          await state(d).then(
            (s) => {
              'status': s?['status'],
              'transport': s?['transport'],
              'audio': audio(s),
              'video': video(s),
              'engine': engine(s),
              'audioAge': stats(s)['audio_rx_native_age_ms'],
            },
          ),
      ]);

      Future<void> runRoute(
        String route,
        ProcessDevice caller,
        ProcessDevice receiver,
        String peer,
      ) async {
        for (final (device, contact) in [(a, ci), (c, ai)]) {
          await device.checked(
            '/contact_set',
            query: {'peer': contact, 'p2p': route == 'p2p' ? 'allow' : 'deny'},
          );
        }
        final placed = await caller.checked(
          '/call_place',
          query: {'peer': peer, 'media': 'video'},
        );
        final id = (placed['call'] as Map)['callId'];
        await waitUntil(
          () async {
            final s = await state(receiver);
            return s?['callId'] == id && s?['status'] == 'ringing';
          },
          what: 'video call rings on $route',
          describe: describe,
        );
        await receiver.checked('/call_accept');
        bool active(Map? s) =>
            s?['callId'] == id &&
            s?['status'] == 'active' &&
            s?['transport'] == route;
        await waitUntil(
          () async {
            final left = await state(a), right = await state(c);
            return active(left) &&
                active(right) &&
                audio(left) >= 10 &&
                audio(right) >= 10 &&
                video(left) > 0 &&
                video(right) > 0 &&
                audioFresh(left) &&
                audioFresh(right);
          },
          what: 'both endpoints receive synthetic audio and video on $route',
          describe: describe,
        );
        final initialA = engine(await state(a));
        final initialC = engine(await state(c));
        expect(initialA, isNotNull);
        expect(initialC, isNotNull);

        for (final seconds in clockStandOffsets) {
          await c.setApplicationClockOffset(Duration(seconds: seconds));
          final beforeA = await state(a), beforeC = await state(c);
          await Future<void>.delayed(const Duration(seconds: 2));
          await waitUntil(
            () async {
              final left = await state(a), right = await state(c);
              return active(left) &&
                  active(right) &&
                  engine(left) == initialA &&
                  engine(right) == initialC &&
                  audio(left) > audio(beforeA) + 5 &&
                  audio(right) > audio(beforeC) + 5 &&
                  video(left) > video(beforeA) &&
                  video(right) > video(beforeC) &&
                  audioFresh(left) &&
                  audioFresh(right);
            },
            what:
                '$route audio/video continues after clock correction $seconds s',
            describe: describe,
            timeout: const Duration(seconds: 25),
          );
          E2eLog.line(
            'APPLICATION_MEDIA_OFFSET_PASS route=$route seconds=$seconds',
          );
        }
        await caller.checked('/call_hangup');
        await waitUntil(
          () async {
            final left = await state(a), right = await state(c);
            return (left == null || left['status'] == 'ended') &&
                (right == null || right['status'] == 'ended');
          },
          what: 'both endpoints close the exact call on $route',
          describe: describe,
        );
      }

      await runRoute('p2p', c, a, ai);
      // The second setup starts with C already ten years ahead.
      await runRoute('relay', a, c, ci);
    },
    skip: gate.mediaSkip == false && synthetic
        ? false
        : 'requires verified native libraries and synthetic media on macOS',
  );
}
