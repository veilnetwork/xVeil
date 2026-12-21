import 'dart:async';

import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/state/call_service.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';

import 'mesh_call_media.dart';

/// One end of a two-process call. Only the test barriers use adb.
class MeshPeerCalls {
  MeshPeerCalls(
    this.media,
    MessagingService chat,
    this.peer,
    P2PEndpointService endpoints,
  ) {
    calls = CallService(
      chat,
      media: media,
      localAllowsP2P: (id) async => id == peer,
      peerReachableForP2P: endpoints.ensureReady,
    )..start();
  }

  final MeshCallMedia media;
  final NodeId peer;
  late final CallService calls;

  Future<void> _wait(String step, bool Function() ready) async {
    final clock = Stopwatch()..start();
    while (!ready()) {
      if (clock.elapsed.inSeconds >= 40) {
        throw StateError(
          '$step: ${calls.current?.status}, ${media.received.length} packets',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> connect({required bool caller, required bool video}) async {
    media.received.clear();
    if (!caller) {
      await _wait('ringing', () => calls.current?.status == CallStatus.ringing);
      if (calls.current?.peer != peer) throw StateError('wrong caller');
    }
    final result = caller
        ? await calls.placeCall(peer, CallMedia(audio: true, video: video))
        : await calls.accept();
    if (result != CallSetupResult.submitted) {
      throw StateError('call setup $result');
    }
    await _wait(
      'active',
      () => calls.current?.status == CallStatus.active && media.channel != null,
    );
    _checkRoute(video);
  }

  void _checkRoute(bool video) {
    final call = calls.current;
    if (call == null ||
        call.status != CallStatus.active ||
        !call.media.audio ||
        call.media.video != video ||
        call.transport != CallTransportKind.p2p ||
        media.activeTransport != CallTransportKind.p2p) {
      throw StateError('expected active direct call with video=$video');
    }
  }

  Future<void> exchange({required bool video, required bool phone}) async {
    // The FFI callback may only inspect the datagram length after delivery.
    // Use disjoint lengths per direction, packet and media kind.
    const ticks = 250;
    final clock = Stopwatch()..start();
    for (var i = 0; i < ticks; i++) {
      final delay = Duration(milliseconds: i * 20) - clock.elapsed;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      _checkRoute(video);
      media.send(video: false, audioSize: 64 + (phone ? ticks : 0) + i);
      if (video && i.isEven) {
        media.send(
          video: true,
          videoSize: 650 + (phone ? ticks ~/ 2 : 0) + i ~/ 2,
        );
      }
    }
    final expected = <int>{
      for (var i = 0; i < ticks; i++) 64 + (phone ? 0 : ticks) + i,
      if (video)
        for (var i = 0; i < ticks ~/ 2; i++) 650 + (phone ? 0 : ticks ~/ 2) + i,
    };
    await _wait('RTP', () => media.received.length >= expected.length);
    _checkRoute(video);
    if (media.received.length != expected.length ||
        !media.received.toSet().containsAll(expected)) {
      throw StateError('duplicate or unexpected RTP');
    }
  }

  Future<void> finish({required bool caller}) async {
    if (caller) await calls.hangup();
    await _wait('hangup', () => calls.current == null && media.channel == null);
  }

  Future<void> close() async {
    calls.dispose();
    await media.stop();
  }
}
