@Timeout(Duration(minutes: 8))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/elapsed_clock.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/group_call_service.dart';

import '../support/clock_stand_cases.dart';
import 'device_fixture.dart';
import 'e2e_env.dart';

class _SignalingMedia extends GroupCallMediaController {
  @override
  Future<bool> start(GroupCall call) async => true;

  @override
  Future<void> update(GroupCall call) async {}

  @override
  Future<void> stop() async {}
}

void main() {
  final gate = E2eGate.read();
  test(
    'group calls ring, join and leave across application clock offsets',
    () async {
      var offset = Duration.zero;
      DateTime aClock() => DateTime.now();
      DateTime cClock() => DateTime.now().add(offset);
      final fleet = await E2eFleet.start(
        gate: gate,
        labels: const ['A', 'C'],
        wallClocks: {'A': aClock, 'C': cClock},
      );
      addTearDown(fleet.dispose);
      await fleet.introduce(fleet.a, fleet.c);
      final a = fleet.a.groups!;
      final c = fleet.c.groups!;
      final group = await a.createGroup('Clock stand group');
      expect(
        await a.addControlOp(
          group,
          ControlOp.addMember,
          target: fleet.c.identityNodeId,
          role: GroupRole.member,
        ),
        isTrue,
      );
      await waitUntil(
        () async => await c.currentVoiceChannelAdmission(group, null) != null,
        what: 'C stores the signed roster and group epoch key',
      );

      final aCalls = GroupCallService(
        a,
        media: _SignalingMedia(),
        now: aClock,
        elapsedNow: startElapsedClock(),
      )..start();
      final cCalls = GroupCallService(
        c,
        media: _SignalingMedia(),
        now: cClock,
        elapsedNow: startElapsedClock(),
      )..start();
      addTearDown(aCalls.dispose);
      addTearDown(cCalls.dispose);

      for (final seconds in clockStandOffsets) {
        offset = Duration(seconds: seconds);
        for (final (caller, callee) in [(aCalls, cCalls), (cCalls, aCalls)]) {
          expect(
            await caller.startCall(group, const CallMedia(audio: true)),
            isTrue,
          );
          final id = caller.current!.callId;
          await waitUntil(
            () =>
                callee.current?.callId == id &&
                callee.current?.status == GroupCallStatus.ringing,
            what: 'group invitation rings at offset $seconds',
          );
          expect(await callee.join(), isTrue);
          await waitUntil(
            () =>
                caller.current?.participants.length == 2 &&
                callee.current?.status == GroupCallStatus.active,
            what: 'both participants join at offset $seconds',
          );
          final crossesDecades =
              identical(callee, cCalls) &&
              seconds.abs() == const Duration(days: 3650).inSeconds;
          if (crossesDecades) {
            offset = Duration(seconds: -seconds);
            for (final enabled in [false, true]) {
              await cCalls.setMicEnabled(enabled);
              await waitUntil(
                () =>
                    aCalls
                        .current
                        ?.participants[fleet.c.identityNodeId.hex]
                        ?.media
                        .audio ==
                    enabled,
                what: 'the active peer applies mic=$enabled after clock jump',
              );
              expect(aCalls.current?.callId, id);
              expect(aCalls.current?.status, GroupCallStatus.active);
            }
          }
          await callee.leave();
          await waitUntil(
            () => caller.current?.participants.length == 1,
            what: 'the caller sees the peer leave at offset $seconds',
          );
          await caller.leave();
          if (crossesDecades) {
            E2eLog.line(
              'GROUP_CALL_ACTIVE_CLOCK_JUMP_PASS from=$seconds to=${-seconds}',
            );
            offset = Duration(seconds: seconds);
          }
        }
        E2eLog.line('GROUP_CALL_CLOCK_OFFSET_PASS seconds=$seconds');
      }
    },
    skip: gate.skip,
  );
}
