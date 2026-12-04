import 'dart:async';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart'
    show CameraErrorEvent, CameraPlatform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/capture_resource_lifetime.dart';
import '../core/diagnostic_journal.dart';
import '../core/log.dart';
import 'owned_camera_controller.dart';

export 'owned_camera_controller.dart' show CameraCaptureRetirementFailure;

/// Receives one captured frame as tightly-packed I420 (y=w*h, u=v=cw*ch).
typedef I420FrameSink =
    void Function(Uint8List y, Uint8List u, Uint8List v, int width, int height);

typedef Android420FrameSink =
    bool Function(
      Uint8List y,
      Uint8List u,
      Uint8List v,
      int width,
      int height,
      int yStride,
      int uStride,
      int vStride,
      int uvPixelStride,
      int rotation,
    );

/// Native camera texture used by the in-call self-preview. Unlike the RGBA
/// diagnostic/presentation path this is composited without a YUV -> RGBA copy
/// through Dart, so the preview can follow the camera/display cadence.
final ValueNotifier<CameraController?> androidCallCameraPreviewController =
    ValueNotifier(null);

/// A retired CameraX preview can still own the device while its close drains.
/// Register the close before notifying listeners that the preview is gone.
class AndroidCameraCloseTracker {
  static const restartWait = Duration(seconds: 5);
  static final _trackers = Expando<AndroidCameraCloseTracker>();

  // The backend owns the camera across calls and their controllers. When
  // stopping a capture, use the backend it actually opened.
  static AndroidCameraCloseTracker forBackend([AndroidCameraCapture? camera]) {
    final platform =
        camera?._controllers.values.firstOrNull?.platform ??
        CameraPlatform.instance;
    return _trackers[platform] ??= AndroidCameraCloseTracker();
  }

  static void _forgetReleased(
    AndroidCameraCapture camera,
    CameraPlatform platform,
  ) {
    final closing = _trackers[platform]?._closing;
    // Profile retirement can complete an earlier failed close independently.
    // Leave an in-flight close registered until its own reply settles.
    if (closing != null && closing[camera] == null) closing.remove(camera);
  }

  // Null records a returned error. The same source still owns its backend
  // and a later attempt must retry its close before opening another camera.
  final _closing = Map<AndroidCameraCapture, Future<void>?>.identity();

  Future<void> close(AndroidCameraCapture camera) {
    final pending = _closing[camera];
    if (pending != null) return pending;
    final closing = Completer<void>();
    _closing[camera] = closing.future;
    unawaited(
      Future<void>.sync(camera.stop).then<void>(
        (_) {
          _closing.remove(camera);
          closing.complete();
        },
        onError: (Object error, StackTrace stack) {
          if (camera._controllers.isEmpty) {
            _closing.remove(camera);
          } else {
            _closing[camera] = null;
          }
          closing.completeError(error, stack);
        },
      ),
    );
    return closing.future;
  }

  Future<bool>? prepareToOpen() {
    if (_closing.isEmpty) return null;
    final cameras = _closing.keys.toList();
    return Future.wait(cameras.map(close), eagerError: true)
        .then<bool>(
          (_) => true,
          onError: (Object _, StackTrace _) {
            devLog(() => 'veil-cam: previous camera close failed');
            return false;
          },
        )
        .timeout(
          restartWait,
          onTimeout: () {
            // End the attempt to reopen while the original close and backend
            // lease continue waiting for the platform reply.
            devLog(() => 'veil-cam: previous camera close still pending');
            return false;
          },
        );
  }
}

const MethodChannel _cameraCapabilitiesChannel = MethodChannel(
  'xveil/camera_capabilities',
);

/// Chooses the highest exact capture cadence that the camera reports, capped
/// at 60 fps. Exact ranges matter: a compatibility layer may accept an
/// unsupported 60 fps request but silently broaden it to 10-30, producing a
/// visibly uneven stream instead of failing initialization and letting us
/// retry at 30.
@visibleForTesting
int preferredExactCameraFps(Iterable<int> available) {
  final rates = available.where((fps) => fps > 0 && fps <= 60).toSet();
  if (rates.contains(60)) return 60;
  if (rates.contains(30)) return 30;
  if (rates.isEmpty) return 30;
  return rates.reduce((a, b) => a > b ? a : b);
}

/// Android camera SEND path for a video call. macOS captures natively inside
/// libveil_media (AVCaptureSession); Android has no native backend, so this
/// Dart capturer streams YUV420 frames from the `camera` plugin,
/// converts each to I420, and hands them to a sink that pushes into the engine.
///
/// Anonymous media stays deliberately low-res because every RTP packet occupies
/// a padded 16KB onion cell. Direct P2P uses the medium capture preset and lets
/// WebRTC adapt it under the larger route-specific bitrate budget.
/// One capturer per live call.
class AndroidCameraCapture implements CaptureResource {
  AndroidCameraCapture({
    this.highQuality = false,
    this.requestedCameraId,
    // Stands in for a FACT about the device — which cameras it has — never for
    // a decision. Without a seam the supersede rule below can only be tested by
    // owning a camera, and it is a rule about awaits, not about hardware.
    @visibleForTesting Future<List<CameraDescription>> Function()? listCameras,
    @visibleForTesting this.onWorkerExit,
    CaptureResourceLifetime? captureLifetime,
  }) : _listCameras = listCameras ?? availableCameras,
       _captureLifetime = captureLifetime ?? CaptureResourceLifetime.current();

  /// Direct P2P can afford a 720p capture source that WebRTC scales/adapts;
  /// padded onion media keeps the old low-resolution source.
  final bool highQuality;

  /// Physical camera ID shared by Camera2 and the Android camera plugin.
  /// Null preserves the default front-first selection. An explicit selection
  /// must never silently open a different lens when it is unavailable.
  final String? requestedCameraId;
  final Future<List<CameraDescription>> Function() _listCameras;
  final CaptureResourceLifetime _captureLifetime;
  @visibleForTesting
  final VoidCallback? onWorkerExit;

  /// Which start this is.
  ///
  /// A start walks several awaits before it owns anything the caller can see:
  /// the worker isolate, the camera list, and the controller open — which
  /// retries per fps candidate, widening the window further. `stop()` looked
  /// at `_ctrl`, found the null a start had not filled in yet, cleared nothing
  /// and returned. The start then published its controller to a capturer
  /// nobody was holding any more: the physical camera stayed open with no
  /// owner for the rest of the process — the OS indicator lit after a hangup,
  /// a lock or an identity switch, the battery draining, and the next call
  /// unable to open the camera at all (report22 XV-CAM1).
  ///
  /// Bumped by `stop()`, captured by each start, and checked after every await
  /// that could have spanned one.
  int _generation = 0;

  /// The start in flight, so `stop()` can WAIT for it rather than race it.
  Future<bool>? _starting;
  final _acceptedStarts = <Future<bool>>{};
  final _controllers = <CameraController, OwnedCameraController>{};
  Future<void>? _stopping, _tearingDown, _retiring;
  bool _retired = false;

  CameraController? _ctrl;
  String? get cameraId => _ctrl?.description.name;
  bool _captureFailed = false;
  bool get captureFailed => _captureFailed;
  Timer? _cameraErrorDeadline;
  StreamSubscription<CameraErrorEvent>? _cameraErrors;
  int _rotCw = 0; // clockwise rotation to make the frame upright (0/90/180/270)
  Isolate? _worker;
  ReceivePort? _workerResults;
  ReceivePort? _workerExit;
  StreamSubscription<Object?>? _workerExitSubscription;
  Future<void>? _workerExited;
  bool _workerLaunching = false;
  StreamSubscription<Object?>? _workerSubscription;
  SendPort? _workerJobs;
  I420FrameSink? _sink;
  Android420FrameSink? _rawSink;
  bool _workerBusy = false;
  int? _requestedFps;
  int _inputFrames = 0;
  int _outputFrames = 0;
  int? _firstInputUs;
  int? _lastInputUs;
  int _maxInputGapUs = 0;
  int _inputHoldsOver75Ms = 0;

  /// Open the requested camera and stream frames to [sink]. Without an explicit
  /// choice, prefer the front camera, then the first available camera.
  /// Returns false if the requested lens is missing or cannot initialize.
  Future<bool> start(I420FrameSink sink) async {
    return _start(i420Sink: sink);
  }

  /// Call-only fast path: hand Camera2's strided Android420 planes to libyuv
  /// instead of de-striding and rotating every pixel in Dart.
  Future<bool> startAndroid420(Android420FrameSink sink) async {
    return _start(rawSink: sink);
  }

  Future<bool> _start({I420FrameSink? i420Sink, Android420FrameSink? rawSink}) {
    if (_retired || !_captureLifetime.admit(this)) return Future.value(false);
    final pending = _starting;
    if (pending != null) return pending;
    if (_stopping != null || _controllers.isNotEmpty || _worker != null) {
      return Future.value(false);
    }
    final result = Completer<bool>();
    _starting = result.future;
    _acceptedStarts.add(result.future);
    _startOnce(i420Sink: i420Sink, rawSink: rawSink).then(
      (value) {
        _starting = null;
        _acceptedStarts.remove(result.future);
        _forgetIfIdle();
        result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        _starting = null;
        _acceptedStarts.remove(result.future);
        _forgetIfIdle();
        result.completeError(error, stack);
      },
    );
    return result.future;
  }

  Future<bool> _startOnce({
    I420FrameSink? i420Sink,
    Android420FrameSink? rawSink,
  }) async {
    final gen = ++_generation;
    _captureFailed = false;
    try {
      _rawSink = rawSink;
      if (gen != _generation) return false;
      final cams = await _listCameras();
      if (gen != _generation) return false;
      if (cams.isEmpty) return false;
      final requested = requestedCameraId;
      final cam = requested == null
          ? cams.firstWhere(
              (c) => c.lensDirection == CameraLensDirection.front,
              orElse: () => cams.first,
            )
          : cams.where((c) => c.name == requested).firstOrNull;
      if (cam == null) return false;
      // Missing/rejected selection must not leave an unused converter isolate.
      // Open it only once we know which physical camera will be attempted.
      if (i420Sink != null) await _startWorker(i420Sink);
      if (gen != _generation) {
        await _teardown();
        return false;
      }
      // Camera frames arrive in sensor orientation; rotate them clockwise by
      // sensorOrientation so the far side sees an upright image. (Device-checked:
      // the front sensor here reports 90 -> a 90° CW rotation lands upright; the
      // earlier 360-sensor form produced 270° = upside-down.)
      _rotCw = cam.sensorOrientation % 360;
      devLog(
        () =>
            'veil-cam: lens=${cam.lensDirection} '
            'sensor=${cam.sensorOrientation} rotCw=$_rotCw',
      );
      final ctrl = await _openController(cam, gen);
      // Superseded while the controller was opening. Nobody is holding this
      // capturer any more, so publishing the controller would hand the camera
      // to no one — `_openController` has already closed it.
      if (ctrl == null) {
        await _teardown();
        return false;
      }
      if (gen != _generation) {
        try {
          await _closeController(ctrl);
        } catch (_) {}
        return false;
      }
      _ctrl = ctrl;
      _watchCaptureErrors(ctrl, gen);
      androidCallCameraPreviewController.value = ctrl;
      if (gen != _generation) return false;
      await ctrl.startImageStream((image) {
        if (gen == _generation && identical(_ctrl, ctrl)) _onImage(image);
      });
      // A stop that landed after the publish took the controller with it and
      // has closed it. Nothing to release here — but the caller must not be
      // told it has video.
      if (gen != _generation) return false;
      diagnosticJournal.recordAndroidCameraPreview(
        backend: AndroidCameraPreviewBackend.cameraX,
        lens: switch (cam.lensDirection) {
          CameraLensDirection.front => AndroidCameraPreviewLens.front,
          CameraLensDirection.back => AndroidCameraPreviewLens.back,
          CameraLensDirection.external => AndroidCameraPreviewLens.external,
        },
      );
      return true;
    } catch (_) {
      // NOT `stop()`: this runs inside the very future `stop()` waits for.
      await _teardown();
      return false;
    }
  }

  final Stopwatch _sw = Stopwatch()..start();
  int _lastPushMs = -1000;
  int get _minGapMs => highQuality ? 0 : 80; // direct native rate, onion ~12fps

  double get captureFps {
    final first = _firstInputUs;
    final last = _lastInputUs;
    if (first == null || last == null || last <= first || _inputFrames < 2) {
      return 0;
    }
    return ((_inputFrames - 1) * 1000000 / (last - first) * 10).round() / 10;
  }

  Map<String, Object?> get diagnostics => {
    'camera_requested_fps': _requestedFps ?? 0,
    'camera_capture_fps': captureFps,
    'camera_capture_frames': _inputFrames,
    'camera_processed_frames': _outputFrames,
    'camera_capture_max_gap_ms': _maxInputGapUs ~/ 1000,
    'camera_capture_holds_75ms': _inputHoldsOver75Ms,
  };

  Future<void> _startWorker(I420FrameSink sink) async {
    _sink = sink;
    final ready = Completer<SendPort>();
    final results = ReceivePort();
    _workerResults = results;
    _workerSubscription = results.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is! _CameraFrameResult) return;
      _workerBusy = false;
      final activeSink = _sink;
      if (activeSink == null) return;
      final y = message.y.materialize().asUint8List();
      final u = message.u.materialize().asUint8List();
      final v = message.v.materialize().asUint8List();
      _outputFrames++;
      activeSink(y, u, v, message.width, message.height);
    });
    final exited = Completer<void>();
    final exit = ReceivePort();
    _workerExit = exit;
    _workerExited = exited.future;
    _workerExitSubscription = exit.listen((_) {
      if (!exited.isCompleted) {
        onWorkerExit?.call();
        exited.complete();
      }
    });
    _workerLaunching = true;
    try {
      _worker = await Isolate.spawn(
        _cameraFrameWorker,
        results.sendPort,
        onExit: exit.sendPort,
      );
    } catch (_) {
      // No isolate was returned. There is no worker whose exit can be awaited.
      if (!exited.isCompleted) exited.complete();
      rethrow;
    } finally {
      _workerLaunching = false;
    }
    _workerJobs = await ready.future.timeout(const Duration(seconds: 3));
  }

  /// Ask the Android camera backend for the best stable exact rate on a direct
  /// route, but do not make camera support
  /// for that exact mode a call prerequisite. Devices commonly expose only
  /// 30 fps for the selected front-camera resolution, and camera backends may
  /// reject an unsupported exact FPS range instead of selecting the closest
  /// one. In that case retry with the platform default.
  /// Opens a controller for [cam], or null when start [gen] was superseded.
  ///
  /// The check is INSIDE the retry loop, not only around it: each candidate is
  /// a separate `initialize()`, and a `stop()` waiting on this would otherwise
  /// wait for every remaining candidate.
  Future<CameraController?> _openController(
    CameraDescription cam,
    int gen,
  ) async {
    var directFps = 30;
    if (highQuality) {
      try {
        final exactRates = await _cameraCapabilitiesChannel
            .invokeListMethod<int>('exactFps', {'cameraId': cam.name});
        directFps = preferredExactCameraFps(exactRates ?? const <int>[]);
        devLog(
          () =>
              'veil-cam: camera=${cam.name} exactFps=$exactRates '
              'selected=$directFps',
        );
      } catch (error) {
        // Stable 30 is a safer compatibility fallback than an unsupported 60:
        // A compatibility layer may accept the latter but silently turn it
        // into variable 10-30. The channel is app-owned and can be absent in
        // older test hosts.
        devLog(() => 'veil-cam: exact FPS query failed, using 30: $error');
      }
    }
    final requestedRates = highQuality
        ? <int?>[directFps, null]
        : const <int?>[null];
    Object? lastError;
    for (final fps in requestedRates) {
      if (gen != _generation) return null;
      final ctrl = CameraController(
        cam,
        highQuality ? ResolutionPreset.medium : ResolutionPreset.low,
        enableAudio: false,
        fps: fps,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      final owner = OwnedCameraController.tryOwn(
        ctrl,
        lifetime: _captureLifetime,
      );
      if (owner == null) {
        await ctrl
            .dispose(); // Not initialized: no platform resource was acquired.
        return null;
      }
      _controllers[ctrl] = owner;
      try {
        await ctrl.initialize();
        if (gen != _generation) {
          try {
            await _closeController(ctrl);
          } catch (_) {}
          return null;
        }
        _requestedFps = fps;
        devLog(
          () =>
              'veil-cam: requestedFps=${fps ?? 'default'} '
              'preview=${ctrl.value.previewSize}',
        );
        return ctrl;
      } catch (error) {
        lastError = error;
        try {
          await _closeController(ctrl);
        } catch (_) {}
      }
    }
    throw StateError('Unable to initialize camera: $lastError');
  }

  void _watchCaptureErrors(CameraController controller, int generation) {
    controller.addListener(_observeCaptureError);
    // CameraController observes only the first error. On CameraX the driver's
    // broadcast stream can also tell us about errors after a recovery.
    final events = _controllers[controller]?.platform.onCameraError(
      controller.cameraId,
    );
    if (events != null && events.isBroadcast) {
      _cameraErrors = events.listen((_) {
        if (generation == _generation && identical(_ctrl, controller)) {
          _startCaptureErrorDeadline(controller);
        }
      }, onError: (Object _) {});
    }
    _observeCaptureError();
  }

  void _observeCaptureError() {
    final controller = _ctrl;
    if (controller == null || !controller.value.hasError) return;
    controller.removeListener(_observeCaptureError);
    _startCaptureErrorDeadline(controller);
  }

  void _startCaptureErrorDeadline(CameraController controller) {
    // CameraX can report a recoverable device error. Give the same owned
    // stream a chance to resume before treating the error as terminal.
    _cameraErrorDeadline ??= Timer(const Duration(seconds: 2), () {
      _cameraErrorDeadline = null;
      if (!identical(_ctrl, controller)) return;
      _captureFailed = true;
      unawaited(
        stop().catchError((Object _) {
          // The lifetime retains any controller whose close was unconfirmed.
        }),
      );
    });
  }

  void _cancelCaptureErrorDeadline() {
    _cameraErrorDeadline?.cancel();
    _cameraErrorDeadline = null;
  }

  void _stopWatchingCaptureErrors(CameraController? controller) {
    controller?.removeListener(_observeCaptureError);
    _cancelCaptureErrorDeadline();
    final errors = _cameraErrors;
    _cameraErrors = null;
    if (errors != null) unawaited(errors.cancel().catchError((Object _) {}));
  }

  void _onImage(CameraImage img) {
    if (img.format.group != ImageFormatGroup.yuv420 || img.planes.length < 3) {
      return;
    }
    _cancelCaptureErrorDeadline();
    // Direct calls use every frame at the highest exact cadence reported by
    // the camera (up to 60 fps; see [_openController]). Padded onion calls stay
    // near 12 fps to protect CPU and cell bandwidth.
    final now = _sw.elapsedMilliseconds;
    if (_minGapMs > 0 && now - _lastPushMs < _minGapMs) return;
    _lastPushMs = now;
    final nowUs = _sw.elapsedMicroseconds;
    final previousUs = _lastInputUs;
    _firstInputUs ??= nowUs;
    if (previousUs != null) {
      final gapUs = nowUs - previousUs;
      if (gapUs > _maxInputGapUs) _maxInputGapUs = gapUs;
      if (gapUs >= 75000) _inputHoldsOver75Ms++;
    }
    _lastInputUs = nowUs;
    _inputFrames++;

    final rawSink = _rawSink;
    if (rawSink != null) {
      final p0 = img.planes[0], p1 = img.planes[1], p2 = img.planes[2];
      final uPixelStride = p1.bytesPerPixel ?? 1;
      final vPixelStride = p2.bytesPerPixel ?? 1;
      if (uPixelStride == vPixelStride &&
          rawSink(
            p0.bytes,
            p1.bytes,
            p2.bytes,
            img.width,
            img.height,
            p0.bytesPerRow,
            p1.bytesPerRow,
            p2.bytesPerRow,
            uPixelStride,
            _rotCw,
          )) {
        _outputFrames++;
      }
      return;
    }

    // Camera callbacks arrive on Flutter's UI isolate. Keep that callback
    // bounded to ownership transfer; de-striding and rotating hundreds of
    // thousands of pixels there made both the preview and all controls hitch.
    if (_workerBusy) return;
    final jobs = _workerJobs;
    if (jobs == null) return;
    _workerBusy = true;
    final p0 = img.planes[0], p1 = img.planes[1], p2 = img.planes[2];
    jobs.send(
      _CameraFrameJob(
        width: img.width,
        height: img.height,
        rotation: _rotCw,
        y: TransferableTypedData.fromList([p0.bytes]),
        u: TransferableTypedData.fromList([p1.bytes]),
        v: TransferableTypedData.fromList([p2.bytes]),
        yStride: p0.bytesPerRow,
        uStride: p1.bytesPerRow,
        vStride: p2.bytesPerRow,
        uPixelStride: p1.bytesPerPixel ?? 1,
        vPixelStride: p2.bytesPerPixel ?? 1,
      ),
    );
  }

  /// How long [stop] will wait for a start that has not come back.
  ///
  /// A platform call that never answers is not hypothetical on Android: the
  /// camera service can sit on `availableCameras`, on `initialize` or on
  /// `startImageStream` for as long as it likes. Waiting for it without a
  /// bound made HANGING UP wait for it too — the call ended on screen while
  /// the audio engine, the media channel and the call slot stayed behind that
  /// await (report24 MEDIA-1).
  static const Duration stopStartGrace = Duration(seconds: 2);

  Future<void> stop() {
    _fence();
    final pending = _stopping;
    if (pending != null) return pending;
    final result = Completer<void>();
    _stopping = result.future;
    _stopBounded().then(
      (_) {
        _stopping = null;
        _forgetIfIdle();
        result.complete();
      },
      onError: (Object error, StackTrace stack) {
        _stopping = null;
        _forgetIfIdle();
        result.completeError(error, stack);
      },
    );
    return result.future;
  }

  void _fence() {
    _generation++;
    _stopWatchingCaptureErrors(_ctrl);
    _sink = null;
    _rawSink = null;
  }

  Future<void> _stopBounded() async {
    final starting = _starting;
    if (starting != null) {
      try {
        await starting.timeout(stopStartGrace);
      } catch (_) {}
    }
    await _teardown();
  }

  /// Stronger than normal hangup's bounded stop: seal this source permanently
  /// and join ALL accepted starts, every known controller close and the actual
  /// converter-isolate exit. No timeout is interpreted as absence. Platform
  /// acknowledgements still need independent device qualification; this port
  /// alone is not permission to erase an entire profile.
  @override
  Future<void> retire() {
    _retired = true;
    _fence();
    final pending = _retiring;
    if (pending != null) return pending;
    final result = Completer<void>();
    _retiring = result.future;
    unawaited(() async {
      try {
        await Future.wait(
          _acceptedStarts.toList().map((work) async {
            try {
              await work;
            } catch (_) {}
          }),
        );
        final stopping = _stopping;
        if (stopping != null) {
          try {
            await stopping;
          } catch (_) {}
        }
        await _teardown();
        _captureLifetime.forget(this);
        result.complete();
      } catch (_) {
        result.completeError(const CameraCaptureRetirementFailure());
      } finally {
        _retiring = null;
      }
    }());
    return result.future;
  }

  void _forgetIfIdle() {
    if (_acceptedStarts.isEmpty &&
        _controllers.isEmpty &&
        _worker == null &&
        !_workerLaunching &&
        _workerResults == null &&
        _tearingDown == null &&
        _stopping == null) {
      _captureLifetime.forget(this);
    }
  }

  Future<void> _closeController(CameraController controller) async {
    final owner = _controllers[controller];
    if (owner == null) return;
    await owner.close();
    _controllers.remove(controller);
    AndroidCameraCloseTracker._forgetReleased(this, owner.platform);
  }

  Future<void> _teardown() {
    final pending = _tearingDown;
    if (pending != null) return pending;
    _sink = null;
    _rawSink = null;
    final c = _ctrl;
    _ctrl = null;
    _stopWatchingCaptureErrors(c);
    final result = Completer<void>();
    _tearingDown = result.future;
    if (identical(androidCallCameraPreviewController.value, c)) {
      androidCallCameraPreviewController.value = null;
    }
    unawaited(() async {
      Object? failure;
      try {
        await Future.wait(_controllers.keys.toList().map(_closeController));
      } catch (error) {
        failure = error;
      }
      try {
        _workerJobs = null;
        _workerBusy = false;
        // A bounded ordinary stop may land while spawn itself is pending.
        // The fenced start will clean its late worker; retire joins that start.
        if (!_workerLaunching) {
          _worker?.kill(priority: Isolate.immediate);
          await _workerExited;
          _worker = null;
          await _workerSubscription?.cancel();
          _workerSubscription = null;
          _workerResults?.close();
          _workerResults = null;
          await _workerExitSubscription?.cancel();
          _workerExitSubscription = null;
          _workerExit?.close();
          _workerExit = null;
          _workerExited = null;
        }
      } catch (error) {
        failure = error;
      }
      _tearingDown = null;
      if (failure == null) {
        result.complete();
      } else {
        result.completeError(const CameraCaptureRetirementFailure());
      }
    }());
    return result.future;
  }
}

class _CameraFrameJob {
  const _CameraFrameJob({
    required this.width,
    required this.height,
    required this.rotation,
    required this.y,
    required this.u,
    required this.v,
    required this.yStride,
    required this.uStride,
    required this.vStride,
    required this.uPixelStride,
    required this.vPixelStride,
  });

  final int width, height, rotation;
  final TransferableTypedData y, u, v;
  final int yStride, uStride, vStride, uPixelStride, vPixelStride;
}

class _CameraFrameResult {
  const _CameraFrameResult({
    required this.width,
    required this.height,
    required this.y,
    required this.u,
    required this.v,
  });

  final int width, height;
  final TransferableTypedData y, u, v;
}

void _cameraFrameWorker(SendPort results) {
  final jobs = ReceivePort();
  results.send(jobs.sendPort);
  jobs.listen((message) {
    if (message is! _CameraFrameJob) return;
    final w = message.width, h = message.height;
    final cw = (w + 1) >> 1, ch = (h + 1) >> 1;
    final y = Uint8List(w * h);
    final u = Uint8List(cw * ch);
    final v = Uint8List(cw * ch);
    _copyPlane(
      message.y.materialize().asUint8List(),
      y,
      w,
      h,
      message.yStride,
      1,
    );
    _copyPlane(
      message.u.materialize().asUint8List(),
      u,
      cw,
      ch,
      message.uStride,
      message.uPixelStride,
    );
    _copyPlane(
      message.v.materialize().asUint8List(),
      v,
      cw,
      ch,
      message.vStride,
      message.vPixelStride,
    );

    var outY = y, outU = u, outV = v;
    var ow = w, oh = h;
    if (message.rotation != 0) {
      final swap = message.rotation == 90 || message.rotation == 270;
      ow = swap ? h : w;
      oh = swap ? w : h;
      final ocw = (ow + 1) >> 1, och = (oh + 1) >> 1;
      outY = Uint8List(ow * oh);
      outU = Uint8List(ocw * och);
      outV = Uint8List(ocw * och);
      _rotatePlane(y, w, h, outY, message.rotation);
      _rotatePlane(u, cw, ch, outU, message.rotation);
      _rotatePlane(v, cw, ch, outV, message.rotation);
    }
    results.send(
      _CameraFrameResult(
        width: ow,
        height: oh,
        y: TransferableTypedData.fromList([outY]),
        u: TransferableTypedData.fromList([outU]),
        v: TransferableTypedData.fromList([outV]),
      ),
    );
  });
}

void _copyPlane(
  Uint8List bytes,
  Uint8List out,
  int width,
  int height,
  int rowStride,
  int pixelStride,
) {
  if (pixelStride == 1 && rowStride == width && bytes.length >= out.length) {
    out.setRange(0, out.length, bytes);
    return;
  }
  var offset = 0;
  for (var row = 0; row < height; row++) {
    var input = row * rowStride;
    for (var column = 0; column < width; column++) {
      out[offset++] = input < bytes.length ? bytes[input] : 128;
      input += pixelStride;
    }
  }
}

void _rotatePlane(Uint8List src, int sw, int sh, Uint8List out, int degrees) {
  if (degrees == 90) {
    final dw = sh;
    for (var y = 0; y < sh; y++) {
      final row = y * sw;
      for (var x = 0; x < sw; x++) {
        out[x * dw + (sh - 1 - y)] = src[row + x];
      }
    }
  } else if (degrees == 270) {
    final dw = sh;
    for (var y = 0; y < sh; y++) {
      final row = y * sw;
      for (var x = 0; x < sw; x++) {
        out[(sw - 1 - x) * dw + y] = src[row + x];
      }
    }
  } else {
    final length = sw * sh;
    for (var i = 0; i < length; i++) {
      out[i] = src[length - 1 - i];
    }
  }
}
