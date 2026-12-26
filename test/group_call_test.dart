import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_content.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/domain/group_payload.dart';
import 'package:xveil/domain/group_reaction.dart';
import 'package:xveil/domain/space_channel.dart';
import 'package:xveil/domain/space_moderation.dart';
import 'package:xveil/domain/space_post.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/veil_group_call_media.dart';
import 'package:xveil/state/call_service.dart';

import 'support/fake_hv_container.dart';
import 'support/clock_stand_cases.dart';

NodeId _id(int byte) => NodeId(Uint8List.fromList(List.filled(32, byte)));

class _Signer implements GroupSigner {
  _Signer(this.selfId);

  @override
  final NodeId selfId;

  @override
  Uint8List get selfPubKey => Uint8List.fromList(selfId.bytes);

  @override
  SpaceManifest signSpaceManifest(SpaceManifest value) =>
      value.withSignature(Uint8List(64));

  @override
  ControlEntry signControl(ControlEntry unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.author.bytes);

  @override
  GroupMessage signMessage(GroupMessage unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.author.bytes);

  @override
  GroupReaction signReaction(GroupReaction unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.author.bytes);

  @override
  SpacePost signPost(SpacePost unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.author.bytes);

  @override
  GroupContentRequest signContentRequest(GroupContentRequest unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.requester.bytes);

  @override
  GroupCallSignal signCallSignal(GroupCallSignal unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.author.bytes);
  @override
  SpaceModerationAppeal signModerationAppeal(SpaceModerationAppeal unsigned) =>
      unsigned.withSignature(Uint8List(64), unsigned.appellant.bytes);
  @override
  SpaceModerationAppealDecision signModerationAppealDecision(
    SpaceModerationAppealDecision unsigned,
  ) => unsigned.withSignature(Uint8List(64), unsigned.reviewer.bytes);

  bool _valid(List<int> signature, List<int> publicKey) =>
      signature.length == 64 && publicKey.length == 32;

  @override
  bool verifyControl(ControlEntry entry) =>
      _valid(entry.signature, entry.authorPubKey);
  @override
  bool verifyControlAt(ControlEntry entry, int atUnixSecs) =>
      verifyControl(entry);

  @override
  bool verifyMessage(GroupMessage message) =>
      _valid(message.signature, message.authorPubKey);

  @override
  bool verifyReaction(GroupReaction reaction) =>
      _valid(reaction.signature, reaction.authorPubKey);

  @override
  bool verifyPost(SpacePost post) => _valid(post.signature, post.authorPubKey);

  @override
  bool verifyContentRequest(GroupContentRequest request) =>
      _valid(request.signature, request.authorPubKey);

  @override
  bool verifyCallSignal(GroupCallSignal signal) =>
      _valid(signal.signature, signal.authorPubKey) &&
      signal.authorPubKey.every((byte) => byte == signal.author.bytes.first);
  @override
  bool verifyModerationAppeal(SpaceModerationAppeal appeal) =>
      _valid(appeal.signature, appeal.authorPubKey);
  @override
  bool verifyModerationAppealDecision(SpaceModerationAppealDecision decision) =>
      _valid(decision.signature, decision.authorPubKey);

  @override
  bool verifySpaceManifest(SpaceManifest value) =>
      value.owner == NodeId(Uint8List.fromList(value.genesisPubKey)) &&
      value.signature.length == 64;

  @override
  ({Uint8List signature, Uint8List publicKey}) signDetached(
    Uint8List message,
  ) => (signature: Uint8List(64), publicKey: selfPubKey);

  @override
  bool verifyDetached({
    required NodeId signer,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) =>
      signer == NodeId(Uint8List.fromList(publicKey)) &&
      _valid(signature, publicKey);

  @override
  bool verifySovereign({
    required String algorithm,
    required NodeId nodeId,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) => false;
}

class _DeviceProofSigner extends _Signer {
  _DeviceProofSigner(super.selfId, this.device);

  final NodeId device;

  @override
  bool verifyDetached({
    required NodeId signer,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) =>
      signer == device &&
      NodeId(blake3Hash(publicKey)) == device &&
      signature.length == 64 &&
      signature.every((byte) => byte == 13);
}

/// [GroupService] whose voice-channel admission can be switched off to model
/// the live-stand window where the ring already arrived but the (rotated)
/// admission control has not — the transient the soft-fail join covers.
class _GateableAdmissionGroups extends GroupService {
  _GateableAdmissionGroups(
    super.storage,
    super.signer, {
    required super.epochService,
    super.sendGroupCallFrame,
  });

  bool admissionAvailable = true;

  @override
  Future<GroupVoiceAdmission?> currentVoiceChannelAdmission(
    NodeId groupId,
    NodeId? channelId,
  ) async {
    if (!admissionAvailable) return null;
    return super.currentVoiceChannelAdmission(groupId, channelId);
  }
}

class _Media extends GroupCallMediaController {
  int starts = 0;
  int updates = 0;
  int stops = 0;
  final List<NodeId> invalidated = [];
  final detached = <NodeId>{};
  @override
  bool canRequestMediaRepair(NodeId peer) => !detached.contains(peer);
  bool audioStatsSupported = false;
  bool videoStatsSupported = false;
  @override
  bool get supportsVideoReceiveStats => videoStatsSupported;
  final Map<String, DateTime> audioRx = {};
  final Map<String, DateTime> videoRx = {};
  @override
  DateTime? lastVideoRxAt(NodeId peer) => videoRx[peer.hex];
  DateTime Function(NodeId)? mediaRx;
  @override
  bool get supportsAudioReceiveStats => audioStatsSupported;
  @override
  DateTime? lastAudioRxAt(NodeId peer) => audioRx[peer.hex];
  @override
  DateTime? lastMediaRxAt(NodeId peer) => mediaRx?.call(peer);
  GroupCall? latest;
  String? selectedScreenId;
  final StreamController<void> screenStops = StreamController.broadcast();
  final List<CallMediaDevice> screens = const [
    CallMediaDevice(
      id: 'display-1',
      label: 'Studio display',
      kind: CallMediaDeviceKind.screen,
      selected: true,
    ),
    CallMediaDevice(
      id: 'display-2',
      label: 'Projector',
      kind: CallMediaDeviceKind.screen,
    ),
  ];

  @override
  Stream<void> get screenShareStopped => screenStops.stream;

  @override
  Future<bool> start(GroupCall call) async {
    starts++;
    latest = call;
    return true;
  }

  @override
  Future<void> update(GroupCall call) async {
    updates++;
    latest = call;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> invalidatePeerChannel(NodeId peer) async {
    invalidated.add(peer);
  }

  @override
  Future<List<CallMediaDevice>> listScreens() async => screens;

  @override
  Future<bool> selectScreen(String id) async {
    if (!screens.any((screen) => screen.id == id)) return false;
    selectedScreenId = id;
    return true;
  }
}

class _CallEgressFixture {
  final storage = FakeHvContainer().storage();
  final owner = _id(1), bob = _id(2), carol = _id(3);
  late GroupService groups;
  late NodeId gid;
  NodeId? channel;
  final frames = <({NodeId peer, GroupCallSignal signal, String json})>[];
  final entered = Completer<void>(), release = Completer<void>();
  Completer<void>? holdBob;
  final updates = <bool Function()>[];
  bool holdNext = true;
  bool throwSync = false, throwAsync = false;
  int active = 0, maxActive = 0;

  Future<void> open(String mode) async {
    await storage.open(password: 'fixture', createIfMissing: true);
    groups = GroupService(
      storage,
      _Signer(owner),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendGroupCallFrame: (peer, signal, json, {canPublish}) {
        if (throwSync) {
          throwSync = false;
          throw StateError('synthetic sender failure');
        }
        if (peer == bob && signal.type == GroupCallSignalType.renegotiate) {
          updates.add(canPublish ?? () => true);
        }
        return send(peer, signal, json);
      },
    );
    gid = mode == 'group'
        ? await groups.createGroup('Egress fixture')
        : await groups.createSpace('Egress fixture');
    for (final peer in [bob, carol]) {
      expect(
        await groups.addControlOp(
          gid,
          ControlOp.addMember,
          target: peer,
          role: GroupRole.member,
        ),
        isTrue,
      );
    }
    if (mode != 'group') {
      channel = await groups.createChannel(
        gid,
        name: 'Voice',
        kind: SpaceChannelKind.voice,
        access: mode == 'protected'
            ? SpaceChannelAccess.restricted
            : SpaceChannelAccess.space,
        members: [bob, carol],
      );
      expect(channel, isNotNull);
    }
  }

  Future<void> send(NodeId peer, GroupCallSignal signal, String json) async {
    active++;
    if (active > maxActive) maxActive = active;
    try {
      frames.add((peer: peer, signal: signal, json: json));
      if (holdNext) {
        holdNext = false;
        entered.complete();
        await release.future;
      } else if (peer == bob && holdBob != null) {
        await holdBob!.future;
      }
      if (throwAsync) {
        throwAsync = false;
        throw StateError('synthetic async sender failure');
      }
    } finally {
      active--;
    }
  }

  Future<GroupCallSignal?> broadcast(
    String id, {
    bool Function()? canPublish,
  }) => groups.broadcastGroupCallSignal(
    gid,
    channelId: channel,
    callId: id,
    type: GroupCallSignalType.join,
    media: const CallMedia(audio: true),
    canPublish: canPublish,
  );

  Future<void> close() async {
    if (!release.isCompleted) release.complete();
    await groups.dispose();
    await storage.close();
  }
}

void main() {
  final owner = _id(1);
  final bob = _id(2);
  final carol = _id(3);
  final stranger = _id(9);

  for (final mode in ['group', 'protected']) {
    test('rejoining releases stalled presence only for the retired call in $mode', () async {
      final stand = _CallEgressFixture();
      await stand.open(mode);
      addTearDown(stand.close);
      Future<GroupCallSignal?> refresh() => stand.groups.broadcastGroupCallSignal(
        stand.gid,
        channelId: stand.channel,
        callId: 'live-room',
        type: GroupCallSignalType.announce,
        media: const CallMedia(audio: true),
        liveRefreshFor: (_) => true,
      );
      int sent() => stand.frames.where((frame) => frame.peer == bob).length;
      await refresh();
      stand.groups.retireGroupCallConfirmations(stand.gid, stand.channel, 'other');
      await refresh();
      expect(sent(), 1);
      stand.groups.retireGroupCallConfirmations(stand.gid, stand.channel, 'live-room');
      final next = stand.holdBob = Completer<void>();
      addTearDown(() {
        if (!next.isCompleted) next.complete();
      });
      await refresh();
      expect(sent(), 2);
      stand.release.complete();
      await pumpEventQueue();
      await refresh();
      expect(sent(), 2, reason: 'late completion must preserve the new send');
      next.complete();
      await pumpEventQueue();
      await refresh();
      expect(sent(), 3);
    });

    test('a stalled live refresh does not block a durable invite in $mode', () async {
      final stand = _CallEgressFixture();
      await stand.open(mode);
      addTearDown(stand.close);
      Future<GroupCallSignal?> announce({bool periodic = true}) =>
          stand.groups.broadcastGroupCallSignal(
            stand.gid,
            channelId: stand.channel,
            callId: 'live-room',
            type: GroupCallSignalType.announce,
            media: const CallMedia(audio: true),
            liveRefreshFor: periodic ? (peer) => peer == bob : null,
          );
      await announce().timeout(const Duration(seconds: 2));
      expect(stand.frames, hasLength(2));
      expect(stand.frames.first.peer, bob);
      expect(stand.frames.first.signal.liveRefresh, isTrue);
      expect(stand.frames.last.peer, carol);
      expect(stand.frames.last.signal.liveRefresh, isFalse);
      expect(stand.frames.first.json, stand.frames.last.json);
      await announce();
      expect(stand.frames, hasLength(3));
      expect(stand.frames.last.peer, carol);
      await announce(periodic: false);
      expect(stand.frames, hasLength(5));
      expect(stand.frames.skip(2).every((f) => !f.signal.liveRefresh), isTrue);
      stand.release.complete();
    });
  }

  test(
    'group call accepts a device proof only with both valid signatures',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'fixture', createIfMissing: true);
      final key = _id(12).bytes;
      final signer = _DeviceProofSigner(owner, NodeId(blake3Hash(key)));
      var allowed = false;
      final groups = GroupService(
        storage,
        signer,
        groupCallDeviceProofAllowed: (identity, device) =>
            allowed && identity == bob && device == signer.device,
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
      );
      addTearDown(() async {
        await groups.dispose();
        await storage.close();
      });
      final group = await groups.createGroup('Live device proof');
      expect(
        await groups.addControlOp(
          group,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );
      final epoch = (await groups.stateOf(group))!.epoch;
      final epochKey = (await groups.load(group))!.localEpochKeys[epoch]!;
      final validSignature = Uint8List.fromList(List.filled(64, 13));
      final invalidSignature = Uint8List(64);
      final signed = GroupCallSignal(
        groupId: group,
        author: bob,
        type: GroupCallSignalType.announce,
        callId: 'live-device',
        nonce: '102132435465768798a9bacb',
        membershipEpoch: epoch,
        media: const CallMedia(audio: true),
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        authorPubKey: key,
        signature: validSignature,
      );
      Future<bool> ingest(Uint8List signature, Uint8List order) async {
        final signal = signed.withSignature(signature, key).withOrder((
          origin: '112132435465768798a9bacb',
          sequence: 1,
          signature: order,
        ));
        final payload = await encryptGroupCallPayload(
          groupId: group,
          membershipEpoch: epoch,
          author: bob,
          clearText: Uint8List.fromList(utf8.encode(signal.encode())),
          epochKey: epochKey,
        );
        return groups.ingestGroupCallFrame(
          bob,
          GroupCallWireFrame(
            groupId: group,
            membershipEpoch: epoch,
            payload: payload,
          ).encode(),
        );
      }

      expect(await ingest(validSignature, validSignature), isFalse);
      allowed = true;
      expect(await ingest(invalidSignature, validSignature), isFalse);
      expect(await ingest(validSignature, invalidSignature), isFalse);
      expect(await ingest(validSignature, validSignature), isTrue);
    },
  );

  test(
    'group call signals verify liveness across calendar offsets and corrections',
    () async {
      var wall = DateTime.now();
      var bobOffset = Duration.zero;
      var elapsed = Duration.zero;
      var holdConfirmation = false;
      var holdAnnounce = false;
      Completer<String>? confirmation;
      Completer<bool>? lateChallenge;
      String? lastAnnounce;
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'fixture', createIfMissing: true);
      await bobStorage.open(password: 'fixture', createIfMissing: true);
      late GroupService a, b;
      final received = <GroupCallSignal>[];
      bool freshAt(GroupCallSignal signal, DateTime receiver) {
        final age = receiver.millisecondsSinceEpoch - signal.sentAtMs;
        return age >= -30000 && age <= 120000;
      }
      a = GroupService(
        ownerStorage,
        _Signer(owner),
        now: () => wall,
        groupCallElapsed: () => elapsed,
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (signal.type == GroupCallSignalType.announce) {
            lastAnnounce = json;
            if (holdAnnounce) return;
          }
          if (holdConfirmation &&
              signal.type == GroupCallSignalType.freshnessConfirmed) {
            confirmation!.complete(json);
            return;
          }
          final accepted = await b.ingestGroupCallFrame(owner, json);
          if (signal.type == GroupCallSignalType.announce) {
            expect(accepted, freshAt(signal, wall.add(bobOffset)));
          }
        },
      );
      b = GroupService(
        bobStorage,
        _Signer(bob),
        now: () => wall.add(bobOffset),
        groupCallElapsed: () => elapsed,
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          final accepted = await a.ingestGroupCallFrame(bob, json);
          if (signal.type == GroupCallSignalType.freshnessCheck) {
            lateChallenge?.complete(accepted);
          }
          if (signal.type == GroupCallSignalType.join) {
            expect(accepted, freshAt(signal, wall));
          }
        },
      );
      final subscriptions = [
        a.groupCallIncoming.listen(received.add),
        b.groupCallIncoming.listen(received.add),
      ];
      addTearDown(() async {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        await a.dispose();
        await b.dispose();
        await ownerStorage.close();
        await bobStorage.close();
      });
      final groupId = await a.createGroup('Clock recovery');
      expect(
        await a.addControlOp(
          groupId,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );
      expect(
        await b.ingestSnapshot(
          a.snapshotJson((await a.load(groupId))!, recipient: bob),
        ),
        isTrue,
      );
      final reference = wall.add(const Duration(seconds: 5));
      const media = CallMedia(audio: true);
      Future<void> exchange(String callId) async {
        final before = received.length;
        final atB = b.groupCallIncoming.firstWhere((row) => row.callId == callId);
        final announce = await a.broadcastGroupCallSignal(
          groupId,
          callId: callId,
          type: GroupCallSignalType.announce,
          media: media,
        );
        expect(announce, isNotNull);
        expect(
          announce!.sentAtMs - wall.millisecondsSinceEpoch,
          inInclusiveRange(0, 1000),
        );
        expect((await atB.timeout(const Duration(seconds: 5))).nonce, announce.nonce);
        final atA = a.groupCallIncoming.firstWhere((row) => row.callId == callId);
        final join = await b.broadcastGroupCallSignal(
          groupId,
          callId: callId,
          type: GroupCallSignalType.join,
          media: media,
        );
        expect(join, isNotNull);
        expect(
          join!.sentAtMs - wall.add(bobOffset).millisecondsSinceEpoch,
          inInclusiveRange(0, 1000),
        );
        expect((await atA.timeout(const Duration(seconds: 5))).nonce, join.nonce);
        await Future<void>.delayed(Duration.zero);
        expect(received.skip(before).map((signal) => signal.callId), [
          callId,
          callId,
        ]);
      }

      // Advance the normal group mutation clock as well as the ephemeral call
      // clock. Unrelated local changes must not pin all future call signals to
      // the previous incorrect calendar reading.
      for (final seconds in clockStandMagnitudes) {
        wall = reference.add(Duration(seconds: seconds));
        await a.createGroup('Local group at offset $seconds');
        await b.createGroup('Local group at offset $seconds');
        await exchange('before-correction-$seconds');
        wall = reference;
        await exchange('after-correction-$seconds');
      }

      for (final seconds in clockStandOffsets) {
        bobOffset = Duration(seconds: seconds);
        await exchange('independent-$seconds');
        final beforeReplay = received.length;
        await b.ingestGroupCallFrame(owner, lastAnnounce!);
        expect(received.length, beforeReplay);
      }

      final before = received.length;
      bobOffset = const Duration(hours: 1);
      holdConfirmation = true;
      confirmation = Completer<String>();
      expect(
        await a.broadcastGroupCallSignal(
          groupId,
          callId: 'expired-confirmation',
          type: GroupCallSignalType.announce,
          media: media,
        ),
        isNotNull,
      );
      final held = await confirmation.future.timeout(const Duration(seconds: 5));
      elapsed += const Duration(seconds: 10);
      expect(await b.ingestGroupCallFrame(owner, held), isFalse);
      expect(received.length, before);
      holdConfirmation = false;

      holdAnnounce = true;
      const ended = 'ended-before-delivery';
      expect(await a.broadcastGroupCallSignal(
        groupId,
        callId: ended,
        type: GroupCallSignalType.announce,
        media: media,
      ), isNotNull);
      a.retireGroupCallConfirmations(groupId, null, ended);
      lateChallenge = Completer<bool>();
      expect(await b.ingestGroupCallFrame(owner, lastAnnounce!), isFalse);
      expect(await lateChallenge.future.timeout(const Duration(seconds: 5)), isFalse);
      expect(received.length, before);
      lateChallenge = null;
      holdAnnounce = false;

      bobOffset = Duration.zero;
      await exchange('after-independent-correction');
    },
  );

  test(
    'a held group heartbeat leaves roster expiry and other recipients available',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await bobStorage.open(password: 'pw', createIfMissing: true);
      var now = DateTime.now();
      var hold = false;
      final entered = Completer<void>();
      final released = Completer<void>();
      final otherRecipient = Completer<void>();
      late GroupService ownerGroups;
      late GroupService bobGroups;
      ownerGroups = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (hold && signal.type == GroupCallSignalType.heartbeat) {
            if (peer == bob) {
              if (!entered.isCompleted) entered.complete();
              await released.future;
            } else if (peer == carol && !otherRecipient.isCompleted) {
              otherRecipient.complete();
            }
          }
          if (peer == bob) await bobGroups.ingestGroupCallFrame(owner, json);
        },
      );
      final groupId = await ownerGroups.createGroup('Heartbeat audit');
      for (final peer in [bob, carol]) {
        await ownerGroups.addControlOp(
          groupId,
          ControlOp.addMember,
          target: peer,
          role: GroupRole.member,
        );
      }
      bobGroups = GroupService(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (peer == owner) await ownerGroups.ingestGroupCallFrame(bob, json);
        },
      );
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(groupId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );
      final ownerCalls = GroupCallService(
        ownerGroups,
        media: _Media(),
        now: () => now,
        heartbeatInterval: const Duration(milliseconds: 40),
      )..start();
      final bobCalls = GroupCallService(
        bobGroups,
        media: _Media(),
        now: () => now,
        heartbeatInterval: const Duration(hours: 1),
      )..start();
      try {
        expect(
          await ownerCalls.startCall(groupId, const CallMedia(audio: true)),
          isTrue,
        );
        await pumpEventQueue();
        expect(await bobCalls.join(), isTrue);
        await pumpEventQueue();
        expect(ownerCalls.current?.participants, contains(bob.hex));

        hold = true;
        await entered.future.timeout(const Duration(seconds: 2));
        await otherRecipient.future.timeout(const Duration(seconds: 2));
        now = now.add(kGroupCallLivenessTimeout + const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(milliseconds: 180));
        expect(ownerCalls.current?.participants, isNot(contains(bob.hex)));
        hold = false;
        released.complete();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(ownerCalls.current?.participants, isNot(contains(bob.hex)));
      } finally {
        if (!released.isCompleted) released.complete();
        await ownerCalls.dispose();
        await bobCalls.dispose();
        await ownerGroups.dispose();
        await bobGroups.dispose();
        await ownerStorage.close();
        await bobStorage.close();
      }
    },
  );

  test(
    'a held call sender leaves incoming group validation available',
    () async {
      final aStore = FakeHvContainer().storage();
      final bStore = FakeHvContainer().storage();
      await aStore.open(password: 'fixture', createIfMissing: true);
      await bStore.open(password: 'fixture', createIfMissing: true);
      final entered = Completer<void>(), release = Completer<void>();
      var hold = false;
      String? incoming;
      final a = GroupService(
        aStore,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (_, _, _, {canPublish}) async {
          if (hold) {
            entered.complete();
            await release.future;
          }
        },
      );
      final b = GroupService(
        bStore,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (_, _, json, {canPublish}) async {
          incoming = json;
        },
      );
      Future<GroupCallSignal?>? sending;
      Future<bool>? receiving;
      try {
        final gid = await a.createGroup('Call lane');
        expect(
          await a.addControlOp(
            gid,
            ControlOp.addMember,
            target: bob,
            role: GroupRole.member,
          ),
          isTrue,
        );
        expect(
          await b.ingestSnapshot(
            a.snapshotJson((await a.load(gid))!, recipient: bob),
          ),
          isTrue,
        );
        expect(
          await b.broadcastGroupCallSignal(
            gid,
            callId: 'lane-fixture',
            type: GroupCallSignalType.heartbeat,
          ),
          isNotNull,
        );
        hold = true;
        sending = a.broadcastGroupCallSignal(
          gid,
          callId: 'lane-fixture',
          type: GroupCallSignalType.heartbeat,
        );
        await entered.future;
        var admitted = false;
        receiving = a.ingestGroupCallFrame(bob, incoming!).then((ok) {
          admitted = ok;
          return ok;
        });
        await pumpEventQueue();
        final beforeRelease = admitted;
        release.complete();
        expect(await sending, isNotNull);
        expect(await receiving, isTrue);
        expect(
          beforeRelease,
          isTrue,
          reason: 'the outgoing sender must not own the mutation lane',
        );
      } finally {
        if (!release.isCompleted) release.complete();
        await sending;
        await receiving;
        await a.dispose();
        await b.dispose();
        await aStore.close();
        await bStore.close();
      }
    },
  );

  test('simultaneous call sends can await the opposite ingress', () async {
    final aStore = FakeHvContainer().storage();
    final bStore = FakeHvContainer().storage();
    await aStore.open(password: 'fixture', createIfMissing: true);
    await bStore.open(password: 'fixture', createIfMissing: true);
    final entered = Completer<void>(), cleanup = Completer<void>();
    final receipts = <Future<bool>>[], accepted = <bool>[];
    var senders = 0;
    late GroupService a, b;
    Future<void> send(GroupService target, NodeId peer, String json) async {
      if (++senders == 2) entered.complete();
      await entered.future;
      final receipt = target.ingestGroupCallFrame(peer, json).then((ok) {
        accepted.add(ok);
        return ok;
      });
      receipts.add(receipt);
      await Future.any<void>([receipt.then<void>((_) {}), cleanup.future]);
    }

    a = GroupService(
      aStore,
      _Signer(owner),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendGroupCallFrame: (_, _, json, {canPublish}) => send(b, owner, json),
    );
    b = GroupService(
      bStore,
      _Signer(bob),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendGroupCallFrame: (_, _, json, {canPublish}) => send(a, bob, json),
    );
    final jobs = <Future<GroupCallSignal?>>[];
    try {
      final gid = await a.createGroup('Bidirectional call lane');
      expect(
        await a.addControlOp(
          gid,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );
      expect(
        await b.ingestSnapshot(
          a.snapshotJson((await a.load(gid))!, recipient: bob),
        ),
        isTrue,
      );
      for (final service in [a, b]) {
        jobs.add(
          service.broadcastGroupCallSignal(
            gid,
            callId: 'lane-fixture',
            type: GroupCallSignalType.heartbeat,
          ),
        );
      }
      await entered.future;
      await pumpEventQueue();
      final beforeCleanup = accepted.toList();
      cleanup.complete();
      expect(await Future.wait(jobs), everyElement(isNotNull));
      expect(await Future.wait(receipts), [true, true]);
      expect(
        beforeCleanup,
        [true, true],
        reason: 'both senders must finish without the teardown escape',
      );
    } finally {
      if (!cleanup.isCompleted) cleanup.complete();
      await Future.wait(jobs);
      await Future.wait(receipts);
      await a.dispose();
      await b.dispose();
      await aStore.close();
      await bStore.close();
    }
  });

  for (final mode in ['group', 'open', 'protected']) {
    for (final change in [
      'none',
      'membership',
      'shutdown',
      if (mode == 'protected') 'channel',
      if (mode == 'protected') 'voice',
      if (mode != 'group') 'archive',
    ]) {
      test(
        'call egress retains authorization mode=$mode change=$change',
        () async {
          final stand = _CallEgressFixture();
          await stand.open(mode);
          Future<GroupCallSignal?>? first, second;
          Future<void>? closing;
          try {
            first = stand.broadcast('first');
            await stand.entered.future;
            final firstFrame = stand.frames.single;
            final removed = firstFrame.peer == stand.bob
                ? stand.carol
                : stand.bob;
            second = stand.broadcast('second');
            await pumpEventQueue();
            expect(
              stand.frames.length,
              1,
              reason: 'queued egress must retain FIFO',
            );
            if (change == 'membership') {
              expect(
                await stand.groups.addControlOp(
                  stand.gid,
                  ControlOp.removeMember,
                  target: removed,
                ),
                isTrue,
              );
            } else if (change == 'channel') {
              expect(
                await stand.groups.setChannelMembers(
                  stand.gid,
                  stand.channel!,
                  [firstFrame.peer],
                ),
                isTrue,
              );
            } else if (change == 'voice') {
              expect(
                await stand.groups.moderateSpace(
                  stand.gid,
                  kind: SpaceModerationKind.restrictVoice,
                  target: removed,
                  scope: SpaceModerationScope.voice,
                  reason: 'fixture restriction',
                ),
                isNotNull,
              );
            } else if (change == 'archive') {
              expect(
                await stand.groups.setChannelArchived(
                  stand.gid,
                  stand.channel!,
                  true,
                ),
                isTrue,
              );
            } else if (change == 'shutdown') {
              var drained = false;
              closing = stand.groups.dispose().then((_) => drained = true);
              await pumpEventQueue();
              expect(drained, isFalse, reason: 'dispose joins the live sender');
              expect(await stand.broadcast('late'), isNull);
            }
            stand.release.complete();
            expect(await first, change == 'none' ? isNotNull : isNull);
            final next = await second;
            expect(
              next,
              change == 'shutdown' || change == 'archive' ? isNull : isNotNull,
            );
            await closing;
            expect(stand.maxActive, 1);
            if (change == 'none') {
              expect(stand.frames.map((frame) => frame.signal.callId), [
                'first',
                'first',
                'second',
                'second',
              ]);
              expect(stand.frames.map((frame) => frame.peer).toSet(), {
                stand.bob,
                stand.carol,
              });
            } else if (change == 'membership' ||
                change == 'channel' ||
                change == 'voice') {
              expect(stand.frames.length, 2);
              expect(stand.frames.last.peer, firstFrame.peer);
              expect(stand.frames.last.signal.callId, 'second');
              if (change == 'membership') {
                expect(
                  next!.membershipEpoch,
                  greaterThan(firstFrame.signal.membershipEpoch),
                );
              } else if (change == 'channel') {
                expect(
                  next!.channelEpoch,
                  greaterThan(firstFrame.signal.channelEpoch!),
                );
              } else {
                expect(
                  next!.membershipEpoch,
                  firstFrame.signal.membershipEpoch,
                );
                expect(next.channelEpoch, firstFrame.signal.channelEpoch);
              }
            } else {
              expect(stand.frames.length, 1);
            }
            for (final frame in stand.frames) {
              final decoded = GroupCallWireFrame.tryDecode(frame.json)!;
              expect(decoded.isChannelEncrypted, mode == 'protected');
              expect(decoded.channelEpoch, frame.signal.channelEpoch);
              expect(
                frame.json,
                isNot(contains(jsonEncode(frame.signal.callId))),
              );
            }
          } finally {
            if (!stand.release.isCompleted) stand.release.complete();
            await first;
            await second;
            await closing;
            await stand.close();
          }
        },
      );
    }
  }

  for (final restriction in ['membership', 'voice']) {
    test(
      'queued call sends recheck local author $restriction authorization',
      () async {
        final stand = _CallEgressFixture();
        await stand.open(restriction == 'voice' ? 'open' : 'group');
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'fixture', createIfMissing: true);
        final entered = Completer<void>(), release = Completer<void>();
        var sent = 0;
        final peer = GroupService(
          storage,
          _Signer(stand.bob),
          epochService: GroupEpochService(
            LoopbackMailboxCrypto(senderForOpen: stand.owner),
          ),
          sendGroupCallFrame: (_, _, _, {canPublish}) async {
            if (++sent == 1) {
              entered.complete();
              await release.future;
            }
          },
        );
        Future<GroupCallSignal?>? first, second;
        try {
          expect(
            await peer.ingestSnapshot(
              stand.groups.snapshotJson(
                (await stand.groups.load(stand.gid))!,
                recipient: stand.bob,
              ),
            ),
            isTrue,
          );
          final epochBefore = (await peer.stateOf(stand.gid))!.epoch;
          first = peer.broadcastGroupCallSignal(
            stand.gid,
            channelId: stand.channel,
            callId: 'first',
            type: GroupCallSignalType.join,
            media: const CallMedia(audio: true),
          );
          await entered.future;
          second = peer.broadcastGroupCallSignal(
            stand.gid,
            channelId: stand.channel,
            callId: 'second',
            type: GroupCallSignalType.join,
            media: const CallMedia(audio: true),
          );
          if (restriction == 'membership') {
            expect(
              await stand.groups.addControlOp(
                stand.gid,
                ControlOp.removeMember,
                target: stand.bob,
              ),
              isTrue,
            );
          } else {
            expect(
              await stand.groups.moderateSpace(
                stand.gid,
                kind: SpaceModerationKind.restrictVoice,
                target: stand.bob,
                scope: SpaceModerationScope.voice,
                reason: 'fixture restriction',
              ),
              isNotNull,
            );
          }
          expect(
            await peer.ingestSnapshot(
              stand.groups.snapshotJson(
                (await stand.groups.load(stand.gid))!,
                recipient: stand.bob,
              ),
            ),
            isTrue,
          );
          expect(
            (await peer.stateOf(stand.gid))!.members.containsKey(stand.bob.hex),
            restriction == 'voice',
          );
          expect(
            (await peer.stateOf(stand.gid))!.epoch,
            restriction == 'voice' ? epochBefore : greaterThan(epochBefore),
          );
          release.complete();
          expect(await first, isNull);
          expect(await second, isNull);
          expect(
            sent,
            1,
            reason: 'only the previously admitted callback may finish',
          );
        } finally {
          if (!release.isCompleted) release.complete();
          await first;
          await second;
          await peer.dispose();
          await storage.close();
          await stand.close();
        }
      },
    );
  }

  test('retire queued room posture after toggles and departure', () async {
    final stand = _CallEgressFixture()..holdNext = false;
    await stand.open('group');
    final calls = GroupCallService(stand.groups, media: _Media())..start();
    addTearDown(() async {
      await calls.dispose();
      await stand.close();
    });
    expect(
      await calls.startCall(stand.gid, const CallMedia(audio: true, video: true)),
      isTrue,
    );
    await calls.setMicEnabled(false);
    expect(stand.updates.single(), isTrue);
    await calls.setCameraEnabled(false);
    await calls.setCameraEnabled(true);
    // No handoff occurred between toggles. The old update must stay retired
    // even though the same track combination is current again.
    expect(stand.updates.map((current) => current()), [false, false, true]);
    await calls.leave();
    expect(stand.updates.last(), isFalse);
  });

  test('retired call fanouts skip pending recipients and release their turn', () async {
    final stand = _CallEgressFixture();
    await stand.open('group');
    addTearDown(stand.close);
    var current = true;
    final first = stand.broadcast('retired', canPublish: () => current);
    await stand.entered.future;
    final queued = stand.broadcast('also-retired', canPublish: () => current);
    current = false;
    final retry = stand.broadcast('retry');
    stand.release.complete();

    expect(await first, isNull);
    expect(await queued, isNull);
    expect(await retry, isNotNull);
    expect(stand.frames.map((frame) => frame.signal.callId), [
      'retired',
      'retry',
      'retry',
    ]);
  });

  for (final synchronous in [false, true]) {
    test(
      'call egress sender failure retires its turn sync=$synchronous',
      () async {
        final stand = _CallEgressFixture();
        await stand.open('group');
        try {
          stand.holdNext = false;
          stand.throwSync = synchronous;
          stand.throwAsync = !synchronous;
          final failed = stand.broadcast('failed');
          final recovered = stand.broadcast('recovered');
          expect(await failed, isNull);
          expect(await recovered, isNotNull);
          expect(
            stand.frames.where((f) => f.signal.callId == 'recovered').length,
            2,
          );
          expect(stand.maxActive, 1);
        } finally {
          await stand.close();
        }
      },
    );
  }

  test(
    'a held group call sender does not serialize a different group',
    () async {
      final stand = _CallEgressFixture();
      await stand.open('group');
      Future<GroupCallSignal?>? held;
      try {
        held = stand.broadcast('held');
        await stand.entered.future;
        final other = await stand.groups.createGroup('Other group');
        expect(
          await stand.groups.addControlOp(
            other,
            ControlOp.addMember,
            target: stand.bob,
            role: GroupRole.member,
          ),
          isTrue,
        );
        expect(
          await stand.groups.broadcastGroupCallSignal(
            other,
            callId: 'other',
            type: GroupCallSignalType.heartbeat,
          ),
          isNotNull,
        );
        expect(stand.frames.map((f) => f.signal.callId), ['held', 'other']);
        expect(stand.maxActive, 2);
      } finally {
        if (!stand.release.isCompleted) stand.release.complete();
        await held;
        await stand.close();
      }
    },
  );

  test(
    'a lost video repair retries even while group audio is healthy',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await bobStorage.open(password: 'pw', createIfMissing: true);
      var now = DateTime.now();
      final ownerSignals = <GroupCallSignal>[];
      final recoveryTargets = <NodeId>[];
      final pendingVideo = <bool Function()>[];
      late GroupService ownerGroups;
      late GroupService bobGroups;
      ownerGroups = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          ownerSignals.add(signal);
          if (signal.type == GroupCallSignalType.repairVideo) {
            recoveryTargets.add(peer);
            pendingVideo.add(canPublish!);
            if (recoveryTargets.length == 1) return;
          }
          if (peer == bob) await bobGroups.ingestGroupCallFrame(owner, json);
        },
      );
      final groupId = await ownerGroups.createGroup('Video watchdog');
      await ownerGroups.addControlOp(
        groupId,
        ControlOp.addMember,
        target: bob,
        role: GroupRole.member,
      );
      await ownerGroups.addControlOp(
        groupId,
        ControlOp.addMember,
        target: carol,
        role: GroupRole.member,
      );
      bobGroups = GroupService(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (peer == owner) {
            await ownerGroups.ingestGroupCallFrame(bob, json);
          }
        },
      );
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(groupId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );
      final media = _Media()
        ..audioStatsSupported = true
        ..videoStatsSupported = true
        ..mediaRx = (_) => now;
      final ownerCalls = GroupCallService(
        ownerGroups,
        media: media,
        now: () => now,
        heartbeatInterval: const Duration(milliseconds: 10),
      )..start();
      final bobMedia = _Media();
      final bobCalls = GroupCallService(
        bobGroups,
        media: bobMedia,
        now: () => now,
      )..start();
      addTearDown(() async {
        await ownerGroups.dispose();
        await bobGroups.dispose();
        await ownerStorage.close();
        await bobStorage.close();
      });
      addTearDown(ownerCalls.dispose);
      addTearDown(bobCalls.dispose);
      expect(
        await ownerCalls.startCall(
          groupId,
          const CallMedia(audio: true, video: true),
        ),
        isTrue,
      );
      await pumpEventQueue();
      expect(await bobCalls.join(), isTrue);
      await pumpEventQueue();
      int repairs() => ownerSignals
          .where((s) => s.type == GroupCallSignalType.repairVideo)
          .length;
      Future<void> tick() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await pumpEventQueue();
      }

      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isTrue);
      now = now.add(const Duration(seconds: 6));
      media.audioRx[bob.hex] = now;
      await tick();
      expect(repairs(), 0, reason: 'initial video still has startup grace');
      media.videoRx[bob.hex] = now;
      now = now.add(kGroupCallVideoStall - const Duration(seconds: 1));
      await tick();
      expect(repairs(), 0, reason: 'brief frame gap');
      now = now.add(const Duration(seconds: 1));
      media.audioRx[bob.hex] = now;
      media.detached.add(bob);
      await tick();
      expect(repairs(), 0, reason: 'wait for a local receiver');
      media.detached.remove(bob);
      await tick();
      expect(repairs(), 1);
      expect(ownerCalls.current?.participants, contains(bob.hex));
      expect(bobMedia.invalidated, isEmpty);
      expect(recoveryTargets, [bob]);
      expect(pendingVideo.single(), isTrue);

      await bobCalls.setMicEnabled(false);
      await pumpEventQueue();
      expect(ownerCalls.current?.participants[bob.hex]?.media.audio, isFalse);
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isTrue);
      now = now.add(
        kGroupCallMediaRepairMinInterval - const Duration(seconds: 1),
      );
      await tick();
      expect(repairs(), 1);
      now = now.add(const Duration(seconds: 1));
      await tick();
      expect(repairs(), 2);
      expect(ownerCalls.current?.participants, contains(bob.hex));
      expect(bobMedia.invalidated, [owner]);
      expect(recoveryTargets, [bob, bob]);
      expect(pendingVideo.first(), isFalse, reason: 'older repair expired');
      expect(pendingVideo.last(), isTrue);
      now = now.add(const Duration(seconds: 1));
      media.videoRx[bob.hex] = now;
      expect(pendingVideo.last(), isFalse, reason: 'picture already recovered');

      now = now.add(kGroupCallMediaRepairMinInterval);
      media.videoRx[bob.hex] = now;
      await tick();
      expect(repairs(), 2, reason: 'fresh video ends the retry');
      now = now.add(kGroupCallVideoStall);
      media.audioRx[bob.hex] = now;
      await tick();
      expect(repairs(), 3, reason: 'a later video gap gets a new request');
      expect(pendingVideo.last(), isTrue);
      await bobCalls.setCameraEnabled(false);
      await pumpEventQueue();
      expect(pendingVideo.last(), isFalse, reason: 'remote camera stopped');
      await bobCalls.setCameraEnabled(true);
      await pumpEventQueue();
      expect(pendingVideo.last(), isFalse, reason: 'new camera interval');
    },
  );

  for (final supported in [true, false]) {
    test(
      'audio watchdog repairs video-only ingress (native audio stats: $supported)',
      () async {
        final ownerStorage = FakeHvContainer().storage();
        final bobStorage = FakeHvContainer().storage();
        await ownerStorage.open(password: 'pw', createIfMissing: true);
        await bobStorage.open(password: 'pw', createIfMissing: true);
        var now = DateTime.now();
        final repairTargets = <NodeId>[];
        final listenerTargets = <NodeId>[];
        final pendingAudio = <bool Function()>[];
        late GroupService ownerGroups;
        late GroupService bobGroups;
        ownerGroups = GroupService(
          ownerStorage,
          _Signer(owner),
          epochService: GroupEpochService(
            LoopbackMailboxCrypto(senderForOpen: owner),
          ),
          sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
            if (signal.type == GroupCallSignalType.repairAudio) {
              listenerTargets.add(peer);
              expect(signal.media, isNull);
            }
            if (signal.type == GroupCallSignalType.join) {
              repairTargets.add(peer);
              pendingAudio.add(canPublish!);
            }
            if (peer == bob) await bobGroups.ingestGroupCallFrame(owner, json);
          },
        );
        final groupId = await ownerGroups.createGroup('Audio watchdog');
        await ownerGroups.addControlOp(
          groupId,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        );
        // A member outside this call must never receive a repair JOIN.
        await ownerGroups.addControlOp(
          groupId,
          ControlOp.addMember,
          target: carol,
          role: GroupRole.member,
        );
        bobGroups = GroupService(
          bobStorage,
          _Signer(bob),
          epochService: GroupEpochService(
            LoopbackMailboxCrypto(senderForOpen: owner),
          ),
          sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
            if (peer == owner) {
              await ownerGroups.ingestGroupCallFrame(bob, json);
            }
          },
        );
        expect(
          await bobGroups.ingestSnapshot(
            ownerGroups.snapshotJson(
              (await ownerGroups.load(groupId))!,
              recipient: bob,
            ),
          ),
          isTrue,
        );
        final media = _Media()
          ..audioStatsSupported = supported
          ..mediaRx = (_) => now;
        final ownerCalls = GroupCallService(
          ownerGroups,
          media: media,
          now: () => now,
          heartbeatInterval: const Duration(milliseconds: 10),
        )..start();
        final bobMedia = _Media();
        final bobCalls = GroupCallService(
          bobGroups,
          media: bobMedia,
          now: () => now,
        )..start();
        addTearDown(ownerCalls.dispose);
        addTearDown(bobCalls.dispose);
        expect(
          await ownerCalls.startCall(
            groupId,
            const CallMedia(audio: true, video: true),
          ),
          isTrue,
        );
        await pumpEventQueue();
        expect(await bobCalls.join(), isTrue);
        await pumpEventQueue();
        int repairs() => repairTargets.length;
        Future<void> tick() async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await pumpEventQueue();
        }

        expect(repairs(), 0);
        media.audioRx[bob.hex] = now;
        now = now.add(const Duration(seconds: 11));
        media.detached.add(bob);
        await tick();
        expect(repairs(), 0, reason: 'wait for a local receiver');
        media.detached.remove(bob);
        await tick();
        expect(
          repairs(),
          supported ? 1 : 0,
          reason:
              'video ingress cannot keep a known silent audio stream healthy',
        );
        expect(ownerCalls.current?.participants, contains(bob.hex));
        expect(repairTargets, supported ? [bob] : isEmpty);
        final initialRepairs = repairs();
        if (supported) {
          expect(pendingAudio.single(), isTrue);
          // The same old packet's time is reconstructed from a native
          // millisecond age on each poll, with a different sampling delay.
          media.audioRx[bob.hex] = media.audioRx[bob.hex]!.add(
            const Duration(milliseconds: 2),
          );
          expect(
            pendingAudio.single(),
            isTrue,
            reason: 'adjusted stale timestamp is not new audio',
          );
        }
        now = now.add(const Duration(seconds: 1));
        await tick();
        expect(repairs(), initialRepairs, reason: 'repair JOIN has a cooldown');
        media.audioRx[bob.hex] = now;
        if (supported) {
          expect(pendingAudio.single(), isFalse,
              reason: 'a delayed JOIN must not reset a recovered channel');
        }
        now = now.add(const Duration(seconds: 5));
        await tick();
        expect(repairs(), initialRepairs);

        await bobCalls.setMicEnabled(false);
        await pumpEventQueue();
        now = now.add(const Duration(seconds: 30));
        await tick();
        expect(
          repairs(),
          initialRepairs,
          reason: 'muted participants need no audio repair',
        );
        await bobCalls.setMicEnabled(true);
        await pumpEventQueue();
        await tick();
        expect(
          repairs(),
          initialRepairs,
          reason: 'remote unmute starts an audio grace window',
        );
        now = now.add(const Duration(seconds: 11));
        await tick();
        expect(repairs(), initialRepairs + (supported ? 1 : 0));
        if (supported) {
          expect(pendingAudio.last(), isTrue);
          await bobCalls.setMicEnabled(false);
          await pumpEventQueue();
          expect(pendingAudio.last(), isFalse, reason: 'remote muted');
          await bobCalls.setMicEnabled(true);
          await pumpEventQueue();
          expect(pendingAudio.last(), isFalse, reason: 'new audio interval');
          now = now.add(kGroupCallMediaRepairMinInterval);
          await tick();
          expect(repairs(), initialRepairs + 2);
          expect(pendingAudio.last(), isTrue);
          await ownerCalls.setMicEnabled(false);
          expect(pendingAudio.last(), isFalse, reason: 'stale local JOIN media');
          await ownerCalls.setMicEnabled(true);
          expect(pendingAudio.last(), isFalse, reason: 'cancelled on all paths');
          await ownerCalls.setMicEnabled(false);
          await ownerCalls.setCameraEnabled(false);
          await pumpEventQueue();
          bobMedia.invalidated.clear();
          now = now.add(kGroupCallMediaRepairMinInterval);
          await tick();
          expect(listenerTargets, [bob]);
          expect(bobMedia.invalidated, [owner]);
          expect(bobCalls.current?.participants[owner.hex]?.media.isEmpty, isTrue);
        }
      },
    );
  }

  test(
    'signed signal round-trips canonically and rejects mixed clear shape',
    () {
      final unsigned = GroupCallSignal(
        groupId: _id(8),
        callId: 'call-1',
        author: owner,
        membershipEpoch: 4,
        type: GroupCallSignalType.announce,
        media: const CallMedia(audio: true, video: true),
        sentAtMs: 123456,
        nonce: '00112233445566778899aabb',
        signature: Uint8List(0),
        authorPubKey: Uint8List(0),
      );
      final signed = _Signer(owner).signCallSignal(unsigned);
      final decoded = GroupCallSignal.tryDecode(signed.encode());
      expect(decoded, isNotNull);
      expect(decoded!.canonicalBytes(), signed.canonicalBytes());
      expect(decoded.callId, 'call-1');
      expect(decoded.media?.video, isTrue);

      const origin = '102132435465768798a9bacb';
      final ordered = signed.withOrder((
        origin: origin,
        sequence: 17,
        signature: Uint8List(64),
      ));
      final delivered = ordered.deliveredIn(3);
      expect(delivered.position, (generation: 3, sequence: 17));
      final reread = GroupCallSignal.tryDecode(delivered.encode())!;
      expect(reread.order?.sequence, 17);
      expect(reread.deliveryGeneration, isNull);
      expect(reread.canonicalBytes(), signed.canonicalBytes());
      expect(
        reread.orderingBytes(origin, 18),
        isNot(reread.orderingBytes(origin, 17)),
      );
      expect(ordered.toJson()..remove('ord'), signed.toJson());

      final malformed = signed.toJson()..['n'] = 'short';
      expect(GroupCallSignal.tryDecode(malformed), isNull);
      final unknown = signed.toJson()..['k'] = 999;
      expect(GroupCallSignal.tryDecode(unknown), isNull);
    },
  );

  test('Space voice-session v2 binds the signed channel id', () {
    final channelId = _id(7);
    final unsigned = GroupCallSignal(
      groupId: _id(8),
      channelId: channelId,
      callId: 'voice-session-1',
      author: owner,
      membershipEpoch: 2,
      type: GroupCallSignalType.announce,
      media: const CallMedia(audio: true),
      sentAtMs: 123456,
      nonce: '00112233445566778899aabb',
      protocolVersion: kSpaceVoiceSessionProtocolVersion,
      signature: Uint8List(0),
      authorPubKey: Uint8List(0),
    );
    final signed = _Signer(owner).signCallSignal(unsigned);
    final decoded = GroupCallSignal.tryDecode(signed.encode());
    expect(decoded?.channelId, channelId);
    expect(decoded?.protocolVersion, kSpaceVoiceSessionProtocolVersion);
    expect(decoded?.canonicalBytes(), signed.canonicalBytes());

    expect(
      GroupCallSignal(
        groupId: _id(8),
        callId: 'missing-channel',
        author: owner,
        membershipEpoch: 2,
        type: GroupCallSignalType.announce,
        media: const CallMedia(audio: true),
        sentAtMs: 123456,
        nonce: '00112233445566778899aabb',
        protocolVersion: kSpaceVoiceSessionProtocolVersion,
        signature: Uint8List(0),
        authorPubKey: Uint8List(0),
      ).isStructurallyValid,
      isFalse,
    );
  });

  test(
    'restricted voice-session v3 binds channel epoch and uses channel AEAD',
    () async {
      final spaceId = _id(8);
      final channelId = _id(7);
      final channelKey = Uint8List.fromList(
        List<int>.generate(32, (index) => index),
      );
      final unsigned = GroupCallSignal(
        groupId: spaceId,
        channelId: channelId,
        channelEpoch: 4,
        callId: 'protected-voice-session',
        author: owner,
        membershipEpoch: 9,
        type: GroupCallSignalType.announce,
        media: const CallMedia(audio: true),
        sentAtMs: 123456,
        nonce: '00112233445566778899aabb',
        protocolVersion: kProtectedSpaceVoiceSessionProtocolVersion,
        signature: Uint8List(0),
        authorPubKey: Uint8List(0),
      );
      final signed = _Signer(owner).signCallSignal(unsigned);
      final decoded = GroupCallSignal.tryDecode(signed.encode());
      expect(decoded?.channelId, channelId);
      expect(decoded?.channelEpoch, 4);
      expect(decoded?.canonicalBytes(), signed.canonicalBytes());

      final clear = Uint8List.fromList(utf8.encode(signed.encode()));
      final payload = await encryptSpaceChannelCallPayload(
        spaceId: spaceId,
        channelId: channelId,
        channelEpoch: 4,
        author: owner,
        clearText: clear,
        channelKey: channelKey,
        random: Random(11),
      );
      final frame = GroupCallWireFrame(
        groupId: spaceId,
        channelId: channelId,
        channelEpoch: 4,
        payload: payload,
      );
      final frameJson = frame.encode();
      expect(frameJson, isNot(contains('protected-voice-session')));
      expect(frameJson, isNot(contains('announce')));
      final decodedFrame = GroupCallWireFrame.tryDecode(frameJson);
      expect(decodedFrame?.isChannelEncrypted, isTrue);
      expect(decodedFrame?.membershipEpoch, isNull);
      expect(decodedFrame?.channelId, channelId);
      expect(decodedFrame?.channelEpoch, 4);
      final opened = await decryptSpaceChannelCallPayload(
        spaceId: spaceId,
        channelId: channelId,
        channelEpoch: 4,
        author: owner,
        payload: payload,
        channelKey: channelKey,
      );
      expect(
        GroupCallSignal.tryDecode(utf8.decode(opened))?.callId,
        'protected-voice-session',
      );
      opened.fillRange(0, opened.length, 0);
      clear.fillRange(0, clear.length, 0);

      await expectLater(
        decryptSpaceChannelCallPayload(
          spaceId: spaceId,
          channelId: _id(6),
          channelEpoch: 4,
          author: owner,
          payload: payload,
          channelKey: channelKey,
        ),
        throwsFormatException,
      );
      final mixedFrame = jsonDecode(frameJson) as Map<String, dynamic>
        ..['e'] = 9;
      expect(GroupCallWireFrame.tryDecode(jsonEncode(mixedFrame)), isNull);
      expect(
        GroupCallSignal(
          groupId: spaceId,
          channelId: channelId,
          callId: 'missing-channel-epoch',
          author: owner,
          membershipEpoch: 9,
          type: GroupCallSignalType.announce,
          media: const CallMedia(audio: true),
          sentAtMs: 123456,
          nonce: '00112233445566778899aabb',
          protocolVersion: kProtectedSpaceVoiceSessionProtocolVersion,
          signature: Uint8List(0),
          authorPubKey: Uint8List(0),
        ).isStructurallyValid,
        isFalse,
      );
    },
  );

  test('Space voice session starts only in an active voice channel', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final groups = GroupService(
      storage,
      _Signer(owner),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendGroupCallFrame: (_, _, _, {canPublish}) async {},
    );
    final spaceId = await groups.createSpace('Voice Space');
    final textChannel = (await groups.channelsOf(spaceId)).single.channelId;
    final voiceChannel = await groups.createChannel(
      spaceId,
      name: 'Town hall',
      kind: SpaceChannelKind.voice,
    );
    expect(voiceChannel, isNotNull);

    final calls = GroupCallService(groups)..start();
    addTearDown(calls.dispose);
    expect(
      await calls.startCall(
        spaceId,
        const CallMedia(audio: true),
        channelId: textChannel,
      ),
      isFalse,
    );
    expect(
      await calls.startCall(
        spaceId,
        const CallMedia(audio: true),
        channelId: _id(99),
      ),
      isFalse,
    );
    expect(
      await calls.startCall(
        spaceId,
        const CallMedia(audio: true),
        channelId: voiceChannel,
      ),
      isTrue,
    );
    expect(calls.current?.channelId, voiceChannel);
    await calls.leave();

    expect(
      await groups.setChannelArchived(spaceId, voiceChannel!, true),
      isTrue,
    );
    expect(
      await calls.startCall(
        spaceId,
        const CallMedia(audio: true),
        channelId: voiceChannel,
      ),
      isFalse,
    );
  });

  test(
    'restricted voice uses channel fanout and ACL rotation tears media down',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      final carolStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await bobStorage.open(password: 'pw', createIfMissing: true);
      await carolStorage.open(password: 'pw', createIfMissing: true);
      late GroupService ownerGroups;
      late GroupService bobGroups;
      late GroupService carolGroups;
      final ownerFrames =
          <({NodeId peer, GroupCallSignal signal, String json})>[];
      final bobFrames =
          <({NodeId peer, GroupCallSignal signal, String json})>[];
      final ownerAccepted = <bool>[];
      ownerGroups = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          ownerFrames.add((peer: peer, signal: signal, json: json));
          if (peer == bob) {
            await bobGroups.ingestGroupCallFrame(owner, json);
          } else if (peer == carol) {
            await carolGroups.ingestGroupCallFrame(owner, json);
          }
        },
      );
      final spaceId = await ownerGroups.createSpace('Protected voice');
      expect(
        await ownerGroups.addControlOp(
          spaceId,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );
      expect(
        await ownerGroups.addControlOp(
          spaceId,
          ControlOp.addMember,
          target: carol,
          role: GroupRole.member,
        ),
        isTrue,
      );
      final voiceChannel = await ownerGroups.createChannel(
        spaceId,
        name: 'Core voice',
        kind: SpaceChannelKind.voice,
        access: SpaceChannelAccess.restricted,
        members: [bob],
      );
      expect(voiceChannel, isNotNull);

      bobGroups = GroupService(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          bobFrames.add((peer: peer, signal: signal, json: json));
          if (peer == owner) {
            ownerAccepted.add(
              await ownerGroups.ingestGroupCallFrame(bob, json),
            );
          }
        },
      );
      carolGroups = GroupService(
        carolStorage,
        _Signer(carol),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (_, _, _, {canPublish}) async {},
      );
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(spaceId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );
      expect(
        await carolGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(spaceId))!,
            recipient: carol,
          ),
        ),
        isTrue,
      );
      expect(
        (await bobGroups.channelsOf(spaceId)).map((entry) => entry.channelId),
        contains(voiceChannel),
      );
      expect(
        (await carolGroups.channelsOf(spaceId)).map((entry) => entry.channelId),
        isNot(contains(voiceChannel)),
      );

      final ownerMedia = _Media();
      final bobMedia = _Media();
      final carolMedia = _Media();
      final ownerCalls = GroupCallService(
        ownerGroups,
        media: ownerMedia,
        channelEpochReannounceDelays: const [Duration(milliseconds: 300)],
      )..start();
      final bobCalls = GroupCallService(bobGroups, media: bobMedia)..start();
      final carolCalls = GroupCallService(carolGroups, media: carolMedia)
        ..start();
      addTearDown(ownerCalls.dispose);
      addTearDown(bobCalls.dispose);
      addTearDown(carolCalls.dispose);
      addTearDown(ownerGroups.dispose);
      addTearDown(bobGroups.dispose);
      addTearDown(carolGroups.dispose);

      expect(
        await ownerCalls.startCall(
          spaceId,
          const CallMedia(audio: true),
          channelId: voiceChannel,
        ),
        isTrue,
      );
      await pumpEventQueue();
      expect(ownerFrames.map((entry) => entry.peer), [bob]);
      expect(bobCalls.current?.status, GroupCallStatus.ringing);
      expect(carolCalls.current, isNull);
      final firstFrame = GroupCallWireFrame.tryDecode(ownerFrames.single.json);
      expect(firstFrame?.isChannelEncrypted, isTrue);
      expect(firstFrame?.channelId, voiceChannel);
      expect(firstFrame?.channelEpoch, 1);
      expect(
        ownerFrames.single.json,
        isNot(contains(ownerCalls.current!.callId)),
      );
      expect(
        ownerFrames.single.signal.protocolVersion,
        kProtectedSpaceVoiceSessionProtocolVersion,
      );
      expect(ownerFrames.single.signal.channelEpoch, 1);

      expect(await bobCalls.join(), isTrue);
      await pumpEventQueue();
      expect(ownerAccepted.last, isTrue);
      expect(ownerCalls.current?.participants.keys, contains(bob.hex));
      expect(ownerCalls.current?.channelEpoch, 1);

      expect(
        await ownerGroups.setChannelMembers(spaceId, voiceChannel!, [carol]),
        isTrue,
      );
      await pumpEventQueue();
      expect(ownerCalls.current?.channelEpoch, 2);
      expect(ownerCalls.current?.participants.keys, [owner.hex]);
      expect(ownerMedia.latest?.participants.keys, [owner.hex]);
      expect(ownerFrames.last.peer, carol);
      expect(ownerFrames.last.signal.channelEpoch, 2);

      // Bob has not seen the rotation yet and can still mint an epoch-1 frame;
      // the authoritative owner rejects it before it reaches the call FSM.
      expect(
        await bobGroups.broadcastGroupCallSignal(
          spaceId,
          channelId: voiceChannel,
          callId: bobCalls.current!.callId,
          type: GroupCallSignalType.heartbeat,
          media: const CallMedia(audio: true),
        ),
        isNotNull,
      );
      expect(ownerAccepted.last, isFalse);
      expect(bobFrames.last.signal.channelEpoch, 1);

      final rotated = (await ownerGroups.load(spaceId))!;
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(rotated, recipient: bob),
        ),
        isTrue,
      );
      expect(
        await carolGroups.ingestSnapshot(
          ownerGroups.snapshotJson(rotated, recipient: carol),
        ),
        isTrue,
      );
      await pumpEventQueue();
      expect(bobCalls.current?.status, GroupCallStatus.ended);
      expect(bobMedia.stops, greaterThanOrEqualTo(1));
      expect(
        (await bobGroups.channelsOf(spaceId)).map((entry) => entry.channelId),
        isNot(contains(voiceChannel)),
      );
      expect(
        (await carolGroups.channelsOf(spaceId)).map((entry) => entry.channelId),
        contains(voiceChannel),
      );

      // The channel-epoch re-ring rides a real 300 ms one-shot Timer; poll for
      // it rather than sleeping a hair over 300 ms, which races under parallel
      // test load (the timer can miss a fixed 350 ms window on a busy machine).
      //
      // The bound is 10 s rather than the 2 s it was, because 2 s was still not
      // enough: this assertion is the one test that reddened the v0.12.0 tag on
      // a two-core CI runner, with an EMPTY frame list — the timer had simply
      // not fired yet. Waiting longer cannot hide a regression: a re-ring that
      // never happens still fails, just ten seconds later, and the assertion
      // below is unchanged. The loop exits on the first frame, so a healthy run
      // pays nothing for the larger ceiling.
      final before = ownerFrames.length;
      for (var i = 0; i < 200 && ownerFrames.length == before; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await pumpEventQueue();
      }
      expect(ownerFrames.skip(before).map((entry) => entry.peer), [carol]);
      expect(carolCalls.current?.status, GroupCallStatus.ringing);
      expect(carolCalls.current?.channelEpoch, 2);
    },
  );

  test('signed Space voice restriction prevents starting a session', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final ownerGroups = GroupService(
      storage,
      _Signer(owner),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendGroupCallFrame: (_, _, _, {canPublish}) async {},
    );
    final spaceId = await ownerGroups.createSpace('Quiet room');
    final voiceChannel = await ownerGroups.createChannel(
      spaceId,
      name: 'Town hall',
      kind: SpaceChannelKind.voice,
    );
    expect(voiceChannel, isNotNull);
    expect(
      await ownerGroups.addControlOp(
        spaceId,
        ControlOp.addMember,
        target: bob,
        role: GroupRole.member,
      ),
      isTrue,
    );
    expect(
      await ownerGroups.moderateSpace(
        spaceId,
        kind: SpaceModerationKind.restrictVoice,
        target: bob,
        scope: SpaceModerationScope.voice,
        reason: 'voice cool-down',
      ),
      isNotNull,
    );

    final bobGroups = GroupService(
      storage,
      _Signer(bob),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendGroupCallFrame: (_, _, _, {canPublish}) async {},
    );
    final bobCalls = GroupCallService(bobGroups)..start();
    addTearDown(bobCalls.dispose);
    addTearDown(ownerGroups.dispose);
    addTearDown(bobGroups.dispose);
    expect(
      await bobCalls.startCall(
        spaceId,
        const CallMedia(audio: true),
        channelId: voiceChannel,
      ),
      isFalse,
    );
  });

  test(
    'group-call AEAD binds gid, epoch and authenticated transport author',
    () async {
      final key = Uint8List.fromList(List.generate(32, (index) => index));
      final clear = Uint8List.fromList(utf8.encode('signed signal'));
      final payload = await encryptGroupCallPayload(
        groupId: _id(8),
        membershipEpoch: 3,
        author: owner,
        clearText: clear,
        epochKey: key,
        random: Random(7),
      );
      final opened = await decryptGroupCallPayload(
        groupId: _id(8),
        membershipEpoch: 3,
        author: owner,
        payload: payload,
        epochKey: key,
      );
      expect(utf8.decode(opened), 'signed signal');
      opened.fillRange(0, opened.length, 0);
      await expectLater(
        decryptGroupCallPayload(
          groupId: _id(8),
          membershipEpoch: 3,
          author: stranger,
          payload: payload,
          epochKey: key,
        ),
        throwsFormatException,
      );
      await expectLater(
        decryptGroupCallPayload(
          groupId: _id(8),
          membershipEpoch: 4,
          author: owner,
          payload: payload,
          epochKey: key,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'ephemeral signal is ciphertext-only, replay-safe and current-member gated',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      final ownerFrames =
          <({NodeId peer, GroupCallSignal signal, String json})>[];
      final ownerService = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          ownerFrames.add((peer: peer, signal: signal, json: json));
        },
      );
      final groupId = await ownerService.createGroup('Calls');
      expect(
        await ownerService.addControlOp(
          groupId,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );

      final bobStorage = FakeHvContainer().storage();
      await bobStorage.open(password: 'pw', createIfMissing: true);
      final bobFrames =
          <({NodeId peer, GroupCallSignal signal, String json})>[];
      final bobService = GroupService(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          bobFrames.add((peer: peer, signal: signal, json: json));
        },
      );
      final ownerBundle = (await ownerService.load(groupId))!;
      expect(
        await bobService.ingestSnapshot(
          ownerService.snapshotJson(ownerBundle, recipient: bob),
        ),
        isTrue,
      );

      final incoming = bobService.groupCallIncoming.first;
      final sent = await ownerService.broadcastGroupCallSignal(
        groupId,
        callId: 'private-call-id',
        type: GroupCallSignalType.announce,
        media: const CallMedia(audio: true, video: true),
      );
      expect(sent, isNotNull);
      expect(ownerFrames, hasLength(1));
      expect(ownerFrames.single.peer, bob);
      expect(ownerFrames.single.json, isNot(contains('private-call-id')));
      expect(ownerFrames.single.json, isNot(contains('announce')));
      expect(
        await bobService.ingestGroupCallFrame(owner, ownerFrames.single.json),
        isTrue,
      );
      expect((await incoming).callId, 'private-call-id');
      expect(
        await bobService.ingestGroupCallFrame(owner, ownerFrames.single.json),
        isFalse,
      );
      expect(
        await bobService.ingestGroupCallFrame(
          stranger,
          ownerFrames.single.json,
        ),
        isFalse,
      );

      expect(
        await bobService.broadcastGroupCallSignal(
          groupId,
          callId: 'private-call-id',
          type: GroupCallSignalType.join,
          media: const CallMedia(audio: true, video: true),
        ),
        isNotNull,
      );
      expect(bobFrames, hasLength(1));
      final ownerIncoming = ownerService.groupCallIncoming.first;
      expect(
        await ownerService.ingestGroupCallFrame(bob, bobFrames.single.json),
        isTrue,
      );
      expect((await ownerIncoming).type, GroupCallSignalType.join);

      expect(
        await ownerService.addControlOp(
          groupId,
          ControlOp.removeMember,
          target: bob,
        ),
        isTrue,
      );
      // Bob's stale local view can still mint epoch-2 ciphertext, but the
      // authoritative current fold rejects it silently after removal.
      expect(
        await bobService.broadcastGroupCallSignal(
          groupId,
          callId: 'private-call-id',
          type: GroupCallSignalType.heartbeat,
        ),
        isNotNull,
      );
      expect(bobFrames, hasLength(2));
      expect(
        await ownerService.ingestGroupCallFrame(bob, bobFrames.last.json),
        isFalse,
      );
      final before = ownerFrames.length;
      expect(
        await ownerService.broadcastGroupCallSignal(
          groupId,
          callId: 'owner-only',
          type: GroupCallSignalType.announce,
          media: const CallMedia(audio: true),
        ),
        isNotNull,
      );
      expect(ownerFrames, hasLength(before));

      final persisted = utf8.decode(
        (await ownerStorage.loadFile('group:${groupId.hex}'))!,
      );
      expect(persisted, isNot(contains('private-call-id')));
    },
  );

  test(
    'join defers while admission is unavailable instead of ending the room',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await bobStorage.open(password: 'pw', createIfMissing: true);
      late GroupService ownerGroups;
      late _GateableAdmissionGroups bobGroups;
      ownerGroups = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (peer == bob) await bobGroups.ingestGroupCallFrame(owner, json);
        },
      );
      final groupId = await ownerGroups.createGroup('Deferred room');
      await ownerGroups.addControlOp(
        groupId,
        ControlOp.addMember,
        target: bob,
        role: GroupRole.member,
      );
      bobGroups = _GateableAdmissionGroups(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (peer == owner) await ownerGroups.ingestGroupCallFrame(bob, json);
        },
      );
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(groupId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );

      final ownerCalls = GroupCallService(ownerGroups, media: _Media())
        ..start();
      final bobCalls = GroupCallService(bobGroups, media: _Media())..start();
      addTearDown(ownerCalls.dispose);
      addTearDown(bobCalls.dispose);

      expect(
        await ownerCalls.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      await pumpEventQueue();
      expect(bobCalls.current?.status, GroupCallStatus.ringing);

      // The (possibly rotated) admission has not arrived yet: joining must
      // fail SOFT — the room keeps ringing so a later retry can succeed.
      // Pre-fix this ended the room ("join → ended" on the live stand).
      bobGroups.admissionAvailable = false;
      expect(await bobCalls.join(), isFalse);
      expect(bobCalls.current?.status, GroupCallStatus.ringing);

      bobGroups.admissionAvailable = true;
      expect(await bobCalls.join(), isTrue);
      await pumpEventQueue();
      expect(bobCalls.current?.status, GroupCallStatus.active);
    },
  );

  test(
    'posture survives clock rollback, late frames and a publisher restart',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await bobStorage.open(password: 'pw', createIfMissing: true);
      final reference = DateTime.now();
      var bobWall = reference.add(const Duration(days: 3650));
      var holdHeartbeat = false;
      String? heldHeartbeat;
      late GroupService ownerGroups;
      late GroupService bobGroups;
      ownerGroups = GroupService(
        ownerStorage,
        _Signer(owner),
        now: () => reference,
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (peer == bob) await bobGroups.ingestGroupCallFrame(owner, json);
        },
      );
      final groupId = await ownerGroups.createGroup('Rejoin room');
      await ownerGroups.addControlOp(
        groupId,
        ControlOp.addMember,
        target: bob,
        role: GroupRole.member,
      );
      GroupService openBob() => GroupService(
        bobStorage,
        _Signer(bob),
        now: () => bobWall,
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (holdHeartbeat && signal.type == GroupCallSignalType.heartbeat) {
            heldHeartbeat = json;
            return;
          }
          if (peer == owner) await ownerGroups.ingestGroupCallFrame(bob, json);
        },
      );
      bobGroups = openBob();
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(groupId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );

      final ownerMedia = _Media();
      final bobMedia = _Media();
      final ownerCalls = GroupCallService(ownerGroups, media: ownerMedia)
        ..start();
      final bobCalls = GroupCallService(bobGroups, media: bobMedia)..start();
      addTearDown(ownerGroups.dispose);
      addTearDown(() => bobGroups.dispose());
      addTearDown(ownerCalls.dispose);
      addTearDown(bobCalls.dispose);

      expect(
        await ownerCalls.startCall(groupId, const CallMedia(audio: true, video: true)),
        isTrue,
      );
      await pumpEventQueue();
      expect(bobCalls.current?.status, GroupCallStatus.ringing);

      // First join must NOT invalidate anything — there is no stale channel.
      expect(await bobCalls.join(), isTrue);
      await pumpEventQueue();
      expect(
        ownerCalls.current?.participants.keys,
        containsAll([owner.hex, bob.hex]),
      );
      expect(ownerMedia.invalidated, isEmpty);

      final callId = bobCalls.current!.callId;
      Future<void> queueHeartbeat() async {
        holdHeartbeat = true;
        expect(await bobGroups.broadcastGroupCallSignal(
          groupId,
          callId: callId,
          type: GroupCallSignalType.heartbeat,
          media: const CallMedia(audio: true, video: true),
        ), isNotNull);
        holdHeartbeat = false;
      }

      await queueHeartbeat();
      bobWall = reference.subtract(const Duration(days: 3650));
      await bobCalls.setMicEnabled(false);
      await bobCalls.setCameraEnabled(false);
      await pumpEventQueue();
      expect(ownerCalls.current?.participants[bob.hex]?.media.audio, isFalse);
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isFalse);

      final delayed = ownerGroups.groupCallIncoming.firstWhere(
        (signal) => signal.type == GroupCallSignalType.heartbeat,
      );
      expect(await ownerGroups.ingestGroupCallFrame(bob, heldHeartbeat!), isFalse);
      await delayed.timeout(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(ownerCalls.current?.participants[bob.hex]?.media.audio, isFalse);
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isFalse);

      // The restarted publisher starts a new sequence even with a calendar
      // date inside the legacy freshness window.
      bobWall = reference;
      await queueHeartbeat();
      await bobCalls.dispose();
      await bobGroups.dispose();
      bobGroups = openBob();
      expect(
        await bobGroups.broadcastGroupCallSignal(
          groupId,
          callId: callId,
          type: GroupCallSignalType.join,
          media: const CallMedia(audio: true),
        ),
        isNotNull,
      );
      await pumpEventQueue();
      expect(ownerMedia.invalidated, [bob]);
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isFalse);
      expect(await ownerGroups.ingestGroupCallFrame(bob, heldHeartbeat!), isFalse);
      await pumpEventQueue();
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isFalse);
      // The following roster sync re-dials: media update ran after the join.
      expect(ownerMedia.updates, greaterThanOrEqualTo(2));
    },
  );

  test(
    'N-party FSM rings, joins, syncs media and honors admin end + revoke',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final bobStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await bobStorage.open(password: 'pw', createIfMissing: true);
      late GroupService ownerGroups;
      late GroupService bobGroups;
      final bobSignals = <GroupCallSignal>[];
      var elapsed = DateTime.utc(2026);
      final durableRefresh = Completer<void>();
      ownerGroups = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          if (peer == bob) await bobGroups.ingestGroupCallFrame(owner, json);
        },
      );
      final groupId = await ownerGroups.createGroup('Live room');
      await ownerGroups.addControlOp(
        groupId,
        ControlOp.addMember,
        target: bob,
        role: GroupRole.member,
      );
      bobGroups = GroupService(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (peer, signal, json, {canPublish}) async {
          bobSignals.add(signal);
          if (signal.type == GroupCallSignalType.announce &&
              !signal.liveRefresh &&
              !durableRefresh.isCompleted) {
            durableRefresh.complete();
          }
          if (peer == owner) await ownerGroups.ingestGroupCallFrame(bob, json);
        },
      );
      expect(
        await bobGroups.ingestSnapshot(
          ownerGroups.snapshotJson(
            (await ownerGroups.load(groupId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );

      final ownerMedia = _Media();
      final bobMedia = _Media();
      final ownerCalls = GroupCallService(ownerGroups, media: ownerMedia)
        ..start();
      final bobCalls = GroupCallService(
        bobGroups,
        media: bobMedia,
        elapsedNow: () => elapsed,
        heartbeatInterval: const Duration(milliseconds: 10),
        reannounceInterval: const Duration(milliseconds: 25),
      )..start();
      addTearDown(ownerCalls.dispose);
      addTearDown(bobCalls.dispose);

      expect(
        await ownerCalls.startCall(
          groupId,
          const CallMedia(audio: true, video: true),
        ),
        isTrue,
      );
      await pumpEventQueue();
      expect(ownerCalls.current?.status, GroupCallStatus.active);
      expect(ownerMedia.starts, 1);
      expect(bobCalls.current?.status, GroupCallStatus.ringing);
      expect(bobCalls.current?.initiator, owner);

      expect(await bobCalls.join(), isTrue);
      await pumpEventQueue();
      expect(bobCalls.current?.status, GroupCallStatus.active);
      expect(
        ownerCalls.current?.participants.keys,
        containsAll([owner.hex, bob.hex]),
      );
      expect(ownerMedia.updates, greaterThanOrEqualTo(1));

      await bobCalls.setMicEnabled(false);
      await bobCalls.setCameraEnabled(false);
      await pumpEventQueue();
      expect(bobCalls.current?.micOn, isFalse);
      expect(bobCalls.current?.participants[bob.hex]?.media.audio, isFalse);
      expect(bobCalls.current?.participants[bob.hex]?.media.video, isFalse);
      expect(ownerCalls.current?.participants[bob.hex]?.media.audio, isFalse);
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isFalse);

      // Renegotiate is live-only and can be lost. Periodic heartbeat and
      // reannounce must repeat the CURRENT posture, not restore the room's
      // original audio+video capabilities. Short injected intervals make this
      // a fast deterministic regression for the physical-iPhone failure.
      final afterToggle = bobSignals.length;
      await Future<void>.delayed(const Duration(milliseconds: 45));
      await pumpEventQueue();
      final recoverySignals = bobSignals
          .skip(afterToggle)
          .where(
            (signal) =>
                signal.type == GroupCallSignalType.heartbeat ||
                signal.type == GroupCallSignalType.announce,
          );
      expect(recoverySignals, isNotEmpty);
      final recoveryHeartbeats = recoverySignals.where(
        (signal) => signal.type == GroupCallSignalType.heartbeat,
      );
      final recoveryAnnounces = recoverySignals.where(
        (signal) => signal.type == GroupCallSignalType.announce,
      );
      expect(recoveryHeartbeats, isNotEmpty);
      expect(
        recoveryHeartbeats.every(
          (signal) =>
              signal.media?.audio == false && signal.media?.video == false,
        ),
        isTrue,
      );
      expect(recoveryAnnounces, isNotEmpty);
      expect(recoveryAnnounces.every((s) => s.liveRefresh), isTrue);
      expect(
        recoveryAnnounces.every(
          (signal) =>
              signal.media?.audio == true && signal.media?.video == true,
        ),
        isTrue,
      );
      expect(ownerCalls.current?.participants[bob.hex]?.media.audio, isFalse);
      expect(ownerCalls.current?.participants[bob.hex]?.media.video, isFalse);

      // At the exact liveness boundary the peer is still on the roster,
      // but its old presence no longer justifies skipping durable delivery.
      expect(durableRefresh.isCompleted, isFalse);
      elapsed = elapsed.add(kGroupCallLivenessTimeout);
      await durableRefresh.future.timeout(const Duration(seconds: 2));
      expect(bobCalls.current!.isJoined(owner), isTrue);
      await pumpEventQueue();

      // A plain member cannot terminate the room for everyone.
      expect(await bobCalls.endForEveryone(), isFalse);
      final endedCallId = ownerCalls.current!.callId;
      expect(await ownerCalls.endForEveryone(), isTrue);
      await pumpEventQueue();
      expect(ownerCalls.current?.status, GroupCallStatus.ended);
      expect(bobCalls.current?.status, GroupCallStatus.ended);
      expect(ownerMedia.stops, greaterThanOrEqualTo(1));
      expect(bobMedia.stops, greaterThanOrEqualTo(1));

      // A delayed durable periodic announce must not ring a room again after
      // its admin end. This happened on the four-device physical-iPhone run.
      expect(
        await ownerGroups.broadcastGroupCallSignal(
          groupId,
          callId: endedCallId,
          type: GroupCallSignalType.announce,
          media: const CallMedia(audio: true, video: true),
        ),
        isNotNull,
      );
      await pumpEventQueue();
      expect(bobCalls.current?.callId, endedCallId);
      expect(bobCalls.current?.status, GroupCallStatus.ended);

      // The same protection must work when durable end arrives before the
      // first announce for a room (different relay/outbox ordering).
      const reorderedCallId = 'end-before-announce';
      expect(
        await ownerGroups.broadcastGroupCallSignal(
          groupId,
          callId: reorderedCallId,
          type: GroupCallSignalType.end,
          reason: CallEndReason.hangup,
        ),
        isNotNull,
      );
      expect(
        await ownerGroups.broadcastGroupCallSignal(
          groupId,
          callId: reorderedCallId,
          type: GroupCallSignalType.announce,
          media: const CallMedia(audio: true),
        ),
        isNotNull,
      );
      await pumpEventQueue();
      expect(bobCalls.current?.callId, endedCallId);
      expect(bobCalls.current?.status, GroupCallStatus.ended);

      // A fresh room drops a participant from the authoritative projection as
      // soon as the group control fold revokes them; no call signal is required.
      expect(
        await ownerCalls.startCall(groupId, const CallMedia(audio: true)),
        isTrue,
      );
      await pumpEventQueue();
      expect(ownerCalls.current?.micOn, isTrue);
      expect(ownerCalls.current?.cameraOn, isFalse);
      expect(ownerCalls.current?.screenOn, isFalse);
      expect(await bobCalls.join(), isTrue);
      await pumpEventQueue();
      expect(ownerCalls.current?.participants, hasLength(2));
      expect(
        await ownerGroups.addControlOp(
          groupId,
          ControlOp.removeMember,
          target: bob,
        ),
        isTrue,
      );
      await pumpEventQueue();
      expect(ownerCalls.current?.participants.keys, [owner.hex]);
      expect(ownerMedia.latest?.participants.keys, [owner.hex]);

      await ownerCalls.leave();
      expect(
        await ownerCalls.startCall(
          groupId,
          const CallMedia(audio: true, video: true, screen: true),
        ),
        isTrue,
      );
      await pumpEventQueue();
      expect(ownerCalls.current?.micOn, isTrue);
      expect(ownerCalls.current?.cameraOn, isFalse);
      expect(ownerCalls.current?.screenOn, isTrue);
      expect(await ownerCalls.listScreens(), ownerMedia.screens);
      expect(await ownerCalls.selectScreen('display-2'), isTrue);
      expect(ownerMedia.selectedScreenId, 'display-2');
      expect(await ownerCalls.selectScreen('missing'), isFalse);

      ownerMedia.screenStops.add(null);
      await pumpEventQueue();
      expect(
        ownerCalls.current?.screenOn,
        isFalse,
        reason: 'an OS-revoked projection is folded into room state',
      );
    },
  );

  test(
    'every member of a room reaches the same media secret, outsiders none',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      final ownerService = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (_, _, _, {canPublish}) async {},
      );
      final groupId = await ownerService.createGroup('Room media');
      expect(
        await ownerService.addControlOp(
          groupId,
          ControlOp.addMember,
          target: bob,
          role: GroupRole.member,
        ),
        isTrue,
      );

      final bobStorage = FakeHvContainer().storage();
      await bobStorage.open(password: 'pw', createIfMissing: true);
      final bobService = GroupService(
        bobStorage,
        _Signer(bob),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (_, _, _, {canPublish}) async {},
      );
      expect(
        await bobService.ingestSnapshot(
          ownerService.snapshotJson(
            (await ownerService.load(groupId))!,
            recipient: bob,
          ),
        ),
        isTrue,
      );

      final epoch = (await ownerService.stateOf(groupId))!.epoch;
      final ownerSecret = await ownerService.groupCallMediaSecret(
        groupId: groupId,
        membershipEpoch: epoch,
        callId: 'room-1',
      );
      final bobSecret = await bobService.groupCallMediaSecret(
        groupId: groupId,
        membershipEpoch: epoch,
        callId: 'room-1',
      );

      expect(ownerSecret, isNotNull);
      expect(ownerSecret, hasLength(32));
      expect(ownerSecret!.any((byte) => byte != 0), isTrue);
      expect(
        bobSecret,
        ownerSecret,
        reason:
            'two members that reach different room secrets cannot open '
            "each other's media cells at all",
      );

      // …and the per-pair keys hanging off it are mirror images, so each end
      // opens exactly what the other sealed.
      final fromOwner = deriveGroupCallMediaKeys(
        roomSecret: ownerSecret,
        localNode: owner,
        peerNode: bob,
      );
      final fromBob = deriveGroupCallMediaKeys(
        roomSecret: bobSecret!,
        localNode: bob,
        peerNode: owner,
      );
      expect(fromOwner.txKey, fromBob.rxKey);
      expect(fromOwner.rxKey, fromBob.txKey);

      expect(
        await ownerService.groupCallMediaSecret(
          groupId: groupId,
          membershipEpoch: epoch,
          callId: 'room-2',
        ),
        isNot(ownerSecret),
        reason: 'a second room in the same epoch must not reuse the cells',
      );

      final strangerStorage = FakeHvContainer().storage();
      await strangerStorage.open(password: 'pw', createIfMissing: true);
      final strangerService = GroupService(
        strangerStorage,
        _Signer(stranger),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendGroupCallFrame: (_, _, _, {canPublish}) async {},
      );
      expect(
        await strangerService.groupCallMediaSecret(
          groupId: groupId,
          membershipEpoch: epoch,
          callId: 'room-1',
        ),
        isNull,
        reason: 'a non-member holds no epoch key, so it can seal nothing',
      );
    },
  );
}
