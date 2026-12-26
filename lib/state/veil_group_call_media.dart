import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:veil_flutter/veil_flutter.dart' show VeilException;
import 'package:veil_media/veil_media.dart';

import '../core/ids.dart';
import '../core/elapsed_clock.dart';
import '../core/log.dart';
import '../core/capture_resource_lifetime.dart';
import '../core/diagnostic_audio_output.dart';
import '../core/diagnostic_journal.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/storage/profile_preferences.dart';
import '../domain/group_call.dart';
import '../domain/call_signal.dart';
import 'android_call_foreground.dart';
import 'android_camera_capture.dart';
import 'android_screen_capture.dart';
import 'call_service.dart' show CallMediaDevice, screenSourceDeviceKind;
import 'call_camera_state.dart';
import 'call_audio_route.dart';
import 'call_microphone_state.dart';
import 'call_network_activity.dart';
import 'desktop_screen_capture_start.dart';
import 'call_bitrate_adapter.dart';
import 'call_audio_receive_activity.dart';
import 'call_audio_source_pressure.dart';
import 'group_call_service.dart';
import 'group_call_audio_adapter.dart';
import 'group_call_source_priority.dart';
import 'mac_media_permissions.dart';
import 'media_ffi.dart';

abstract interface class GroupMediaChannelTransport {
  Future<Uint8List> localNodeId();

  /// Open a media datagram channel to one room participant. The keys are
  /// required for the same reason as in a 1:1 call: the channel seals every
  /// cell with them and has no unsealed mode.
  Future<int> open(
    NodeId peer, {
    required Uint8List txKey,
    required Uint8List rxKey,
  });

  void close(int channel);

  /// Returns true for a queued or already pending native route refresh.
  bool repair(int channel);

  /// Select only this endpoint's independent screen producer.
  int setScreenSharing(int channel, bool on);

  /// Expiring, endpoint-local source admission; never sent to room peers.
  Future<bool> reportLocalSourcePressure({
    required bool pressured,
    required DateTime sampledAt,
    DateTime? growthHoldStartedAt,
  });
}

class VeilGroupMediaChannelTransport implements GroupMediaChannelTransport {
  VeilGroupMediaChannelTransport(this._transport, {this.allowDirect});

  // Membership alone never initiates a dial or shares an address. Only reuse
  // a session already admitted by the node for this specific participant.
  final Future<bool> Function(NodeId)? allowDirect;
  final _direct = <int>{};

  Future<bool> _canUseDirect(NodeId peer, {bool keepOnTimeout = false}) async {
    final allowed = allowDirect;
    if (allowed == null) return false;
    const deadline = Duration(milliseconds: 600);
    try {
      final status = await _transport
          .peerPnetStatus(peer.bytes)
          .timeout(deadline);
      if (!status.admitted) return false;
    } on TimeoutException {
      if (!keepOnTimeout) return false;
    } on VeilException catch (error) {
      if (!keepOnTimeout || !error.message.contains('pnet_status timed out')) {
        return false;
      }
    } catch (_) {
      return false;
    }
    // A stalled admission query is inconclusive only for a live direct
    // channel. Consent must still be positively confirmed on every check.
    try {
      return await allowed(peer).timeout(deadline);
    } catch (_) {
      return false;
    }
  }

  bool isDirect(int channel) => _direct.contains(channel);

  Future<bool> routeChanged(
    NodeId peer,
    int channel, {
    required bool receiving,
  }) async {
    final direct = isDirect(channel);
    return await _canUseDirect(peer, keepOnTimeout: direct && receiving) !=
        direct;
  }

  final VeilFlutterTransport _transport;

  @override
  // The authenticated room roster names identities. A linked device's SDK
  // node id differs: using it opens a channel to our own roster entry and
  // derives keys/SSRCs that the other participants cannot reproduce.
  Future<Uint8List> localNodeId() async =>
      (await _transport.peerFacingNodeId()).bytes;

  @override
  Future<int> open(
    NodeId peer, {
    required Uint8List txKey,
    required Uint8List rxKey,
  }) async {
    if (await _canUseDirect(peer)) {
      int? channel;
      try {
        channel = await _transport.openMediaChannel(
          peer.bytes,
          txKey: txKey,
          rxKey: rxKey,
          direct: true,
        );
      } catch (_) {
        // Admission can disappear between the probe and the native open.
      }
      if (channel != null) {
        // Do not hand a handle to the engine after permission was withdrawn.
        if (await _canUseDirect(peer)) {
          _direct.add(channel);
          return channel;
        }
        _transport.closeMediaChannel(channel);
      }
    }
    return _transport.openMediaChannel(peer.bytes, txKey: txKey, rxKey: rxKey);
  }

  @override
  int setScreenSharing(int channel, bool on) =>
      _transport.setMediaScreenSharing(channel, on);

  @override
  void close(int channel) {
    _direct.remove(channel);
    _transport.closeMediaChannel(channel);
  }

  @override
  bool repair(int channel) {
    final result = _transport.repairMediaChannel(channel);
    return result == 0 || result == 1;
  }

  @override
  Future<bool> reportLocalSourcePressure({
    required bool pressured,
    required DateTime sampledAt,
    DateTime? growthHoldStartedAt,
  }) => _transport.reportLocalSourcePressure(
    pressured: pressured,
    sampledAt: sampledAt,
    growthHoldStartedAt: growthHoldStartedAt,
  );
}

/// Resolves the room-scoped root secret the per-pair media keys hang off.
/// Null means this device cannot seal for that room, and therefore must not
/// open a media channel into it.
typedef GroupCallMediaSecretResolver =
    Future<Uint8List?> Function(GroupCall call);

Uint8List _groupMediaHash(Iterable<List<int>> parts) {
  final builder = BytesBuilder(copy: false);
  for (final part in parts) {
    builder.add(part);
  }
  final material = builder.takeBytes();
  try {
    return Uint8List.fromList(sha256.convert(material).bytes);
  } finally {
    material.fillRange(0, material.length, 0);
  }
}

/// Directional media keys for ONE pair of room participants, derived from the
/// room's [roomSecret] and the two node ids.
///
/// The pair master is order-independent (ids sorted), so both endpoints agree;
/// the directional keys are order-DEPENDENT, so A's tx is B's rx. Every member
/// of the room can derive every pair's keys, and that is not a weakness here:
/// who said what is settled by the signature the sender puts on its call
/// signal, while this seal exists to keep the RELAYS carrying the datagrams —
/// which are not members — out of the audio.
@visibleForTesting
({Uint8List txKey, Uint8List rxKey}) deriveGroupCallMediaKeys({
  required Uint8List roomSecret,
  required NodeId localNode,
  required NodeId peerNode,
}) {
  if (roomSecret.length != 32) {
    throw ArgumentError('roomSecret must be 32 bytes');
  }
  if (localNode == peerNode) {
    throw ArgumentError('a participant has no media channel to itself');
  }
  final ordered = localNode.hex.compareTo(peerNode.hex) < 0
      ? [localNode, peerNode]
      : [peerNode, localNode];
  Uint8List? master;
  try {
    master = _groupMediaHash([
      utf8.encode('xveil/group-call-media/pair/v1'),
      const [0],
      roomSecret,
      const [0],
      ordered[0].bytes,
      ordered[1].bytes,
    ]);
    Uint8List directionKey(NodeId from, NodeId to) => _groupMediaHash([
      utf8.encode('xveil/group-call-media/direction/v1'),
      const [0],
      master!,
      from.bytes,
      to.bytes,
    ]);
    return (
      txKey: directionKey(localNode, peerNode),
      rxKey: directionKey(peerNode, localNode),
    );
  } finally {
    master?.fillRange(0, master.length, 0);
  }
}

abstract interface class GroupAudioEngine {
  bool addPeer({required int channel, required NodeId peer});
  bool removePeer(NodeId peer);
  bool startAudio();
  bool stopAudio();
  void setMicMuted(bool muted);
  bool get supportsNoiseSuppression => false;
  bool setNoiseSuppression(bool enabled) => false;
  int peerRxPackets(NodeId peer);
  Map<String, dynamic> getStats() => const {};
  bool get supportsAudioBudget => false;
  bool setAudioBudget({required int packetMs, required int payloadBps}) =>
      false;
  bool setVideoBitrate({required int maxBitrateKbps, required num maxFps}) =>
      false;
  bool get supportsLowRateVideo => false;
  bool get supportsVideoSendPause => false;
  bool setVideoSendPaused(bool paused) => false;
  bool setAudioSourcePressure(
    bool? pressured, {
    DateTime? sampledAt,
    DateTime? growthHoldStartedAt,
  }) => false;
  bool startVideo() => false;
  bool stopVideo() => true;
  bool startCamera() => false;
  bool stopCamera() => true;
  bool startScreen({String? sourceId}) => false;
  bool stopScreen() => true;
  List<MediaDevice> listScreens() => const [];
  bool pushVideoFrame(
    Uint8List y,
    Uint8List u,
    Uint8List v,
    int width,
    int height,
  ) => false;
  VeilVideoFrame? peerVideoFrame(NodeId peer) => null;
  VeilVideoFrame? localVideoFrame() => null;
  void dispose();
}

typedef GroupAudioEngineFactory = GroupAudioEngine? Function(Uint8List localId);

@visibleForTesting
bool supportsNativeGroupMedia(String operatingSystem, {Abi? abi}) {
  if (operatingSystem == 'windows') {
    return (abi ?? Abi.current()) == Abi.windowsX64;
  }
  return const {'macos', 'ios', 'android', 'linux'}.contains(operatingSystem);
}

class NativeGroupAudioEngine implements GroupAudioEngine {
  NativeGroupAudioEngine._(this._engine, {this._syntheticCamera = false});

  final VeilGroupMediaEngine _engine;
  final bool _syntheticCamera;

  static NativeGroupAudioEngine? create(Uint8List localId) {
    final engine = VeilGroupMediaEngine.create(localId: localId);
    return engine == null ? null : NativeGroupAudioEngine._(engine);
  }

  /// The test-hook library feeds its moving image from `startVideo`.
  @visibleForTesting
  static NativeGroupAudioEngine? createWithSyntheticCamera(Uint8List localId) {
    final engine = VeilGroupMediaEngine.create(localId: localId);
    return engine == null
        ? null
        : NativeGroupAudioEngine._(engine, syntheticCamera: true);
  }

  @override
  bool addPeer({required int channel, required NodeId peer}) =>
      _engine.addPeer(veilChan: channel, peerId: peer.bytes);

  @override
  bool removePeer(NodeId peer) => _engine.removePeer(peer.bytes);

  @override
  bool startAudio() => _engine.startAudio();

  @override
  bool stopAudio() => _engine.stopAudio();

  @override
  void setMicMuted(bool muted) => _engine.setMicMuted(muted);

  @override
  bool get supportsNoiseSuppression => _engine.supportsNoiseSuppression;
  @override
  bool setNoiseSuppression(bool enabled) =>
      _engine.setNoiseSuppression(enabled);

  @override
  int peerRxPackets(NodeId peer) => _engine.peerRxPackets(peer.bytes);

  @override
  Map<String, dynamic> getStats() => _engine.getStats();

  @override
  bool get supportsAudioBudget => _engine.supportsAudioBudget;

  @override
  bool setAudioBudget({required int packetMs, required int payloadBps}) =>
      _engine.setAudioBudget(packetMs: packetMs, payloadBps: payloadBps);

  @override
  bool get supportsLowRateVideo => _engine.supportsLowRateVideo;

  @override
  bool get supportsVideoSendPause => _engine.supportsVideoSendPause;

  @override
  bool setVideoSendPaused(bool paused) => _engine.setVideoSendPaused(paused);

  @override
  bool setAudioSourcePressure(
    bool? pressured, {
    DateTime? sampledAt,
    DateTime? growthHoldStartedAt,
  }) => _engine.setAudioSourcePressure(
    pressured,
    sampledAt: sampledAt,
    growthHoldStartedAt: growthHoldStartedAt,
  );

  @override
  bool setVideoBitrate({required int maxBitrateKbps, required num maxFps}) =>
      _engine.setVideoBitrate(maxBitrateKbps: maxBitrateKbps, maxFps: maxFps);

  @override
  bool startVideo() => _engine.startVideo();

  @override
  bool stopVideo() => _engine.stopVideo();

  @override
  bool startCamera() => _syntheticCamera || _engine.startCamera();

  @override
  bool stopCamera() => _engine.stopCamera();

  @override
  bool startScreen({String? sourceId}) =>
      _engine.startScreen(sourceId: sourceId);

  @override
  bool stopScreen() => _engine.stopScreen();

  @override
  List<MediaDevice> listScreens() => _engine.listScreenInputs();

  @override
  bool pushVideoFrame(
    Uint8List y,
    Uint8List u,
    Uint8List v,
    int width,
    int height,
  ) => _engine.pushVideoFrame(y, u, v, width, height);

  @override
  VeilVideoFrame? peerVideoFrame(NodeId peer) =>
      _engine.getPeerVideoFrame(peer.bytes);

  @override
  VeilVideoFrame? localVideoFrame() => _engine.getLocalVideoFrame();

  @override
  void dispose() => _engine.dispose();
}

/// Production N-party audio/video controller.
///
/// One native engine owns the microphone, Opus/VP8 encoders, shared capture
/// source and WebRTC mixer. Dart reconciles the authenticated room roster,
/// pumps Android camera I420 into the native source, and pulls only the latest
/// decoded RGBA frames for UI rendering. RTP/RTCP and decoded PCM stay native.
class VeilGroupCallMediaController implements GroupCallMediaController {
  VeilGroupCallMediaController(
    this._transport, {
    required GroupCallMediaSecretResolver roomMediaSecret,
    this._engineFactory = NativeGroupAudioEngine.create,
    Future<void>? audioProcessingReady,
    Future<bool> Function()? requestMicrophone,
    Future<bool> Function()? requestCamera,
    bool? desktopScreenCaptureSupported,
    @visibleForTesting bool? androidCapture,
    @visibleForTesting AndroidCameraCapture Function()? cameraCaptureFactory,
    @visibleForTesting AndroidScreenCaptureFactory? screenCaptureFactory,
    this._statsInterval = const Duration(seconds: 1),
    DateTime Function()? now,
    DateTime Function()? elapsedNow,
    CallNetworkActivity? networkActivity,
  }) : // Public `roomMediaSecret:` param → private field, as with `media:` on
       // GroupCallService.
       // ignore: prefer_initializing_formals
       _roomMediaSecret = roomMediaSecret,
       // Public constructor parameter, private stored readiness gate.
       // ignore: prefer_initializing_formals
       _audioProcessingReady = audioProcessingReady,
       // Public permission seams used by media tests.
       // ignore: prefer_initializing_formals
       _requestMicrophone = requestMicrophone,
       // ignore: prefer_initializing_formals
       _requestCamera = requestCamera,
       _desktopScreenCaptureSupported =
           desktopScreenCaptureSupported ?? Platform.isMacOS,
       _androidCapture = androidCapture ?? Platform.isAndroid,
       _injectedCameraFactory = cameraCaptureFactory,
       _injectedScreenFactory = screenCaptureFactory,
       _now = now ?? DateTime.now,
       _elapsedNow = elapsedNow ?? now ?? startElapsedClock(),
       _networkActivity = networkActivity ?? CallNetworkActivity.shared;

  // Keep this in sync with the platforms that bundle the group-engine ABI.
  static bool get isSupportedPlatform =>
      supportsNativeGroupMedia(Platform.operatingSystem) &&
      (!Platform.isWindows || VeilMediaNative.available());

  bool _noiseSuppressionEnabled = true;
  bool setNoiseSuppression(bool enabled) {
    final engine = _engine;
    if (engine != null) {
      try {
        if (!engine.setNoiseSuppression(enabled)) return false;
      } catch (_) {
        return false;
      }
    }
    _noiseSuppressionEnabled = enabled;
    return true;
  }

  final GroupMediaChannelTransport _transport;
  final GroupCallMediaSecretResolver _roomMediaSecret;
  final GroupAudioEngineFactory _engineFactory;
  final Future<void>? _audioProcessingReady;
  final Future<bool> Function()? _requestMicrophone;
  final Future<bool> Function()? _requestCamera;
  // The injected engine's screen capability can differ from the test host.
  final bool _desktopScreenCaptureSupported;
  final bool _androidCapture;
  final AndroidCameraCapture Function()? _injectedCameraFactory;
  final AndroidScreenCaptureFactory? _injectedScreenFactory;
  final Duration _statsInterval;
  final DateTime Function() _now;
  final DateTime Function() _elapsedNow;
  final CallNetworkActivity _networkActivity;
  final _networkActivityOwner = Object();
  AndroidScreenCaptureSource _screenCaptureFactory(
    VoidCallback onUnexpectedStop,
  ) =>
      _injectedScreenFactory?.call(onUnexpectedStop) ??
      createAndroidScreenCapture(
        onUnexpectedStop,
        captureLifetime: _cameraLifetime,
      );

  AndroidCameraCapture _createAndroidCamera() =>
      _injectedCameraFactory?.call() ??
      AndroidCameraCapture(captureLifetime: _cameraLifetime);
  final Map<String, _GroupPeerChannel> _peers = {};
  final _directPeers = ValueNotifier<Set<NodeId>>(const {});
  ValueListenable<Set<NodeId>> get directPeers => _directPeers;

  void _reportDirectPeers() {
    final transport = _transport;
    if (transport is! VeilGroupMediaChannelTransport) return;
    final current = {
      for (final peer in _peers.values)
        if (transport.isDirect(peer.channel)) peer.nodeId,
    };
    if (!setEquals(current, _directPeers.value)) {
      _directPeers.value = Set.unmodifiable(current);
    }
  }

  bool _screenSourceSelected = false;
  final Map<String, int> _lastRxPackets = {};
  final Map<String, DateTime> _lastRxAt = {};
  final Map<String, DateTime> _lastVideoRxAt = {};
  bool _videoSendPaused = false;
  final Map<String, CallAudioReceiveActivity> _audioReceiveActivity = {};
  final _sourcePressure = CallAudioSourcePressure();
  final Set<String> _expectedMediaPeers = {};
  bool? _sourcePressured;
  int? _lastAudioLatencyRecoveryCount;
  GroupCallAudioAdapter? _audioAdapter;
  GroupCallSourcePriority _sourcePriority = GroupCallSourcePriority();
  bool _sourceFeedbackPending = false;
  int _sourceFeedbackQueued = 0;
  int _sourceFeedbackSkipped = 0;
  bool _supportsAudioReceiveStats = false;
  bool _supportsAudioReceiveAgeStats = false;
  int _peerAudioPlayoutPeers = 0;
  Map<String, dynamic> _latestNativeStats = const {};
  DateTime? _latestNativeStatsAt;

  // The debug API reads the same sample used by the audio-priority policy;
  // polling the API must not cause additional native worker/RTCP sampling.
  Map<String, dynamic> get debugNativeStats => _engine == null
      ? const {}
      : {
          ..._latestNativeStats,
          'local_source_pressured': _sourcePressured,
          'local_source_feedback_queued': _sourceFeedbackQueued,
          'local_source_feedback_skipped': _sourceFeedbackSkipped,
          'local_source_priority': _sourcePriority.diagnostics,
          'video_pause_causes': _bitrateAdapter?.debugPauseCauses,
          'call_network_activity_active': _networkActivity.heldBy(
            _networkActivityOwner,
          ),
          if (_audioAdapter case final adapter?)
            'local_audio_budget': {
              'packet_ms': adapter.target.packetMs,
              'payload_bps': adapter.target.payloadBps,
              'pending': adapter.pending,
              'level': adapter.level,
            },
        };
  DateTime? get debugNativeStatsAt => _latestNativeStatsAt;
  int? get debugMediaEpoch => _engine == null ? null : _mediaEpoch;
  final Set<String> _expectedAudioPeers = {};
  final Map<String, ValueNotifier<VeilVideoFrame?>> _peerVideoFrames = {};
  final ValueNotifier<VeilVideoFrame?> localVideoFrame = ValueNotifier(null);

  GroupAudioEngine? _engine;
  GroupAudioEngine? _audioStoppedEngine;
  int? _engineRequest;
  Timer? _statsTimer;
  Timer? _frameTimer;
  AndroidCameraCapture? _androidCamera;
  int _cameraIntentEpoch = 0;
  // Camera and screen commands can detach a source outside the lifecycle lane.
  // Keep known stop replies with their engine, including late cleanup.
  final _captureRetirements =
      Map<GroupAudioEngine, Set<Future<void>>>.identity();
  final _microphoneForeground = AndroidCallForegroundService.bind();
  final _cameraLifetime = CaptureResourceLifetime.current();
  AndroidScreenCaptureSource? _androidScreen;
  bool _androidScreenPushLogged = false;
  final _screenShareStops =
      StreamController<
        ({GroupAudioEngine engine, int request, int epoch})
      >.broadcast();
  final _cameraFailures = StreamController<GroupCallCameraFailure>.broadcast();
  GroupCallCameraFailure? _cameraOwner;
  bool _startedWithoutCamera = false;
  @override
  bool get startedWithoutCamera => _startedWithoutCamera;
  @override
  Stream<GroupCallCameraFailure> get cameraUnavailable =>
      _cameraFailures.stream;
  bool _videoRunning = false;
  final _cameraState = CallCameraState();
  bool get _cameraEnabled => _cameraState.enabled;
  bool _audioEnabled = false;
  final _microphoneState = CallMicrophoneState();
  CallBitrateAdapter? _bitrateAdapter;
  bool _screenSharing = false;
  String? _selectedScreenId;
  int _screenSelectionEpoch = 0;
  Future<void> _tail = Future<void>.value();
  int _sessionRequestEpoch = 0;
  Completer<void> _sessionSuperseded = Completer<void>();
  final _openingPeers = <(int, NodeId)>{};
  int? _peerRetryRequest;
  static const _peerOpenDeadline = Duration(seconds: 5);
  static const _peerOpenConcurrency = 4;
  Completer<MediaPermissionStatus>? _startPermissionCancellation;

  MediaPermissionStatus? _microphonePermission;
  MediaPermissionStatus? _cameraPermission;
  MediaPermissionStatus? get microphonePermission => _microphonePermission;
  MediaPermissionStatus? get cameraPermission => _cameraPermission;

  Future<MediaPermissionStatus> _permission({
    required bool camera,
    Future<MediaPermissionStatus>? cancellation,
  }) async {
    final request = camera ? _requestCamera : _requestMicrophone;
    final result = request == null
        ? (camera
              ? MacMediaPermissions.requestCameraAccess()
              : MacMediaPermissions.requestMicrophoneAccess())
        : request().then(
            (allowed) => allowed
                ? MediaPermissionStatus.allowed
                : MediaPermissionStatus.denied,
          );
    final pending = cancellation == null
        ? result
        : Future.any([result, cancellation]);
    return pending.timeout(
      const Duration(seconds: 5),
      onTimeout: () => MediaPermissionStatus.unavailable,
    );
  }

  Future<MediaPermissionStatus> _waitForStartPermission({
    required bool camera,
  }) async {
    final cancellation = _startPermissionCancellation =
        Completer<MediaPermissionStatus>();
    try {
      return await _permission(
        camera: camera,
        cancellation: cancellation.future,
      );
    } finally {
      _startPermissionCancellation = null;
    }
  }

  int _supersedeSessionRequest() {
    final request = ++_sessionRequestEpoch;
    final superseded = _sessionSuperseded;
    _sessionSuperseded = Completer<void>();
    superseded.complete();
    final cancellation = _startPermissionCancellation;
    _startPermissionCancellation = null;
    cancellation?.complete(MediaPermissionStatus.unavailable);
    return request;
  }

  void onCaptureAccessGranted({required bool camera}) {
    if (camera) {
      _cameraPermission = MediaPermissionStatus.allowed;
    } else {
      _microphonePermission = MediaPermissionStatus.allowed;
    }
  }

  Future<T> _locked<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }

  @override
  // Revalidate on delivery: subscribers may pause while another source or
  // room takes over. Keep the public stream compatible with other controllers.
  Stream<void> get screenShareStopped => _screenShareStops.stream
      .where(
        (event) =>
            identical(_engine, event.engine) &&
            _engineRequest == event.request &&
            _sessionRequestEpoch == event.request &&
            _mediaEpoch == event.epoch &&
            !_screenSharing &&
            _androidScreen == null,
      )
      .map<void>((_) {});

  void _reportScreenShareStopped(
    GroupAudioEngine engine,
    int request,
    int epoch,
  ) {
    if (!identical(_engine, engine) ||
        _engineRequest != request ||
        _sessionRequestEpoch != request ||
        _mediaEpoch != epoch) {
      return;
    }
    _screenShareStops.add((engine: engine, request: request, epoch: epoch));
  }

  // Guarded for the same reason as the 1:1 controller's pair: read from the
  // overlay outside any catch, and meaningless without an engine anyway.
  @override
  bool get screenCaptureConsentDeclined => _screenCaptureConsentDeclined;

  bool _screenCaptureConsentDeclined = false;

  @override
  bool get screenCaptureAccessGranted =>
      !Platform.isMacOS ||
      (VeilMediaNative.guard(() => platformScreenCaptureAccessGranted) ??
          false);

  @override
  bool requestScreenCaptureAccess() =>
      !Platform.isMacOS ||
      (VeilMediaNative.guard(requestPlatformScreenCaptureAccess) ?? false);

  @override
  Future<bool> start(GroupCall call) {
    final request = _supersedeSessionRequest();
    _cameraOwner = GroupCallCameraFailure(
      groupId: call.groupId,
      channelId: call.channelId,
      callId: call.callId,
    );
    _startedWithoutCamera = false;
    // A remote initiator may reuse a call id in another group/channel. Such a
    // room must not inherit the first room's capture choices.
    final captureScope = jsonEncode([
      call.groupId.hex,
      call.channelId?.hex,
      call.callId,
    ]);
    // Bind before waiting for the native operation lane: intent changes while
    // this start is queued must not be replaced by its captured Call snapshot.
    _cameraState.beginCall(
      captureScope,
      enabled: call.cameraOn && call.media.video,
    );
    _microphoneState.beginCall(captureScope, micOn: call.micOn);
    return _locked(() => _startLocked(call, request, captureScope));
  }

  Future<bool> _startLocked(
    GroupCall call,
    int request,
    String captureScope,
  ) async {
    bool isCurrent() => request == _sessionRequestEpoch;
    if (!isCurrent()) return false;
    await _stopLocked();
    if (!isCurrent()) return false;
    _audioEnabled = call.media.audio;
    // Match direct calls: bound the permission prompt, then bring up playout
    // even when capture permission is denied or still pending.
    _microphonePermission = null;
    _cameraPermission = null;
    if (call.media.audio && call.micOn) {
      final status = await _waitForStartPermission(camera: false);
      if (!isCurrent()) return false;
      _microphonePermission = status;
    }
    if (call.media.video &&
        call.cameraOn &&
        MacMediaPermissions.hasPermissionBridge) {
      final status = await _waitForStartPermission(camera: true);
      if (!isCurrent()) return false;
      _cameraPermission = status;
    }
    final superseded = _sessionSuperseded.future;
    final localId = await Future.any<Uint8List?>([
      _transport.localNodeId(),
      superseded.then((_) => null),
    ]);
    if (localId == null || !isCurrent()) return false;
    _localNode = NodeId(localId);
    _localIdHex = _localNode!.hex;
    // Bindings load the local choice asynchronously. Do not start capture
    // with defaults and apply a saved off-choice after the first samples.
    try {
      final ready = _audioProcessingReady;
      if (ready != null &&
          !await Future.any<bool>([
            ready.then((_) => true),
            superseded.then((_) => false),
          ])) {
        return false;
      }
    } catch (_) {
      return false;
    }
    if (!isCurrent()) return false;
    final engine = _engineFactory(localId);
    if (engine == null) return false;
    if (engine.supportsNoiseSuppression &&
        !engine.setNoiseSuppression(_noiseSuppressionEnabled)) {
      engine.dispose();
      return false;
    }
    _engine = engine;
    _engineRequest = request;
    var committed = false;
    try {
      await _networkActivity.acquire(_networkActivityOwner);
      if (!isCurrent()) return false;
      // Capture intent can change while permission or channel setup is pending.
      // Apply it before audio starts, then keep it as the video policy's source.
      engine.setMicMuted(_microphoneState.mutedForCall(captureScope));
      // Before capture opens: keeps AudioRecord unmuted once the screen locks;
      // released by _stopLocked on every teardown path.
      if (call.media.audio) {
        await _microphoneForeground.setActive(true);
        if (!isCurrent()) return false;
      }
      await _syncPeersLocked(call, startWhenReady: true);
      if (!isCurrent()) return false;
      if (call.media.audio && engine.supportsAudioBudget) {
        _audioAdapter = GroupCallAudioAdapter();
        if (_applyAudioBudget(engine, _audioAdapter!) == false) {
          return false;
        }
      }
      if (call.media.audio) {
        await callAudioRouter.useDefaultFor(call.media);
        if (!isCurrent()) return false;
      }
      final audioReady = !call.media.audio || engine.startAudio();
      if (diagnosticJournal.enabled && call.media.audio) {
        Map<String, dynamic> startupStats = const {};
        try {
          startupStats = engine.getStats();
        } catch (_) {
          // No engine error text, peer map or device label is copied.
        }
        diagnosticJournal.recordAudioStart(
          success: audioReady,
          stats: startupStats,
        );
      }
      var videoReady = !(call.media.video || call.media.screen);
      if (!videoReady) {
        videoReady = await _startVideoLocked(
          startScreen: call.screenOn || call.media.screen,
        );
      }
      if (!isCurrent()) return false;
      if (!audioReady || !videoReady) {
        return false;
      }
      _statsTimer = Timer.periodic(_statsInterval, (_) => _pollStats(engine));
      devLog(
        () =>
            'xVeil[group-call-media]: audio started peers=${_peers.length} '
            'video=${call.media.video || call.media.screen}',
      );
      committed = true;
      return true;
    } finally {
      // A newer start can repair this same call. Its user's mute intent must
      // survive disposal of this engine; an explicit stop clears it in order.
      if (!committed) await _stopLocked();
    }
  }

  @override
  Future<void> update(GroupCall call) {
    // Roster updates can accumulate behind a slow peer open. Bind them when
    // requested: taking the epoch only after entering the lane would authorize
    // old work with a stop/replacement's newer epoch and reopen media on exit.
    final request = _sessionRequestEpoch;
    return _locked(() async {
      bool isCurrent() =>
          request == _sessionRequestEpoch &&
          _engine != null &&
          _engineRequest == request;
      if (!isCurrent()) return;
      await _syncPeersLocked(call);
      if (!isCurrent()) return;
      final roomHasVideo =
          call.media.video ||
          call.media.screen ||
          call.participants.values.any(
            (participant) =>
                participant.media.video || participant.media.screen,
          );
      if (roomHasVideo && !_videoRunning) {
        await _startVideoLocked(startScreen: call.screenOn);
      }
    });
  }

  @override
  Future<void> retryMissingPeers(GroupCall call) async {
    final request = _sessionRequestEpoch;
    bool hasMissingPeer() => call.participants.values.any((participant) {
      final peer = participant.nodeId;
      return peer != _localNode &&
          _expectedMediaPeers.contains(peer.hex) &&
          !_peers.containsKey(peer.hex) &&
          !_openingPeers.contains((request, peer));
    });

    final routes = _transport;
    final checkRoutes =
        routes is VeilGroupMediaChannelTransport &&
        routes.allowDirect != null &&
        _peers.isNotEmpty;
    if (_engineRequest != request ||
        _peerRetryRequest == request ||
        (!checkRoutes && !hasMissingPeer())) {
      return;
    }
    _peerRetryRequest = request;
    try {
      // Probe concurrently outside the engine lock. Never retire a channel
      // that was replaced while a status or consent read was outstanding.
      final changed = <_GroupPeerChannel>[];
      if (checkRoutes) {
        await Future.wait(
          _peers.values.toList().map((entry) async {
            final last = _lastRxAt[entry.nodeId.hex];
            if (await routes.routeChanged(
              entry.nodeId,
              entry.channel,
              receiving:
                  last != null &&
                  _elapsedNow().difference(last) < kGroupCallHeartbeatInterval,
            )) {
              changed.add(entry);
            }
          }),
        );
      }
      await _locked(() async {
        if (_sessionRequestEpoch != request || _engineRequest != request) {
          return;
        }
        for (final entry in changed) {
          if (identical(_peers[entry.nodeId.hex], entry)) {
            _removeChannel(entry, _engine);
          }
        }
        if (!hasMissingPeer()) {
          return;
        }
        await _syncPeersLocked(call, retryOnly: true);
      });
    } finally {
      if (_peerRetryRequest == request) _peerRetryRequest = null;
    }
  }

  @override
  Future<bool> setVideoEnabled(bool enabled) async {
    if (!enabled) return false;
    final request = _sessionRequestEpoch;
    if (Platform.isMacOS || Platform.isIOS) {
      final status = await _permission(camera: true);
      if (status != MediaPermissionStatus.allowed) return false;
    }
    return _locked(() async {
      if (request != _sessionRequestEpoch) return false;
      final engine = _engine;
      if (engine == null || _engineRequest != request) return false;
      if (_videoRunning) return true;
      return _startVideoLocked();
    });
  }

  Future<bool> _startVideoLocked({bool startScreen = false}) async {
    final engine = _engine;
    final request = _sessionRequestEpoch;
    if (engine == null || _engineRequest != request) return false;
    if (_videoRunning) return true;
    final adapter = _bitrateAdapter = CallBitrateAdapter(
      baseBitrateKbps: 150,
      baseFps: 15,
      supportsLowRateVideo: engine.supportsLowRateVideo,
      elapsedNow: _elapsedNow,
    );
    if (engine.supportsVideoSendPause) {
      Map<String, dynamic> stats;
      try {
        stats = engine.getStats();
      } catch (_) {
        stats = {'worker_stalled': 1};
      }
      if (stats['audio_rx_native_age_supported'] == 1) {
        _supportsAudioReceiveAgeStats = true;
      }
      _observeAudioPlayoutPeers(stats);
      adapter.prepareVideoSend(
        stats,
        sendAudioExpected: _audioEnabled && !_microphoneState.muted,
        receiveAudioExpected: _hasExpectedIncomingAudio,
        requireAudioReceivePlayout:
            _hasExpectedIncomingAudio && _supportsAudioReceiveAgeStats,
        audioReceiveDelayMs: _groupAudioReceivePressureDelay(stats),
        audioInterrupted: _audioInterrupted,
        audioReceiveQuality: _groupAudioReceiveQuality(stats),
        peerAudioDelayMs: _groupPeerAudioPressureDelay(stats),
        requirePeerAudioPlayout: _requirePeerAudioPlayout,
      );
      // Mount while transmission is paused: an older engine may reject the
      // cold budget and need its retry immediately after start.
      if (!_setVideoPaused(engine, true)) {
        return false;
      }
    }
    adapter.applyPendingTarget(
      (target) => engine.setVideoBitrate(
        maxBitrateKbps: target.maxBitrateKbps,
        maxFps: target.maxFps,
      ),
    );
    final ready = engine.startVideo();
    if (!ready) return false;
    _videoRunning = true;
    _applyVideoPolicy(engine, adapter);
    await callAudioRouter.useDefaultFor(
      const CallMedia(audio: true, video: true),
    );
    if (_engine != engine || request != _sessionRequestEpoch) return false;
    _frameTimer ??= Timer.periodic(
      const Duration(milliseconds: 33),
      (_) => _pollFrames(engine),
    );
    if (startScreen) {
      _prepareVideoCapture(engine);
      if (!_selectScreenSource(true)) return false;
      if (_androidCapture) {
        final superseded = _sessionSuperseded.future;
        final start = _startAndroidScreen(
          engine,
          request: request,
          epoch: _mediaEpoch,
        );
        _screenStarting = start;
        try {
          final started = await Future.any<bool>([
            start,
            superseded.then((_) => false),
          ]);
          if (request != _sessionRequestEpoch || _engine != engine) return false;
          _screenSharing = started;
        } finally {
          if (identical(_screenStarting, start)) _screenStarting = null;
        }
      } else {
        try {
          _screenSharing = engine.startScreen(sourceId: _selectedScreenId);
        } catch (_) {}
      }
      if (!_screenSharing) _selectScreenSource(false);
    } else if (_cameraEnabled) {
      if (_androidCapture) {
        unawaited(
          _startAndroidCamera(engine, origin: CameraStartOrigin.callStart),
        );
      } else {
        _startDesktopCamera(engine, CameraStartOrigin.callStart);
      }
    }
    return true;
  }

  bool _selectScreenSource(bool on) {
    final changed = <int>[];
    for (final peer in _peers.values) {
      if (_transport.setScreenSharing(peer.channel, on) != 0) {
        for (final channel in changed) {
          _transport.setScreenSharing(channel, _screenSourceSelected);
        }
        return false;
      }
      changed.add(peer.channel);
    }
    _screenSourceSelected = on;
    return true;
  }

  Future<void> _syncPeersLocked(
    GroupCall call, {
    bool startWhenReady = false,
    bool retryOnly = false,
  }) async {
    final request = _sessionRequestEpoch;
    final engine = _engine;
    if (engine == null || _engineRequest != request) return;
    bool isCurrent() =>
        request == _sessionRequestEpoch &&
        _engineRequest == request &&
        _engine == engine;
    final desired = <String, NodeId>{
      for (final participant in call.participants.values)
        if (participant.nodeId.hex != _localIdHex &&
            (!retryOnly ||
                _expectedMediaPeers.contains(participant.nodeId.hex)))
          participant.nodeId.hex: participant.nodeId,
    };

    if (!retryOnly) {
      final nextAudioPeers = call.participants.values
          .where((peer) => peer.nodeId.hex != _localIdHex && peer.media.audio)
          .map((peer) => peer.nodeId.hex)
          .toSet();
      final nextMediaPeers = call.participants.keys
          .where((key) => key != _localIdHex)
          .toSet();
      final newListener = !_microphoneState.muted &&
          nextMediaPeers.any((key) => !_expectedMediaPeers.contains(key));
      final newSender = nextAudioPeers.any(
        (key) => !_expectedAudioPeers.contains(key),
      );
      if (!setEquals(nextMediaPeers, _expectedMediaPeers) ||
          !setEquals(nextAudioPeers, _expectedAudioPeers)) {
        // A new/unmuted/replaced receiver cannot spend the old roster's earned
        // source headroom while channel creation or its measurements are pending.
        _sourcePressure.reset();
        _sourcePressured = null;
        _engine?.setAudioSourcePressure(null);
        _sourcePriority.invalidate();
      }
      _expectedMediaPeers
        ..clear()
        ..addAll(nextMediaPeers);
      if (_audioEnabled && _videoRunning && (newListener || newSender)) {
        // Reduce before adding the channel. A listener with a muted mic still
        // receives our audio and needs fresh playout measurements. An existing
        // peer that unmutes also introduces a new incoming audio stream.
        final adapter = _bitrateAdapter;
        if (adapter != null && engine.supportsVideoSendPause) {
          adapter.prepareVideoSend(
            const {},
            requirePeerAudioPlayout: newListener,
            audioReceiveQuality: (expected: newSender, ageMs: null),
          );
          _applyVideoPolicy(engine, adapter);
        }
      }
      _expectedAudioPeers
        ..clear()
        ..addAll(nextAudioPeers);
      for (final key in _peers.keys.toList(growable: false)) {
        if (desired.containsKey(key)) continue;
        final peer = _peers.remove(key)!;
        _reportDirectPeers();
        _lastRxPackets.remove(key);
        _lastRxAt.remove(key);
        _lastVideoRxAt.remove(key);
        _audioReceiveActivity.remove(key);
        _peerVideoFrames[key]?.value = null;
        try {
          engine.removePeer(peer.nodeId);
        } finally {
          _transport.close(peer.channel);
        }
      }
    }
    final missing = desired.entries
        .where(
          (entry) =>
              !_peers.containsKey(entry.key) &&
              !_openingPeers.contains((request, entry.value)),
        )
        .toList(growable: false);
    if (missing.isEmpty) return;
    final localNode = _localNode;
    // Resolved BEFORE any open, exactly once per reconcile: the room secret is
    // what the mandatory per-pair keys are derived from, so a device that
    // cannot resolve it opens nothing rather than opening something unsealed.
    final superseded = _sessionSuperseded.future;
    var stoppedResolving = false;
    Uint8List? unclaimedSecret;
    final resolution = localNode == null
        ? null
        : Future<Uint8List?>.sync(() => _roomMediaSecret(call)).then((secret) {
            if (stoppedResolving || !isCurrent()) {
              secret?.fillRange(0, secret.length, 0);
              return null;
            }
            return unclaimedSecret = secret;
          });
    Uint8List? roomSecret;
    try {
      if (resolution != null) {
        roomSecret = await Future.any<Uint8List?>([
          resolution,
          superseded.then((_) => null),
        ]).timeout(_peerOpenDeadline, onTimeout: () => null);
      }
    } finally {
      stoppedResolving = true;
      if (roomSecret == null) {
        final late = unclaimedSecret;
        late?.fillRange(0, late.length, 0);
      }
    }
    if (localNode == null || roomSecret == null) {
      devLog(
        () =>
            'xVeil[group-call-media]: no room media secret for ${call.callId}; '
            'refusing to open ${missing.length} unsealable peer channel(s)',
      );
      return;
    }
    final secret = roomSecret;
    final firstReady = Completer<void>();
    var next = 0;
    Future<void> worker() async {
      while (isCurrent() && next < missing.length) {
        final entry = missing[next++];
        final peer = entry.value;
        final key = (request, peer);
        if (!_openingPeers.add(key)) continue;
        final keys = deriveGroupCallMediaKeys(
          roomSecret: secret,
          localNode: localNode,
          peerNode: peer,
        );
        var retired = false;
        int? channel;
        int? unclaimedChannel;
        // An IPC open can still return a handle after its owner stops or
        // changes rooms. Reap it without admitting it to the new engine.
        final opening =
            Future<int>.sync(
                  () => _transport.open(
                    peer,
                    txKey: keys.txKey,
                    rxKey: keys.rxKey,
                  ),
                )
                .then<int?>((opened) {
                  if (retired || !isCurrent()) {
                    _transport.close(opened);
                    return null;
                  }
                  return unclaimedChannel = opened;
                })
                .whenComplete(() {
                  _openingPeers.remove(key);
                  keys.txKey.fillRange(0, keys.txKey.length, 0);
                  keys.rxKey.fillRange(0, keys.rxKey.length, 0);
                });
        try {
          channel = await Future.any<int?>([
            opening,
            superseded.then((_) => null),
          ]).timeout(_peerOpenDeadline, onTimeout: () => null);
          if (channel == null) continue;
          unclaimedChannel = null;
          if (!isCurrent() ||
              !_expectedMediaPeers.contains(entry.key) ||
              _peers.containsKey(entry.key) ||
              (_screenSourceSelected &&
                  _transport.setScreenSharing(channel, true) != 0) ||
              !engine.addPeer(channel: channel, peer: peer)) {
            _transport.close(channel);
            continue;
          }
          _peers[entry.key] = _GroupPeerChannel(peer, channel, _elapsedNow());
          _reportDirectPeers();
          _peerVideoFrames.putIfAbsent(entry.key, () => ValueNotifier(null));
          if (!firstReady.isCompleted) firstReady.complete();
        } catch (error) {
          if (channel != null) _transport.close(channel);
          devLog(
            () =>
                'xVeil[group-call-media]: peer open failed ${peer.short}: $error',
          );
        } finally {
          retired = true;
          final late = unclaimedChannel;
          if (late != null) _transport.close(late);
        }
      }
    }

    final openingBatch = Future.wait([
      for (var i = 0; i < missing.length && i < _peerOpenConcurrency; i++)
        worker(),
    ]).whenComplete(() => secret.fillRange(0, secret.length, 0));
    if (startWhenReady && missing.length > 1) {
      // A playable channel is enough to start the engine. A late channel
      // still has to belong to the current engine and the latest roster.
      await Future.any<void>([
        openingBatch.then<void>((_) {}),
        firstReady.future,
      ]);
    } else {
      await openingBatch;
    }
  }

  String? _localIdHex;
  NodeId? _localNode;

  void _pollStats(GroupAudioEngine expected) {
    if (_engine != expected) return;
    final now = _elapsedNow();
    for (final entry in _peers.entries) {
      final packets = expected.peerRxPackets(entry.value.nodeId);
      final previous = _lastRxPackets[entry.key] ?? 0;
      if (packets > previous) {
        _lastRxPackets[entry.key] = packets;
        _lastRxAt[entry.key] = now;
      }
    }
    Map<String, dynamic> stats;
    try {
      stats = expected.getStats();
    } catch (error) {
      stats = const {};
      devLog(
        () => 'xVeil[group-call-media]: quality sample unavailable: $error',
      );
    }
    _latestNativeStats = Map.unmodifiable(stats);
    _observeCameraCapture(expected, stats);
    diagnosticJournal.recordMediaStats(stats);
    unawaited(
      diagnosticAudioOutput.sample(
        duringCall: true,
        stillCurrent: () => _engine == expected,
      ),
    );
    _latestNativeStatsAt = _now();
    var audioRecovered = false;
    final recoveries = stats['audio_latency_recovery_count'];
    if (stats['worker_stalled'] == 0 && recoveries is int && recoveries >= 0) {
      final previous = _lastAudioLatencyRecoveryCount;
      audioRecovered =
          _hasExpectedIncomingAudio &&
          previous != null &&
          recoveries > previous;
      _lastAudioLatencyRecoveryCount = recoveries;
    }
    _observeAudioPlayoutPeers(stats);
    if (stats['audio_rx_supported'] == 1) _supportsAudioReceiveStats = true;
    if (stats['audio_rx_native_age_supported'] == 1) {
      _supportsAudioReceiveAgeStats = true;
    }
    if (_supportsAudioReceiveStats) {
      final receivers = stats['audio_receivers'];
      for (final key in _peers.keys) {
        final receiver = receivers is Map ? receivers[key] : null;
        final activity = _audioReceiveActivity.putIfAbsent(
          key,
          CallAudioReceiveActivity.new,
        );
        activity.observe({
          if (receiver is Map && stats['worker_stalled'] == 0)
            'audio_rx_pkts': receiver['audio_rx_pkts'],
          'worker_stalled': stats['worker_stalled'],
          if (receiver is Map) 'audio_delay_ms': receiver['audio_delay_ms'],
          if (receiver is Map)
            'audio_pressure_delay_ms': receiver['audio_pressure_delay_ms'],
          if (receiver is Map)
            'audio_interruption_count': receiver['audio_interruption_count'],
          if (receiver is Map && _supportsAudioReceiveAgeStats)
            'audio_rx_native_age_ms': receiver['audio_rx_native_age_ms'],
        }, now);
      }
    }
    final audioAdapter = _audioAdapter;
    final expectedPeers = _expectedMediaPeers.every(_peers.containsKey)
        ? _expectedMediaPeers.length
        : 0;
    final sparseAudioRecovery =
        _hasExpectedIncomingAudio &&
        !_audioInterrupted &&
        !audioRecovered &&
        GroupCallAudioAdapter.peerAllowsSparseRecovery(stats, expectedPeers) &&
        _expectedAudioPeers.every(
          (key) => GroupCallAudioAdapter.receiverAllowsSparseRecovery(
            _groupAudioReceiverStats(stats, key),
          ),
        );
    if (audioAdapter != null) {
      final canRetryFloor = _sourcePriority.observe(
        stats,
        now,
        videoExpected:
            _videoRunning &&
            (_cameraEnabled || _screenSharing || _screenStarting != null),
        appliedAudioMs: audioAdapter.applied?.packetMs,
        expectedPeers: expectedPeers,
        audioSending: _audioEnabled && !_microphoneState.muted,
        sparseAudioRecovery: sparseAudioRecovery,
      );
      audioAdapter.observe(
        stats,
        now,
        expectedPeers: _expectedMediaPeers.length,
        sending: _audioEnabled && !_microphoneState.muted,
        receiving: _hasExpectedIncomingAudio,
        secondaryYielded: _sourcePriority.yielded,
      );
      // Completed concealment/catch-up already reaches source-pressure and
      // the shared video ladder. Its brief hold must not bypass that ladder
      // by forcing the group camera straight to one fps. Hard outgoing
      // pressure still requires actual secondary yield before longer audio.
      if (audioAdapter.needsSecondaryYield &&
          !audioAdapter.secondaryYieldTransient) {
        _sourcePriority.requestYield(
          now,
          isolatedLoss: audioAdapter.isolatedLoss,
        );
      } else if (canRetryFloor) {
        _sourcePriority.retryFloor(now);
      }
      _applyAudioBudget(expected, audioAdapter);
    }
    _reportSourcePressure(expected, stats, now, recovered: audioRecovered);
    if (!_videoRunning) return;
    final adapter = _bitrateAdapter;
    if (adapter == null) return;
    _constrainVideoSource(adapter);
    try {
      // The encoder budget is shared by the whole fanout. One healthy peer
      // cannot establish audio quality for peers whose RTCP has gone missing.
      // Native aggregates count only fresh AUDIO reports, not video reports.
      adapter.onNativeStats(
        stats,
        sampledAt: now,
        sourceBudgetPressured:
            _sourceFeedbackQueued > 0 && _sourcePressured == true,
        sparseGroupAudioRecovery: sparseAudioRecovery,
        videoSendExpected: _cameraEnabled || _screenSharing,
        sendAudioExpected: _audioEnabled && !_microphoneState.muted,
        receiveAudioExpected: _hasExpectedIncomingAudio,
        requireAudioReceivePlayout:
            _hasExpectedIncomingAudio && _supportsAudioReceiveAgeStats,
        audioReceiveDelayMs: _groupAudioReceivePressureDelay(stats),
        audioInterrupted: _audioInterrupted,
        audioRecoveryObserved: audioRecovered,
        requirePeerAudioPlayout: _requirePeerAudioPlayout,
        peerAudioDelayMs: _groupPeerAudioPressureDelay(stats),
        peerCurrentAudioDelayMs: _groupPeerAudioPressureDelay(stats),
        peerAudioSampleSequence: _groupPeerAudioSequence(stats),
        peerAudioBufferGrowing: _groupPeerAudioSequence(stats) == null
            ? false
            : null,
        audioReceiveQuality: _groupAudioReceiveQuality(stats),
        expectedVideoFeedbackReports: _peers.length,
        expectedAudioFeedbackReports: _audioEnabled && !_microphoneState.muted
            ? _peers.length
            : null,
      );
      // Retry an abandoned video-worker operation on the next poll. Advancing
      // the policy is separate from successfully applying an encoder budget.
      if (expected.supportsVideoSendPause && adapter.audioReserve) {
        adapter.applyPendingPause(
          (paused) => _setVideoPaused(expected, paused),
        );
      }
      final applied = adapter.applyPendingTarget(
        (target) => _setVideoBudget(expected, target),
      );
      if (expected.supportsVideoSendPause && !adapter.audioReserve) {
        // A busy bitrate operation must not resume the previous larger budget.
        if (applied != false) {
          adapter.applyPendingPause(
            (paused) => _setVideoPaused(expected, paused),
          );
        }
      }
      if (applied == true) {
        final target = adapter.targetForStart;
        devLog(
          () =>
              'xVeil[group-call-media]: audio-quality retune level='
              '${adapter.level} ${target.maxBitrateKbps}kbps@${target.maxFps}fps',
        );
      }
    } catch (error) {
      devLog(
        () => 'xVeil[group-call-media]: quality sample unavailable: $error',
      );
    }
  }

  bool get _hasExpectedIncomingAudio =>
      _audioEnabled && _peers.keys.any(_expectedAudioPeers.contains);

  bool? _applyAudioBudget(
    GroupAudioEngine engine,
    GroupCallAudioAdapter adapter,
  ) {
    try {
      return adapter.applyPending(
        (target) => engine.setAudioBudget(
          packetMs: target.packetMs,
          payloadBps: target.payloadBps,
        ),
        _elapsedNow(),
      );
    } catch (error) {
      devLog(() => 'xVeil[group-call-media]: audio retune unavailable: $error');
      return false;
    }
  }

  void _reportSourcePressure(
    GroupAudioEngine engine,
    Map<String, dynamic> stats,
    DateTime now, {
    required bool recovered,
  }) {
    final sendExpected =
        _audioEnabled &&
        !_microphoneState.muted &&
        _expectedMediaPeers.isNotEmpty;
    final receiveExpected = _audioEnabled && _expectedAudioPeers.isNotEmpty;
    final channelsComplete = _expectedMediaPeers.every(_peers.containsKey);
    var peerDelay = _groupPeerAudioPressureDelay(stats);
    final reports = stats['audio_playout_reports'];
    // Any known overloaded listener suffices. Recovery requires fresh reports
    // for the whole fanout, including listeners whose microphones are muted.
    // Older peers without this optional report cannot prove source headroom.
    if ((reports is! num ||
            !reports.isFinite ||
            reports < _expectedMediaPeers.length ||
            !channelsComplete) &&
        (peerDelay == null ||
            peerDelay < CallAudioSourcePressure.playoutDegradeMs)) {
      peerDelay = null;
    }
    final receiveQuality = _groupAudioReceiveQuality(stats);
    final measuredPressure = _sourcePressure.observe(
      nativeStats: stats,
      sampledAt: now,
      sendExpected: sendExpected,
      receiveExpected: receiveExpected,
      requirePeerPlayout: sendExpected,
      peerDelayMs: peerDelay,
      peerCurrentDelayMs: peerDelay,
      peerSampleSequence: _groupPeerAudioSequence(stats),
      peerBufferGrowing: _groupPeerAudioSequence(stats) == null ? false : null,
      receiveDelayMs: channelsComplete
          ? _groupAudioReceivePressureDelay(stats)
          : null,
      receiveAgeMs: channelsComplete ? receiveQuality.ageMs : null,
      interrupted: _audioInterrupted,
      recovered: recovered,
      audioLossReportUs: stats['audio_loss_report_us'],
      peerAudioRecoveryReportUs: stats['audio_peer_recovery_report_us'],
      peerAudioConcealmentReportUs: stats['audio_peer_concealment_report_us'],
      localAudioConcealmentReportUs: stats['audio_local_concealment_report_us'],
      audioTxDrops: stats['audio_tx_rtp_drops'] is int
          ? stats['audio_tx_rtp_drops'] as int
          : null,
    );
    // Forward measured state before the transport floor override and without
    // waiting for SDK IPC. A cold reservation is not measured audio damage.
    final pressureStamp = projectElapsedMediaSample(
      sampledAt: now,
      growthHoldStartedAt: _sourcePressure.growthHoldStartedAt,
      elapsedNow: _elapsedNow(),
      wallNow: _now(),
    );
    if (pressureStamp == null) {
      engine.setAudioSourcePressure(null);
    } else {
      engine.setAudioSourcePressure(
        _sourcePressure.measuredAudioPressure,
        sampledAt: pressureStamp.sampledAt,
        growthHoldStartedAt: pressureStamp.growthHoldStartedAt,
      );
    }
    final pressure = sendExpected && _sourcePriority.floor
        ? true
        : measuredPressure;
    _sourcePressured = pressure;
    if (pressureStamp == null || pressure == null || _sourceFeedbackPending) return;
    final epoch = _mediaEpoch;
    bool currentEngine() => _engine == engine && _mediaEpoch == epoch;
    if (pressure) _sourcePriority.noteTransportPressure(now);
    _sourceFeedbackPending = true;
    unawaited(
      Future<bool>.sync(
            () => _transport.reportLocalSourcePressure(
              pressured: pressure,
              sampledAt: pressureStamp.sampledAt,
              growthHoldStartedAt: pressureStamp.growthHoldStartedAt,
            ),
          )
          .then<void>(
            (queued) {
              if (!currentEngine()) return;
              if (queued) {
                _sourceFeedbackQueued++;
              } else {
                _sourceFeedbackSkipped++;
              }
            },
            onError: (Object _) {
              // Unavailable/older local IPC lets the original lease expire.
              if (currentEngine()) _sourceFeedbackSkipped++;
            },
          )
          .whenComplete(() {
            if (currentEngine()) _sourceFeedbackPending = false;
          }),
    );
  }

  void _applyVideoPolicy(GroupAudioEngine engine, CallBitrateAdapter adapter) {
    _constrainVideoSource(adapter);
    final applied = adapter.applyPendingTarget(
      (target) => _setVideoBudget(engine, target),
    );
    if (applied == false) {
      // Keep the old encoder budget off the new fanout while the worker is
      // busy. The stats poll retries the budget before releasing this pause.
      if (engine.supportsVideoSendPause) _setVideoPaused(engine, true);
      adapter.invalidateAppliedState();
    } else if (engine.supportsVideoSendPause) {
      adapter.applyPendingPause((paused) => _setVideoPaused(engine, paused));
    }
  }

  void _prepareVideoCapture(GroupAudioEngine engine) {
    final adapter = _bitrateAdapter;
    if (adapter == null) return;
    _applyVideoPolicy(engine, adapter);
  }

  void _constrainVideoSource(CallBitrateAdapter adapter) {
    _sourcePriority.constrainVideo(
      adapter,
      now: _elapsedNow(),
      pressured: _sourcePressured,
      directPeers: _directPeers.value.length,
    );
    final acknowledged = adapter.acknowledgedTarget;
    if (acknowledged != null && acknowledged.maxFps <= 1) {
      _sourcePriority.acknowledgeFloor(_elapsedNow());
    }
    if (_sourcePriority.paused && adapter.acknowledgedPause == true) {
      _sourcePriority.acknowledgePause(true, _elapsedNow());
    }
  }

  bool _setVideoBudget(
    GroupAudioEngine engine,
    ({int maxBitrateKbps, double maxFps}) target,
  ) {
    final ok = engine.setVideoBitrate(
      maxBitrateKbps: target.maxBitrateKbps,
      maxFps: target.maxFps,
    );
    if (ok && target.maxFps <= 1) _sourcePriority.acknowledgeFloor(_elapsedNow());
    return ok;
  }

  bool _setVideoPaused(GroupAudioEngine engine, bool paused) {
    final ok = engine.setVideoSendPaused(paused);
    if (ok) {
      _sourcePriority.acknowledgePause(paused, _elapsedNow());
      _videoSendPaused = paused;
    }
    return ok;
  }

  int? _groupAudioReceivePressureDelay(Map<String, dynamic> stats) {
    if (stats['worker_stalled'] != 0) return null;
    var complete = true;
    var worstDelay = 0;
    for (final key in _peers.keys.where(_expectedAudioPeers.contains)) {
      final delay = CallAudioReceiveActivity.nativePlayoutDelayAfterReserve(
        _groupAudioReceiverStats(stats, key),
      );
      if (delay == null) {
        complete = false;
        continue;
      }
      if (delay > worstDelay) worstDelay = delay;
    }
    return complete || worstDelay >= CallBitrateAdapter.playoutDegradeMs
        ? worstDelay
        : null;
  }

  Map<String, Object?> _groupAudioReceiverStats(
    Map<String, dynamic> stats,
    String key,
  ) {
    final receivers = stats['audio_receivers'];
    final receiver = receivers is Map ? receivers[key] : null;
    return {
      'worker_stalled': stats['worker_stalled'],
      if (receiver is Map) ...{
        'audio_rx_pkts': receiver['audio_rx_pkts'],
        'audio_delay_ms': receiver['audio_delay_ms'],
        'audio_pressure_delay_ms': receiver['audio_pressure_delay_ms'],
        'audio_jb_target_ms': receiver['audio_jb_target_ms'],
        if (_supportsAudioReceiveAgeStats)
          'audio_rx_native_age_ms': receiver['audio_rx_native_age_ms'],
      },
    };
  }

  bool get _audioInterrupted =>
      _audioEnabled &&
      _expectedAudioPeers.any(
        (key) => _audioReceiveActivity[key]?.interrupted == true,
      );

  ({bool expected, int? ageMs}) _groupAudioReceiveQuality(
    Map<String, dynamic> stats,
  ) {
    final peers = _peers.keys.where(_expectedAudioPeers.contains);
    if (!_audioEnabled || !_supportsAudioReceiveAgeStats || peers.isEmpty) {
      return (expected: false, ageMs: null);
    }
    var complete = true;
    var worstAge = 0;
    final receivers = stats['audio_receivers'];
    for (final key in peers) {
      final receiver = receivers is Map ? receivers[key] : null;
      final packets = receiver is Map ? receiver['audio_rx_pkts'] : null;
      final age = receiver is Map ? receiver['audio_rx_native_age_ms'] : null;
      if (stats['worker_stalled'] != 0 ||
          packets is! num ||
          !packets.isFinite ||
          packets <= 0 ||
          age is! num ||
          !age.isFinite ||
          age < 0) {
        complete = false;
        continue;
      }
      if (age > worstAge) worstAge = age.toInt();
    }
    // A known outage suffices to pause even if another peer is unknown.
    // Recovery requires every expected peer; mute/removal changes that set.
    return (
      expected: true,
      ageMs: complete || worstAge >= CallBitrateAdapter.audioReceivePauseMs
          ? worstAge
          : null,
    );
  }

  bool get _requirePeerAudioPlayout =>
      _audioEnabled && !_microphoneState.muted && _peerAudioPlayoutPeers > 0;

  int? _groupPeerAudioSequence(Map<String, dynamic> stats) {
    final value = stats['audio_playout_sequence'];
    return value is int && value >= 0 ? value : null;
  }

  void _observeAudioPlayoutPeers(Map<String, dynamic> stats) {
    final peers = stats['audio_playout_peers'];
    // A missing/failed sample cannot revoke a capability already observed.
    // Native explicitly reports zero when the last capable peer leaves.
    if (peers is num && peers.isFinite && peers >= 0) {
      _peerAudioPlayoutPeers = peers.toInt();
    }
  }

  // Require every capable receiver before earning recovery. A known poor
  // estimate still substantiates congestion when another estimate is missing.
  int? _groupPeerAudioPressureDelay(Map<String, dynamic> stats) {
    final peers = _peerAudioPlayoutPeers;
    final reports = stats['audio_playout_reports'];
    final delay = GroupCallAudioAdapter.peerPressureDelayMs(stats);
    if (delay == null ||
        peers <= 0 ||
        reports is! num ||
        !reports.isFinite ||
        reports <= 0) {
      return null;
    }
    return reports >= peers || delay >= CallBitrateAdapter.playoutDegradeMs
        ? delay
        : null;
  }

  void _pollFrames(GroupAudioEngine expected) {
    if (_engine != expected || !_videoRunning) return;
    try {
      final local = expected.localVideoFrame();
      if (local != null) localVideoFrame.value = local;
    } catch (_) {}
    for (final entry in _peers.entries) {
      try {
        final frame = expected.peerVideoFrame(entry.value.nodeId);
        if (frame != null) {
          _lastVideoRxAt[entry.key] = _elapsedNow();
          _peerVideoFrames
                  .putIfAbsent(entry.key, () => ValueNotifier(null))
                  .value =
              frame;
        }
      } catch (_) {}
    }
  }

  @override
  Future<void> invalidatePeerChannel(NodeId peer) => _locked(() async {
    final engine = _engine;
    final cached = _peers[peer.hex];
    if (cached == null) return;
    // A repair JOIN or a missing picture can arrive while the reverse
    // stream is healthy. Closing the channel also destroys that decoder,
    // causing a reciprocal repair. Try refreshing the outbound route once.
    final now = _elapsedNow();
    final received = _lastRxAt[peer.hex];
    final previous = cached.lastRefresh;
    // Audio and video watchdogs can report the same outage on adjacent
    // heartbeats. Give a pending native refresh its own repair interval.
    if (previous != null &&
        now.difference(previous) < kGroupCallMediaRepairMinInterval) {
      return;
    }
    if (received != null &&
        now.difference(received) < kGroupCallMediaRepairSilence &&
        (previous == null ||
            now.difference(previous) > kGroupCallMediaRepairMinInterval * 2)) {
      try {
        if (_transport.repair(cached.channel)) {
          cached.lastRefresh = now;
          devLog(() => 'xVeil[group-call-media]: requested route refresh');
          return;
        }
      } catch (_) {
        // Unsupported or closed channels still require a fresh dial.
      }
    }
    _removeChannel(cached, engine);
  });

  void _removeChannel(_GroupPeerChannel cached, GroupAudioEngine? engine) {
    final peer = cached.nodeId;
    _peers.remove(peer.hex);
    _reportDirectPeers();
    _sourcePressure.reset();
    _sourcePressured = null;
    _lastRxPackets.remove(peer.hex);
    _lastRxAt.remove(peer.hex);
    _lastVideoRxAt.remove(peer.hex);
    _audioReceiveActivity.remove(peer.hex);
    _peerVideoFrames[peer.hex]?.value = null;
    if (engine != null) {
      try {
        engine.removePeer(cached.nodeId);
      } catch (_) {}
    }
    try {
      _transport.close(cached.channel);
    } catch (_) {}
    devLog(
      () =>
          'xVeil[group-call-media]: invalidated stale channel to '
          '${peer.short} (route reset)',
    );
  }

  ValueListenable<VeilVideoFrame?> videoFrameFor(NodeId peer) =>
      _peerVideoFrames.putIfAbsent(peer.hex, () => ValueNotifier(null));

  @override
  bool canRequestMediaRepair(NodeId peer) {
    final channel = _peers[peer.hex];
    return channel != null &&
        _elapsedNow().difference(channel.attachedAt) >=
            kGroupCallHeartbeatInterval;
  }

  @override
  DateTime? lastMediaRxAt(NodeId peer) => _lastRxAt[peer.hex];

  @override
  bool get supportsAudioReceiveStats => _supportsAudioReceiveStats;

  @override
  DateTime? lastAudioRxAt(NodeId peer) =>
      _audioReceiveActivity[peer.hex]?.lastRxAt;

  @override
  bool get supportsVideoReceiveStats => _videoRunning;

  @override
  DateTime? lastVideoRxAt(NodeId peer) => _lastVideoRxAt[peer.hex];

  @override
  bool get videoSendingPaused => _videoSendPaused;

  @override
  Future<void> setMicMuted(bool muted) async {
    final changed = muted != _microphoneState.muted;
    _microphoneState.setMuted(muted);
    final currentEngine = _engine;
    // A newer queued room owns this choice, not the retiring engine that may
    // still be waiting on a channel/permission operation before cleanup.
    if (currentEngine == null || _engineRequest != _sessionRequestEpoch) return;
    if (changed) {
      _sourcePressure.reset();
      _sourcePressured = null;
    }
    try {
      final adapter = _bitrateAdapter;
      final engine = _engine;
      if (changed &&
          !muted &&
          _audioEnabled &&
          _videoRunning &&
          adapter != null &&
          engine != null &&
          engine.supportsVideoSendPause) {
        adapter.prepareVideoSend(const {}, requirePeerAudioPlayout: true);
        _applyVideoPolicy(engine, adapter);
      }
      currentEngine.setMicMuted(muted);
    } catch (_) {}
  }

  @override
  void updateCameraIntent(bool enabled) {
    _cameraIntentEpoch++;
    _cameraState.setEnabled(enabled);
    // An old queued failure cannot undo a newer successful capture attempt.
    if (enabled) _startedWithoutCamera = false;
  }

  void _startDesktopCamera(GroupAudioEngine engine, CameraStartOrigin origin) {
    if (_engine != engine || _engineRequest != _sessionRequestEpoch) return;
    var started = false;
    try {
      started = engine.startCamera();
    } catch (_) {
      // Only categorical/numeric evidence leaves the native boundary.
    }
    _reportCameraStartOutcome(engine, started, origin);
  }

  void _reportCameraStartOutcome(
    GroupAudioEngine engine,
    bool started,
    CameraStartOrigin origin,
  ) {
    final owner = _cameraOwner;
    if (_engine != engine ||
        _engineRequest != _sessionRequestEpoch ||
        !_cameraEnabled ||
        owner == null) {
      return;
    }
    Map<String, dynamic> stats = const {};
    if (diagnosticJournal.enabled) {
      try {
        stats = engine.getStats();
      } catch (_) {}
    }
    diagnosticJournal.recordCameraStart(
      success: started,
      origin: origin,
      stats: stats,
    );
    _startedWithoutCamera = !started;
    if (!started) _cameraFailures.add(owner);
  }

  void _observeCameraCapture(
    GroupAudioEngine engine,
    Map<String, dynamic> stats,
  ) {
    final owner = _cameraOwner;
    if (_engine != engine ||
        _engineRequest != _sessionRequestEpoch ||
        !_videoRunning ||
        !_cameraEnabled ||
        _startedWithoutCamera ||
        _screenSharing ||
        _screenStarting != null ||
        owner == null) {
      return;
    }
    if (_androidCapture) {
      final camera = _androidCamera;
      if (camera == null || !camera.captureFailed) return;
      _androidCamera = null;
      unawaited(_retireCamera(engine, camera).catchError((Object _) {}));
      diagnosticJournal.recordCameraStopped(const {});
    } else {
      final capturing = stats['camera_capturing'];
      if (capturing is! int || capturing != 0) return;
      diagnosticJournal.recordCameraStopped(stats);
    }
    _startedWithoutCamera = true;
    _cameraFailures.add(owner);
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    updateCameraIntent(enabled);
    final intent = _cameraIntentEpoch;
    final engine = _engine;
    if (engine == null ||
        _engineRequest != _sessionRequestEpoch ||
        !_videoRunning) {
      return;
    }
    if (enabled && (_screenSharing || _screenStarting != null)) return;
    if (enabled && !_selectScreenSource(false)) return;
    if (enabled) _prepareVideoCapture(engine);
    if (_androidCapture) {
      if (enabled) {
        await _startAndroidCamera(engine);
      } else {
        final camera = _androidCamera;
        _androidCamera = null;
        if (camera != null) {
          try {
            await _retireCamera(engine, camera);
          } catch (_) {}
        }
        if (intent == _cameraIntentEpoch && _engine == engine) {
          localVideoFrame.value = null;
        }
      }
      return;
    }
    try {
      if (enabled) {
        _startDesktopCamera(engine, CameraStartOrigin.toggle);
      } else {
        engine.stopCamera();
        localVideoFrame.value = null;
      }
    } catch (_) {}
  }

  @override
  Future<bool> setScreenShareEnabled(bool enabled) async {
    final engine = _engine;
    if (engine == null ||
        _engineRequest != _sessionRequestEpoch ||
        !_videoRunning) {
      return false;
    }
    if (enabled) _prepareVideoCapture(engine);
    if (_androidCapture) {
      if (!enabled) {
        final screen = _androidScreen;
        if (screen != null) {
          try {
            await _retireScreen(engine, screen);
          } catch (_) {
            // Keep the source available for another stop after a lost reply.
            return false;
          }
        }
        if (_engine != engine || _androidScreen != screen) return false;
        _androidScreen = null;
        _selectScreenSource(false);
        _screenSharing = false;
        return true;
      }
      if (_androidScreen != null) return true;
      final inFlight = _screenStarting;
      if (inFlight != null) return inFlight;
      final start = _startAndroidScreenShare(engine);
      _screenStarting = start;
      try {
        return await start;
      } finally {
        if (identical(_screenStarting, start)) _screenStarting = null;
      }
    }
    if (!_desktopScreenCaptureSupported) return false;
    try {
      if (enabled) {
        final started = startDesktopScreenCapture(
          selectSource: _selectScreenSource,
          startCapture: () => engine.startScreen(sourceId: _selectedScreenId),
          mayRestoreCamera: () =>
              _engine == engine && _videoRunning && _cameraEnabled,
          restoreCamera: () {
            _startDesktopCamera(engine, CameraStartOrigin.recovery);
          },
        );
        _screenSharing = started;
        return started;
      }
      final stopped = engine.stopScreen();
      if (stopped) {
        _selectScreenSource(false);
        _screenSharing = false;
      }
      return stopped;
    } catch (_) {
      if (enabled) _selectScreenSource(false);
      return false;
    }
  }

  @override
  Future<List<CallMediaDevice>> listScreens() async {
    if (!Platform.isMacOS) return const [];
    try {
      return listPlatformScreenInputs().indexed
          .map(
            (entry) => CallMediaDevice(
              id: entry.$2.id,
              label: entry.$2.label,
              kind: screenSourceDeviceKind(entry.$2.kind),
              selected:
                  entry.$2.id == _selectedScreenId ||
                  (_selectedScreenId == null && entry.$1 == 0),
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> selectScreen(String id) async {
    final engine = _engine;
    final request = _sessionRequestEpoch;
    final epoch = _mediaEpoch;
    if (engine == null || _engineRequest != request || !Platform.isMacOS) {
      return false;
    }
    final operation = ++_screenSelectionEpoch;
    final preferencesOwner = ProfilePreferencesLifetime.current();
    bool current() =>
        identical(_engine, engine) &&
        _engineRequest == request &&
        _sessionRequestEpoch == request &&
        _mediaEpoch == epoch &&
        operation == _screenSelectionEpoch &&
        preferencesOwner.isCurrent;
    final devices = await listScreens();
    if (!current()) return false;
    if (!devices.any((device) => device.id == id)) return false;
    final previous = _selectedScreenId;
    if (!_screenSharing) {
      _selectedScreenId = id;
      return true;
    }
    try {
      if (!engine.stopScreen()) return false;
    } catch (_) {
      return false;
    }
    bool start(String? sourceId) {
      if (!current()) return false;
      try {
        return engine.startScreen(sourceId: sourceId);
      } catch (_) {
        return false;
      }
    }

    if (start(id)) {
      if (!current()) return false;
      _selectedScreenId = id;
      return true;
    }
    if (!current()) return false;
    if (!start(previous) && current()) {
      // Capture stopped and neither source restarted. Keep audio/video receive
      // alive, but stop advertising a screen that is no longer being captured.
      _screenSharing = false;
      _selectScreenSource(false);
      localVideoFrame.value = null;
      _reportScreenShareStopped(engine, request, epoch);
    }
    return false;
  }

  @override
  Future<void> stop() {
    // Let the old start leave the operation lane even if the OS prompt is
    // still visible. Native media teardown remains serialized below.
    _supersedeSessionRequest();
    // Clear at the request boundary, not in delayed cleanup: a queued newer
    // call may already have installed its own intent by the time cleanup runs.
    _cameraState.clear();
    _cameraOwner = null;
    _startedWithoutCamera = false;
    _microphoneState.clear();
    _audioEnabled = false;
    // Peer opens can still own the lifecycle lane. Quiesce audio
    // at the request boundary rather than waiting for that work to return.
    final engine = _engine;
    _stopEngineAudio(engine);
    final screen = _androidScreen;
    _androidScreen = null;
    // Initial screen consent can itself own the lane. Cancel it now: native
    // Stop can resolve that start request. Keep the retiring engine alive
    // until the capture reply while the call waits only for its teardown grace.
    if (screen != null) {
      unawaited(_retireScreen(engine, screen).catchError((Object _) {}));
    }
    return _locked(_stopLocked);
  }

  /// Bumped by every teardown, so work started before one can tell.
  ///
  /// `setScreenShareEnabled` is not taken under `_locked` while `stop()` is,
  /// so the two interleave: enabling share nulls the camera field and awaits
  /// the platform stop, and a teardown landing in that window finds no camera
  /// and no screen, tears the session down, and the continuation then creates
  /// and starts a foreground MediaProjection on the far side of it (report19
  /// XV19-H3). The direct controller has carried this since report18 XV18-H3;
  /// the group one is the same code and did not.
  int _mediaEpoch = 0;

  /// One screen start at a time.
  ///
  /// Two enables in flight both stop the camera, then both create a source
  /// into the same field and the same platform handler: the second overwrites
  /// the first, the first's source is left with nobody holding it, and
  /// teardown cannot stop what it cannot see. A second caller waits for the
  /// first answer instead, which is what it was asking for anyway.
  Future<bool>? _screenStarting;

  /// Stop the camera, then take the screen — checking, at each await, that
  /// the session that asked for this is still the session running.
  Future<bool> _startAndroidScreenShare(GroupAudioEngine engine) async {
    final request = _sessionRequestEpoch;
    final epoch = _mediaEpoch;
    bool current() =>
        identical(_engine, engine) &&
        _engineRequest == request &&
        _sessionRequestEpoch == request &&
        _mediaEpoch == epoch &&
        _videoRunning;
    if (!current()) return false;
    final cameraWasRunning = _androidCamera != null;
    final camera = _androidCamera;
    _androidCamera = null;
    if (camera != null) await _retireCamera(engine, camera);
    if (!current()) return false;
    if (!_selectScreenSource(true)) return false;
    final bool started;
    try {
      started = await _startAndroidScreen(
        engine,
        request: request,
        epoch: epoch,
      );
    } catch (_) {
      if (current()) _selectScreenSource(false);
      rethrow;
    }
    // The source helper reclaims its own retired source. Never read a newer
    // session's shared source here after the platform start reply.
    if (!current()) return false;
    if (!started) _selectScreenSource(false);
    _screenSharing = started;
    if (!started && cameraWasRunning) {
      await _startAndroidCamera(engine, origin: CameraStartOrigin.recovery);
    }
    return started;
  }

  Future<void> _retireCamera(
    GroupAudioEngine? engine,
    AndroidCameraCapture camera,
  ) => _retireCapture(
    engine,
    () => AndroidCameraCloseTracker.forBackend(camera).close(camera),
  );

  Future<void> _retireScreen(
    GroupAudioEngine? engine,
    AndroidScreenCaptureSource screen,
  ) => _retireCapture(engine, screen.stop);

  Future<void> _retireCapture(
    GroupAudioEngine? engine,
    Future<void> Function() stop,
  ) {
    if (engine == null) return Future<void>.sync(stop);
    final completion = Completer<void>();
    final pending = _captureRetirements.putIfAbsent(
      engine,
      Set<Future<void>>.identity,
    );
    // The preview's synchronous listeners can request leave/dispose here.
    pending.add(completion.future);
    unawaited(
      Future<void>.sync(stop).then<void>(
        (_) => completion.complete(),
        onError: (Object error, StackTrace stack) =>
            completion.completeError(error, stack),
      ),
    );
    void forget() {
      pending.remove(completion.future);
      if (pending.isEmpty && identical(_captureRetirements[engine], pending)) {
        _captureRetirements.remove(engine);
      }
    }

    unawaited(
      completion.future.then<void>(
        (_) => forget(),
        onError: (Object _, StackTrace _) => forget(),
      ),
    );
    return completion.future;
  }

  Future<void> _joinCaptureRetirements(GroupAudioEngine engine) async {
    for (;;) {
      final pending = _captureRetirements[engine];
      if (pending == null || pending.isEmpty) return;
      // The command keeps its existing error contract. Ending remains
      // best-effort after a returned failure; no response is still pending.
      await Future.wait(
        pending.toList().map((reply) => reply.catchError((Object _) {})),
      );
    }
  }

  void _stopEngineAudio(GroupAudioEngine? engine) {
    if (engine == null || identical(_audioStoppedEngine, engine)) return;
    // Fence before invoking the port: a synchronous callback can stop again.
    // Only a successful reply suppresses the later cleanup attempt.
    _audioStoppedEngine = engine;
    var stopped = false;
    try {
      stopped = engine.stopAudio();
    } catch (_) {}
    if (!stopped && identical(_audioStoppedEngine, engine)) {
      _audioStoppedEngine = null;
    }
  }

  Future<void> _stopLocked() async {
    final engine = _engine;
    // Also covers implicit teardown before a replacement engine is started.
    _stopEngineAudio(engine);
    _audioEnabled = false;
    _sourcePressure.reset();
    _sourcePressured = null;
    _sourceFeedbackPending = false;
    _sourceFeedbackQueued = 0;
    _lastAudioLatencyRecoveryCount = null;
    _audioAdapter = null;
    _sourcePriority = GroupCallSourcePriority();
    _sourceFeedbackSkipped = 0;
    _expectedMediaPeers.clear();
    _peerAudioPlayoutPeers = 0;
    _supportsAudioReceiveAgeStats = false;
    _latestNativeStats = const {};
    _latestNativeStatsAt = null;
    _expectedAudioPeers.clear();
    _mediaEpoch++;
    _screenSourceSelected = false;
    _statsTimer?.cancel();
    _statsTimer = null;
    _bitrateAdapter = null;
    _frameTimer?.cancel();
    _frameTimer = null;
    _screenSharing = false;
    // A still-pending permission/start reply belongs to the retiring session.
    // It cannot answer a later session's enable request.
    _screenStarting = null;
    final androidCamera = _androidCamera;
    _androidCamera = null;
    final androidScreen = _androidScreen;
    _androidScreen = null;
    final peers = _peers.values.toList(growable: false);
    _peers.clear();
    _reportDirectPeers();
    final videoWasRunning = _videoRunning;
    _videoRunning = false;
    _engine = null;
    _engineRequest = null;
    localVideoFrame.value = null;
    for (final frame in _peerVideoFrames.values) {
      frame.value = null;
    }
    for (final peer in peers) {
      try {
        _transport.close(peer.channel);
      } catch (_) {}
    }

    Future<void> retireEngine() async {
      await Future.wait<void>([
        if (androidCamera != null)
          _retireCamera(engine, androidCamera).catchError((Object _) {}),
        if (androidScreen != null)
          _retireScreen(engine, androidScreen).catchError((Object _) {}),
      ]);
      if (engine == null) return;
      await _joinCaptureRetirements(engine);
      if (videoWasRunning) {
        try {
          engine.stopVideo();
        } catch (_) {}
      }
      for (final peer in peers) {
        try {
          engine.removePeer(peer.nodeId);
        } catch (_) {}
      }
      try {
        engine.dispose();
      } catch (_) {}
    }

    _lastRxPackets.clear();
    _lastRxAt.clear();
    _lastVideoRxAt.clear();
    _videoSendPaused = false;
    _audioReceiveActivity.clear();
    _supportsAudioReceiveStats = false;
    _localIdHex = null;
    _localNode = null;
    if (identical(_audioStoppedEngine, engine)) _audioStoppedEngine = null;
    // A native stop may still refer to the retiring engine. Keep it alive
    // until those acknowledgements arrive, within a bounded wait for callers.
    await retireEngine().timeout(const Duration(seconds: 2), onTimeout: () {
      devLog(() => 'xVeil[group-call]: capture teardown still pending');
    });
    try {
      await callAudioRouter.release();
    } finally {
      await _networkActivity.release(_networkActivityOwner);
      await _microphoneForeground.setActive(false);
    }
  }

  Future<void> _startAndroidCamera(
    GroupAudioEngine engine, {
    CameraStartOrigin origin = CameraStartOrigin.toggle,
  }) async {
    final epoch = _mediaEpoch;
    final intent = _cameraIntentEpoch;
    final screenRequest = _screenStarting;
    bool mayCapture() =>
        _engine == engine &&
        _engineRequest == _sessionRequestEpoch &&
        epoch == _mediaEpoch &&
        _videoRunning &&
        _cameraEnabled &&
        !_screenSharing;
    bool stillStarting() =>
        mayCapture() &&
        intent == _cameraIntentEpoch &&
        identical(_screenStarting, screenRequest) &&
        _androidCamera == null;
    if (!stillStarting()) return;
    final cameraCloses = AndroidCameraCloseTracker.forBackend();
    var closing = cameraCloses.prepareToOpen();
    while (closing != null) {
      final closed = await closing;
      if (!stillStarting()) return;
      if (!closed) {
        _reportCameraStartOutcome(
          engine,
          false,
          CameraStartOrigin.previousCameraClose,
        );
        return;
      }
      closing = cameraCloses.prepareToOpen();
    }
    final camera = _createAndroidCamera();
    _androidCamera = camera;
    bool current() => mayCapture() && _androidCamera == camera;
    var started = false;
    try {
      started = await camera.start((y, u, v, width, height) {
        if (!current()) return;
        try {
          engine.pushVideoFrame(y, u, v, width, height);
        } catch (_) {}
      });
    } catch (_) {
      // Treat a source exception as a capture refusal, keeping receive/audio.
    }
    final owned = current();
    if (owned) _reportCameraStartOutcome(engine, started, origin);
    if (!started || !owned) {
      if (_androidCamera == camera) _androidCamera = null;
      try {
        await _retireCamera(engine, camera);
      } catch (_) {
        // The source's capture lifetime retains failed retirement work. Never
        // publish this source to a newer engine or resume its frame delivery.
      }
    }
  }

  Future<bool> _startAndroidScreen(
    GroupAudioEngine engine, {
    required int request,
    required int epoch,
  }) async {
    _screenCaptureConsentDeclined = false;
    bool current() =>
        identical(_engine, engine) &&
        _engineRequest == request &&
        _sessionRequestEpoch == request &&
        _mediaEpoch == epoch &&
        _videoRunning;
    if (!current()) return false;
    _androidScreenPushLogged = false;
    late final AndroidScreenCaptureSource screen;
    screen = _screenCaptureFactory(() {
      if (!current() || _androidScreen != screen) return;
      _androidScreen = null;
      if (_engine == engine) _selectScreenSource(false);
      _screenSharing = false;
      localVideoFrame.value = null;
      _reportScreenShareStopped(engine, request, epoch);
    });
    _androidScreen = screen;
    Future<void> retire() async {
      // Detach before entering the port, but register its reply before any
      // callback can leave/dispose the call. Never detach a replacement.
      if (identical(_androidScreen, screen)) _androidScreen = null;
      try {
        await _retireScreen(engine, screen);
      } catch (_) {}
    }

    final bool started;
    try {
      started = await screen.start((y, u, v, width, height) {
        if (!current() || _androidScreen != screen) {
          return;
        }
        try {
          final pushed = engine.pushVideoFrame(y, u, v, width, height);
          if (!_androidScreenPushLogged) {
            _androidScreenPushLogged = true;
            devLog(() => 'veil-screen: first group engine push=$pushed');
          }
        } catch (_) {}
      });
    } catch (_) {
      await retire();
      rethrow;
    }
    if (!current() || !identical(_androidScreen, screen)) {
      // Teardown may have stopped this source before its start reply. Reclaim
      // only this source; the registered reply retains its own engine.
      await retire();
      return false;
    }
    _screenCaptureConsentDeclined =
        screen is AndroidScreenCapture && screen.consentDeclined;
    if (!started) await retire();
    return started;
  }

  bool get audioRunning => _engine != null;
  bool get videoRunning => _videoRunning;
  bool get localVideoReady => localVideoFrame.value != null;
  int get renderingPeerCount =>
      _peerVideoFrames.values.where((frame) => frame.value != null).length;
  int get connectedPeerCount => _peers.length;
  int get receivingPeerCount => _lastRxAt.length;
}

class _GroupPeerChannel {
  _GroupPeerChannel(this.nodeId, this.channel, this.attachedAt);

  final DateTime attachedAt;

  DateTime? lastRefresh;

  final NodeId nodeId;
  final int channel;
}
