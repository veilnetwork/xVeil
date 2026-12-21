import 'dart:ffi';
import 'dart:typed_data';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/state/call_network_activity.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service.dart' show GroupService;
import 'package:xveil/state/veil_group_call_media.dart';
import 'mesh_call_media.dart';

// The room controller owns the channels. Keep callbacks alive until it has
// closed every native handle, including one retired by a repeated JOIN.
class MeshRoomEngine implements GroupAudioEngine {
  MeshRoomEngine(this.client, this.lib, this.routes);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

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
      media.releaseCallback();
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
  int peerRxPackets(NodeId peer) => peers[peer]?.rxPackets ?? 0;
  @override
  VeilVideoFrame? localVideoFrame() => null;
  @override
  VeilVideoFrame? peerVideoFrame(NodeId peer) {
    final link = peers[peer];
    if (link == null || !link.freshVideo) return null;
    // The native probe validates the picture and discards the pixels.
    // Notify the video watchdog only once per fresh decoded image.
    link.freshVideo = false;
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

(GroupCallService, MeshRoomEngine) startMeshRoom(
  DynamicLibrary lib,
  GroupService groups,
  VeilFlutterTransport client,
  Future<bool> Function(NodeId) allowDirect,
) {
  final routes = VeilGroupMediaChannelTransport(
    client,
    allowDirect: allowDirect,
  );
  final engine = MeshRoomEngine(client, lib, routes);
  final media = roomController(groups, routes, (_) => engine);
  final service = GroupCallService(groups, media: media)..start();
  return (service, engine);
}

VeilGroupCallMediaController roomController(
  GroupService groups,
  VeilGroupMediaChannelTransport routes,
  GroupAudioEngineFactory factory,
) => VeilGroupCallMediaController(
  routes,
  engineFactory: factory,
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

Future<void> paceMeshMedia(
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
