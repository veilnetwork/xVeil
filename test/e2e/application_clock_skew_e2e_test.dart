@Timeout(Duration(minutes: 20))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/call_service.dart';

import '../support/clock_stand_cases.dart';
import 'device_fixture.dart';
import 'e2e_env.dart';

/// Real application providers, storage, embedded Veil transport and local
/// relay island. Only the application wall clock is injected. The native
/// runtime's calendar (certificate and envelope validation) stays untouched.
void main() {
  final gate = E2eGate.read();

  test(
    'ordinary messages and call ringing across application clock skew',
    () async {
      var cOffset = Duration.zero;
      final f = await E2eFleet.start(
        gate: gate,
        labels: const ['A', 'C'],
        anonymous: true,
        wallClocks: {'C': () => DateTime.now().add(cOffset)},
      );
      addTearDown(f.dispose);
      await f.introduce(f.a, f.c);

      Future<void> exchange(E2eDevice from, E2eDevice to, String body) async {
        expect(await from.messaging.sendText(to.identityNodeId, body), isTrue);
        await waitUntil(() async {
          final received = await to.conversationRows(from.identityNodeId);
          final sent = await from.conversationRows(to.identityNodeId);
          return received.where((m) => m.body == body).length == 1 &&
              sent.any(
                (m) => m.body == body && m.status == MessageStatus.delivered,
              );
        }, what: 'message delivered exactly once and acknowledged: $body');
      }

      Future<void> ring(
        E2eDevice from,
        E2eDevice to, {
        required bool video,
      }) async {
        final result = await from.calls.placeCall(
          to.identityNodeId,
          CallMedia(audio: true, video: video),
        );
        expect(result, CallSetupResult.submitted);
        final id = from.calls.current!.callId;
        await waitUntil(
          () =>
              to.calls.current?.callId == id &&
              to.calls.current?.status == CallStatus.ringing,
          what:
              '${from.label} → ${to.label} ${video ? 'video' : 'audio'} rings at ${cOffset.inSeconds}s',
          describe: () =>
              'caller=${from.calls.current?.status} receiver=${to.calls.current?.status}',
          timeout: const Duration(seconds: 60),
        );
        expect(to.calls.current!.media.audio, isTrue);
        expect(to.calls.current!.media.video, video);
        await from.calls.hangup();
        await waitUntil(
          () =>
              !(from.calls.current?.isLive ?? false) &&
              !(to.calls.current?.isLive ?? false),
          what: 'both endpoints close the current call',
          timeout: const Duration(seconds: 30),
        );
      }

      // Establish a normal call on the same nodes before testing corrections.
      await exchange(f.a, f.c, 'clock-reference-A-C');
      await ring(f.a, f.c, video: false);
      for (final seconds in clockStandOffsets) {
        cOffset = Duration(seconds: seconds);
        await exchange(f.a, f.c, 'clock-$seconds-A-C');
        await exchange(f.c, f.a, 'clock-$seconds-C-A');
        await ring(f.a, f.c, video: false);
        await ring(f.c, f.a, video: true);
        E2eLog.line('APPLICATION_CLOCK_OFFSET_PASS seconds=$seconds');
      }
    },
    skip: gate.skip,
  );
}
