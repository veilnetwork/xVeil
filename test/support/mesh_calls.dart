import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/call_network_activity.dart';
import 'package:xveil/state/call_service.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service.dart' show GroupService;
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/veil_call_media.dart'
    show openSealedCallMediaChannel, callMediaRoutePeer;
import 'package:xveil/state/veil_group_call_media.dart';

import 'isolated_chat.dart';

typedef _Receive = Void Function(Pointer<Void>, Pointer<Uint8>, Size);

final _codecProbe = switch (Platform.environment['XV_RTP_PROBE']) {
  final String path => DynamicLibrary.open(path),
  null => null,
};

// Exercise the native encrypted channel without opening a camera or mic.
// The packet pointer expires on the native thread. Use only copied scalars.
class MeshCallMedia extends CallMediaController {
  MeshCallMedia(this.client, this.lib);
  final VeilFlutterTransport client;
  final DynamicLibrary lib;
  final received = <int>[];
  final decoded = <int>[];
  // Keep the controller's counter monotonic across per-stage list resets.
  int _rxPackets = 0;
  bool _freshVideo = false;
  void Function(int kind, int sequence)? _track;
  NativeCallable<_Receive>? _receiver;
  int? channel;

  @override
  int get signalProtocolVersion => kCallSignalProtocolVersion;
  @override
  CallTransportKind? get activeTransport =>
      channel == null ? null : CallTransportKind.p2p;
  @override
  Future<bool> isDirectPeerAdmitted(Call call) async =>
      (await client.peerPnetStatus(call.peer.bytes)).admitted;
  @override
  Future<bool?> currentDirectPeerAdmission(Call call) =>
      isDirectPeerAdmitted(call);

  @override
  Future<bool> start(Call call) async {
    if (call.transport != CallTransportKind.p2p || channel != null) {
      return false;
    }
    final admitted = (await client.peerPnetStatus(
      (call.peerDevice ?? call.peer).bytes,
    )).admitted;
    final opened = await openSealedCallMediaChannel(
      call: call.copyWith(
        mediaRoutePeer: callMediaRoutePeer(call, sessionAdmitted: admitted),
      ),
      opener: client,
      localNodeId: (await client.peerFacingNodeId()).bytes,
    );
    if (opened == null) return false;
    channel = opened.channel;
    if (opened.transport == CallTransportKind.p2p && attach(opened.channel)) {
      return true;
    }
    await stop();
    return false;
  }

  bool attach(int id) {
    channel = id;
    final register = lib
        .lookupFunction<
          Int32 Function(
            Uint64,
            Pointer<NativeFunction<_Receive>>,
            Pointer<Void>,
          ),
          int Function(int, Pointer<NativeFunction<_Receive>>, Pointer<Void>)
        >('veil_media_set_recv_callback');
    final receiver = _receiver = NativeCallable<_Receive>.listener((
      Pointer<Void> report,
      Pointer<Uint8> _,
      int length,
    ) {
      _rxPackets++;
      if (report != nullptr) {
        decoded.add(report.address);
        if (report.address >= 4) _freshVideo = true;
        _track?.call(report.address, length);
      } else {
        received.add(length);
      }
    });
    final probe = _codecProbe;
    if (probe != null) {
      final callback = probe.lookup<NativeFunction<_Receive>>(
        'fixture_receive',
      );
      return register(id, callback, receiver.nativeFunction.cast()) == 0;
    }
    return register(id, receiver.nativeFunction, nullptr) == 0;
  }

  int _sequence = 0;
  void send({required bool video, int audioSize = 92, int videoSize = 940}) {
    final packet = Uint8List(video ? videoSize : audioSize);
    packet.setAll(0, [
      0x80,
      video ? 0xe0 : 111,
      0,
      1,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      video ? 2 : 1,
    ]);
    final header = ByteData.sublistView(packet);
    header.setUint16(2, ++_sequence);
    header.setUint32(4, _sequence * (video ? 3000 : 960));
    expect(client.sendMediaDatagram(channel!, packet), 0);
  }

  int _audioSequence = 0;
  int _videoSequence = 0;

  bool decodedFrom(int side, bool video) =>
      decoded.where((v) => v == 1 + side).length >= 10 &&
      (!video || decoded.where((v) => v == 4 + side).length >= 5);

  Future<void> sendBurst(int side, bool video) async {
    for (var i = 0; i < 10; i++) {
      sendEncoded(side, video: false);
      if (video && i.isEven) sendEncoded(side, video: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  void sendEncoded(int side, {required bool video}) {
    final encode = _codecProbe!
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32, Int32),
          int Function(Pointer<Uint8>, int, int)
        >('fixture_payload');
    final raw = calloc<Uint8>(1013);
    try {
      final size = encode(raw + 12, video ? 1 : 0, side);
      expect(size, inInclusiveRange(1, 1001));
      final packet = raw.asTypedList(12 + size);
      final header = ByteData.sublistView(packet);
      header.setUint8(0, 0x80);
      header.setUint8(1, video ? 0xe0 : 111);
      final seq = video ? ++_videoSequence : ++_audioSequence;
      header.setUint16(2, seq);
      header.setUint32(4, seq * (video ? 3600 : 960));
      header.setUint32(8, 0x58000000 + 2 * side + (video ? 1 : 0));
      expect(client.sendMediaDatagram(channel!, packet), 0);
    } finally {
      calloc.free(raw);
    }
  }

  @override
  Future<void> stop() async {
    if (channel != null) client.closeMediaChannel(channel!);
    channel = null;
    _receiver?.close();
    _receiver = null;
  }
}

// The room controller owns the channels. Keep callbacks alive until it has
// closed every native handle, including one retired by a repeated JOIN.
class _RoomEngine extends Fake implements GroupAudioEngine {
  _RoomEngine(this.client, this.lib, this.routes);
  final VeilFlutterTransport client;
  final DynamicLibrary lib;
  final VeilGroupMediaChannelTransport routes;
  final peers = <NodeId, MeshCallMedia>{};
  final retired = <MeshCallMedia>[];
  @override
  bool addPeer({required int channel, required NodeId peer}) {
    final media = MeshCallMedia(client, lib);
    if (!routes.isDirect(channel) || !media.attach(channel)) {
      retired.add(media);
      return false;
    }
    peers[peer] = media;
    return true;
  }

  @override
  bool removePeer(NodeId peer) {
    final old = peers.remove(peer);
    if (old != null) retired.add(old);
    return old != null;
  }

  @override
  void dispose() {}
  void releaseCallbacks() {
    for (final media in [...retired, ...peers.values]) {
      media._receiver?.close();
    }
  }

  @override
  bool startAudio() => true;
  @override
  bool stopAudio() => true;
  // The stand injects synthetic RTP directly into the native channels.
  bool videoRunning = false;
  @override
  bool startVideo() => videoRunning = true;
  @override
  bool stopVideo() {
    videoRunning = false;
    return true;
  }

  @override
  bool startCamera() => videoRunning;
  @override
  bool stopCamera() => true;
  @override
  bool setVideoBitrate({required int maxBitrateKbps, required num maxFps}) =>
      true;
  @override
  void setMicMuted(bool muted) {}
  @override
  bool get supportsNoiseSuppression => false;
  @override
  bool get supportsAudioBudget => false;
  @override
  bool get supportsVideoSendPause => false;
  @override
  bool get supportsLowRateVideo => false;
  @override
  int peerRxPackets(NodeId peer) => peers[peer]?._rxPackets ?? 0;
  @override
  VeilVideoFrame? localVideoFrame() => null;
  @override
  VeilVideoFrame? peerVideoFrame(NodeId peer) {
    final link = peers[peer];
    if (link == null || !link._freshVideo) return null;
    // The native probe validates the picture and discards the pixels.
    // Notify the video watchdog only once per fresh decoded image.
    link._freshVideo = false;
    return VeilVideoFrame(rgba: Uint8List(16), width: 2, height: 2);
  }

  @override
  Map<String, dynamic> getStats() => {};
  @override
  bool setAudioSourcePressure(
    bool? pressured, {
    DateTime? sampledAt,
    DateTime? growthHoldStartedAt,
  }) => false;
}

GroupCallService _roomCalls(
  IsolatedChatStand stand,
  GroupService groups,
  VeilFlutterTransport client,
  List<_RoomEngine> engines,
  Future<bool> Function(NodeId) allowDirect,
) {
  final routes = VeilGroupMediaChannelTransport(
    client,
    allowDirect: allowDirect,
  );
  final engine = _RoomEngine(client, stand.lib, routes);
  engines.add(engine);
  final media = VeilGroupCallMediaController(
    routes,
    engineFactory: (_) => engine,
    requestMicrophone: () async => true,
    requestCamera: () async => true,
    networkActivity: CallNetworkActivity(setActive: (_) async => false),
    roomMediaSecret: (call) => groups.groupCallMediaSecret(
      groupId: call.groupId,
      channelId: call.channelId,
      channelEpoch: call.channelEpoch,
      membershipEpoch: call.membershipEpoch,
      callId: call.callId,
    ),
  );
  final service = GroupCallService(groups, media: media)..start();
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
  if (_codecProbe == null) return;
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

Future<void> _paceMedia(
  Stopwatch watch,
  int seconds,
  void Function(int) send,
) async {
  var next = 0;
  for (var tick = 0; tick < seconds * 50; tick++) {
    // Preserve the media cadence. Never dump a backlog of late packets
    // into the transport when the test isolate resumes after a pause.
    final remaining = next - watch.elapsedMilliseconds;
    if (remaining > 0) {
      await Future<void>.delayed(Duration(milliseconds: remaining));
    }
    final now = watch.elapsedMilliseconds;
    next = (now > next + 10 ? now : next) + 20;
    send(tick);
  }
}

// One synthetic frame per RTP packet. Compare sequence numbers only after
// validating the decoded tone or image, including its direction of travel.
Future<void> _sustain(
  List<MeshCallMedia> pair,
  bool video,
  List<CallService> calls,
) async {
  expect(_codecProbe, isNotNull);
  final seconds = video ? 60 : 30;
  final watch = Stopwatch()..start();
  final streams = <int, _Delivery>{};
  var wrongSource = 0;
  for (final (side, sender) in pair.indexed) {
    streams[1 + side] = _Delivery('opus-$side', sender._audioSequence);
    if (video) {
      streams[4 + side] = _Delivery('vp8-$side', sender._videoSequence);
    }
    pair[1 - side]._track = (kind, seq) {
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
    await _paceMedia(watch, seconds, (tick) {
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
      media._track = null;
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
  final engines = <_RoomEngine>[];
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

const _roomWriters = {'full': 0, 'partial': 1, 'restored': 2};

// Drive chat traffic while media is live, including B → A while their
// direct media permission is off. Only the group log carries these posts.
Future<void> _roomPost(
  GroupService group,
  NodeId gid,
  List<NodeId> ids,
  int index,
  String stage,
  Stopwatch clock,
  int seconds,
) async {
  final writer = _roomWriters[stage]!;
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
  required _RoomEngine engine,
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
      .._audioSequence = base
      .._videoSequence = base
      .._track = (kind, seq) {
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
      _paceMedia(clock, seconds, (tick) {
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
      link._track = null;
    }
  }
}

/// Each participant has its own controller, policy, channels and IDs.
/// The barrier exchanges only progress between the three stand participants.
Future<void> exerciseMeshParticipant({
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
  final engines = <_RoomEngine>[];
  var allowed = true;
  final calls = _roomCalls(
    stand,
    group,
    client,
    engines,
    (peer) async =>
        peers.contains(peer) && (allowed || index == 2 || peer == ids.last),
  );
  final engine = engines.single;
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
  final unaffected = <NodeId, MeshCallMedia>{};
  Future<void> packets(String stage, int size) async {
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
      if (index == 2 || peer == ids.last) {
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
    if (_codecProbe != null) {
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
      if (sustainCalls) {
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
  await barrier('finished');
  if (sustainCalls) {
    final rows = await group.messagesOf(gid);
    expect(
      rows.map((row) => (row.author, row.body)),
      unorderedEquals([
        for (final entry in _roomWriters.entries)
          (ids[entry.value], 'During room ${entry.key}'),
      ]),
    );
  }
  await calls.dispose();
}
