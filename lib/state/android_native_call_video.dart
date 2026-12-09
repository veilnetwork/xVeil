import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/log.dart';

final _videoElapsed = Stopwatch()..start();

@immutable
class AndroidNativeCallVideoTexture {
  const AndroidNativeCallVideoTexture({
    required this.textureId,
    required this.width,
    required this.height,
    required this.frames,
    required this.lastFrameElapsedAt,
  });

  final int textureId;
  final int width;
  final int height;
  final int frames;
  final Duration? lastFrameElapsedAt;

  bool staleAfter(Duration interval) {
    final last = lastFrameElapsedAt;
    return last != null && _videoElapsed.elapsed - last >= interval;
  }

  bool get hasFrame => frames > 0 && width > 0 && height > 0;
}

final ValueNotifier<AndroidNativeCallVideoTexture?>
androidNativeCallVideoTexture = ValueNotifier<AndroidNativeCallVideoTexture?>(
  null,
);

class _VideoRequest {
  _VideoRequest(this.owner);

  final AndroidNativeCallVideoRenderer owner;
  int pendingStats = 0;
  int lastIssuedStats = 0;
  int lastAppliedStats = 0;
}

/// Control-only bridge for Android's native decoded-video texture.
class AndroidNativeCallVideoRenderer {
  static const platformChannel = MethodChannel('xveil/native_call_video');
  static const _platformReplyTimeout = Duration(seconds: 2);

  AndroidNativeCallVideoRenderer({
    MethodChannel? channel,
    this.onFrameAvailabilityChanged,
  }) : _channel = channel ?? platformChannel;

  final MethodChannel _channel;
  final VoidCallback? onFrameAvailabilityChanged;

  // MainActivity owns one remote-video surface across bridge instances.
  // Claim it before the first await; ordered commands need not have ordered
  // asynchronous completions. A retired instance must never stop its successor.
  static _VideoRequest? _activeRequest;
  _VideoRequest? _request;
  final Set<Future<void>> _drainingStops = {};

  Timer? _statsTimer;
  int? _textureId;
  int _lastFrames = 0;
  Duration? _lastFrameAt;
  bool _hasFrame = false;
  Map<String, Object?> _diagnostics = const {};

  bool get isRunning => _textureId != null;
  bool get hasFrame => _hasFrame;
  Map<String, Object?> get diagnostics => _diagnostics;

  Future<bool> start({required int engineAddress}) async {
    final previous = _activeRequest;
    previous?.owner._retireLocal(previous);
    final request = _VideoRequest(this);
    _request = request;
    _activeRequest = request;
    final stopped = _stopPlatform(retiringOwner: previous?.owner);
    androidNativeCallVideoTexture.value = null;
    if (!await stopped
        .then((_) => true)
        .timeout(_platformReplyTimeout, onTimeout: () => false)) {
      if (_owns(request)) {
        _retireLocal(request);
        _activeRequest = null;
      }
      return false;
    }
    if (!_owns(request)) return _finishSupersededStart();
    try {
      final value = await _channel
          .invokeMapMethod<Object?, Object?>('start', {'engine': engineAddress})
          .timeout(_platformReplyTimeout);
      // The replacement has already issued the platform stop for this source.
      // Never clean up a stale answer with a global stop of its new surface.
      if (!_owns(request)) return _finishSupersededStart();
      final textureId = (value?['textureId'] as num?)?.toInt();
      if (textureId == null || textureId < 0) {
        await stop();
        return false;
      }
      _textureId = textureId;
      _lastFrames = 0;
      _lastFrameAt = null;
      _statsTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (request.pendingStats != 0) return;
        unawaited(refreshStats());
      });
      androidNativeCallVideoTexture.value = AndroidNativeCallVideoTexture(
        textureId: textureId,
        width: 0,
        height: 0,
        frames: 0,
        lastFrameElapsedAt: null,
      );
      // Notifier listeners run synchronously and may replace this renderer.
      if (!_owns(request)) return _finishSupersededStart();
      unawaited(refreshStats());
      return true;
    } on PlatformException catch (error) {
      if (!_owns(request)) return _finishSupersededStart();
      devLog(
        () =>
            'veil-video-texture: start failed ${error.code}: ${error.message}',
      );
      await stop();
      return false;
    } catch (error) {
      if (!_owns(request)) return _finishSupersededStart();
      devLog(() => 'veil-video-texture: start failed: $error');
      await stop();
      return false;
    }
  }

  Future<void> refreshStats() async {
    final request = _request;
    final textureId = _textureId;
    if (request == null || !_owns(request) || textureId == null) return;
    // Explicit refreshes may overlap each other. Only the timer waits for the
    // current polls, and an older reply must not overwrite newer evidence.
    final poll = ++request.lastIssuedStats;
    request.pendingStats++;
    try {
      final value = await _channel
          .invokeMapMethod<Object?, Object?>('stats')
          .timeout(_platformReplyTimeout);
      if (value == null ||
          !_owns(request) ||
          poll <= request.lastAppliedStats) {
        return;
      }
      request.lastAppliedStats = poll;
      final diagnostics = value.map(
        (key, item) => MapEntry(key?.toString() ?? '', item),
      )..remove('');
      _diagnostics = diagnostics;
      if (diagnostics['video_texture_running'] == false) {
        // Retire the Flutter texture immediately. Decoded frames remain
        // readable while the native stop fences the old window.
        final hadFrame = _hasFrame;
        final stopped = stop();
        if (hadFrame) onFrameAvailabilityChanged?.call();
        await stopped;
        return;
      }
      final frames =
          (diagnostics['video_texture_frames'] as num?)?.toInt() ?? 0;
      final width = (diagnostics['video_texture_width'] as num?)?.toInt() ?? 0;
      final height =
          (diagnostics['video_texture_height'] as num?)?.toInt() ?? 0;
      if (frames > _lastFrames) _lastFrameAt = _videoElapsed.elapsed;
      _lastFrames = frames;
      final next = AndroidNativeCallVideoTexture(
        textureId: textureId,
        width: width,
        height: height,
        frames: frames,
        lastFrameElapsedAt: _lastFrameAt,
      );
      final availabilityChanged = _hasFrame != next.hasFrame;
      _hasFrame = next.hasFrame;
      final previous = androidNativeCallVideoTexture.value;
      if (previous?.textureId != next.textureId ||
          previous?.width != next.width ||
          previous?.height != next.height ||
          previous?.frames != next.frames) {
        androidNativeCallVideoTexture.value = next;
      }
      if (availabilityChanged && _owns(request)) {
        onFrameAvailabilityChanged?.call();
      }
    } catch (_) {
      // A diagnostics poll is advisory and cannot disturb a running renderer.
    } finally {
      request.pendingStats--;
    }
  }

  bool _owns(_VideoRequest request) =>
      identical(_request, request) && identical(_activeRequest, request);

  Future<bool> _finishSupersededStart() async {
    // False permits the caller to release its engine. Fence the old native
    // surface detach first, even when a successor sent that stop on our behalf.
    await Future.wait(_drainingStops.toList());
    return false;
  }

  void _retireLocal(_VideoRequest request) {
    if (!identical(_request, request)) return;
    _request = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    _textureId = null;
    _lastFrames = 0;
    _lastFrameAt = null;
    _hasFrame = false;
    _diagnostics = const {};
  }

  void _trackStop(Future<void> stopped) {
    if (!_drainingStops.add(stopped)) return;
    unawaited(
      stopped.then<void>((_) {
        _drainingStops.remove(stopped);
      }),
    );
  }

  Future<void> _stopPlatform({AndroidNativeCallVideoRenderer? retiringOwner}) {
    final stopped = () async {
      try {
        await _channel.invokeMethod<void>('stop');
      } catch (_) {
        // The native plugin also retires its texture when the window detaches.
      }
    }();
    _trackStop(stopped);
    retiringOwner?._trackStop(stopped);
    return stopped;
  }

  Future<void> stop() async {
    final request = _request;
    if (request != null && _owns(request)) {
      _retireLocal(request);
      _activeRequest = null;
      _stopPlatform();
      androidNativeCallVideoTexture.value = null;
    }
    await Future.wait(_drainingStops.toList());
  }
}
