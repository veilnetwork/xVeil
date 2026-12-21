import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_policy.dart';
import 'package:xveil/state/call_slot.dart';
import 'package:xveil/state/incoming_call_policy.dart';
import 'support/fake_setting_storage.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service.dart';

class _PendingSend {
  final entered = Completer<void>();
  final release = Completer<void>();
}

/// Minimal [GroupService] stand-in: only the members [GroupCallService]
/// touches are real (selfId, changes, groupCallIncoming, stateOf,
/// broadcastGroupCallSignal); everything else routes to noSuchMethod.
class _FakeGroups implements GroupService {
  _FakeGroups(this._selfId);

  final NodeId _selfId;
  final List<GroupCallSignalType> sent = [];

  /// When set, [broadcastGroupCallSignal] records the signal only after the
  /// gate completes — models the slow per-member durable fan-out.
  Completer<void>? sendGate;
  String? failNextAt;

  void _maybeFail(String stage) {
    if (failNextAt != stage) return;
    failNextAt = null;
    throw StateError('test group setup failure at $stage');
  }

  /// One-shot refusal; later broadcasts can complete independently.
  _PendingSend? refuseNextSend;

  /// One-shot: the NEXT admission read waits on it and then answers
  /// "excluded". Consumed on entry, so everything after it — including a new
  /// room started while the first read is parked — is answered normally.
  ///
  /// That one-shot shape is the whole fixture: an exclusion verdict has to be
  /// in flight about the OLD room while the NEW one is admitted.
  Completer<void>? excludeOnceGate;

  /// One-shot: the NEXT admission read waits on it and then answers NORMALLY.
  ///
  /// The exclusion gate above models a verdict about a room that is gone. This
  /// one models the ordinary case — a reconcile parked mid-read while the
  /// person carries on using the call.
  Completer<void>? admitOnceGate;

  /// What the admission reports as the channel epoch. Changing it is what
  /// gives a reconcile something to publish — otherwise it finds nothing
  /// different and writes nothing, and a test built on it proves nothing.
  int? channelEpoch;
  int membershipEpoch = 0;
  final voicePeers = <NodeId>{};
  NodeId? groupOwner;
  Completer<void>? stateOnceGate;

  final _incoming = StreamController<GroupCallSignal>.broadcast();

  @override
  // ignore: overridden_fields — the real service exposes a field too.
  final GroupChangeSignal changes = GroupChangeSignal();

  @override
  NodeId get selfId => _selfId;

  @override
  Stream<GroupCallSignal> get groupCallIncoming => _incoming.stream;

  @override
  Future<GroupState?> stateOf(NodeId groupId) async {
    _maybeFail('state');
    final gate = stateOnceGate;
    stateOnceGate = null;
    await gate?.future;
    return GroupState.genesis(groupOwner ?? _selfId);
  }

  @override
  Future<GroupVoiceAdmission?> currentVoiceChannelAdmission(
    NodeId groupId,
    NodeId? channelId,
  ) async {
    _maybeFail('state');
    _maybeFail('admission');
    final gate = excludeOnceGate;
    if (gate != null) {
      excludeOnceGate = null;
      await gate.future;
      return (
        membershipEpoch: membershipEpoch,
        channelEpoch: null,
        recipients: <NodeId>{},
      );
    }
    final admit = admitOnceGate;
    if (admit != null) {
      admitOnceGate = null;
      await admit.future;
    }
    return channelId == null
        ? (
            membershipEpoch: membershipEpoch,
            channelEpoch: channelEpoch,
            recipients: {_selfId, ...voicePeers},
          )
        : null;
  }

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
    _maybeFail(type.name);
    final refusal = refuseNextSend;
    if (refusal != null) {
      refuseNextSend = null;
      refusal.entered.complete();
      await refusal.release.future;
      return null;
    }
    final gate = sendGate;
    if (gate != null) await gate.future;
    if (canPublish?.call() == false) return null;
    sent.add(type);
    return GroupCallSignal(
      groupId: groupId,
      callId: callId,
      author: _selfId,
      membershipEpoch: 1,
      type: type,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      nonce: 'aabbccddeeff001122334455',
      signature: Uint8List(64),
      authorPubKey: Uint8List(32),
      media: media,
      reason: reason,
    );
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

/// A media engine whose screen-share switch can be held open, so the window
/// between the native call and the state publish is observable.
class _GatedMedia extends GroupCallMediaController {
  _GatedMedia() {
    addTearDown(screenStops.close);
  }
  final screenStops = StreamController<void>.broadcast();
  @override
  Stream<void> get screenShareStopped => screenStops.stream;

  Completer<void>? shareGate;
  Completer<void>? shareEntered;
  bool shareOk = true;
  final cameras = <bool>[];
  Future<void> Function(bool)? cameraOperation;
  Completer<bool>? videoGate;
  final videoEntered = Completer<void>();

  /// How many times media was actually asked to start.
  int starts = 0;
  int stops = 0;
  Completer<bool>? nextStart;
  Future<void> Function(int)? onStop;

  @override
  Future<bool> start(GroupCall call) async {
    starts++;
    final pending = nextStart;
    nextStart = null;
    return pending == null ? true : await pending.future;
  }

  @override
  Future<void> update(GroupCall call) async {}
  @override
  Future<void> stop() async {
    stops++;
    await onStop?.call(stops);
  }

  @override
  Future<bool> setScreenShareEnabled(bool enabled) async {
    final entered = shareEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    await shareGate?.future;
    return shareOk;
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    cameras.add(enabled);
    await cameraOperation?.call(enabled);
  }

  @override
  Future<bool> setVideoEnabled(bool enabled) async {
    if (!videoEntered.isCompleted) videoEntered.complete();
    return videoGate?.future ?? false;
  }
}

void main() {
  final groupId = NodeId.fromHex('b' * 64);

  test('periodic announcements fall between heartbeats and stop on leave', () {
    fakeAsync((async) {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final service = GroupCallService(groups)..start();
      try {
        unawaited(service.startCall(groupId, const CallMedia(audio: true)));
        async.flushMicrotasks();
        expect(groups.sent, [GroupCallSignalType.announce]);
        groups.sent.clear();
        for (var minute = 0; minute < 2; minute++) {
          async.elapse(const Duration(seconds: 55));
          expect(groups.sent, List.filled(11, GroupCallSignalType.heartbeat));
          groups.sent.clear();
          async.elapse(const Duration(milliseconds: 2500));
          expect(groups.sent, [GroupCallSignalType.announce]);
          groups.sent.clear();
          async.elapse(const Duration(milliseconds: 2500));
          expect(groups.sent, [GroupCallSignalType.heartbeat]);
          groups.sent.clear();
        }
        unawaited(service.leave());
        async.flushMicrotasks();
        groups.sent.clear();
        async.elapse(const Duration(minutes: 2));
        expect(groups.sent, isEmpty);
      } finally {
        unawaited(service.dispose());
        unawaited(groups.close());
        async.flushMicrotasks();
      }
    });
  });

  Future<GroupCallService> liveRoom(_FakeGroups fake) async {
    final svc = GroupCallService(fake)..start();
    final ok = await svc.startCall(groupId, const CallMedia(audio: true));
    expect(ok, isTrue);
    expect(svc.current?.isLive, isTrue);
    return svc;
  }

  Future<(GroupCallService, _FakeGroups, _GatedMedia)> videoRoom({
    bool camera = true,
  }) async {
    final groups = _FakeGroups(NodeId.fromHex('a' * 64));
    final media = _GatedMedia();
    final service = GroupCallService(groups, media: media)..start();
    addTearDown(() async {
      if (media.shareGate?.isCompleted == false) media.shareGate!.complete();
      await service.dispose();
      await groups.close();
    });
    final active = service.changes.firstWhere(
      (call) => call?.status == GroupCallStatus.active,
    );
    expect(
      await service.startCall(
        groupId,
        const CallMedia(audio: true, video: true),
      ),
      isTrue,
    );
    await active;
    expect(service.current?.status, GroupCallStatus.active);
    await service.setScreenShareEnabled(true);
    if (!camera) await service.setCameraEnabled(false);
    expect(service.current?.screenOn, isTrue);
    media.cameras.clear();
    return (service, groups, media);
  }

  for (final choice in ['keep on', 'off', 'off then on']) {
    test('pending group video upgrade respects $choice', () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64)),
          media = _GatedMedia();
      final service = GroupCallService(groups, media: media)..start();
      addTearDown(() async {
        if (media.videoGate?.isCompleted == false) {
          media.videoGate!.complete(false);
        }
        await service.dispose();
        await groups.close();
      });
      final active = service.changes.firstWhere(
        (call) => call?.status == GroupCallStatus.active,
      );
      expect(
        await service.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      await active;
      media.videoGate = Completer<bool>();
      final enabling = service.setCameraEnabled(true);
      await media.videoEntered.future;
      Future<void>? newer;
      try {
        if (choice != 'keep on') await service.setCameraEnabled(false);
        if (choice == 'off then on') newer = service.setCameraEnabled(true);
        media.videoGate!.complete(true);
        await enabling;
        await newer;
        final on = choice != 'off';
        expect(service.current?.cameraOn, on);
        expect(service.current?.media.video, on);
        expect(media.cameras, on ? [true] : isEmpty);
      } finally {
        if (!media.videoGate!.isCompleted) media.videoGate!.complete(false);
        await enabling;
        await newer;
      }
    });
  }

  for (final terminal in ['leave', 'replacement', 'dispose']) {
    test('group share stop cannot enable a camera after $terminal', () async {
      final (service, groups, media) = await videoRoom();
      media.shareGate = Completer<void>();
      media.shareEntered = Completer<void>();
      final stopping = service.setScreenShareEnabled(false);
      await media.shareEntered!.future;
      try {
        if (terminal == 'dispose') {
          await service.dispose();
        } else {
          await service.leave();
          expect(service.current?.status, GroupCallStatus.ended);
          if (terminal == 'replacement') {
            final active = service.changes.firstWhere(
              (call) => call?.status == GroupCallStatus.active,
            );
            expect(
              await service.startCall(
                groupId,
                const CallMedia(audio: true, video: true),
              ),
              isTrue,
            );
            await active;
            expect(service.current?.status, GroupCallStatus.active);
          }
        }
        final before = service.current;
        media.cameras.clear();
        groups.sent.clear();
        media.shareGate!.complete();
        await stopping;
        expect(service.current, same(before));
        expect(
          media.cameras,
          isEmpty,
          reason:
              'old source completion cannot enable capture in a retired or replacement room',
        );
        expect(
          groups.sent.where((t) => t == GroupCallSignalType.renegotiate),
          isEmpty,
        );
      } finally {
        if (!media.shareGate!.isCompleted) media.shareGate!.complete();
        await stopping;
      }
    });
  }

  for (final camera in [false, true]) {
    test(
      'group share stop uses camera intent changed to $camera during wait',
      () async {
        final (service, _, media) = await videoRoom(camera: !camera);
        media.shareGate = Completer<void>();
        media.shareEntered = Completer<void>();
        final stopping = service.setScreenShareEnabled(false);
        await media.shareEntered!.future;
        try {
          await service.setCameraEnabled(camera);
          media.cameras.clear();
          media.shareGate!.complete();
          await stopping;
          expect(service.current?.cameraOn, camera);
          expect(service.current?.screenOn, isFalse);
          expect(media.cameras, camera ? [true] : isEmpty);
          expect(
            service
                .current!
                .participants[service.current!.initiator.hex]
                ?.media
                .video,
            camera,
          );
        } finally {
          if (!media.shareGate!.isCompleted) media.shareGate!.complete();
          await stopping;
        }
      },
    );
  }

  test(
    'refused group share stop keeps screen intent and does not enable camera',
    () async {
      final (service, groups, media) = await videoRoom();
      media.shareOk = false;
      groups.sent.clear();
      await service.setScreenShareEnabled(false);
      expect(service.current?.screenOn, isTrue);
      expect(media.cameras, isEmpty);
      expect(
        groups.sent.where((t) => t == GroupCallSignalType.renegotiate),
        isEmpty,
      );
    },
  );

  test(
    'an observed group OS stop survives a refused redundant cleanup',
    () async {
      final (service, groups, media) = await videoRoom();
      final stopped = service.changes.firstWhere(
        (call) => call?.screenOn == false,
      );
      media.shareOk = false;
      media.screenStops.add(null);
      await stopped;
      await pumpEventQueue();
      expect(service.current?.screenOn, isFalse);
      expect(media.cameras, [true]);
      expect(
        service.current!.participants[groups.selfId.hex]?.media.screen,
        isFalse,
      );
    },
  );

  test(
    'an observed stop cannot authorize capture in a replacement room',
    () async {
      final (service, groups, media) = await videoRoom();
      media.shareGate = Completer<void>();
      media.shareEntered = Completer<void>();
      media.shareOk = false;
      media.screenStops.add(null);
      await media.shareEntered!.future;
      try {
        await service.leave();
        final active = service.changes.firstWhere(
          (call) => call?.status == GroupCallStatus.active,
        );
        expect(
          await service.startCall(
            groupId,
            const CallMedia(audio: true, video: true),
          ),
          isTrue,
        );
        await active;
        final before = service.current;
        groups.sent.clear();
        media.cameras.clear();
        media.shareGate!.complete();
        await pumpEventQueue();
        expect(service.current, same(before));
        expect(media.cameras, isEmpty);
        expect(
          groups.sent.where((t) => t == GroupCallSignalType.renegotiate),
          isEmpty,
        );
      } finally {
        if (!media.shareGate!.isCompleted) media.shareGate!.complete();
        await pumpEventQueue();
      }
    },
  );

  for (final camera in [false, true]) {
    test(
      'unchanged group camera intent $camera survives share hand-back',
      () async {
        final (service, _, media) = await videoRoom(camera: camera);
        await service.setScreenShareEnabled(false);
        expect(service.current?.isLive, isTrue);
        expect(service.current?.screenOn, isFalse);
        expect(service.current?.cameraOn, camera);
        expect(media.cameras, camera ? [true] : isEmpty);
      },
    );
  }

  test(
    'group share hand-back preserves concurrent mic and channel epoch updates',
    () async {
      final (service, groups, media) = await videoRoom();
      media.shareGate = Completer<void>();
      media.shareEntered = Completer<void>();
      final stopping = service.setScreenShareEnabled(false);
      await media.shareEntered!.future;
      try {
        await service.setMicEnabled(false);
        final reconciled = service.changes.firstWhere(
          (call) => call?.channelEpoch == 7,
        );
        groups.channelEpoch = 7;
        groups.changes.value++;
        await reconciled;
        media.shareGate!.complete();
        await stopping;
        expect(service.current?.micOn, isFalse);
        expect(service.current?.channelEpoch, 7);
        expect(service.current?.screenOn, isFalse);
        expect(
          service.current!.participants[groups.selfId.hex]?.media.audio,
          isFalse,
        );
        expect(media.cameras, [true]);
      } finally {
        if (!media.shareGate!.isCompleted) media.shareGate!.complete();
        await stopping;
      }
    },
  );

  for (final change in ['leave', 'replacement', 'camera off']) {
    test('group camera hand-back completion respects $change', () async {
      final (service, groups, media) = await videoRoom();
      final cameraEntered = Completer<void>(),
          cameraRelease = Completer<void>();
      media.cameraOperation = (enabled) async {
        if (enabled) {
          cameraEntered.complete();
          await cameraRelease.future;
        }
      };
      final stopping = service.setScreenShareEnabled(false);
      await cameraEntered.future;
      try {
        expect(service.current?.screenOn, isFalse);
        if (change == 'camera off') {
          await service.setCameraEnabled(false);
        } else {
          await service.leave();
          if (change == 'replacement') {
            final active = service.changes.firstWhere(
              (call) => call?.status == GroupCallStatus.active,
            );
            expect(
              await service.startCall(
                groupId,
                const CallMedia(audio: true, video: true),
              ),
              isTrue,
            );
            await active;
          }
        }
        final before = service.current;
        groups.sent.clear();
        media.cameras.clear();
        cameraRelease.complete();
        await stopping;
        expect(media.cameras, isEmpty);
        if (change == 'camera off') {
          expect(service.current?.cameraOn, isFalse);
          expect(
            service.current!.participants[groups.selfId.hex]?.media.video,
            isFalse,
          );
          expect(
            groups.sent.where((t) => t == GroupCallSignalType.renegotiate),
            hasLength(1),
          );
        } else {
          expect(service.current, same(before));
          expect(
            groups.sent.where((t) => t == GroupCallSignalType.renegotiate),
            isEmpty,
          );
        }
      } finally {
        if (!cameraRelease.isCompleted) cameraRelease.complete();
        await stopping;
      }
    });
  }

  test(
    'a screen share that lands after the room ended does not revive it',
    () async {
      // Everything in `setScreenShareEnabled` awaits the native engine, and the
      // room can end while that runs. The call it publishes afterwards used to
      // be the snapshot taken BEFORE the await, so an ended room came back live
      // — carrying its own callId, with no timers and no media behind it.
      final fake = _FakeGroups(NodeId.fromHex('a' * 64));
      final media = _GatedMedia();
      final svc = GroupCallService(fake, media: media)..start();
      addTearDown(svc.dispose);
      expect(
        await svc.startCall(groupId, const CallMedia(audio: true, video: true)),
        isTrue,
      );

      media.shareGate = Completer<void>();
      final sharing = svc.setScreenShareEnabled(true);

      // The room ends while the engine is still switching.
      await svc.leave();
      expect(svc.current?.status, GroupCallStatus.ended);

      media.shareGate!.complete();
      await sharing;
      await pumpEventQueue();

      expect(
        svc.current?.status,
        GroupCallStatus.ended,
        reason: 'a late share must not put the ended room back on screen',
      );
      expect(
        svc.current?.screenOn,
        isNot(isTrue),
        reason: 'and must not report sharing from a room nobody is in',
      );
    },
  );

  test('a reconcile that was parked does not undo a mic toggle', () async {
    // The membership reads are awaited, and the verdict is published as
    // `snapshot.copyWith(...)` — the WHOLE snapshot, taken before the awaits.
    // So anything the person changed while they ran is written back to what it
    // was: a mic muted mid-reconcile comes back on, and the peers are told so
    // by the reannounce that follows (report14 X14-M7).
    final fake = _FakeGroups(NodeId.fromHex('a' * 64));
    final svc = await liveRoom(fake);
    addTearDown(svc.dispose);
    expect(svc.current?.micOn, isTrue, reason: 'the room starts with audio');

    // A reconcile starts and parks in its admission read — and it has
    // something to publish when it comes back, or the assertion below is
    // about a pass that writes nothing.
    fake.channelEpoch = 7;
    final admitted = Completer<void>();
    fake.admitOnceGate = admitted;
    fake.changes.value++;
    await pumpEventQueue();

    // The person mutes while it is parked.
    await svc.setMicEnabled(false);
    expect(svc.current?.micOn, isFalse);

    admitted.complete();
    await pumpEventQueue();

    expect(
      svc.current?.micOn,
      isFalse,
      reason:
          'the reconcile owns membership, not the microphone — publishing '
          'its own stale snapshot un-mutes a person who muted',
    );
    expect(
      svc.current?.isLive,
      isTrue,
      reason: 'and it must still be the same live room',
    );
    expect(
      svc.current?.channelEpoch,
      7,
      reason:
          'the reconcile DID publish — without that this test is about a '
          'pass that writes nothing',
    );
  });

  test(
    'an exclusion decided about the old room does not end the new one',

    () async {
      // Both membership reads are awaited, and a room can end and another begin
      // while they run. The exclusion branch ended whatever room was current
      // when its verdict landed — the participant update two lines below it has
      // always checked that it is still talking about the same call.
      final fake = _FakeGroups(NodeId.fromHex('a' * 64));
      final svc = GroupCallService(fake)..start();
      addTearDown(svc.dispose);
      expect(
        await svc.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      final first = svc.current!.callId;

      // A reconcile starts against the first room and parks in its admission
      // read, which will answer "you are not in this room".
      // Held here, not read back from the fake: the fake CONSUMES the field the
      // moment it parks, so `fake.excludeOnceGate` is null by the time the test
      // wants to release it — and the first version of this fixture quietly
      // released nothing.
      final verdict = Completer<void>();
      fake.excludeOnceGate = verdict;
      fake.changes.value++;
      await pumpEventQueue();

      // That room ends and a new one begins while the verdict is in flight. The
      // gate is one-shot, so this room is admitted normally.
      await svc.leave();
      expect(
        await svc.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
        reason: 'the fixture needs a NEW live room for the verdict to land on',
      );

      verdict.complete();
      await pumpEventQueue();

      expect(
        svc.current?.isLive,
        isTrue,
        reason: 'the new room must survive a verdict about the old one',
      );
      expect(svc.current?.callId, isNot(first));
    },
  );

  // These inject signals at the already-authenticated GroupService boundary.
  // They exercise the real call FSM, not wire signatures or physical transport.
  void announce(_FakeGroups groups) {
    groups._incoming.add(
      GroupCallSignal(
        groupId: groupId,
        callId: 'incoming-room',
        author: NodeId.fromHex('d' * 64),
        membershipEpoch: 1,
        type: GroupCallSignalType.announce,
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        nonce: 'aabbccddeeff001122334455',
        signature: Uint8List(64),
        authorPubKey: Uint8List(32),
        media: const CallMedia(audio: true),
      ),
    );
  }

  Future<void> ring(GroupCallService service, _FakeGroups groups) async {
    final ringing = service.changes.firstWhere(
      (call) => call?.status == GroupCallStatus.ringing,
    );
    announce(groups);
    await ringing;
  }

  test('muting group calls leaves the room available for manual entry', () async {
    final policy = IncomingCallPolicy(FakeSettingStorage());
    addTearDown(policy.dispose);
    await policy.ready;
    await policy.update(groups: false);
    final groups = _FakeGroups(NodeId.fromHex('a' * 64));
    addTearDown(groups.close);
    final service = GroupCallService(groups, incomingPolicy: policy)..start();
    addTearDown(service.dispose);
    announce(groups);
    await pumpEventQueue();
    expect(service.current, isNull);
    expect(service.activeRoomFor(groupId)?.callId, 'incoming-room');
  });


  for (final scenario in [
    'winner',
    'selection',
    'ended',
    'departed',
    'late-end',
    'expired',
    'excluded',
    'new-call',
  ]) {
    test('simultaneous group call handoff respects $scenario', () async {
      final peer = NodeId.fromHex('d' * 64);
      final groups = _FakeGroups(NodeId.fromHex('a' * 64))
        ..groupOwner = peer
        ..voicePeers.add(peer);
      final slot = CallSlot();
      final stopped = Completer<void>();
      final heldRead = Completer<void>();
      final media = _GatedMedia()..onStop = (_) => stopped.future;
      var now = DateTime(2026, 12, 4);
      final service = GroupCallService(
        groups,
        media: media,
        callSlot: slot,
        now: () => now,
      )..start();
      addTearDown(() async {
        if (!heldRead.isCompleted) heldRead.complete();
        if (!stopped.isCompleted) stopped.complete();
        await service.dispose();
        await groups.close();
      });
      void push(String id, GroupCallSignalType type) {
        groups._incoming.add(
          GroupCallSignal(
            groupId: groupId,
            callId: id,
            author: peer,
            membershipEpoch: 0,
            type: type,
            sentAtMs: now.millisecondsSinceEpoch,
            nonce: 'aabbccddeeff001122334455',
            signature: Uint8List(64),
            authorPubKey: Uint8List(32),
            media: type == GroupCallSignalType.announce
                ? const CallMedia(audio: true)
                : null,
          ),
        );
      }

      const audio = CallMedia(audio: true);
      expect(await service.startCall(groupId, audio), isTrue);
      await pumpEventQueue();
      final outgoing = service.current!;
      expect(outgoing.status, GroupCallStatus.active);
      push('0-b', GroupCallSignalType.announce);
      await pumpEventQueue();
      expect(service.current?.status, GroupCallStatus.ended);
      expect(slot.isReleasing, isTrue);
      expect(media.starts, 1);

      if (scenario == 'selection') {
        push('0-a', GroupCallSignalType.announce);
        push(outgoing.callId, GroupCallSignalType.end);
        push('0-c', GroupCallSignalType.announce);
        await pumpEventQueue();
        expect(service.activeRoomFor(groupId)?.callId, '0-a');
      }
      if (scenario == 'ended' || scenario == 'late-end') {
        if (scenario == 'late-end') groups.stateOnceGate = heldRead;
        push('0-b', GroupCallSignalType.end);
        await pumpEventQueue();
        expect(groups.stateOnceGate, isNull);
      }
      if (scenario == 'departed') {
        push('0-b', GroupCallSignalType.leave);
        await pumpEventQueue();
        expect(service.activeRoomFor(groupId), isNull);
      }
      if (scenario == 'expired') now = now.add(kGroupCallRingTimeout);
      if (scenario == 'excluded') groups.voicePeers.clear();
      if (scenario == 'new-call') groups.admitOnceGate = heldRead;
      stopped.complete();
      await pumpEventQueue();

      expect(slot.isReleasing, isFalse);
      expect(media.starts, 1);
      if (scenario == 'new-call') {
        expect(groups.admitOnceGate, isNull);
        final nextGroup = NodeId.fromHex('e' * 64);
        expect(await service.startCall(nextGroup, audio), isTrue);
        await pumpEventQueue();
        final replacement = service.current;
        expect(replacement?.groupId, nextGroup);
        expect(replacement?.status, GroupCallStatus.active);
        heldRead.complete();
        await pumpEventQueue();
        expect(service.current, same(replacement));
        expect(slot.owner, CallSlotOwner.group);
      } else if (scenario == 'winner' ||
          scenario == 'selection' ||
          scenario == 'late-end') {
        expect(service.current?.callId, scenario == 'selection' ? '0-a' : '0-b');
        expect(service.current?.status, GroupCallStatus.ringing);
        expect(slot.owner, CallSlotOwner.group);
        if (scenario == 'late-end') {
          heldRead.complete();
          await pumpEventQueue();
          expect(service.current?.status, GroupCallStatus.ended);
          expect(slot.owner, isNull);
        } else {
          expect(await service.join(), isTrue);
          await pumpEventQueue();
          expect(service.current?.status, GroupCallStatus.active);
          expect(media.starts, 2);
          if (scenario == 'selection') {
            push('0-c', GroupCallSignalType.announce);
            await pumpEventQueue();
            expect(service.current?.callId, '0-a');
            expect(service.activeRoomFor(groupId), isNull);
          }
        }
      } else {
        expect(service.current?.callId, outgoing.callId);
        expect(service.current?.status, GroupCallStatus.ended);
        expect(slot.owner, isNull);
      }
    });
  }

  test(
    'a late exclusion cannot stop media or release the next call slot',
    () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final slot = CallSlot();
      final firstStop = Completer<void>(), extraStop = Completer<void>();
      final media = _GatedMedia()
        ..onStop = (number) => (number == 1 ? firstStop : extraStop).future;
      final service = GroupCallService(groups, media: media, callSlot: slot)
        ..start();
      final verdict = Completer<void>();
      addTearDown(() async {
        if (!verdict.isCompleted) verdict.complete();
        if (!firstStop.isCompleted) firstStop.complete();
        if (!extraStop.isCompleted) extraStop.complete();
        await service.dispose();
        await groups.close();
      });

      expect(
        await service.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      await pumpEventQueue();
      groups.excludeOnceGate = verdict;
      groups.changes.value++;
      await pumpEventQueue();
      expect(groups.excludeOnceGate, isNull);
      await service.leave();
      expect(slot.owner, CallSlotOwner.group);
      verdict.complete();
      await pumpEventQueue();
      final retiredReason = service.current?.endReason;
      final retiredStops = media.stops;

      firstStop.complete();
      await pumpEventQueue();
      expect(slot.owner, isNull);
      expect(
        await service.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      extraStop.complete();
      await pumpEventQueue();
      expect(slot.owner, CallSlotOwner.group);
      expect(service.current?.status, GroupCallStatus.active);
      expect(retiredReason, CallEndReason.hangup);
      expect(retiredStops, 1);
    },
  );

  for (final finishedCall in [false, true]) {
    test('disposing idle group media leaves the direct route alone '
        '(finishedCall=$finishedCall)', () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final media = _GatedMedia();
      final slot = CallSlot();
      final service = GroupCallService(groups, media: media, callSlot: slot)
        ..start();
      addTearDown(groups.close);
      if (finishedCall) {
        expect(
          await service.startCall(groupId, const CallMedia(audio: true)),
          isTrue,
        );
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.active);
        await service.leave();
        await pumpEventQueue();
      }
      final stops = finishedCall ? 1 : 0;
      expect(media.stops, stops);
      final directLease = slot.acquire(CallSlotOwner.direct);
      expect(directLease, isNotNull);
      await service.dispose();
      expect(media.stops, stops);
      expect(slot.owner, CallSlotOwner.direct);
    });
  }

  test('disposing joins a pending group media stop', () async {
    final groups = _FakeGroups(NodeId.fromHex('a' * 64));
    final slot = CallSlot(), stopped = Completer<void>();
    final media = _GatedMedia()
      ..onStop = (number) async {
        if (number == 1) await stopped.future;
      };
    final service = GroupCallService(groups, media: media, callSlot: slot)
      ..start();
    Future<void>? disposal;
    addTearDown(() async {
      if (!stopped.isCompleted) stopped.complete();
      await (disposal ?? service.dispose());
      await groups.close();
    });
    expect(
      await service.startCall(groupId, const CallMedia(audio: true)),
      isTrue,
    );
    await service.leave();
    var disposed = false;
    disposal = service.dispose().then<void>((_) {
      disposed = true;
    });
    await pumpEventQueue();
    expect(slot.owner, CallSlotOwner.group);
    expect(slot.isReleasing, isTrue);
    expect(media.stops, 1);
    expect(disposed, isFalse);
    stopped.complete();
    await disposal;
    expect(slot.owner, isNull);
    expect(slot.isReleasing, isFalse);
  });

  for (final rejoin in [false, true]) {
    test(
      'an old admission reply cannot end the current room (rejoin=$rejoin)',
      () async {
        final groups = _FakeGroups(NodeId.fromHex('a' * 64));
        final slot = CallSlot(), verdict = Completer<void>();
        final media = _GatedMedia();
        final service = GroupCallService(groups, media: media, callSlot: slot)
          ..start();
        addTearDown(() async {
          if (!verdict.isCompleted) verdict.complete();
          await service.dispose();
          await groups.close();
        });
        await ring(service, groups);
        expect(await service.join(), isTrue);
        await pumpEventQueue();
        final room = service.current?.callId;
        groups.excludeOnceGate = verdict;
        groups.changes.value++;
        await pumpEventQueue();
        expect(groups.excludeOnceGate, isNull);
        if (rejoin) {
          await service.leave();
          await pumpEventQueue();
          expect(await service.joinRoom(groupId), isTrue);
        } else {
          groups.changes.value++;
        }
        await pumpEventQueue();
        expect(service.current?.callId, room);
        verdict.complete();
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.active);
        expect(slot.owner, CallSlotOwner.group);
        expect(media.stops, rejoin ? 1 : 0);
      },
    );
  }

  test(
    'a failed membership read can retry and apply a confirmed exclusion',
    () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final slot = CallSlot();
      final service = GroupCallService(
        groups,
        media: _GatedMedia(),
        callSlot: slot,
      )..start();
      addTearDown(() async {
        await service.dispose();
        await groups.close();
      });
      expect(
        await service.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      await pumpEventQueue();

      groups.failNextAt = 'state';
      groups.changes.value++;
      await pumpEventQueue();
      expect(service.current?.status, GroupCallStatus.active);
      expect(slot.owner, CallSlotOwner.group);

      groups.excludeOnceGate = Completer<void>()..complete();
      groups.changes.value++;
      await pumpEventQueue();
      expect(service.current?.endReason, CallEndReason.error);
      expect(slot.owner, isNull);
    },
  );

  test('a repeated leave from the media stop callback is ignored', () async {
    final groups = _FakeGroups(NodeId.fromHex('a' * 64));
    final media = _GatedMedia();
    final service = GroupCallService(groups, media: media)..start();
    addTearDown(() async {
      await service.dispose();
      await groups.close();
    });
    media.onStop = (number) async {
      if (number == 1) await service.leave();
    };
    expect(
      await service.startCall(groupId, const CallMedia(audio: true)),
      isTrue,
    );
    await service.leave();
    await pumpEventQueue();
    expect(media.stops, 1);
    expect(
      groups.sent.where((signal) => signal == GroupCallSignalType.leave),
      hasLength(1),
    );
  });

  for (final join in [false, true]) {
    for (final stage in ['state', 'admission', 'signal']) {
      test(
        'group ${join ? 'join' : 'start'} can retry after $stage throws',
        () async {
          final groups = _FakeGroups(NodeId.fromHex('a' * 64));
          final media = _GatedMedia();
          final slot = CallSlot();
          final service = GroupCallService(groups, media: media, callSlot: slot)
            ..start();
          addTearDown(() async {
            await service.dispose();
            await groups.close();
          });
          if (join) await ring(service, groups);
          groups.failNextAt = stage == 'signal'
              ? (join ? 'join' : 'announce')
              : stage;
          Future<bool> start() =>
              service.startCall(groupId, const CallMedia(audio: true));

          expect(await (join ? service.join() : start()), isFalse);
          await pumpEventQueue();
          expect(media.starts, 0);
          if (join && stage != 'signal') {
            expect(service.current?.status, GroupCallStatus.ringing);
            expect(slot.owner, CallSlotOwner.group);
            expect(await service.join(), isTrue);
          } else {
            expect(slot.owner, isNull);
            expect(service.current?.isLive, isNot(true));
            expect(await (join ? service.joinRoom(groupId) : start()), isTrue);
          }
          await pumpEventQueue();
          expect(service.current?.status, GroupCallStatus.active);
          expect(media.starts, 1);
        },
      );
    }
  }

  for (final join in [false, true]) {
    test(
      'a stalled group admission leaves ${join ? 'join' : 'start'} retryable',
      () {
        fakeAsync((async) {
          diagnosticJournal.clear();
          final groups = _FakeGroups(NodeId.fromHex('a' * 64));
          final media = _GatedMedia();
          final slot = CallSlot();
          final service = GroupCallService(groups, media: media, callSlot: slot)
            ..start();
          final gate = Completer<void>();
          const audio = CallMedia(audio: true);
          Future<bool> connect() =>
              join ? service.join() : service.startCall(groupId, audio);
          try {
            if (join) {
              unawaited(ring(service, groups));
              async.flushMicrotasks();
            }
            groups.admitOnceGate = gate;
            bool? firstResult;
            unawaited(connect().then((outcome) => firstResult = outcome));
            async.flushMicrotasks();
            expect(groups.admitOnceGate, isNull);
            expect(firstResult, isNull);

            async.elapse(const Duration(seconds: 5));
            expect(firstResult, isFalse);
            expect(service.current?.status, join ? GroupCallStatus.ringing : null);
            expect(slot.owner, join ? CallSlotOwner.group : null);
            expect(groups.sent, isEmpty);
            if (kDiagnosticReportEnabled) {
              final evidence = diagnosticJournal.toJson()['last_evidence'] as Map;
              expect((evidence['groupCallAdmissionTimeout'] as Map)['values'], {
                'durationMs': 5000,
              });
            }

            groups.membershipEpoch = 5;
            bool? secondResult;
            unawaited(connect().then((outcome) => secondResult = outcome));
            async.flushMicrotasks();
            expect(secondResult, isTrue);
            final established = service.current;
            expect(established?.status, GroupCallStatus.active);
            expect(established?.membershipEpoch, 5);
            gate.complete();
            async.flushMicrotasks();
            expect(service.current, same(established));
            expect(media.starts, 1);
            expect(groups.sent, [
              join ? GroupCallSignalType.join : GroupCallSignalType.announce,
            ]);
          } finally {
            if (!gate.isCompleted) gate.complete();
            unawaited(service.dispose());
            unawaited(groups.close());
            async.flushMicrotasks();
          }
        });
      },
    );
  }

  test('a second accept can only join a ringing room once', () async {
    final groups = _FakeGroups(NodeId.fromHex('a' * 64));
    final media = _GatedMedia();
    final service = GroupCallService(groups, media: media)..start();
    final gate = Completer<void>();
    addTearDown(() async {
      if (!gate.isCompleted) gate.complete();
      await service.dispose();
      await groups.close();
    });
    await ring(service, groups);
    groups.admitOnceGate = gate;
    final first = service.join();
    await pumpEventQueue();
    expect(groups.admitOnceGate, isNull);
    expect(await service.join(), isTrue);
    await pumpEventQueue();
    gate.complete();
    expect(await first, isFalse);
    expect(media.starts, 1);
    expect(
      groups.sent.where((signal) => signal == GroupCallSignalType.join),
      hasLength(1),
    );
  });

  test('a stalled group invitation releases the call slot', () {
    fakeAsync((async) {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final slot = CallSlot();
      final media = _GatedMedia();
      final service = GroupCallService(groups, callSlot: slot, media: media)
        ..start();
      final write = Completer<void>();
      try {
        groups.sendGate = write;
        bool? result;
        unawaited(
          service.startCall(groupId, const CallMedia(audio: true))
              .then((outcome) => result = outcome),
        );
        async.flushMicrotasks();
        expect(service.current?.status, GroupCallStatus.connecting);
        expect(result, isNull);
        async.elapse(const Duration(seconds: 15));
        expect(result, isFalse);
        expect(service.current?.status, GroupCallStatus.ended);
        expect(slot.owner, isNull);

        write.complete();
        async.flushMicrotasks();
        expect(media.starts, 0);
        expect(groups.sent, isNot(contains(GroupCallSignalType.announce)));
      } finally {
        if (!write.isCompleted) write.complete();
        unawaited(service.dispose());
        unawaited(groups.close());
        async.flushMicrotasks();
      }
    });
  });

  test(
    'outgoing admission leaves the call slot available during the read',
    () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final slot = CallSlot();
      final service = GroupCallService(groups, callSlot: slot)..start();
      final gate = groups.admitOnceGate = Completer<void>();
      CallSlotLease? competing;
      addTearDown(() async {
        if (!gate.isCompleted) gate.complete();
        slot.release(competing);
        await service.dispose();
        await groups.close();
      });

      final starting = service.startCall(groupId, const CallMedia(audio: true));
      await pumpEventQueue();
      expect(groups.admitOnceGate, isNull);
      competing = slot.acquire(CallSlotOwner.direct);
      expect(competing, isNotNull);
      gate.complete();
      expect(await starting, isFalse);
      expect(groups.sent, isEmpty);
      expect(slot.owner, CallSlotOwner.direct);
    },
  );

  testWidgets('a deferred banner join eventually stops ringing', (
    tester,
  ) async {
    final groups = _FakeGroups(NodeId.fromHex('a' * 64));
    final slot = CallSlot();
    final service = GroupCallService(groups, callSlot: slot)..start();
    addTearDown(() async {
      await service.dispose();
      await groups.close();
    });

    await ring(service, groups);
    await service.decline();
    groups.failNextAt = 'admission';
    expect(await service.joinRoom(groupId), isFalse);
    expect(service.current?.status, GroupCallStatus.ringing);
    await tester.pump(kGroupCallRingTimeout);
    expect(service.current?.endReason, CallEndReason.timeout);
    expect(slot.owner, isNull);
  });

  test(
    'a late join refusal cannot end a new attempt in the same room',
    () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final media = _GatedMedia();
      final slot = CallSlot();
      final service = GroupCallService(groups, media: media, callSlot: slot)
        ..start();
      final refusal = _PendingSend(), gate = Completer<void>();
      addTearDown(() async {
        if (!refusal.release.isCompleted) refusal.release.complete();
        if (!gate.isCompleted) gate.complete();
        await service.dispose();
        await groups.close();
      });
      await ring(service, groups);
      groups.refuseNextSend = refusal;
      final first = service.join();
      await refusal.entered.future;
      final room = service.current?.callId;
      await service.leave();
      await pumpEventQueue();
      groups.sendGate = gate;
      final second = service.joinRoom(groupId);
      await pumpEventQueue();
      expect(service.current?.callId, room);
      expect(service.current?.status, GroupCallStatus.connecting);
      refusal.release.complete();
      expect(await first, isFalse);
      expect(service.current?.status, GroupCallStatus.connecting);
      gate.complete();
      expect(await second, isTrue);
      await pumpEventQueue();
      expect(service.current?.status, GroupCallStatus.active);
      expect(media.starts, 1);
    },
  );

  for (final join in [false, true]) {
    test(
      'media startup failure ends the ${join ? 'joined' : 'outgoing'} room locally',
      () async {
        final groups = _FakeGroups(NodeId.fromHex('a' * 64));
        final startup = Completer<bool>();
        final media = _GatedMedia()..nextStart = startup;
        final slot = CallSlot();
        final service = GroupCallService(groups, media: media, callSlot: slot)
          ..start();
        addTearDown(() async {
          groups.sendGate?.complete();
          await service.dispose();
          await groups.close();
        });
        if (join) await ring(service, groups);
        expect(
          await (join
              ? service.join()
              : service.startCall(groupId, const CallMedia(audio: true))),
          isTrue,
        );
        expect(service.current?.status, GroupCallStatus.connecting);
        expect(media.starts, 1);
        final leaveGate = groups.sendGate = Completer<void>();
        if (join) {
          startup.completeError(StateError('media engine failed'));
        } else {
          startup.complete(false);
        }
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.ended);
        expect(service.current?.endReason, CallEndReason.error);
        expect(media.stops, 1);
        expect(slot.owner, isNull);
        expect(groups.sent, isNot(contains(GroupCallSignalType.leave)));
        leaveGate.complete();
        groups.sendGate = null;
        await pumpEventQueue();
        expect(groups.sent.last, GroupCallSignalType.leave);
        expect(groups.sent, isNot(contains(GroupCallSignalType.end)));
        expect(
          await service.startCall(groupId, const CallMedia(audio: true)),
          isTrue,
        );
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.active);
      },
    );
  }

  for (final ready in [false, true]) {
    test(
      'late media reply (ready=$ready) cannot change a new join attempt',
      () async {
        final groups = _FakeGroups(NodeId.fromHex('a' * 64));
        final startup = Completer<bool>();
        final media = _GatedMedia()..nextStart = startup;
        final slot = CallSlot();
        final service = GroupCallService(groups, media: media, callSlot: slot)
          ..start();
        addTearDown(() async {
          groups.sendGate?.complete();
          await service.dispose();
          await groups.close();
        });
        await ring(service, groups);
        expect(await service.join(), isTrue);
        final firstAttempt = service.current;
        await service.leave();
        await pumpEventQueue();
        expect(slot.owner, isNull);
        final joinGate = groups.sendGate = Completer<void>();
        final rejoining = service.joinRoom(groupId);
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.connecting);
        expect(service.current?.callId, firstAttempt?.callId);
        expect(media.starts, 1);
        startup.complete(ready);
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.connecting);
        expect(media.stops, 1);
        expect(slot.owner, CallSlotOwner.group);
        joinGate.complete();
        groups.sendGate = null;
        expect(await rejoining, isTrue);
        await pumpEventQueue();
        expect(service.current?.status, GroupCallStatus.active);
      },
    );
  }

  for (final operation in ['start', 'join']) {
    for (final terminal in [
      'current',
      'leave',
      'replacement',
      'other-group',
      'dispose',
    ]) {
      test(
        'late $operation refusal respects $terminal room lifetime',
        () async {
          final groups = _FakeGroups(NodeId.fromHex('a' * 64));
          final media = _GatedMedia();
          final slot = CallSlot();
          final service = GroupCallService(groups, media: media, callSlot: slot)
            ..start();
          final refusal = _PendingSend();
          Future<bool>? pending;
          var disposed = false;
          try {
            if (operation == 'join') await ring(service, groups);
            groups.refuseNextSend = refusal;
            pending = operation == 'start'
                ? service.startCall(groupId, const CallMedia(audio: true))
                : service.join();
            await refusal.entered.future;
            final oldId = service.current!.callId;
            expect(service.current?.status, GroupCallStatus.connecting);
            if (terminal == 'dispose') {
              await service.dispose();
              disposed = true;
            } else if (terminal != 'current') {
              await service.leave();
              await pumpEventQueue();
              expect(service.current?.endReason, CallEndReason.hangup);
              if (terminal == 'replacement' || terminal == 'other-group') {
                final active = service.changes.firstWhere(
                  (call) => call?.status == GroupCallStatus.active,
                );
                expect(
                  await service.startCall(
                    terminal == 'other-group'
                        ? NodeId.fromHex('c' * 64)
                        : groupId,
                    const CallMedia(audio: true),
                  ),
                  isTrue,
                );
                await active;
                expect(service.current?.callId, isNot(oldId));
                expect(media.starts, 1);
              }
            }
            final before = service.current;
            final stops = media.stops;
            final owner = slot.owner;
            refusal.release.complete();
            expect(await pending, isFalse);
            await pumpEventQueue();
            if (terminal == 'current') {
              expect(service.current?.callId, oldId);
              expect(service.current?.status, GroupCallStatus.ended);
              expect(service.current?.endReason, CallEndReason.error);
              expect(media.stops, stops + 1);
            } else {
              expect(
                service.current,
                same(before),
                reason:
                    'a verdict about the old call cannot change its successor',
              );
              expect(
                media.stops,
                stops,
                reason: 'a late refusal cannot stop media again',
              );
              expect(
                slot.owner,
                owner,
                reason: 'the replacement keeps its call slot',
              );
            }
          } finally {
            if (!refusal.release.isCompleted) refusal.release.complete();
            await pending;
            if (!disposed) await service.dispose();
            await groups.close();
          }
        },
      );
    }
  }

  for (final terminal in ['current', 'leave', 'replacement', 'other-group']) {
    test('join admission exclusion respects $terminal room lifetime', () async {
      final groups = _FakeGroups(NodeId.fromHex('a' * 64));
      final service = GroupCallService(groups)..start();
      final verdict = Completer<void>();
      Future<bool>? joining;
      try {
        await ring(service, groups);
        groups.excludeOnceGate = verdict;
        joining = service.join();
        await pumpEventQueue();
        expect(
          groups.excludeOnceGate,
          isNull,
          reason: 'join must be parked in the one-shot admission read',
        );
        if (terminal != 'current') {
          await service.leave();
          if (terminal == 'replacement' || terminal == 'other-group') {
            expect(
              await service.startCall(
                terminal == 'other-group' ? NodeId.fromHex('c' * 64) : groupId,
                const CallMedia(audio: true),
              ),
              isTrue,
            );
          }
        }
        final before = service.current;
        verdict.complete();
        expect(await joining, isFalse);
        if (terminal == 'current') {
          expect(service.current?.endReason, CallEndReason.error);
          expect(service.current?.status, GroupCallStatus.ended);
        } else {
          expect(service.current, same(before));
        }
      } finally {
        if (!verdict.isCompleted) verdict.complete();
        await joining;
        await service.dispose();
        await groups.close();
      }
    });
  }

  test('leave clears the room before the fan-out broadcast lands', () async {
    final fake = _FakeGroups(NodeId.fromHex('a' * 64));
    final svc = await liveRoom(fake);

    // The leave broadcast is one durable enqueue PER MEMBER — the local
    // teardown must not be gated on it.
    fake.sendGate = Completer<void>();
    await svc.leave().timeout(const Duration(milliseconds: 200));
    expect(svc.current?.status, GroupCallStatus.ended);
    expect(
      fake.sent.where((t) => t == GroupCallSignalType.leave),
      isEmpty,
      reason: 'leave is still in flight behind the gate',
    );

    fake.sendGate!.complete();
    await pumpEventQueue();
    expect(fake.sent.last, GroupCallSignalType.leave);
    await svc.dispose();
    await fake.close();
  });

  test(
    'a start that lands after the room ended does not arm it',
    () async {
      // report21 XV20-L1. `_end` leaves the same call in `current` with
      // `status: ended` — the banner and the record of who was in it survive
      // on purpose — and the "is this still my call" check compared only the
      // three ids. So a start parked on the announce broadcast came back to a
      // room that was over, was told it was current, and went on to arm the
      // heartbeat and re-announce timers and ask for media. The service is not
      // disposed here, which is what separates this from the teardown case
      // above: nothing else refuses on its behalf.
      final fake = _FakeGroups(NodeId.fromHex('a' * 64));
      final media = _GatedMedia();
      final svc = GroupCallService(fake, media: media)..start();
      addTearDown(svc.dispose);

      fake.sendGate = Completer<void>();
      final starting = svc.startCall(groupId, const CallMedia(audio: true));
      await pumpEventQueue();
      expect(
        media.starts,
        0,
        reason: 'premise: the start is parked on the announce broadcast',
      );

      // The user leaves while the announce is still in flight.
      await svc.leave().timeout(const Duration(milliseconds: 200));
      expect(svc.current?.status, GroupCallStatus.ended);
      expect(
        await starting.timeout(const Duration(milliseconds: 200)),
        isFalse,
        reason: 'leaving must settle the start while the write is still held',
      );
      fake.sendGate!.complete();
      await pumpEventQueue();

      expect(fake.sent, [GroupCallSignalType.leave]);
      expect(
        media.starts,
        0,
        reason: 'media was started for a room that had already ended',
      );
      expect(
        svc.current?.status,
        GroupCallStatus.ended,
        reason: 'the late continuation put the ended room back',
      );

      await fake.close();
    },
  );

  test('admin end-for-everyone clears the room before the broadcast '
      'lands', () async {
    final fake = _FakeGroups(NodeId.fromHex('a' * 64));
    final svc = await liveRoom(fake);

    fake.sendGate = Completer<void>();
    final ok = await svc.endForEveryone().timeout(
      const Duration(milliseconds: 200),
    );
    expect(ok, isTrue, reason: 'genesis owner outranks admin');
    expect(svc.current?.status, GroupCallStatus.ended);
    expect(fake.sent.where((t) => t == GroupCallSignalType.end), isEmpty);

    fake.sendGate!.complete();
    await pumpEventQueue();
    expect(fake.sent.last, GroupCallSignalType.end);
    await svc.dispose();
    await fake.close();
  });
}
