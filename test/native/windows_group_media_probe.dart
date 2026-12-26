// Opt-in Windows x64 probe. Use only a verified veil_media.dll and
// windows_camera_loopback_transport.cpp compiled with XVEIL_GROUP_PROBE.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/state/veil_group_call_media.dart';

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

void main() {
  test(
    'Windows native room receives injected Opus and exchanges synthetic video',
    _room,
    skip:
        !Platform.isWindows ||
        Platform.environment['XVEIL_WINDOWS_GROUP_PROBE'] != '1',
  );
}

Future<void> _room() async {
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
  final stub = DynamicLibrary.open(
    File.fromUri(dll.parent.uri.resolve('veilclient_ffi.dll')).path,
  );
  final channels = stub.lookupFunction<Int32 Function(), int Function()>(
    'probe_group_channels',
  );
  check(channels() == 6, 'Use the isolated group loopback fixture');
  final ids = List.generate(3, (i) => Uint8List(32)..fillRange(0, 32, i + 1));
  check(VeilGroupCallMediaController.isSupportedPlatform, 'room unavailable');
  final engines = <NativeGroupAudioEngine>[];
  final links = [(0, 1), (1, 0), (0, 2), (2, 0), (1, 2), (2, 1)];
  const width = 320, height = 180, area = width * height;
  final uv = Uint8List(area ~/ 4)..fillRange(0, area ~/ 4, 128);
  final frames = List.generate(
    3,
    (i) => Uint8List(area)..fillRange(0, area, 48 + 72 * i),
  );
  // Muted senders have no capture clock. Inject 20 ms of Opus silence
  // per channel at the datagram boundary, never unmute a real microphone.
  final send = stub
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
    for (final id in ids) {
      final engine = NativeGroupAudioEngine.createWithSyntheticCamera(id)!;
      engines.add(engine);
      engine.setMicMuted(true);
    }
    for (final (index, (src, dst)) in links.indexed) {
      check(
        engines[src].addPeer(channel: 42 + index, peer: NodeId(ids[dst])),
        'add $src -> $dst',
      );
    }
    for (final e in engines) {
      check(e.startAudio(), 'muted audio');
      check(e.startVideo(), 'video');
    }
    final decoded = List.filled(6, 0);
    final audio = List.filled(6, 0);
    final emitted = List.filled(6, 0);
    bool ready() =>
        decoded.every((n) => n >= 10) &&
        audio.every((n) => n >= 20) &&
        emitted.every((n) => n >= 4800);
    for (var tick = 0; tick < 150; tick++) {
      for (final (i, e) in engines.indexed) {
        frames[i].fillRange(0, width * 8, tick % 2 == 0 ? 32 : 200);
        check(e.pushVideoFrame(frames[i], uv, uv, width, height), 'push $i');
      }
      for (var part = 0; part < 4; part++) {
        final seq = tick * 4 + part + 1;
        rtp.setUint16(2, seq);
        rtp.setUint32(4, seq * 960);
        for (final (index, (src, _)) in links.indexed) {
          rtp.setUint32(8, _audioSsrc(ids[src]));
          check(send(42 + index, packet, 15) == 0, 'inject audio');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (final (index, (src, dst)) in links.indexed) {
        final frame = engines[dst].peerVideoFrame(NodeId(ids[src]));
        if (frame == null) continue;
        final red = frame
            .rgba[4 * ((frame.height ~/ 2) * frame.width + frame.width ~/ 2)];
        check(
          (red - (48 + 72 * src)).abs() < 30,
          'wrong source $src -> $dst ($red)',
        );
        decoded[index]++;
      }
      if (tick % 10 == 9) {
        final stats = engines.map((e) => e.getStats()).toList();
        for (final (index, (src, dst)) in links.indexed) {
          final key = (src + 1).toRadixString(16).padLeft(2, '0') * 32;
          final rx = stats[dst]['audio_receivers']?[key];
          audio[index] = rx?['audio_rx_pkts'] as int? ?? 0;
          emitted[index] = rx?['audio_output_emitted_samples'] as int? ?? 0;
        }
        if (ready()) break;
      }
    }
    stdout.writeln(
      'Windows group decoded frames $decoded, injected Opus packets $audio, emitted samples $emitted',
    );
    check(decoded.every((n) => n >= 10), 'missing video');
    check(audio.every((n) => n >= 20), 'missing injected audio');
    check(emitted.every((n) => n >= 4800), 'missing audio playout');
    for (final e in engines) {
      check(e.stopVideo(), 'stop video');
      check(e.stopAudio(), 'stop audio');
    }
    for (final (src, dst) in links) {
      check(engines[src].removePeer(NodeId(ids[dst])), 'remove $src -> $dst');
    }
  } finally {
    calloc.free(packet);
    for (final e in engines.reversed) {
      e.dispose();
    }
  }
  stdout.writeln('Windows native room closed');
}
