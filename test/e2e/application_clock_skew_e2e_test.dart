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
    'linked read positions clear only the messages observed across clock skew',
    () async {
      var aOffset = Duration.zero, bOffset = Duration.zero;
      final fleet = await E2eFleet.start(
        gate: gate,
        labels: const ['A', 'B', 'C'],
        wallClocks: {
          'A': () => DateTime.now().add(aOffset),
          'B': () => DateTime.now().add(bOffset),
        },
      );
      addTearDown(fleet.dispose);
      final a = fleet.a, b = fleet.b, c = fleet.c;
      await fleet.introduce(a, c);
      await fleet.linkDevice(master: a, target: b);
      final peer = c.identityNodeId.hex;
      const decade = Duration(days: 3650);
      aOffset = decade;
      bOffset = -decade;
      final author = a.identityNodeId;

      Future<void> deliver(String body) async {
        expect(await c.messaging.sendText(author, body), isTrue);
        await waitUntil(
          () async {
            for (final device in [a, b]) {
              if (!(await device.conversationRows(
                c.identityNodeId,
              )).any((row) => row.body == body && row.readSequencePortable)) {
                return false;
              }
            }
            return true;
          },
          what: 'both linked devices hold the authenticated sequence for $body',
        );
      }

      Future<void> mark(E2eDevice reader, E2eDevice sibling) async {
        await reader.messaging.markRead(peer);
        final position = (await reader.storage.readPositions(peer))![peer]!;
        await waitUntil(
          () async =>
              (await sibling.storage.readPositions(peer))?[peer] == position,
          what: 'the sibling applies the logical read position $position',
        );
      }

      await deliver('clock-read-first');
      await mark(a, b);
      await deliver('clock-read-second');
      expect(
        (await a.storage.loadUnreadMessages(peer)).map((row) => row.body),
        ['clock-read-second'],
      );
      expect(
        (await b.storage.loadUnreadMessages(peer)).map((row) => row.body),
        ['clock-read-second'],
      );
      aOffset = -decade;
      bOffset = decade;
      await mark(b, a);
      await a.restart();
      expect(await a.storage.loadUnreadMessages(peer), isEmpty);
      E2eLog.line('LINKED_READ_CLOCK_OFFSET_PASS');
    },
    skip: gate.skip,
  );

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
