import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart' show VeilException;
import 'package:xveil/data/transport/veil_transport.dart'
    show NetworkAttachment;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/call_service.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service.dart' show GroupService;
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/veil_group_call_media.dart';

import 'isolated_chat.dart';
import 'mesh_call_media.dart';
import 'mesh_room_engine.dart';

export 'mesh_call_media.dart' show MeshCallMedia;

GroupCallService _roomCalls(
  IsolatedChatStand stand,
  GroupService groups,
  VeilFlutterTransport client,
  List<MeshRoomEngine> engines,
  Future<bool> Function(NodeId) allowDirect,
) {
  final (service, engine) = startMeshRoom(
    stand.lib,
    groups,
    client,
    allowDirect,
  );
  engines.add(engine);
  addTearDown(() async {
    await service.dispose();
    engine.releaseCallbacks();
  });
  return service;
}

// The native probe returns 1–3 for the Opus tones and 4–6 for
// the VP8 patterns. A local echo cannot satisfy the opposite side.
Future<void> _verifyEncodedPair(
  List<MeshCallMedia> pair,
  bool video,
  Future<void> Function(String, Future<bool> Function()) waitFor,
) async {
  if (codecProbe == null) return;
  expect(pair, hasLength(2));
  for (final m in pair) {
    m.decoded.clear();
  }
  await Future.wait([
    for (final (side, m) in pair.indexed) m.sendBurst(side, video),
  ]);
  await waitFor(
    video ? 'decoded Opus and VP8' : 'decoded Opus',
    () async => pair.indexed.every(
      (entry) => entry.$2.decodedFrom(1 - entry.$1, video),
    ),
  );
}

final sustainCalls = Platform.environment['XV_SUSTAIN_CALLS'] == '1';

class _Delivery {
  _Delivery(this.label, this.start);
  final String label;
  final int start;
  final sent = <int>[];
  final received = <int>{};
  int duplicates = 0;
  int unexpected = 0;
  final delays = <int>[];

  void record(int seq, int now) {
    final index = seq - start - 1;
    if (index < 0 || index >= sent.length) {
      unexpected++;
    } else if (!received.add(seq)) {
      duplicates++;
    } else {
      delays.add(now - sent[index]);
    }
  }

  String get summary {
    final sorted = delays.toList()..sort();
    final p95 = sorted.isEmpty
        ? '-'
        : sorted[(sorted.length * 0.95).ceil() - 1];
    return '$label=${received.length}/${sent.length} dup=$duplicates '
        'unexpected=$unexpected p95=${p95}ms max=${sorted.lastOrNull ?? "-"}ms';
  }
}

// One synthetic frame per RTP packet. Compare sequence numbers only after
// validating the decoded tone or image, including its direction of travel.
Future<void> _sustain(
  List<MeshCallMedia> pair,
  bool video,
  List<CallService> calls,
) async {
  expect(codecProbe, isNotNull);
  final seconds = video ? 60 : 30;
  final watch = Stopwatch()..start();
  final streams = <int, _Delivery>{};
  var wrongSource = 0;
  for (final (side, sender) in pair.indexed) {
    streams[1 + side] = _Delivery('opus-$side', sender.audioSequence);
    if (video) {
      streams[4 + side] = _Delivery('vp8-$side', sender.videoSequence);
    }
    pair[1 - side].track = (kind, seq) {
      if (kind != 1 + side && !(video && kind == 4 + side)) {
        wrongSource++;
        return;
      }
      streams[kind]!.record(seq, watch.elapsedMilliseconds);
    };
  }
  void report() {
    stdout.writeln(
      'Sustained media t=${watch.elapsedMilliseconds}ms '
      '${streams.values.map((s) => s.summary).join(" ")} wrongSource=$wrongSource',
    );
  }

  try {
    await paceMeshMedia(watch, seconds, (tick) {
      for (final (side, sender) in pair.indexed) {
        streams[1 + side]!.sent.add(watch.elapsedMilliseconds);
        sender.sendEncoded(side, video: false);
        if (video && tick.isEven) {
          streams[4 + side]!.sent.add(watch.elapsedMilliseconds);
          sender.sendEncoded(side, video: true);
        }
      }
      if ((tick + 1) % 500 == 0) {
        report();
        for (final service in calls) {
          expect(service.current?.status, CallStatus.active);
          expect(service.current?.transport, CallTransportKind.p2p);
        }
      }
    });
    final deadline = watch.elapsedMilliseconds + 5000;
    while (watch.elapsedMilliseconds < deadline &&
        streams.values.any((s) => s.received.length < s.sent.length)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    report();
    expect(wrongSource, 0);
    for (final stream in streams.values) {
      expect(stream.unexpected, 0, reason: stream.summary);
      expect(stream.duplicates, 0, reason: stream.summary);
      expect(
        stream.received.length,
        stream.sent.length,
        reason: stream.summary,
      );
    }
  } finally {
    for (final media in pair) {
      media.track = null;
    }
  }
}

Future<void> exerciseDirectCalls(
  MeshCallMedia ma,
  MeshCallMedia mb,
  MessagingService left,
  MessagingService right,
  NodeId alice,
  NodeId bob,
  P2PEndpointService receiver,
  P2PEndpointService sender,
  bool Function() permitAlice,
  bool Function() permitBob,
  Future<void> Function(String, Future<bool> Function()) waitFor,
) async {
  final caller = CallService(
    left,
    media: ma,
    localAllowsP2P: (p) async => permitAlice() && p == bob,
    peerReachableForP2P: receiver.ensureReady,
  )..start();
  final callee = CallService(
    right,
    media: mb,
    localAllowsP2P: (p) async => permitBob() && p == alice,
    peerReachableForP2P: sender.ensureReady,
  )..start();
  addTearDown(() async {
    caller.dispose();
    callee.dispose();
    await ma.stop();
    await mb.stop();
  });
  for (final (from, to, destination, video) in [
    (caller, callee, bob, true),
    (callee, caller, alice, false),
  ]) {
    final kind = video ? 'video' : 'voice';
    final streams = CallMedia(audio: true, video: video);
    for (final media in [ma, mb]) {
      media.received.clear();
    }
    expect(
      await from.placeCall(destination, streams),
      CallSetupResult.submitted,
    );
    await waitFor(
      '$kind ringing',
      () async => to.current?.status == CallStatus.ringing,
    );
    expect(await to.accept(), CallSetupResult.submitted);
    await waitFor(
      'direct $kind call',
      () async =>
          from.current?.status == CallStatus.active &&
          to.current?.status == CallStatus.active,
    );
    for (final side in [from, to]) {
      expect(side.current!.media.audio, isTrue);
      expect(side.current!.media.video, video);
      expect(side.current!.transport, CallTransportKind.p2p);
    }
    for (final media in [ma, mb]) {
      expect(media.activeTransport, CallTransportKind.p2p);
      media.send(video: false);
      if (video) media.send(video: true);
    }
    await waitFor(
      'authenticated packets for $kind',
      () async => [ma, mb].every(
        (m) => m.received.contains(92) && (!video || m.received.contains(940)),
      ),
    );
    await _verifyEncodedPair([ma, mb], video, waitFor);
    if (sustainCalls) {
      await _sustain([ma, mb], video, [caller, callee]);
    }
    await from.hangup();
    await waitFor(
      'remote $kind hangup',
      () async =>
          from.current == null &&
          to.current == null &&
          ma.channel == null &&
          mb.channel == null,
    );
  }
}

Future<void> exerciseMeshRoom(
  IsolatedChatStand stand,
  NodeId gid,
  GroupService owner,
  GroupService member,
  VeilFlutterTransport a,
  VeilFlutterTransport b,
  Future<void> Function(String, Future<bool> Function()) waitFor, {
  bool video = false,
}) async {
  final engines = <MeshRoomEngine>[];
  var allowed = true;
  final x = _roomCalls(
    stand,
    owner,
    a,
    engines,
    (peer) async => allowed && peer == member.selfId,
  );
  final y = _roomCalls(
    stand,
    member,
    b,
    engines,
    (peer) async => allowed && peer == owner.selfId,
  );
  expect(await x.startCall(gid, CallMedia(audio: true, video: video)), isTrue);
  await waitFor(
    'room ringing',
    () async => y.current?.status == GroupCallStatus.ringing,
  );
  expect(y.current!.media.video, video);
  expect(await y.join(), isTrue);
  await waitFor('room direct channels', () async {
    expect(x.current, isNotNull);
    expect(y.current, isNotNull);
    return engines.every((e) => e.peers.length == 1);
  });
  final roomId = x.current!.callId;
  Future<void> packets(String stage, int size, {bool sendVideo = false}) async {
    // A repair JOIN may replace the channel during the first audio frame.
    // Exercise continuous RTP and require delivery on both current handles.
    final timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
      for (final engine in engines) {
        if (sendVideo && !engine.videoRunning) continue;
        engine.peers.values.singleOrNull?.send(
          video: sendVideo,
          audioSize: size,
          videoSize: size,
        );
      }
    });
    try {
      await waitFor(
        stage,
        () async => engines.every(
          (e) =>
              (e.peers.values.singleOrNull?.received
                      .where((n) => n == size)
                      .length ??
                  0) >=
              3,
        ),
      );
    } finally {
      timer.cancel();
    }
  }

  await packets('room authenticated audio', 92);
  if (video) await packets('room authenticated video', 940, sendVideo: true);
  await _verifyEncodedPair(
    [for (final e in engines) e.peers.values.single],
    video,
    waitFor,
  );
  // Keep the signaling session up but withdraw direct media on both ends.
  // This fixture accepts only direct handles and has no onion relay.
  allowed = false;
  await waitFor(
    'room direct permission revoked',
    () async => engines.every((e) => e.peers.isEmpty),
  );
  expect(x.current?.callId, roomId);
  expect(y.current?.callId, roomId);
  allowed = true;
  await waitFor(
    'room direct channels restored',
    () async => engines.every((e) => e.peers.length == 1),
  );
  await packets('room authenticated audio restored', 96);
  if (video) {
    await packets('room authenticated video restored', 948, sendVideo: true);
  }
  await _verifyEncodedPair(
    [for (final e in engines) e.peers.values.single],
    video,
    waitFor,
  );
  expect(x.current?.callId, roomId);
  expect(y.current?.callId, roomId);
  await y.leave();
  await waitFor(
    'room participant left',
    () async => engines.first.peers.isEmpty,
  );
  await x.leave();
  await x.dispose();
  await y.dispose();
}

Future<NodeId> exerciseGroupChat(
  GroupService owner,
  GroupService member,
  NodeId bob,
  Future<void> Function(String, Future<bool> Function()) waitFor,
) async {
  final gid = await owner.createGroup('Direct group');
  expect(
    await owner.addControlOp(
      gid,
      ControlOp.addMember,
      target: bob,
      role: GroupRole.member,
    ),
    isTrue,
  );
  await waitFor('group membership', () async => await member.load(gid) != null);
  expect(await owner.postMessage(gid, 'owner post'), isTrue);
  await waitFor(
    'group post',
    () async =>
        (await member.messagesOf(gid)).any((m) => m.body == 'owner post'),
  );
  expect(await member.postMessage(gid, 'member reply'), isTrue);
  await waitFor(
    'group reply',
    () async =>
        (await owner.messagesOf(gid)).any((m) => m.body == 'member reply'),
  );
  for (final service in [owner, member]) {
    expect(
      (await service.messagesOf(gid)).map((m) => m.body),
      unorderedEquals(['owner post', 'member reply']),
    );
  }
  return gid;
}

final soakRoom = sustainCalls && Platform.environment['XV_ROOM_SOAK'] == '1';
final _roomWriters = {
  'full': 0,
  'partial': 1,
  'restored': 2,
  if (soakRoom)
    for (var minute = 4; minute <= 30; minute++)
      'minute-$minute': (minute - 1) % 3,
};

// Drive chat traffic while media is live, including B → A while their
// direct media permission is off. Only the group log carries these posts.
Future<void> _roomPost(
  GroupService group,
  NodeId gid,
  List<NodeId> ids,
  int index,
  String stage,
  Stopwatch clock,
  int seconds, {
  int? author,
}) async {
  final writer = author ?? _roomWriters[stage]!;
  final body = 'During room $stage';
  await Future<void>.delayed(const Duration(seconds: 2));
  if (index == writer) {
    expect(await group.postMessage(gid, body), isTrue);
  }
  while (clock.elapsed.inSeconds < seconds) {
    final rows = await group.messagesOf(gid);
    final matches = rows.where((row) => row.body == body);
    if (matches.isNotEmpty) {
      expect(matches.single.author, ids[writer]);
      stdout.writeln('Room chat $index $stage verified writer=$writer');
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  fail('Missing room post at $index during $stage');
}

// Each process checks incoming sequence ranges independently. No clock
// synchronization or media data is exchanged through the test barrier.
Future<void> _sustainRoom({
  required MeshRoomEngine engine,
  required GroupService group,
  required NodeId gid,
  required List<NodeId> ids,
  required int index,
  required String stage,
  required Future<void> Function(String) barrier,
}) async {
  const seconds = 30;
  const audioCount = seconds * 50;
  const videoCount = seconds * 25;
  final base = switch (stage) {
    'full' => 10000,
    'partial' => 20000,
    'restored' => 30000,
    _ => throw ArgumentError(stage),
  };
  final links = Map.of(engine.peers);
  final received = <(int, int)>{};
  var invalid = 0;
  var duplicates = 0;
  final total = links.length * (audioCount + videoCount);
  for (final entry in links.entries) {
    final peer = ids.indexOf(entry.key);
    entry.value
      ..audioSequence = base
      ..videoSequence = base
      ..track = (kind, seq) {
        final count = kind == 1 + peer
            ? audioCount
            : kind == 4 + peer
            ? videoCount
            : 0;
        if (seq <= base || seq > base + count) {
          invalid++;
        } else if (!received.add((kind, seq))) {
          duplicates++;
        }
      };
  }
  try {
    await barrier('$stage-stream');
    final clock = Stopwatch()..start();
    await Future.wait([
      _roomPost(group, gid, ids, index, stage, clock, seconds),
      paceMeshMedia(clock, seconds, (tick) {
        if (engine.peers.length != links.length) {
          fail('Unexpected peer change at $stage');
        }
        for (final entry in links.entries) {
          if (!identical(entry.value, engine.peers[entry.key])) {
            fail('Channel replaced during $stage at tick $tick');
          }
          entry.value.sendEncoded(index, video: false);
          if (tick.isEven) entry.value.sendEncoded(index, video: true);
        }
      }),
    ]);
    await barrier('$stage-sent');
    final drain = Stopwatch()..start();
    while (received.length < total && drain.elapsedMilliseconds < 5000) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await barrier('$stage-drained');
    stdout.writeln(
      'Room $index $stage received=${received.length}/$total '
      'duplicates=$duplicates invalid=$invalid',
    );
    expect(invalid, 0);
    expect(duplicates, 0);
    expect(received.length, total);
  } finally {
    for (final link in links.values) {
      link.track = null;
    }
  }
}

/// Each participant has its own controller, policy, channels and IDs.
/// The barrier exchanges only progress between the three stand participants.
// Video gaps use the controller's actual delivery notifications. Audio
// interruptions come from WebRTC, whose counters are sampled once a second.
Future<void> _observeWebRtcPeer(
  VeilGroupCallMediaController media,
  NodeId peer,
  String label,
  Duration duration,
  bool Function() stillConnected,
) async {
  final frames = media.videoFrameFor(peer);
  final watch = Stopwatch()..start();
  var lastFrame = 0;
  var maxGap = 0;
  var count = 0;
  void sampleGap() {
    final gap = watch.elapsedMilliseconds - lastFrame;
    if (gap > maxGap) maxGap = gap;
  }

  void delivered() {
    if (frames.value == null) return;
    sampleGap();
    lastFrame = watch.elapsedMilliseconds;
    count++;
  }

  Map? receiver() =>
      (media.debugNativeStats['audio_receivers'] as Map?)?[peer.hex] as Map?;
  final start = receiver()!;
  var last = start;
  var maxAge = 0;
  var lastProgress = 0;
  var maxStall = 0;
  frames.addListener(delivered);
  try {
    while (watch.elapsed < duration) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!stillConnected()) fail('WebRTC $label lost active direct room');
      final now = watch.elapsedMilliseconds;
      final stall = now - lastProgress;
      if (stall > maxStall) maxStall = stall;
      final current = receiver();
      if (current == null) continue;
      final age = current['audio_rx_native_age_ms'] as int;
      if (age > maxAge) maxAge = age;
      if (current['audio_output_emitted_samples'] >
              last['audio_output_emitted_samples'] &&
          current['audio_rx_pkts'] > last['audio_rx_pkts']) {
        lastProgress = now;
        last = current;
      }
    }
    sampleGap();
    int delta(String key) => (last[key] as int) - (start[key] as int);
    stdout.writeln(
      'WebRTC window $label video=$count maxGapMs=$maxGap '
      'audio=${delta("audio_rx_pkts")} maxSampleAgeMs=$maxAge maxProgressGapMs=$maxStall '
      'interruptions=${delta("audio_interruption_count")} '
      'interruptedMs=${delta("audio_interruption_duration_ms")} '
      'concealed=${delta("audio_concealed_samples")} emitted=${delta("audio_output_emitted_samples")}',
    );
    expect(count, isPositive);
    expect(delta('audio_rx_pkts'), isPositive);
    // Catch a stalled stream even if a final keyframe arrives before
    // the end of the window. This is a liveness bound, not a QoE target.
    expect(maxGap, lessThan(10000), reason: 'Video stalled $label');
    expect(maxStall, lessThan(10000), reason: 'Audio stalled $label');
  } finally {
    frames.removeListener(delivered);
  }
}

Future<void> exerciseMeshParticipant({
  Future<void> Function(bool online)? setRoomRelay,
  Future<void> Function(bool offline)? setThirdPathOffline,
  required IsolatedChatStand stand,
  required GroupService group,
  required VeilFlutterTransport client,
  required int index,
  required List<NodeId> ids,
  required NodeId gid,
  required bool video,
  required Future<void> Function(String) barrier,
  required Future<void> Function(String, Future<bool> Function()) waitFor,
}) async {
  final peers = ids.toSet()..remove(ids[index]);
  final engines = <MeshRoomEngine>[];
  var allowed = true;
  VeilGroupCallMediaController? native;
  final GroupCallService calls;
  if (Platform.environment['XV_WEBRTC_ROOM'] == '1') {
    expect(video, isTrue);
    expect(Platform.environment['XVEIL_E2E_SYNTHETIC_MEDIA'], '1');
    expect(Platform.environment['VEIL_MEDIA_TEST_VIDEO'], '1');
    // Keep direct flutter test invocations hardware-free too.
    expect(Platform.isMacOS, isTrue);
    expect(Platform.environment['VEIL_MEDIA_USE_PLATFORM_ADM'], isNull);
    final library = File(Platform.environment['VEIL_MEDIA_DYLIB']!);
    expect(library.isAbsolute, isTrue);
    final binary = latin1.decode(await library.readAsBytes());
    for (final hook in ['XVEIL_E2E_SYNTHETIC_MEDIA', 'VEIL_MEDIA_TEST_VIDEO']) {
      expect(binary.contains(hook), isTrue, reason: 'Missing test hook $hook');
    }
    native = roomController(
      group,
      VeilGroupMediaChannelTransport(
        client,
        allowDirect: (peer) async => peers.contains(peer),
      ),
      NativeGroupAudioEngine.createWithSyntheticCamera,
    );
    calls = GroupCallService(group, media: native)..start();
    addTearDown(calls.dispose);
  } else {
    calls = _roomCalls(
      stand,
      group,
      client,
      engines,
      (peer) async =>
          peers.contains(peer) && (allowed || index == 2 || peer == ids.last),
    );
    engines.single.reportPacketTracks = Platform.environment['XV_ROOM_REPAIR'] == '1';
  }
  await barrier('calls');
  if (index == 0) {
    expect(
      await calls.startCall(gid, CallMedia(audio: true, video: video)),
      isTrue,
    );
  } else {
    await waitFor(
      'ringing',
      () async => calls.current?.status == GroupCallStatus.ringing,
    );
    expect(await calls.join(), isTrue);
  }
  final roomId = calls.current!.callId;
  final departures = <NodeId>[];
  final events = group.groupCallIncoming.listen((signal) {
    if (signal.groupId == gid &&
        signal.callId == roomId &&
        signal.type == GroupCallSignalType.leave) {
      departures.add(signal.author);
    }
  });
  addTearDown(events.cancel);
  Future<void> isolateThird(bool offline) async {
    await setThirdPathOffline!(offline);
    if (index == 2) {
      await client.networkChanged(
        offline ? NetworkAttachment.offline : NetworkAttachment.wifi,
      );
    }
    await barrier(offline ? 'cut' : 'resume');
    await waitFor(offline ? 'C isolated' : 'C readmitted', () async {
      for (var i = 0; i < ids.length; i++) {
        if (i == index) continue;
        try {
          final connected = await client.mailboxPeerAdmitted(ids[i]);
          if (connected != (!offline || (i != 2 && index != 2))) return false;
        } on VeilException catch (error) {
          if (!error.message.contains('pnet_status timed out')) rethrow;
          return false;
        }
      }
      return true;
    });
    await barrier(offline ? 'isolated' : 'readmitted');
  }

  final backlog = Platform.environment['XV_ROOM_BACKLOG'] == '1';
  final isolatedPosts = {
    ids.first: 'A during split',
    ids.last: 'C during split',
  };
  Future<Set<String>> pendingPosts({bool acrossSplit = false}) async {
    final frames = await group.storage.pendingOutboxFrames();
    return {
      for (final frame in frames)
        if (frame.frameId.startsWith('grp:${gid.hex}:') &&
            (!acrossSplit || index == 2 || frame.peerHex == ids.last.hex))
          frame.frameId,
    };
  }

  const followUp = 'After all three left the room';
  Future<void> verifyRoomPosts({
    bool beforeRelay = false,
    bool afterCall = false,
  }) async {
    if (!sustainCalls && setRoomRelay == null && !backlog && !afterCall) return;
    final rows = await group.messagesOf(gid);
    expect(
      rows.map((row) => (row.author, row.body)),
      unorderedEquals([
        if (afterCall) (ids.last, followUp),
        if (sustainCalls)
          for (final entry in _roomWriters.entries)
            (ids[entry.value], 'During room ${entry.key}'),
        if (backlog)
          for (final entry in isolatedPosts.entries) (entry.key, entry.value),
        if (!beforeRelay && setRoomRelay != null) ...[
          (ids[0], 'During room with-relay'),
          (ids[2], 'During room relay-gone'),
        ],
      ]),
    );
  }

  Future<void> finishRoom() async {
    final mode = native == null ? 'Packet room' : 'WebRTC';
    await barrier('finished');
    stdout.writeln('$mode phase draining');
    // leave() returns before fanout. Do not let an empty sender queue
    // before enqueue, or a peer's liveness timeout, pass as delivery.
    final elapsed = Stopwatch()..start();
    await waitFor(
      'both peer departures',
      () async => peers.every(departures.contains),
    );
    await barrier('leaves-received');
    final receivedAt = elapsed.elapsedMilliseconds;
    final prefix = 'gcall:${gid.hex}:$roomId:';
    var lastPending = -1;
    await waitFor('room outbox drained', () async {
      final rows = await group.storage.pendingOutboxFrames();
      final pending = rows
          .where((row) => row.frameId.startsWith(prefix))
          .toList();
      if (lastPending != pending.length) {
        lastPending = pending.length;
        final leaves = pending.where(
          (r) => r.frameId.startsWith('${prefix}leave:'),
        );
        stdout.writeln(
          'Room $index pending=$lastPending leaves=${leaves.length}',
        );
      }
      return pending.isEmpty;
    });
    final drainedAt = elapsed.elapsedMilliseconds;
    // All profiles must finish checking the pre-post history before C writes.
    await verifyRoomPosts();
    await barrier('leaves-drained');
    stdout.writeln('$mode phase follow-up');
    if (index == 2) expect(await group.postMessage(gid, followUp), isTrue);
    await waitFor(
      'post after departure',
      () async =>
          (await group.messagesOf(
            gid,
          )).any((m) => m.author == ids.last && m.body == followUp) &&
          (await pendingPosts()).isEmpty,
    );
    await barrier('follow-up');
    await verifyRoomPosts(afterCall: true);
    expect(departures, unorderedEquals(peers));
    stdout.writeln(
      'Room $index departures=${receivedAt}ms drained=${drainedAt}ms '
      'follow-up=${elapsed.elapsedMilliseconds}ms',
    );
  }

  if (native != null) {
    final media = native;
    int? epoch;
    Future<void> check(
      String stage,
      Set<NodeId> expected, {
      bool allowExtra = false,
    }) async {
      final baseline =
          <
            NodeId,
            ({
              int packets,
              int samples,
              int decoded,
              int delivered,
              DateTime frame,
            })
          >{};
      final watch = Stopwatch()..start();
      var logAt = 5000;
      await waitFor(stage, () async {
        final stats = media.debugNativeStats;
        final direct = media.directPeers.value;
        final log = watch.elapsedMilliseconds >= logAt;
        if (log) logAt += 5000;
        var ready =
            calls.current?.status == GroupCallStatus.active &&
            (allowExtra || direct.length == expected.length) &&
            direct.containsAll(expected) &&
            stats['camera_capturing'] == -1;
        for (final peer in expected) {
          final audio = (stats['audio_receivers'] as Map?)?[peer.hex] as Map?;
          final video = (stats['video_receivers'] as Map?)?[peer.hex] as Map?;
          final packets = audio?['audio_rx_pkts'] as int? ?? 0;
          final samples = audio?['audio_output_emitted_samples'] as int? ?? 0;
          final age = audio?['audio_rx_native_age_ms'] as int? ?? -1;
          final decoded = video?['decoded'] as int? ?? 0;
          final delivered = video?['delivered'] as int? ?? 0;
          final frame = media.lastVideoRxAt(peer);
          if (log) {
            stdout.writeln(
              'WebRTC $stage $index from ${ids.indexOf(peer)} direct=${direct.length} camera=${stats['camera_capturing']} audio=$packets/$samples age=$age video=$decoded/$delivered frame=$frame',
            );
          }
          if (frame == null ||
              media.videoFrameFor(peer).value == null ||
              packets <= 0 ||
              samples <= 0 ||
              decoded <= 0 ||
              delivered <= 0 ||
              age < 0 ||
              age >= 1000) {
            ready = false;
            continue;
          }
          final before = baseline.putIfAbsent(
            peer,
            () => (
              packets: packets,
              samples: samples,
              decoded: decoded,
              delivered: delivered,
              frame: frame,
            ),
          );
          if (packets <= before.packets + 5 ||
              samples <= before.samples ||
              decoded <= before.decoded ||
              delivered <= before.delivered ||
              !frame.isAfter(before.frame)) {
            ready = false;
          }
        }
        return ready;
      });
      expect(calls.current?.callId, roomId);
      expect(media.debugMediaEpoch, isNotNull);
      epoch ??= media.debugMediaEpoch;
      expect(media.debugMediaEpoch, epoch);
      stdout.writeln(
        'WebRTC $stage $index received audio and video from ${expected.length} peers in ${watch.elapsedMilliseconds}ms',
      );
    }

    await check('triangle', peers);
    await barrier('triangle-live');
    stdout.writeln('WebRTC phase connected');
    if (sustainCalls) {
      const window = Duration(minutes: 1);
      for (final entry in _roomWriters.entries) {
        final stage = entry.key;
        await barrier('live-$stage');
        await Future.wait([
          _roomPost(
            group,
            gid,
            ids,
            index,
            stage,
            Stopwatch()..start(),
            window.inSeconds,
          ),
          for (final peer in peers)
            _observeWebRtcPeer(
              media,
              peer,
              '$stage ${ids.indexOf(peer)}->$index',
              window,
              () =>
                  calls.current?.callId == roomId &&
                  calls.current?.status == GroupCallStatus.active &&
                  media.debugMediaEpoch == epoch &&
                  media.directPeers.value.contains(peer),
            ),
        ]);
        await check('live-$stage', peers);
      }
    } else {
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    await check('steady', peers);
    await barrier('steady-live');
    if (setThirdPathOffline != null) {
      final outage = Stopwatch()..start();
      stdout.writeln('WebRTC phase isolating');
      await isolateThird(true);
      if (backlog) {
        void progress(String step) => stdout.writeln(
          'WebRTC split $index $step at ${outage.elapsedMilliseconds}ms',
        );
        progress('disconnected');
        final before = await pendingPosts(acrossSplit: true);
        final body = isolatedPosts[ids[index]];
        if (body != null) {
          expect(await group.postMessage(gid, body), isTrue);
          progress('stored');
          await waitFor(
            'post queued across split',
            () async => (await pendingPosts(
              acrossSplit: true,
            )).difference(before).isNotEmpty,
          );
        }
        progress('ready');
        await barrier('split-posted');
        await waitFor('local post during split', () async {
          final rows = await group.messagesOf(gid);
          final local = index == 2 ? ids.last : ids.first;
          return rows.any(
            (m) => m.author == local && m.body == isolatedPosts[local],
          );
        });
        final remote = index == 2 ? ids.first : ids.last;
        expect(
          (await group.messagesOf(
            gid,
          )).where((m) => m.body == isolatedPosts[remote]),
          isEmpty,
        );
        progress('local-history');
        await barrier('split-verified');
      }
      if (index != 2) {
        // C can remain in the controller while its transport is down.
        await check('isolated-pair', {ids[1 - index]}, allowExtra: true);
      }
      await barrier('pair-live');
      final isolatedMs = outage.elapsedMilliseconds;
      stdout.writeln('WebRTC phase reconnecting');
      await isolateThird(false);
      final readmittedMs = outage.elapsedMilliseconds;
      await check('rejoined', peers);
      await barrier('recovered');
      stdout.writeln('WebRTC phase recovered');
      stdout.writeln(
        'WebRTC recovered $index in ${outage.elapsedMilliseconds}ms including isolation '
        'isolatedMs=$isolatedMs readmitMs=${readmittedMs - isolatedMs} '
        'mediaMs=${outage.elapsedMilliseconds - readmittedMs}',
      );
    }
    if (backlog) {
      await waitFor('both posts delivered without a relay', () async {
        final rows = await group.messagesOf(gid);
        return isolatedPosts.entries.every(
              (entry) => rows.any(
                (m) => m.author == entry.key && m.body == entry.value,
              ),
            ) &&
            (await pendingPosts()).isEmpty;
      });
      await verifyRoomPosts(beforeRelay: true);
      await check('backlog-drained', peers);
      await barrier('backlog-drained');
    }
    // B changes only its synthetic microphone. All three profiles
    // must retain the muted roster across removal, before B resumes.
    bool micMatches(bool enabled) {
      final call = calls.current;
      final tracks = call?.participants[ids[1].hex]?.media;
      return call?.callId == roomId &&
          call?.status == GroupCallStatus.active &&
          call?.micOn == (index != 1 || enabled) &&
          tracks?.audio == enabled &&
          tracks?.video == true &&
          media.debugMediaEpoch == epoch;
    }

    Future<void> changeMic(bool enabled) async {
      final stage = enabled
          ? 'resumed-without-relay'
          : setRoomRelay == null
          ? 'muted-without-relay'
          : 'muted-with-relay';
      if (index == 1) await calls.setMicEnabled(enabled);
      await waitFor(stage, () async => micMatches(enabled));
      await barrier(stage);
      stdout.writeln('WebRTC microphone $index $stage');
    }

    // Read B's outbound payload counters on B and B's inbound packet
    // count on A and C. A cached sample cannot establish silence.
    Future<({int packets, int bytes, int control})> mutedSample(
      String stage,
    ) async {
      final start = media.debugNativeStatsAt!;
      await waitFor(stage, () async {
        expect(micMatches(false), isTrue);
        final sampled = media.debugNativeStatsAt;
        return sampled != null &&
            sampled.difference(start) >= const Duration(seconds: 2);
      });
      final stats = media.debugNativeStats;
      final receivers = stats['audio_receivers'] as Map;
      int received(int i) => receivers[ids[i].hex]['audio_rx_pkts'] as int;
      final packets = index == 1
          ? stats['audio_tx_payload_pkts'] as int
          : received(1);
      final bytes = index == 1 ? stats['audio_tx_payload_bytes'] as int : 0;
      // A stalled room would also appear silent. Require a live audio
      // stream from C to A, and from A to both B and C.
      final control = received(index == 0 ? 2 : 0);
      stdout.writeln(
        'WebRTC mute $index $stage packets=$packets bytes=$bytes control=$control',
      );
      expect(packets, greaterThan(0));
      expect(control, greaterThan(0));
      if (index == 1) expect(bytes, greaterThan(0));
      return (packets: packets, bytes: bytes, control: control);
    }

    late final ({int packets, int bytes, int control}) muted;
    Future<void> startMute() async {
      await changeMic(false);
      muted = await mutedSample('muted-baseline');
      await barrier('muted-baseline');
    }

    Future<void> endMute() async {
      expect(micMatches(false), isTrue);
      final after = await mutedSample('still-muted-without-relay');
      expect(after.packets, muted.packets);
      expect(after.bytes, muted.bytes);
      expect(after.control, greaterThan(muted.control));
      await barrier('still-muted-without-relay');
      await changeMic(true);
    }

    if (setRoomRelay == null) {
      await startMute();
      await endMute();
      await check('mic-resumed', peers);
      await barrier('mic-resumed');
    } else {
      stdout.writeln('WebRTC phase relay');
      for (final online in [true, false]) {
        final stage = online ? 'with-relay' : 'relay-gone';
        await setRoomRelay(online);
        if (!online) {
          stdout.writeln('WebRTC phase relay-gone');
          await endMute();
        }
        await _roomPost(
          group,
          gid,
          ids,
          index,
          stage,
          Stopwatch()..start(),
          30,
          author: online ? 0 : 2,
        );
        await waitFor(
          'posted group frames drained at $stage',
          () async => (await pendingPosts()).isEmpty,
        );
        await check(stage, peers);
        await barrier(stage);
        if (online) await startMute();
      }
    }
    if (index == 1) {
      final stats = media.debugNativeStats;
      expect(stats['audio_tx_payload_pkts'], greaterThan(muted.packets));
      expect(stats['audio_tx_payload_bytes'], greaterThan(muted.bytes));
    }
    stdout.writeln('WebRTC phase leaving');
    if (index == 2) {
      await calls.leave();
    } else {
      await waitFor(
        'third member left',
        () async => !media.directPeers.value.contains(ids.last),
      );
      await check('pair', {ids[1 - index]});
    }
    await barrier('departure');
    if (index == 1) await calls.leave();
    if (index == 0) {
      await waitFor(
        'second member left',
        () async => media.directPeers.value.isEmpty,
      );
      await calls.leave();
    }
    await finishRoom();
    return;
  }
  final engine = engines.single;
  final unaffected = <NodeId, MeshCallMedia>{};
  void packetPhase(String phase) {
    if (Platform.environment['XV_YGG_QUEUE_DIAGNOSTICS'] == '1') {
      stdout.writeln('Packet room phase $phase');
    }
  }

  Future<void> packets(String stage, int size) async {
    packetPhase(stage);
    final expected = allowed || index == 2 ? peers : {ids.last};
    await waitFor(
      '$stage channels',
      () async =>
          engine.peers.length == expected.length &&
          expected.containsAll(engine.peers.keys),
    );
    expect(calls.current?.callId, roomId);
    expect(calls.current?.media.video, video);
    if (video) expect(engine.videoRunning, isTrue);
    for (final peer in expected) {
      if (stage != 'rejoined' && (index == 2 || peer == ids.last)) {
        expect(
          engine.peers[peer],
          same(unaffected.putIfAbsent(peer, () => engine.peers[peer]!)),
        );
      }
    }
    await barrier('$stage-ready');
    // A repaired link can replace its handle during the first frame.
    // Send at audio cadence on the live handles until *all* receivers
    // have confirmed this stage, including the two unaffected links.
    final stream = Timer.periodic(const Duration(milliseconds: 20), (tick) {
      for (final peer in expected) {
        final media = engine.peers[peer];
        media?.send(video: false, audioSize: size + index);
        if (video && tick.tick.isEven) {
          media?.send(video: true, videoSize: 800 + size + index);
        }
      }
    });
    try {
      await waitFor(
        '$stage audio',
        () async => expected.every(
          (peer) =>
              engine.peers[peer]?.received.contains(size + ids.indexOf(peer)) ==
              true,
        ),
      );
      if (video) {
        await waitFor(
          '$stage video',
          () async => expected.every(
            (peer) =>
                engine.peers[peer]?.received.contains(
                  800 + size + ids.indexOf(peer),
                ) ==
                true,
          ),
        );
      }
      await barrier('$stage-received');
    } finally {
      stream.cancel();
    }
    if (codecProbe != null) {
      for (final m in engine.peers.values) {
        m.decoded.clear();
      }
      await barrier('$stage-codecs');
      await Future.wait([
        for (final m in engine.peers.values) m.sendBurst(index, video),
      ]);
      await waitFor(
        '$stage decoded media',
        () async => expected.every(
          (peer) =>
              engine.peers[peer]?.decodedFrom(ids.indexOf(peer), video) == true,
        ),
      );
      if (sustainCalls && stage != 'rejoined') {
        expect(video, isTrue);
        await _sustainRoom(
          engine: engine,
          group: group,
          gid: gid,
          ids: ids,
          index: index,
          stage: stage,
          barrier: barrier,
        );
      }
      stdout.writeln('Triangle $index $stage decoded ${expected.length} peers');
    }
    expect(calls.current?.callId, roomId);
    expect(engine.peers.keys, unorderedEquals(expected));
    for (final entry in unaffected.entries) {
      expect(engine.peers[entry.key], same(entry.value));
    }
    await barrier('$stage-done');
  }

  await packets('full', 92);
  allowed = false;
  await packets('partial', 100);
  allowed = true;
  await packets('restored', 108);
  if (Platform.environment['XV_ROOM_IDLE'] == '1') {
    packetPhase('idle');
    expect(video, isTrue);
    final original = Map.of(engine.peers);
    await calls.setMicEnabled(false);
    await calls.setCameraEnabled(false);
    bool muted() => peers.every(
      (peer) => calls.current?.participants[peer.hex]?.media.isEmpty == true,
    );
    await waitFor('muted roster', () async => muted());
    await barrier('all-muted');
    // Let in-flight packets drain before checking for sustained silence.
    await Future<void>.delayed(const Duration(seconds: 1));
    final counts = original.map((peer, channel) => MapEntry(peer, channel.rxPackets));
    final idle = Stopwatch()..start();
    do {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(calls.current?.callId, roomId);
      expect(calls.current?.status, GroupCallStatus.active);
      expect(calls.current?.micOn, isFalse);
      expect(calls.current?.cameraOn, isFalse);
      expect(muted(), isTrue);
      for (final peer in peers) {
        expect(engine.peers[peer], same(original[peer]));
        expect(engine.peers[peer]?.rxPackets, counts[peer]);
      }
    } while (idle.elapsed < kGroupCallLivenessTimeout + const Duration(seconds: 2));
    await barrier('idle-checked');
    await calls.setMicEnabled(true);
    await calls.setCameraEnabled(true);
    await waitFor('resumed roster', () async => peers.every((peer) {
      final media = calls.current?.participants[peer.hex]?.media;
      return media?.audio == true && media?.video == true;
    }));
    await barrier('unmuted');
    unaffected.addAll(original);
    // packets checks every saved channel before releasing the departure barrier.
    await packets('resumed', 116);
    stdout.writeln('Triangle $index resumed on original channels after silence');
  }
  if (engine.reportPacketTracks) {
    packetPhase('listener-setup');
    // A only listens. B withholds audio on its original channel to A,
    // but keeps sending video. C continues to reach both peers.
    const picture = 924;
    final initial = Map.of(engine.peers);
    final requests = <GroupCallSignal>[];
    final incoming = group.groupCallIncoming.listen((signal) {
      if (signal.callId == roomId && signal.type.isMediaRepair) {
        requests.add(signal);
      }
    });
    try {
      if (index == 0) await calls.setMicEnabled(false);
      if (index != 1) await calls.setCameraEnabled(false);
      await waitFor(
        'listener roster',
        () async => peers.every((peer) {
          final remote = calls.current?.participants[peer.hex]?.media;
          return remote != null &&
              remote.video == (peer == ids[1]) &&
              remote.audio == (peer != ids.first);
        }),
      );
      await barrier('listener-ready');
      packetPhase('audio-gap');
      final gap = Stopwatch()..start();
      final stream = Timer.periodic(const Duration(milliseconds: 20), (timer) {
        if (index == 0) return;
        for (final peer in peers) {
          final channel = engine.peers[peer];
          if (index == 1 && timer.tick % 10 == 0) {
            channel?.send(video: true, videoSize: picture);
          }
          if (index == 1 &&
              peer == ids.first &&
              identical(channel, initial[peer])) {
            continue;
          }
          channel?.send(video: false, audioSize: 124 + index);
        }
      });
      try {
        bool heard(int sender) =>
            engine.peers[ids[sender]]?.received.contains(124 + sender) == true;
        await waitFor('healthy audio', () async => heard(index == 2 ? 1 : 2));
        if (index == 0) {
          final fromB = initial[ids[1]]!;
          int pictures() => fromB.received.where((n) => n == picture).length;
          await waitFor('video without audio', () async => pictures() > 0);
          await waitFor(
            'audio gap',
            () async => gap.elapsed >= const Duration(seconds: 5),
          );
          final first = pictures();
          await waitFor(
            'ongoing video without audio',
            () async => pictures() > first,
          );
          expect(heard(1), isFalse);
          await waitFor('listener recovered B', () async => heard(1));
          stdout.writeln(
            'Listener recovered audio in ${gap.elapsedMilliseconds} ms',
          );
        }
        await barrier('listener-recovered');
        expect(calls.current?.callId, roomId);
        expect(calls.current?.status, GroupCallStatus.active);
        for (final peer in peers) {
          if (index == 1 && peer == ids.first) {
            expect(requests.single.type, GroupCallSignalType.repairAudio);
            expect(requests.single.author, ids.first);
            expect(engine.peers[peer], isNotNull);
            expect(engine.peers[peer], isNot(same(initial[peer])));
          } else {
            expect(engine.peers[peer], same(initial[peer]));
          }
        }
        if (index != 1) expect(requests, isEmpty);
        await barrier('listener-verified');
      } finally {
        stream.cancel();
      }
    } finally {
      await incoming.cancel();
    }
    if (index == 0) await calls.setMicEnabled(true);
    await calls.setCameraEnabled(true);
    unaffected.clear();
    unaffected.addAll(engine.peers);
    await packets('after-repair', 140);
  }
  if (setThirdPathOffline != null) {
    packetPhase('isolating');
    // A and B keep sending while C loses its only neighbour. C's channels
    // may be repaired, but neither end of A–B should have to reopen.
    unaffected.clear();
    final link = index == 2 ? null : engine.peers[ids[1 - index]]!;
    if (link != null) unaffected[ids[1 - index]] = link;
    expect(codecProbe, isNotNull);
    final timer = Timer.periodic(const Duration(milliseconds: 20), (tick) {
      if (link == null) return;
      if (!identical(engine.peers[ids[1 - index]], link)) {
        tick.cancel();
        fail('A-B channel replaced during C outage at tick ${tick.tick}');
      }
      link.sendEncoded(index, video: false);
      if (tick.tick.isEven) link.sendEncoded(index, video: true);
    });
    final elapsed = Stopwatch()..start();
    try {
      await isolateThird(true);
      if (link != null) {
        link.decoded.clear();
        await waitFor(
          'A-B decoded without C',
          () async => link.decodedFrom(1 - index, video),
        );
      }
      await barrier('pair-live');
      stdout.writeln(
        'Room $index isolated C at ${elapsed.elapsedMilliseconds}ms',
      );
      packetPhase('reconnecting');
      await isolateThird(false);
      await packets('rejoined', 132);
    } finally {
      timer.cancel();
    }
    stdout.writeln('Room $index recovered at ${elapsed.elapsedMilliseconds}ms');
  }
  packetPhase('leaving');
  if (index == 2) {
    await calls.leave();
  } else {
    await waitFor(
      'third member left',
      () async => !engine.peers.containsKey(ids.last),
    );
    expect(engine.peers.keys, contains(ids[1 - index]));
  }
  await barrier('departure');
  if (index == 1) await calls.leave();
  if (index == 0) {
    await waitFor('second member left', () async => engine.peers.isEmpty);
    await calls.leave();
  }
  await finishRoom();
  await calls.dispose();
}
