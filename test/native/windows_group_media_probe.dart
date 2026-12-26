// Opt-in Windows x64 probe. Loopback uses the callback stub. In mesh mode
// each Flutter process owns one Veil node and its native media engine.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame, MediaDevice;
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_native.dart';
import 'package:xveil/state/veil_group_call_media.dart';

import '../support/fake_setting_storage.dart';
import '../support/isolated_chat.dart';
import '../support/mesh_room_engine.dart';
import '../support/phone_room.dart' show roomWait;

void check(bool ok, String step) {
  if (!ok) throw StateError(step);
}

// Match group_audio_ssrc_of in the pinned native engine.
int _audioSsrc(Uint8List id) {
  var hash = 2166136261;
  for (final byte in id) {
    hash = ((hash ^ byte) * 16777619) & 0xffffffff;
  }
  final ssrc = hash ^ 0x47415544;
  return ssrc == 0 ? 1 : ssrc;
}

// Role 2 leaves first. Its physical inputs require a separate explicit
// opt-in and are never opened by the single-process loopback fixture.
bool get _physicalRoom =>
    Platform.environment['XVEIL_WINDOWS_GROUP_PROBE'] == 'mesh' &&
    Platform.environment['XV_WINDOWS_ROOM_CAPTURE'] == 'camera-and-mic';

void main() => runProbe(0);

void runProbe(int role) {
  final mode = Platform.environment['XVEIL_WINDOWS_GROUP_PROBE'];
  test(
    _physicalRoom
        ? 'Windows native room with one physical camera and mic ($role)'
        : 'Windows native room receives injected Opus and exchanges synthetic video ($mode, $role)',
    () => _room(role),
    skip: !Platform.isWindows || (mode != 'mesh' && (role != 0 || mode != '1')),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

Future<void> _room(int role) async {
  check(Platform.isWindows, 'Windows required');
  final dll = File(Platform.environment['VEIL_MEDIA_DYLIB']!);
  check(dll.isAbsolute, 'Use an absolute DLL path');
  // This pinned engine disables implicit ADM recording for a pre-muted
  // sender. Do not exercise audio on an unknown build.
  check(
    sha256.convert(await dll.readAsBytes()).toString() ==
        '4dce45e53dbf722342f89652c146f357292351becbf1b8cb1124460a03dbc24c',
    'Unexpected Windows x64 engine',
  );
  if (Platform.environment['XVEIL_WINDOWS_GROUP_PROBE'] == 'mesh') {
    await _meshRoom(role);
    return;
  }
  final stub = DynamicLibrary.open(
    File.fromUri(dll.parent.uri.resolve('veilclient_ffi.dll')).path,
  );
  final channels = stub.lookupFunction<Int32 Function(), int Function()>(
    'probe_group_channels',
  );
  check(channels() == 6, 'Use the isolated group loopback fixture');
  final ids = List.generate(3, (i) => Uint8List(32)..fillRange(0, 32, i + 1));
  await _exercise(stub, ids, List.generate(6, (i) => 42 + i));
}

const _links = [(0, 1), (1, 0), (0, 2), (2, 0), (1, 2), (2, 1)];

Future<void> _meshRoom(int role) async {
  final env = Platform.environment;
  final path = env['VEIL_FFI_DYLIB']!;
  check(
    File(path).isAbsolute && path.endsWith(r'\veilclient_ffi.dll'),
    'Use the actual Veil library',
  );
  check(ensureVeilClientLoaded(dylibPath: path), 'Veil unavailable');
  check(ensureHiddenVolumeLoaded(), 'storage unavailable');
  final lib = DynamicLibrary.open(path);
  check(!lib.providesSymbol('probe_group_channels'), 'Stub in network test');
  final stand = IsolatedChatStand(lib, ['201::1', '201::2', '201::3']);
  final root = Directory(env['XV_WINDOWS_ROOM_DIR']!);
  check(
    root.isAbsolute && await root.exists(),
    'Use a fresh private directory',
  );
  File marker(String stage, int i) =>
      File.fromUri(root.uri.resolve('$stage-$i'));
  // A reused directory could deliver stale routes before the other roles start.
  await marker('claimed', role).create(exclusive: true);

  Future<void> put(String stage, String value) async {
    final tmp = marker('$stage.tmp', role);
    await tmp.writeAsString(value);
    await tmp.rename(marker(stage, role).path);
  }

  Future<String> get(String stage, int i) async {
    final f = marker(stage, i);
    final timer = Stopwatch()..start();
    while (!await f.exists()) {
      check(timer.elapsed.inSeconds < 45, 'timeout $stage $i');
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    return f.readAsString();
  }

  Future<void> barrier(String stage) async {
    await put(stage, '$pid');
    final processes = {for (var i = 0; i < 3; i++) await get(stage, i)};
    expect(processes, hasLength(3));
  }

  // One owner controls the three isolated adapters. Each profile needs
  // its own process because the native callback registry is keyed by peer.
  final meshes = <EmbeddedYggdrasil>[];
  if (role == 0) {
    for (var i = 0; i < 3; i++) {
      final profile = FakeSettingStorage();
      await profile.putSetting(yggdrasilSetting, '1');
      final mesh = (await EmbeddedYggdrasil.start(
        profile: profile,
        anonymous: false,
        lanListen: true,
        executable: env['XV_MESH_WORKER']!,
      ))!;
      addTearDown(mesh.close);
      meshes.add(mesh);
      final port = RegExp(
        r'\[::1\]:(\d+)',
      ).firstMatch(mesh.listener.config)![1]!;
      await put('port$i', port);
    }
  }
  final port = int.parse(await get('port$role', 0));
  final node = await stand.start(role, listenPort: port);
  final client = node.client;
  await put('invite', node.invite.toUri());
  final invites = [
    for (var i = 0; i < 3; i++) BootstrapInvite.parse(await get('invite', i)),
  ];
  final ids = invites.map((e) => e.nodeId).toList();
  expect(ids.toSet(), hasLength(3));
  if (role == 0) {
    for (var i = 0; i < 3; i++) {
      meshes[i].bindDevice(ids[i]);
    }
    for (final (src, dst) in _links.where((link) => link.$1 < link.$2)) {
      await meshes[src].pairLocal(meshes[dst]);
      final target = meshes[dst].listener.invitationFor(
        invites[dst],
        invites[dst],
      )!;
      final local = await meshes[src].forDial(target.toUri());
      await put('dial$src$dst', local);
    }
  }
  final expected = <NodeId, String>{};
  for (var i = 0; i < 3; i++) {
    if (i == role) continue;
    if (i < role) {
      expected[ids[i]] = 'tcp://[::1]:$port';
      continue;
    }
    final uri = await get('dial$role$i', 0);
    final invite = BootstrapInvite.parse(uri);
    expect(invite.nodeId, ids[i]);
    expect(invite.transport, matches(r'^tcp://\[::1\]:[0-9]+$'));
    expected[ids[i]] = invite.transport!;
    await client.joinP2PEndpoint(uri);
  }
  Future<void> verifyPeers() async {
    final active = (await client.mailboxPeers())
        .where((p) => p.isActive)
        .toList();
    expect(active, hasLength(2));
    expect(active.any((p) => p.relayCapable == true), isFalse);
    expect({for (final peer in active) peer.nodeId: peer.transport}, expected);
    for (final peer in active) {
      expect((await client.peerPnetStatus(peer.nodeId.bytes)).admitted, isTrue);
    }
  }

  final timer = Stopwatch()..start();
  for (final id in expected.keys) {
    while (!(await client.peerPnetStatus(id.bytes)).admitted) {
      check(timer.elapsed.inSeconds < 25, 'mesh timeout $role');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
  await verifyPeers();
  await barrier('admitted');
  final chat = await stand.chatWithId(client, node.path, null);
  for (final id in expected.keys) {
    await chat.store.upsertContact(
      Contact(nodeId: id, status: ContactStatus.accepted),
    );
  }
  final group = await stand.groups(
    role,
    ids[role],
    client,
    chat.store,
    chat.service,
  );
  await barrier('contacts');
  if (role == 0) {
    final gid = await group.createGroup('Windows native room');
    for (final peer in expected.keys) {
      expect(
        await group.addControlOp(
          gid,
          ControlOp.addMember,
          target: peer,
          role: GroupRole.member,
        ),
        isTrue,
      );
    }
    await put('group', gid.hex);
  }
  final gid = NodeId.fromHex(await get('group', 0));
  await roomWait('roster', () async {
    final state = await group.stateOf(gid);
    return state != null && ids.every(state.isMember);
  });
  final route = VeilGroupMediaChannelTransport(
    client,
    allowDirect: (peer) async => expected.containsKey(peer),
  );
  _MutedEngine? engine;
  final media = roomController(group, route, (id) {
    expect(NodeId(id), ids[role]);
    return engine = _MutedEngine(
      _physicalRoom && role == 2
          ? NativeGroupAudioEngine.create(id)!
          : NativeGroupAudioEngine.createWithSyntheticCamera(id)!,
    );
  });
  final calls = GroupCallService(group, media: media)..start();
  addTearDown(calls.dispose);
  await barrier('ring');
  if (role == 0) {
    expect(
      await calls.startCall(gid, CallMedia(audio: true, video: true)),
      isTrue,
    );
    await put('call', calls.current!.callId);
  } else {
    await roomWait(
      'ringing',
      () async => calls.current?.status == GroupCallStatus.ringing,
    );
    expect(await calls.join(), isTrue);
  }
  await roomWait(
    'channels',
    () async =>
        calls.current?.status == GroupCallStatus.active &&
        engine?.channels.length == 2 &&
        media.directPeers.value.length == 2,
  );
  final callId = await get('call', 0);
  final handles = [
    for (final (src, dst) in _links)
      if (src == role) engine!.channels[ids[dst]]!,
  ];
  void verifyCall() {
    expect(calls.current?.callId, callId);
    expect(calls.current?.status, GroupCallStatus.active);
    expect(media.directPeers.value, expected.keys.toSet());
    expect(handles.toSet(), hasLength(2));
    expect(handles.every(route.isDirect), isTrue);
    expect(engine!.channels.values.toSet(), handles.toSet());
  }

  verifyCall();
  await barrier('opened');
  const postTicks = [8, 24];
  String body(int i, int tick) => 'Room $i frame $tick';
  final posts = <Future<bool>>[];
  Future<bool> delivered() async {
    final rows = await group.messagesOf(gid);
    if (rows.length != 6) return false;
    for (final (i, id) in ids.indexed) {
      for (final tick in postTicks) {
        if (!rows.any((m) => m.author == id && m.body == body(i, tick))) {
          return false;
        }
      }
    }
    return !(await chat.store.pendingOutboxFrames()).any(
      (row) =>
          row.frameId.startsWith('grp:${gid.hex}:') ||
          row.frameId.startsWith('grpc:grp:${gid.hex}:'),
    );
  }

  var reported = false;
  await _exercise(
    lib,
    ids.map((id) => id.bytes).toList(),
    handles,
    role: role,
    live: engine!.native,
    physicalRoom: _physicalRoom,
    onInputsStopped: () async {
      await calls.setMicEnabled(false);
      await calls.setCameraEnabled(false);
      check(
        calls.current?.micOn == false && calls.current?.cameraOn == false,
        'physical inputs still announced',
      );
    },
    controller: media,
    onTick: (tick) {
      verifyCall();
      if (postTicks.contains(tick)) {
        posts.add(group.postMessage(gid, body(role, tick)));
      }
    },
    barrier: barrier,
    allReady: () async {
      if (!reported) {
        if (posts.length != 2 || !await delivered()) return false;
        expect(await Future.wait(posts), everyElement(isTrue));
        await put('received', 'ok');
        reported = true;
      }
      return [0, 1, 2].every((i) => marker('received', i).existsSync());
    },
  );
  check(reported, 'media check did not reach quorum');
  await verifyPeers();
  verifyCall();
  stdout.writeln('Windows group $role received six posts, queues empty');
  await barrier('beforeLeave');
  stdout.writeln('Windows group $role beginning leave sequence');
  if (role == 2) {
    await calls.leave();
  } else {
    await roomWait(
      'remaining direct pair',
      () async =>
          media.directPeers.value.length == 1 &&
          !media.directPeers.value.contains(ids[2]),
    );
    expect(calls.current?.callId, callId);
  }
  await barrier('pair');
  if (role != 2) {
    final peer = ids[1 - role];
    final original = engine!.channels[peer]!;
    expect(handles, contains(original));
    // The pair changes luminance after the third participant leaves. Old
    // decoded frames must not satisfy the remaining pair's video check.
    final y = Uint8List(320 * 180)
      ..fillRange(0, 320 * 180, role == 0 ? 200 : 40);
    final uv = Uint8List(160 * 90)..fillRange(0, 160 * 90, 128);
    VeilVideoFrame? last;
    var fresh = 0;
    for (var i = 0; i < 60; i++) {
      expect(calls.current?.callId, callId);
      expect(media.directPeers.value, {peer});
      expect(engine!.channels[peer], original);
      expect(route.isDirect(original), isTrue);
      y.fillRange(0, 320 * 8, i.isEven ? 32 : 200);
      check(engine!.native.pushVideoFrame(y, uv, uv, 320, 180), 'pair video');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final frame = media.videoFrameFor(peer).value;
      if (frame != null && !identical(frame, last)) {
        last = frame;
        final red = frame
            .rgba[4 * ((frame.height ~/ 2) * frame.width + frame.width ~/ 2)];
        if (role == 0 ? red < 70 : red > 175) fresh++;
      }
    }
    check(fresh >= 2, 'missing video after leave');
    stdout.writeln('Windows group $role pair fresh frames $fresh');
  }
  await barrier('pairVideo');
  if (role == 1) await calls.leave();
  if (role == 0) {
    await roomWait(
      'last peer left',
      () async => media.directPeers.value.isEmpty,
    );
    await calls.leave();
  }
  expect(await delivered(), isTrue);
  await barrier('finished');
  stdout.writeln(
    'Windows group $role verified both direct Yggdrasil routes after media',
  );
}

Future<void> _exercise(
  DynamicLibrary transport,
  List<Uint8List> ids,
  List<int> handles, {
  int? role,
  NativeGroupAudioEngine? live,
  bool physicalRoom = false,
  Future<void> Function()? onInputsStopped,
  VeilGroupCallMediaController? controller,
  void Function(int)? onTick,
  Future<void> Function(String)? barrier,
  Future<bool> Function()? allReady,
}) async {
  check(VeilGroupCallMediaController.isSupportedPlatform, 'room unavailable');
  final engines = <int, NativeGroupAudioEngine>{};
  final outgoing = _links
      .where((link) => role == null || link.$1 == role)
      .toList();
  final incoming = _links
      .where((link) => role == null || link.$2 == role)
      .toList();
  const width = 320, height = 180, area = width * height;
  final uv = Uint8List(area ~/ 4)..fillRange(0, area ~/ 4, 128);
  final frames = List.generate(
    3,
    (i) => Uint8List(area)..fillRange(0, area, 48 + 72 * i),
  );
  // Inject 20 ms of Opus silence only on the synthetic channels.
  final capture = physicalRoom && role == 2;
  // Reserve time for the platform capture threads to finish shutting down.
  const captureWindow = Duration(seconds: 24);
  Timer? limit;
  final elapsed = Stopwatch();
  void stopInputs() {
    if (limit == null) return;
    limit!.cancel();
    live!.setMicMuted(true);
    check(live.stopCamera(), 'camera stop');
    limit = null;
    stdout.writeln(
      'Windows capture inputs closed at ${elapsed.elapsedMilliseconds} ms',
    );
  }

  final send = transport
      .lookupFunction<
        Int32 Function(Uint64, Pointer<Uint8>, Size),
        int Function(int, Pointer<Uint8>, int)
      >('veil_media_send_datagram');
  final packet = calloc<Uint8>(15);
  final rtp = ByteData.sublistView(packet.asTypedList(15));
  rtp.setUint8(0, 0x80);
  rtp.setUint8(1, 111);
  packet.asTypedList(15).setAll(12, [0xf8, 0xff, 0xfe]);
  try {
    if (live != null) {
      engines[role!] = live;
    } else {
      for (final (i, id) in ids.indexed) {
        if (role != null && i != role) continue;
        final engine = NativeGroupAudioEngine.createWithSyntheticCamera(id)!;
        engines[i] = engine;
        engine.setMicMuted(true);
      }
      for (final (index, (src, dst)) in outgoing.indexed) {
        check(
          engines[src]!.addPeer(
            channel: handles[index],
            peer: NodeId(ids[dst]),
          ),
          'add $src -> $dst',
        );
      }
      for (final e in engines.values) {
        check(e.startAudio(), 'muted audio');
        check(e.startVideo(), 'video');
      }
    }
    final lastFrames = <int, VeilVideoFrame>{};
    await barrier?.call('started');
    if (capture) {
      // Only after every role has verified both isolated, non-relay peers.
      elapsed.start();
      limit = Timer(captureWindow, stopInputs);
      check(live!.startCamera(), 'physical camera start');
      stdout.writeln(
        'Windows capture camera started at ${elapsed.elapsedMilliseconds} ms',
      );
      await Future<void>.delayed(Duration.zero);
      check(
        limit != null && elapsed.elapsed < captureWindow,
        'camera startup deadline',
      );
      live.setMicMuted(false);
      stdout.writeln(
        'Windows capture audio requested at ${elapsed.elapsedMilliseconds} ms',
      );
    }
    if (physicalRoom) {
      await barrier!('inputs');
    }
    var cameraActive = false;
    var micPackets = 0;
    final decoded = List.filled(incoming.length, 0);
    final audio = List.filled(incoming.length, 0);
    final emitted = List.filled(incoming.length, 0);
    bool ready() =>
        decoded.every((n) => n >= 10) &&
        audio.every((n) => n >= 20) &&
        emitted.every((n) => n >= 4800);
    for (var tick = 0; tick < (physicalRoom ? 300 : 240); tick++) {
      if (capture && limit == null) break;
      onTick?.call(tick);
      for (final MapEntry(key: i, value: e) in engines.entries) {
        if (capture) continue;
        frames[i].fillRange(0, width * 8, tick % 2 == 0 ? 32 : 200);
        check(e.pushVideoFrame(frames[i], uv, uv, width, height), 'push $i');
      }
      for (var part = 0; part < 4; part++) {
        final seq = tick * 4 + part + 1;
        rtp.setUint16(2, seq);
        rtp.setUint32(4, seq * 960);
        for (final (index, (src, _)) in outgoing.indexed) {
          if (capture) continue;
          rtp.setUint32(8, _audioSsrc(ids[src]));
          final rc = send(handles[index], packet, 15);
          check(rc == 0, 'inject audio src=$src link=$index seq=$seq rc=$rc');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (final (index, (src, dst)) in incoming.indexed) {
        final id = NodeId(ids[src]);
        final frame = controller == null
            ? engines[dst]!.peerVideoFrame(id)
            : controller.videoFrameFor(id).value;
        if (frame == null || identical(frame, lastFrames[index])) continue;
        lastFrames[index] = frame;
        if (physicalRoom && src == 2) {
          check(
            frame.width > 0 &&
                frame.height > 0 &&
                frame.rgba.length == frame.width * frame.height * 4,
            'camera frame',
          );
          decoded[index]++;
          continue;
        }
        final red = frame
            .rgba[4 * ((frame.height ~/ 2) * frame.width + frame.width ~/ 2)];
        check(
          (red - (48 + 72 * src)).abs() < 30,
          'wrong source $src -> $dst ($red)',
        );
        decoded[index]++;
      }
      if (tick % 10 == 9) {
        final stats = engines.map((i, e) => MapEntry(i, e.getStats()));
        if (capture) {
          cameraActive |= stats[2]!['camera_capturing'] == 1;
          micPackets = stats[2]!['audio_tx_payload_pkts'] as int? ?? 0;
        }
        for (final (index, (src, dst)) in incoming.indexed) {
          final key = NodeId(ids[src]).hex;
          final rx = stats[dst]!['audio_receivers']?[key];
          audio[index] = rx?['audio_rx_pkts'] as int? ?? 0;
          emitted[index] = rx?['audio_output_emitted_samples'] as int? ?? 0;
        }
        if (physicalRoom && (tick % 40 == 19)) {
          final own = stats[role]!;
          stdout.writeln(
            'Windows group $role tick=$tick camera=${own['camera_capturing']} '
            'encoded=${own['video_tx_frames']} mic=${own['audio_tx_payload_pkts']} '
            'decoded=$decoded packets=$audio emitted=$emitted',
          );
        }
        if (ready() &&
            (await allReady?.call() ?? true) &&
            (!capture || (cameraActive && micPackets >= 20))) {
          break;
        }
      }
    }
    stopInputs();
    if (capture) {
      await onInputsStopped!();
      stdout.writeln(
        'Windows capture camera=$cameraActive mic packets=$micPackets stopped',
      );
      check(cameraActive && micPackets >= 20, 'physical input missing');
      check(live!.getStats()['camera_capturing'] == -1, 'camera still active');
    }
    stdout.writeln(
      'Windows group decoded frames $decoded, Opus packets $audio, emitted samples $emitted',
    );
    check(decoded.every((n) => n >= 10), 'missing video');
    check(audio.every((n) => n >= 20), 'missing audio');
    check(emitted.every((n) => n >= 4800), 'missing audio playout');
    if (barrier != null) {
      // Do not tear down the receiver while another peer is still sending.
      await barrier('sent');
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    if (live != null) return;
    for (final e in engines.values) {
      check(e.stopVideo(), 'stop video');
      check(e.stopAudio(), 'stop audio');
    }
    for (final (src, dst) in outgoing) {
      check(engines[src]!.removePeer(NodeId(ids[dst])), 'remove $src -> $dst');
    }
  } finally {
    stopInputs();
    calloc.free(packet);
    if (live == null) {
      for (final e in engines.values.toList().reversed) {
        e.dispose();
      }
    }
  }
  stdout.writeln('Windows native room closed');
}

// The controller cannot enable capture. Only the bounded physical test
// above may open the native inputs directly after the room is ready.
class _MutedEngine implements GroupAudioEngine {
  _MutedEngine(this.native) {
    native.setMicMuted(true);
  }
  final NativeGroupAudioEngine native;
  final channels = <NodeId, int>{};
  @override
  bool addPeer({required int channel, required NodeId peer}) {
    if (!native.addPeer(channel: channel, peer: peer)) return false;
    channels[peer] = channel;
    return true;
  }

  @override
  bool removePeer(NodeId peer) {
    channels.remove(peer);
    return native.removePeer(peer);
  }

  @override
  bool startAudio() => native.startAudio();

  @override
  bool stopAudio() => native.stopAudio();

  @override
  void setMicMuted(bool muted) => native.setMicMuted(true);

  @override
  bool get supportsNoiseSuppression => native.supportsNoiseSuppression;
  @override
  bool setNoiseSuppression(bool enabled) => native.setNoiseSuppression(enabled);

  @override
  int peerRxPackets(NodeId peer) => native.peerRxPackets(peer);

  @override
  Map<String, dynamic> getStats() => native.getStats();

  @override
  bool get supportsAudioBudget => native.supportsAudioBudget;

  @override
  bool setAudioBudget({required int packetMs, required int payloadBps}) =>
      native.setAudioBudget(packetMs: packetMs, payloadBps: payloadBps);

  @override
  bool get supportsLowRateVideo => native.supportsLowRateVideo;

  @override
  bool get supportsVideoSendPause => native.supportsVideoSendPause;

  @override
  bool setVideoSendPaused(bool paused) => native.setVideoSendPaused(paused);

  @override
  bool setAudioSourcePressure(
    bool? pressured, {
    DateTime? sampledAt,
    DateTime? growthHoldStartedAt,
  }) => native.setAudioSourcePressure(
    pressured,
    sampledAt: sampledAt,
    growthHoldStartedAt: growthHoldStartedAt,
  );

  @override
  bool setVideoBitrate({required int maxBitrateKbps, required num maxFps}) =>
      native.setVideoBitrate(maxBitrateKbps: maxBitrateKbps, maxFps: maxFps);

  @override
  bool startVideo() => native.startVideo();

  @override
  bool stopVideo() => native.stopVideo();

  @override
  bool startCamera() => true;

  @override
  bool stopCamera() => true;

  @override
  bool startScreen({String? sourceId}) => false;

  @override
  bool stopScreen() => native.stopScreen();

  @override
  List<MediaDevice> listScreens() => native.listScreens();

  @override
  bool pushVideoFrame(
    Uint8List y,
    Uint8List u,
    Uint8List v,
    int width,
    int height,
  ) => native.pushVideoFrame(y, u, v, width, height);

  @override
  VeilVideoFrame? peerVideoFrame(NodeId peer) => native.peerVideoFrame(peer);

  @override
  VeilVideoFrame? localVideoFrame() => native.localVideoFrame();

  @override
  void dispose() => native.dispose();
}
