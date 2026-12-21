import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_policy.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service.dart';

import 'support/clock_stand_cases.dart';

final _self = NodeId.fromHex('a' * 64);
final _initiator = NodeId.fromHex('c' * 64);
final _groupId = NodeId.fromHex('b' * 64);

/// Owner = the remote initiator, self = plain member — the shape of "someone
/// else started a call in our group".
GroupState _twoMemberState() => foldControlLog(
  owner: _initiator,
  entries: [
    ControlEntry(
      author: _initiator,
      seq: 1,
      prevHash: '',
      op: ControlOp.addMember,
      target: _self,
      role: GroupRole.member,
      policyVersion: 0,
      createdAtMs: 1,
      signature: Uint8List(64),
    ),
  ],
  verify: (_) => true,
).state;

class _FakeGroups implements GroupService {
  final List<GroupCallSignalType> sent = [];
  final _incoming = StreamController<GroupCallSignal>.broadcast();

  @override
  // ignore: overridden_fields — the real service exposes a field too.
  final GroupChangeSignal changes = GroupChangeSignal();

  @override
  NodeId get selfId => _self;

  @override
  Stream<GroupCallSignal> get groupCallIncoming => _incoming.stream;

  void push(GroupCallSignal signal) => _incoming.add(signal);

  @override
  Future<GroupState?> stateOf(NodeId groupId) async => _twoMemberState();

  @override
  Future<GroupVoiceAdmission?> currentVoiceChannelAdmission(
    NodeId groupId,
    NodeId? channelId,
  ) async =>
      channelId == null
      ? (
          membershipEpoch: _twoMemberState().epoch,
          channelEpoch: null,
          recipients: {_self, _initiator},
        )
      : null;

  @override
  Future<GroupCallSignal?> broadcastGroupCallSignal(
    NodeId groupId, {
    NodeId? channelId,
    required String callId,
    required GroupCallSignalType type,
    CallMedia? media,
    CallEndReason? reason,
    bool Function()? canPublish,
    NodeId? target,
    bool Function(NodeId)? liveRefreshFor,
  }) async {
    sent.add(type);
    return _signal(type, callId: callId, author: _self, media: media);
  }

  Future<void> close() async {
    await _incoming.close();
  }

  @override
  void retireGroupCallConfirmations(
    NodeId groupId,
    NodeId? channelId,
    String callId,
  ) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

GroupCallSignal _signal(
  GroupCallSignalType type, {
  required String callId,
  required NodeId author,
  CallMedia? media,
  CallEndReason? reason,
  int sentAtMs = 1000,
}) => GroupCallSignal(
  groupId: _groupId,
  callId: callId,
  author: author,
  membershipEpoch: 1,
  type: type,
  sentAtMs: sentAtMs,
  nonce: 'aabbccddeeff001122334455',
  signature: Uint8List(64),
  authorPubKey: Uint8List(32),
  media: media,
  reason: reason,
);

class _Media extends GroupCallMediaController {
  @override
  Future<bool> start(GroupCall call) async => true;

  @override
  Future<void> update(GroupCall call) async {}

  @override
  Future<void> stop() async {}
}

void main() {
  for (final offset in clockStandOffsets) {
    test('clock stand: passive room and roster after correction $offset', () async {
      final groups = _FakeGroups();
      var wall = DateTime.utc(2026, 12, 9);
      var elapsed = wall;
      final calls = GroupCallService(
        groups,
        media: _Media(),
        now: () => wall,
        elapsedNow: () => elapsed,
        heartbeatInterval: const Duration(milliseconds: 5),
      )..start();
      addTearDown(groups.close);
      addTearDown(calls.dispose);
      final stamp = wall.millisecondsSinceEpoch;
      groups.push(_signal(
        GroupCallSignalType.announce,
        callId: 'clock-room',
        author: _initiator,
        media: const CallMedia(audio: true, video: true),
        sentAtMs: stamp,
      ));
      await pumpEventQueue();
      await calls.decline();

      wall = wall.add(Duration(seconds: offset));
      expect(calls.activeRoomFor(_groupId)?.callId, 'clock-room');
      expect(await calls.joinRoom(_groupId), isTrue);
      await pumpEventQueue();
      expect(calls.current?.status, GroupCallStatus.active);
      // The remote media revision belongs to its clock, not our corrected
      // wall clock. Its ordinary later mute must still be applied.
      groups.push(_signal(
        GroupCallSignalType.heartbeat,
        callId: 'clock-room',
        author: _initiator,
        media: const CallMedia(audio: false, video: true),
        sentAtMs: stamp + 1,
      ));
      await pumpEventQueue();
      expect(calls.current?.participants[_initiator.hex]?.media.audio, isFalse);

      wall = wall.subtract(Duration(seconds: offset * 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls.current?.participants, contains(_initiator.hex));

      elapsed = elapsed.add(kGroupCallLivenessTimeout + const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls.current?.participants, isNot(contains(_initiator.hex)));
      await calls.leave();
      expect(calls.activeRoomFor(_groupId), isNotNull);

      elapsed = elapsed.add(kGroupCallRoomTtl);
      expect(calls.activeRoomFor(_groupId), isNull);
    });
  }

  for (final leaveFirst in [false, true]) {
    test('a withdrawn group ring stays quiet (leaveFirst=$leaveFirst)', () async {
      final groups = _FakeGroups();
      final calls = GroupCallService(groups)..start();
      addTearDown(groups.close);
      addTearDown(calls.dispose);
      final invitation = _signal(
        GroupCallSignalType.announce,
        callId: 'withdrawn',
        author: _initiator,
        media: const CallMedia(audio: true),
        sentAtMs: 1000,
      );
      final leave = _signal(
        GroupCallSignalType.leave,
        callId: 'withdrawn',
        author: _initiator,
        sentAtMs: 1001,
      );
      if (leaveFirst) {
        groups.push(leave);
        groups.push(invitation);
      } else {
        groups.push(invitation);
        await pumpEventQueue();
        expect(calls.current?.status, GroupCallStatus.ringing);
        groups.push(leave);
        groups.push(invitation);
      }
      await pumpEventQueue();
      expect(calls.current?.isLive, isNot(true));
      expect(calls.activeRoomFor(_groupId), isNull);

      groups.push(_signal(
        GroupCallSignalType.announce,
        callId: 'withdrawn',
        author: _initiator,
        media: const CallMedia(audio: true),
        sentAtMs: 1002,
      ));
      await pumpEventQueue();
      if (leaveFirst) {
        expect(calls.current?.status, GroupCallStatus.ringing);
      } else {
        expect(calls.current?.status, GroupCallStatus.ended);
        expect(calls.activeRoomFor(_groupId)?.callId, 'withdrawn');
      }
    });
  }

  test('an old leave cannot dismiss a newer group invitation', () async {
    final groups = _FakeGroups();
    final calls = GroupCallService(groups)..start();
    addTearDown(groups.close);
    addTearDown(calls.dispose);
    groups.push(_signal(
      GroupCallSignalType.announce,
      callId: 'room-with-newer-presence',
      author: _initiator,
      media: const CallMedia(audio: true),
      sentAtMs: 1100,
    ));
    groups.push(_signal(
      GroupCallSignalType.leave,
      callId: 'room-with-newer-presence',
      author: _initiator,
      sentAtMs: 1000,
    ));
    await pumpEventQueue();
    expect(calls.current?.status, GroupCallStatus.ringing);
    expect(calls.current?.participants.keys, [_initiator.hex]);
  });

  test('a room with another participant keeps ringing after a leave', () async {
    final other = NodeId.fromHex('d' * 64);
    final groups = _FakeGroups();
    final calls = GroupCallService(groups)..start();
    addTearDown(groups.close);
    addTearDown(calls.dispose);
    groups.push(_signal(
      GroupCallSignalType.announce,
      callId: 'ongoing',
      author: _initiator,
      media: const CallMedia(audio: true),
      sentAtMs: 1000,
    ));
    groups.push(_signal(
      GroupCallSignalType.join,
      callId: 'ongoing',
      author: other,
      media: const CallMedia(audio: true),
      sentAtMs: 1001,
    ));
    groups.push(_signal(
      GroupCallSignalType.leave,
      callId: 'ongoing',
      author: _initiator,
      sentAtMs: 1002,
    ));
    await pumpEventQueue();
    expect(calls.current?.status, GroupCallStatus.ringing);
    expect(calls.current?.participants.keys, [other.hex]);
  });

  test('a declined ring leaves a joinable room and never re-rings', () async {
    final fake = _FakeGroups();
    var now = DateTime(2026, 1, 1, 12);
    final svc = GroupCallService(fake, now: () => now)..start();

    fake.push(
      _signal(
        GroupCallSignalType.announce,
        callId: 'room-1',
        author: _initiator,
        media: const CallMedia(audio: true, video: true),
      ),
    );
    await pumpEventQueue();
    expect(svc.current?.status, GroupCallStatus.ringing);
    // While the local call owns this room the banner stays out of the way.
    expect(svc.activeRoomFor(_groupId), isNull);

    await svc.decline();
    expect(svc.current?.status, GroupCallStatus.ended);
    final room = svc.activeRoomFor(_groupId);
    expect(room, isNotNull, reason: 'the room keeps going without us');
    expect(room!.callId, 'room-1');

    // The next periodic announce refreshes the banner but must NOT ring.
    now = now.add(const Duration(seconds: 60));
    fake.push(
      _signal(
        GroupCallSignalType.announce,
        callId: 'room-1',
        author: _initiator,
        media: const CallMedia(audio: true, video: true),
      ),
    );
    await pumpEventQueue();
    expect(svc.current?.status, GroupCallStatus.ended, reason: 'no re-ring');
    expect(svc.activeRoomFor(_groupId)?.lastAnnounceAt, now);

    await svc.dispose();
    await fake.close();
  });

  test('joinRoom adopts the announced room and joins it', () async {
    final fake = _FakeGroups();
    final svc = GroupCallService(fake)..start();

    fake.push(
      _signal(
        GroupCallSignalType.announce,
        callId: 'room-2',
        author: _initiator,
        media: const CallMedia(audio: true),
      ),
    );
    await pumpEventQueue();
    await svc.decline();

    final ok = await svc.joinRoom(_groupId);
    expect(ok, isTrue);
    expect(svc.current?.status, GroupCallStatus.connecting);
    expect(svc.current?.callId, 'room-2');
    expect(fake.sent, contains(GroupCallSignalType.join));
    // Inside the room now — the banner offer disappears.
    expect(svc.activeRoomFor(_groupId), isNull);

    await svc.dispose();
    await fake.close();
  });

  test('an authenticated admin end buries the room for good', () async {
    final fake = _FakeGroups();
    final svc = GroupCallService(fake)..start();

    fake.push(
      _signal(
        GroupCallSignalType.announce,
        callId: 'room-3',
        author: _initiator,
        media: const CallMedia(audio: true),
      ),
    );
    await pumpEventQueue();
    await svc.decline();
    expect(svc.activeRoomFor(_groupId), isNotNull);

    fake.push(
      _signal(
        GroupCallSignalType.end,
        callId: 'room-3',
        author: _initiator,
        reason: CallEndReason.hangup,
      ),
    );
    await pumpEventQueue();
    expect(svc.activeRoomFor(_groupId), isNull, reason: 'room is over');

    // A straggling out-of-order announce cannot resurrect the banner.
    fake.push(
      _signal(
        GroupCallSignalType.announce,
        callId: 'room-3',
        author: _initiator,
        media: const CallMedia(audio: true),
      ),
    );
    await pumpEventQueue();
    expect(svc.activeRoomFor(_groupId), isNull);
    expect(svc.current?.status, GroupCallStatus.ended, reason: 'no ring');

    await svc.dispose();
    await fake.close();
  });

  test('a room expires when its announces stop arriving', () async {
    final fake = _FakeGroups();
    var now = DateTime(2026, 1, 1, 12);
    final svc = GroupCallService(fake, now: () => now)..start();

    fake.push(
      _signal(
        GroupCallSignalType.announce,
        callId: 'room-4',
        author: _initiator,
        media: const CallMedia(audio: true),
      ),
    );
    await pumpEventQueue();
    await svc.decline();
    expect(svc.activeRoomFor(_groupId), isNotNull);

    now = now.add(const Duration(minutes: 3));
    expect(
      svc.activeRoomFor(_groupId),
      isNull,
      reason: 'no announce within the room TTL — the call is over',
    );

    await svc.dispose();
    await fake.close();
  });
}
