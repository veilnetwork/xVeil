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
      elapsedNow: media.elapsedNow,
      overlaySessionAdmissions: media.client.overlaySessionAdmissions,
      networkAttachments: media.client.networkAttachments,
      readNetworkChangeGeneration: () => media.client.networkChangeGeneration,
      localAllowsP2P: (id) async => id == peer,
      peerReachableForP2P: endpoints.ensureReady,
    )..start();
  }

  final MeshCallMedia media;
  final NodeId peer;
  late final CallService calls;
  int verifiedPackets = 0;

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
    verifiedPackets = 0;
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

  Future<void> exchange({
    required bool video,
    required bool phone,
    bool afterSwitch = false,
  }) async {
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
    // A final outage probe may arrive while the next block is starting.
    final packets = afterSwitch
        ? media.received.where((n) => n < 900 || n > 907)
        : media.received;
    await _wait('RTP', () => packets.length >= expected.length);
    _checkRoute(video);
    if (packets.length != expected.length ||
        !packets.toSet().containsAll(expected)) {
      throw StateError('duplicate or unexpected RTP');
    }
    verifiedPackets += expected.length;
  }

  /// Keep the native channel sending through the outage. The only thing
  /// coordinated over adb is which stage both participants have reached.
  Future<int> handover({
    required bool phone,
    required Future<void> Function() switchLink,
    required Future<void> Function(String) barrier,
  }) async {
    _checkRoute(true);
    final id = calls.current!.callId;
    final channel = media.channel!;
    final clock = Stopwatch()..start();
    Duration? last;
    var gap = Duration.zero;
    var wifi = false;
    var interrupted = false;
    final seen = <int>{};
    // Non-overlapping lengths per sender, medium and uplink. Only publish
    // the second pair after re-admission at the signed address.
    final remote = phone ? 900 : 904;
    media.onPacket = (length) {
      if (length < remote || length >= remote + 4) return;
      seen.add(length);
      final now = clock.elapsed;
      final previous = last;
      if (previous != null && now - previous > gap) gap = now - previous;
      last = now;
    };
    void verify() {
      _checkRoute(true);
      if (interrupted ||
          calls.current!.callId != id ||
          media.channel != channel) {
        throw StateError('video call or channel replaced');
      }
    }

    final timer = Timer.periodic(const Duration(milliseconds: 20), (timer) {
      if (calls.current?.callId != id || media.channel != channel) {
        interrupted = true;
        timer.cancel();
        return;
      }
      final size = (phone ? 904 : 900) + (wifi ? 2 : 0);
      // A datagram can be refused or lost while the session is down.
      media.trySend(video: false, size: size);
      if (timer.tick.isEven) media.trySend(video: true, size: size + 1);
    });
    try {
      await _wait('USB media', () => seen.containsAll([remote, remote + 1]));
      await barrier('usb-media');
      await switchLink();
      verify();
      wifi = true;
      await _wait('Wi-Fi media', () {
        verify();
        return seen.containsAll([remote + 2, remote + 3]);
      });
      await barrier('wifi-media');
      verify();
    } finally {
      timer.cancel();
      media.onPacket = null;
    }
    media.received.clear();
    await barrier('wifi-stream');
    await exchange(video: true, phone: phone, afterSwitch: true);
    verify();
    return gap.inMilliseconds;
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
