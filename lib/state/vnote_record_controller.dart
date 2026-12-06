// Video-note recording controller (video-note epic, brick 3): drives the
// native VNOTE1 recorder for the composer's round-video capture UI. Owns the
// recorder lifetime, a poll timer surfacing elapsed time + the live preview
// frame, the 60 s auto-stop, and the mic+camera permission gates.
//
// Mirrors VoiceRecordController exactly: the native recorder sits behind a
// small [VnoteRecorder] interface with an injectable factory so tests drive
// the whole flow with a fake (no native lib, no camera).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_media/veil_media.dart';

import 'media_ffi.dart';

import 'dart:io' show Platform;

import '../core/log.dart';
import '../core/capture_resource_lifetime.dart';
import 'android_camera_capture.dart';
import 'mac_media_permissions.dart';
import 'voice_record_controller.dart' show micPermissionProvider;

/// The captured note handed to the send path.
class VnoteClip {
  const VnoteClip({required this.bytes, required this.durationMs});
  final Uint8List bytes;
  final int durationMs;
}

/// Minimal recorder surface the controller drives — the real impl wraps the
/// native [VeilVnoteRecorder]; tests supply a fake.
abstract class VnoteRecorder {
  Future<bool> start();
  double get level;
  int get elapsedMs;

  /// Latest captured frame for the live round self-preview (null = no new).
  VeilVideoFrame? frame();

  /// Stop + finalize; null for an empty clip.
  VnoteClip? stop();
  /// Stop capture and release the recorder without finalizing a clip.
  void dispose();
}

/// Real recorder: wraps the veil_media native VNOTE1 recorder.
class NativeVnoteRecorder implements VnoteRecorder {
  NativeVnoteRecorder(this._rec);
  final VeilVnoteRecorder _rec;
  final _cameraLifetime = CaptureResourceLifetime.current();
  AndroidCameraCapture? _cam;
  bool _retired = false;

  /// Null when there is no engine to record with, as well as when the engine
  /// declined — see [NativeVoiceRecorder.create] for why those became one
  /// answer.
  static NativeVnoteRecorder? create() {
    if (!VeilMediaNative.available()) return null;
    final rec = VeilMediaNative.guard(VeilVnoteRecorder.create);
    return rec == null ? null : NativeVnoteRecorder(rec);
  }

  /// How long to wait for the first camera frame before recording without one.
  ///
  /// Opening Camera2 and getting a frame back is usually a few hundred
  /// milliseconds; a camera that opens and then delivers nothing must not
  /// leave the record button dead, so the clip starts anyway and any later
  /// frame still gets pushed.
  static const Duration _firstFrameGrace = Duration(seconds: 2);

  /// A moment to get ready, counted from the first frame the person can see.
  ///
  /// Recording the instant the camera is ready gives no chance to compose
  /// yourself — the opening of every note is the half-second of raising the
  /// phone. Frames pushed during this window reach the preview and nothing
  /// else (the native encoder drops them until the clip starts), so it costs a
  /// live round preview and no recorded footage.
  static const Duration _getReadyWindow = Duration(seconds: 1);

  @override
  Future<bool> start() async {
    // Elsewhere the recorder owns its own camera, so the clip and the capture
    // begin together.
    if (_retired) return false;
    if (!Platform.isAndroid) return _rec.start();
    final close = AndroidCameraCloseTracker.forBackend().prepareToOpen();
    if (close != null && !await close) return false;
    if (_retired) return false;

    // Android has no native camera backend — the calls' Dart capturer feeds
    // frames through the push ABI (front lens, upright, ~12 fps). A capture
    // failure degrades to audio-only, mirroring the native mic policy.
    //
    // The clip's clock starts on the FIRST FRAME, not before opening the
    // camera. Starting it first meant the recording began during Camera2's
    // open + session configure, so its opening seconds held no video at all:
    // the timer ran, the preview sat on nothing, and playback showed a frozen
    // picture until the first frame finally landed.
    final cam = AndroidCameraCapture(captureLifetime: _cameraLifetime);
    _cam = cam;
    final firstFrame = Completer<void>();
    final opened = await cam.start((y, u, v, w, h) {
      if (_retired || _cam != cam) return;
      if (!firstFrame.isCompleted) firstFrame.complete();
      // Before the clip starts these only reach the preview; the native
      // encoder drops them until `start()` stamps the clock.
      _rec.pushFrame(y, u, v, w, h);
    });
    if (_retired || _cam != cam) return false;
    if (!opened) {
      _closeCamera();
      devLog(() => 'xVeil[vnote]: android camera start failed — audio-only');
      return _rec.start();
    }
    // A camera that opens and then delivers nothing must not leave the record
    // button dead: fall through and record what we can.
    var sawFrame = true;
    await firstFrame.future.timeout(
      _firstFrameGrace,
      onTimeout: () {
        sawFrame = false;
        devLog(
          () =>
              'xVeil[vnote]: no camera frame in '
              '${_firstFrameGrace.inMilliseconds}ms — recording without video',
        );
      },
    );
    if (_retired || _cam != cam) return false;
    if (sawFrame) await Future<void>.delayed(_getReadyWindow);
    if (_retired || _cam != cam) return false;
    return _rec.start();
  }

  @override
  double get level => _rec.level;
  @override
  int get elapsedMs => _rec.elapsedMs;
  @override
  VeilVideoFrame? frame() => _rec.frame();
  @override
  VnoteClip? stop() {
    _retired = true;
    _closeCamera();
    final r = _rec.stop();
    if (r == null) return null;
    return VnoteClip(bytes: r.bytes, durationMs: r.durationMs);
  }

  @override
  void dispose() {
    _retired = true;
    _closeCamera();
    _rec.dispose();
  }

  void _closeCamera() {
    final cam = _cam;
    _cam = null;
    if (cam == null) return;
    // The close tracker retains ownership across failed or late platform
    // replies; a new recorder/call must not race a still-owned camera.
    unawaited(
      AndroidCameraCloseTracker.forBackend(cam)
          .close(cam)
          .catchError(
            (Object _) => devLog(() => 'xVeil[vnote]: camera close incomplete'),
          ),
    );
  }
}

/// Factory the controller uses to build a recorder; overridden in tests.
typedef VnoteRecorderFactory = VnoteRecorder? Function();

final vnoteRecorderFactoryProvider = Provider<VnoteRecorderFactory>(
  (ref) => NativeVnoteRecorder.create,
);

/// The camera-permission request, injectable for tests (the mic one is shared
/// with voice via [micPermissionProvider] in voice_record_controller.dart).
typedef CameraPermissionRequest = Future<MediaPermissionStatus> Function();

final cameraPermissionProvider = Provider<CameraPermissionRequest>(
  (ref) => MacMediaPermissions.requestCameraAccess,
);

/// `preparing` is the camera warming up and the person getting ready: the
/// preview is live, the clip has not started, and nothing is being kept yet.
enum VnoteRecordPhase { idle, preparing, recording, denied, error }

class VnoteRecordState {
  const VnoteRecordState({
    this.phase = VnoteRecordPhase.idle,
    this.elapsedMs = 0,
    this.level = 0,
    this.permissionStatus,
    this.owner,
  });

  final VnoteRecordPhase phase;
  final int elapsedMs;
  final double level;
  final MediaPermissionStatus? permissionStatus;
  final Object? owner;

  bool get isRecording => phase == VnoteRecordPhase.recording;

  /// Capture is underway in either sense — the gate for "do not start a second
  /// one" and for "the composer is busy". Distinct from [isRecording], which
  /// answers the narrower question of whether anything is being KEPT.
  bool get isCapturing =>
      phase == VnoteRecordPhase.preparing ||
      phase == VnoteRecordPhase.recording;

  VnoteRecordState copyWith({
    VnoteRecordPhase? phase,
    int? elapsedMs,
    double? level,
  }) => VnoteRecordState(
    phase: phase ?? this.phase,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    level: level ?? this.level,
    permissionStatus: permissionStatus,
    owner: owner,
  );
}

class VnoteRecordController extends Notifier<VnoteRecordState> {
  VnoteRecorder? _rec;
  Timer? _poll;
  Timer? _limit;
  Completer<void>? _starting;
  int _gen = 0;
  Object? _owner;

  bool owns(Object owner) => identical(_owner, owner);

  final ValueNotifier<VeilVideoFrame?> preview = ValueNotifier(null);
  static const Duration maxDuration = Duration(seconds: 60);
  static const Duration startDeadline = Duration(seconds: 12);
  static const Duration _pollEvery = Duration(milliseconds: 80);

  @override
  VnoteRecordState build() {
    ref.onDispose(_teardown);
    return const VnoteRecordState();
  }

  Future<void> start({Object? owner}) async {
    if (state.isCapturing || _starting != null) {
      if (owner == null || identical(_owner, owner)) return;
      // A newly requested recording may replace an abandoned composer, but
      // its clip and controls must never be inherited by the new composer.
      cancel();
    }
    _owner = owner;
    final gen = ++_gen;
    final interrupted = Completer<void>();
    _starting = interrupted;
    _lastClip = null;
    Future<MediaPermissionStatus?> permission(
      Future<MediaPermissionStatus> Function() request,
    ) => Future.any<MediaPermissionStatus?>([
      Future.sync(request),
      interrupted.future.then((_) => null),
    ]);
    try {
      final mic = await permission(ref.read(micPermissionProvider));
      if (gen != _gen || mic == null) return;
      final access = mic == MediaPermissionStatus.allowed
          ? await permission(ref.read(cameraPermissionProvider))
          : mic;
      if (gen != _gen || access == null) return;
      if (access != MediaPermissionStatus.allowed) {
        state = VnoteRecordState(
          phase: VnoteRecordPhase.denied,
          permissionStatus: access,
          owner: _owner,
        );
        return;
      }
      final rec = ref.read(vnoteRecorderFactoryProvider)();
      _rec = rec;
      if (rec == null) {
        _fail();
        return;
      }
      preview.value = null;
      state = VnoteRecordState(
        phase: VnoteRecordPhase.preparing,
        owner: _owner,
      );
      if (gen != _gen || !identical(_rec, rec)) return;
      _poll = Timer.periodic(_pollEvery, (_) => _tick());
      // Camera open can lose a system reply. The recorder's dispose contract
      // fences that late start; do not hold the composer in preparing forever.
      final started = await Future.any<bool>([
        Future.sync(rec.start),
        interrupted.future.then((_) => false),
      ]).timeout(startDeadline, onTimeout: () => false);
      if (gen != _gen || !identical(_rec, rec)) return;
      if (!started) {
        _fail();
        return;
      }
      state = state.copyWith(phase: VnoteRecordPhase.recording);
      if (gen == _gen && identical(_rec, rec)) {
        _limit = Timer(maxDuration, _autoStop);
      }
    } catch (_) {
      if (gen == _gen) _fail();
    } finally {
      if (identical(_starting, interrupted)) _starting = null;
    }
  }

  void _tick() {
    final rec = _rec;
    if (rec == null) return;
    try {
      final f = rec.frame();
      if (f != null) preview.value = f;
      if (!identical(_rec, rec) || !state.isRecording) return;
      final elapsed = rec.elapsedMs;
      state = state.copyWith(elapsedMs: elapsed, level: rec.level);
      if (identical(_rec, rec) && elapsed >= maxDuration.inMilliseconds) {
        _autoStop();
      }
    } catch (_) {
      if (identical(_rec, rec)) _fail();
    }
  }

  void _autoStop() {
    if (_rec != null && state.isRecording) _finish(auto: true);
  }

  VnoteClip? _lastClip;

  VnoteClip? takeAutoStopped({Object? owner}) {
    if (!identical(_owner, owner)) return null;
    final c = _lastClip;
    _lastClip = null;
    return c;
  }

  VnoteClip? stop({Object? owner}) {
    if (!identical(_owner, owner)) return null;
    if (!state.isRecording) {
      if (state.isCapturing || _starting != null) cancel();
      return null;
    }
    return _finish();
  }

  void stopForPrivacy() => cancel();

  void cancel({Object? owner}) {
    if (owner != null && !owns(owner)) return;
    _owner = null;
    _interruptStart();
    _lastClip = null;
    _discardRecorder();
    preview.value = null;
    state = const VnoteRecordState();
  }

  void _interruptStart() {
    _gen++;
    final pending = _starting;
    _starting = null;
    pending?.complete();
  }

  VnoteRecorder? _detachRecorder() {
    _poll?.cancel();
    _poll = null;
    _limit?.cancel();
    _limit = null;
    final rec = _rec;
    _rec = null;
    return rec;
  }

  bool _disposeRecorder(VnoteRecorder? rec) {
    try {
      rec?.dispose();
      return true;
    } catch (_) {
      devLog(() => 'xVeil[vnote]: recorder disposal failed');
      return false;
    }
  }

  void _discardRecorder() => _disposeRecorder(_detachRecorder());

  void _fail() {
    _interruptStart();
    _lastClip = null;
    _discardRecorder();
    preview.value = null;
    devLog(() => 'xVeil[vnote]: recorder operation failed');
    state = VnoteRecordState(phase: VnoteRecordPhase.error, owner: _owner);
  }

  VnoteClip? _finish({bool auto = false}) {
    _interruptStart();
    final rec = _detachRecorder();
    if (rec == null) return null;
    VnoteClip? clip;
    var failed = false;
    try {
      clip = rec.stop();
    } catch (_) {
      failed = true;
    } finally {
      if (!_disposeRecorder(rec)) failed = true;
    }
    preview.value = null;
    if (failed) {
      _lastClip = null;
      state = VnoteRecordState(phase: VnoteRecordPhase.error, owner: _owner);
      return null;
    }
    if (auto) {
      _lastClip = clip;
    } else {
      _owner = null;
    }
    state = VnoteRecordState(owner: _owner);
    return clip;
  }

  void _teardown() {
    _owner = null;
    _interruptStart();
    _lastClip = null;
    _discardRecorder();
    preview.dispose();
  }
}

final vnoteRecordControllerProvider =
    NotifierProvider<VnoteRecordController, VnoteRecordState>(
      VnoteRecordController.new,
    );
