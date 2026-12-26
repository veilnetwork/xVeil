import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:xveil/core/elapsed_clock.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/state/call_service.dart';
import 'package:xveil/state/veil_call_media.dart'
    show openSealedCallMediaChannel, callMediaRoutePeer;

typedef _Receive = Void Function(Pointer<Void>, Pointer<Uint8>, Size);

final codecProbe = switch (Platform.environment['XV_RTP_PROBE']) {
  final String path => DynamicLibrary.open(path),
  null =>
    const bool.fromEnvironment('PROBE_ROOM_CODECS')
        ? DynamicLibrary.open('libroom_probe.so')
        : null,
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
  int rxPackets = 0;
  bool freshVideo = false;
  void Function(int kind, int sequence)? track;
  NativeCallable<_Receive>? _receiver;
  int? channel;
  final elapsedNow = startElapsedClock();
  @override
  DateTime? lastMediaRxAt;
  @override
  Future<DateTime?> readLatestMediaRxAt() async => lastMediaRxAt;
  void Function(int)? onPacket;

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
      rxPackets++;
      if (report != nullptr) {
        decoded.add(report.address);
        if (report.address >= 4) freshVideo = true;
        track?.call(report.address, length);
      } else {
        lastMediaRxAt = elapsedNow();
        received.add(length);
        onPacket?.call(length);
      }
    });
    final roomProbe = Platform.environment['XV_ROOM_RTP'];
    if (roomProbe != null ||
        (const bool.fromEnvironment('PROBE_ROOM') && codecProbe == null)) {
      final callback = DynamicLibrary.open(
        roomProbe ?? 'libroom_probe.so',
      ).lookup<NativeFunction<_Receive>>('room_receive');
      return register(id, callback, receiver.nativeFunction.cast()) == 0;
    }
    final probe = codecProbe;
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
    final rc = trySend(video: video, size: video ? videoSize : audioSize);
    if (rc != 0) throw StateError('media send failed: $rc');
  }

  int trySend({required bool video, required int size}) {
    final packet = Uint8List(size);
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
    return client.sendMediaDatagram(channel!, packet);
  }

  void sendRoomPacket(int stream, int seq, int length) {
    final packet = Uint8List(length);
    final video = stream > 3;
    final header = ByteData.sublistView(packet);
    header.setUint8(0, 0x80);
    header.setUint8(1, video ? 0xe0 : 111);
    header.setUint16(2, seq);
    header.setUint32(4, seq * (video ? 3600 : 960));
    header.setUint32(8, stream);
    _send(packet);
  }

  void _send(Uint8List packet) {
    final rc = client.sendMediaDatagram(channel!, packet);
    if (rc != 0) throw StateError('media send failed: $rc');
  }

  int audioSequence = 0;
  int videoSequence = 0;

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
    final encode = codecProbe!
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32, Int32),
          int Function(Pointer<Uint8>, int, int)
        >('fixture_payload');
    final raw = calloc<Uint8>(1013);
    try {
      final size = encode(raw + 12, video ? 1 : 0, side);
      if (size < 1 || size > 1001) throw StateError('invalid RTP size $size');
      final packet = raw.asTypedList(12 + size);
      final header = ByteData.sublistView(packet);
      header.setUint8(0, 0x80);
      header.setUint8(1, video ? 0xe0 : 111);
      final seq = video ? ++videoSequence : ++audioSequence;
      header.setUint16(2, seq);
      header.setUint32(4, seq * (video ? 3600 : 960));
      header.setUint32(8, 0x58000000 + 2 * side + (video ? 1 : 0));
      _send(packet);
    } finally {
      calloc.free(raw);
    }
  }

  @override
  Future<void> stop() async {
    if (channel != null) client.closeMediaChannel(channel!);
    channel = null;
    lastMediaRxAt = null;
    releaseCallback();
  }

  void releaseCallback() {
    _receiver?.close();
    _receiver = null;
  }
}
