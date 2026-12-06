// Voice recording controller (voice epic, brick 2): drives the native
// veil_media recorder for the composer's hold-to-record UI. Owns the recorder
// lifetime, a poll timer that surfaces the live level + elapsed time, a max-
// duration auto-stop, and the mic-permission gate.
//
// The native recorder is behind a small [VoiceRecorder] interface with an
// injectable factory, so widget tests drive the whole flow with a fake (no
// native lib, no real mic) — same pattern as the storage/messaging fakes.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_media/veil_media.dart';

import 'media_ffi.dart';

import '../core/log.dart';
import 'mac_media_permissions.dart';

/// The captured clip handed to the send path.
class VoiceClip {
  const VoiceClip({
    required this.bytes,
    required this.durationMs,
    required this.waveform,
  });

  final Uint8List bytes;
  final int durationMs;
  final List<double> waveform;
}

/// Minimal recorder surface the controller drives — the real impl wraps the
/// native [VeilAudioRecorder]; tests supply a fake.
abstract class VoiceRecorder {
  /// Begin capture. False if the mic can't be opened (permission/device).
  bool start();
  double get level;
  int get elapsedMs;

  /// Stop + finalize; null for an empty clip.
  VoiceClip? stop({int waveformBars});
  /// Stop capture and release the recorder without finalizing a clip.
  void dispose();
}

/// Real recorder: wraps the veil_media native recorder.
class NativeVoiceRecorder implements VoiceRecorder {
  NativeVoiceRecorder(this._rec);
  final VeilAudioRecorder _rec;

  /// Create the native recorder, or null if unavailable (no engine / no
  /// encoder).
  ///
  /// "No engine" used to be a different outcome from "no encoder": a build
  /// without libveil_media threw an uncaught `ArgumentError` out of
  /// `VeilAudioRecorder.create` — out of the mic button's tap handler — while a
  /// null from the native side landed in the caller's error phase and showed a
  /// toast. They are one outcome now, and it is the one that was already
  /// handled.
  static NativeVoiceRecorder? create() {
    if (!VeilMediaNative.available()) return null;
    final rec = VeilMediaNative.guard(VeilAudioRecorder.create);
    return rec == null ? null : NativeVoiceRecorder(rec);
  }

  @override
  bool start() => _rec.start();
  @override
  double get level => _rec.level;
  @override
  int get elapsedMs => _rec.elapsedMs;
  @override
  VoiceClip? stop({int waveformBars = 48}) {
    final r = _rec.stop(waveformBars: waveformBars);
    if (r == null) return null;
    return VoiceClip(
      bytes: r.bytes,
      durationMs: r.durationMs,
      waveform: r.waveform,
    );
  }

  @override
  void dispose() => _rec.dispose();
}

/// Factory the controller uses to build a recorder; overridden in tests.
typedef VoiceRecorderFactory = VoiceRecorder? Function();

final voiceRecorderFactoryProvider = Provider<VoiceRecorderFactory>(
  (ref) => NativeVoiceRecorder.create,
);

/// The mic-permission request, injectable for tests (defaults to the real
/// platform prompt).
typedef MicPermissionRequest = Future<MediaPermissionStatus> Function();

final micPermissionProvider = Provider<MicPermissionRequest>(
  (ref) => MacMediaPermissions.requestMicrophoneAccess,
);

enum VoiceRecordPhase { idle, recording, denied, error }

class VoiceRecordState {
  const VoiceRecordState({
    this.phase = VoiceRecordPhase.idle,
    this.elapsedMs = 0,
    this.level = 0,
    this.permissionStatus,
    this.owner,
  });

  final VoiceRecordPhase phase;
  final int elapsedMs;
  final double level;
  final MediaPermissionStatus? permissionStatus;
  final Object? owner;

  bool get isRecording => phase == VoiceRecordPhase.recording;

  VoiceRecordState copyWith({
    VoiceRecordPhase? phase,
    int? elapsedMs,
    double? level,
  }) => VoiceRecordState(
    phase: phase ?? this.phase,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    level: level ?? this.level,
    permissionStatus: permissionStatus,
    owner: owner,
  );
}

class VoiceRecordController extends Notifier<VoiceRecordState> {
  VoiceRecorder? _rec;
  Timer? _poll;
  Timer? _limit;
  Completer<void>? _starting;
  int _gen = 0;
  Object? _owner;

  bool owns(Object owner) => identical(_owner, owner);

  /// Hard ceiling even if the native elapsed counter stops advancing.
  static const Duration maxDuration = Duration(minutes: 5);
  static const Duration _pollEvery = Duration(milliseconds: 80);

  @override
  VoiceRecordState build() {
    ref.onDispose(_teardown);
    return const VoiceRecordState();
  }

  Future<void> start({Object? owner}) async {
    if (state.isRecording || _starting != null) {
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
    try {
      final granted = await Future.any<MediaPermissionStatus?>([
        Future.sync(ref.read(micPermissionProvider)),
        interrupted.future.then((_) => null),
      ]);
      if (gen != _gen || granted == null) return;
      if (granted != MediaPermissionStatus.allowed) {
        state = VoiceRecordState(
          phase: VoiceRecordPhase.denied,
          permissionStatus: granted,
          owner: _owner,
        );
        return;
      }
      final rec = ref.read(voiceRecorderFactoryProvider)();
      // Own even a partly started recorder before invoking the backend.
      _rec = rec;
      if (rec == null || !rec.start()) {
        _fail();
        return;
      }
      state = VoiceRecordState(
        phase: VoiceRecordPhase.recording,
        owner: _owner,
      );
      if (gen != _gen || !identical(_rec, rec)) return;
      _poll = Timer.periodic(_pollEvery, (_) => _tick());
      _limit = Timer(maxDuration, _autoStop);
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
    if (_rec != null) _finish(auto: true);
  }

  VoiceClip? _lastClip;

  /// The clip produced by the most recent auto-stop, consumed once.
  VoiceClip? takeAutoStopped({Object? owner}) {
    if (!identical(_owner, owner)) return null;
    final c = _lastClip;
    _lastClip = null;
    return c;
  }

  VoiceClip? stop({Object? owner}) {
    if (!identical(_owner, owner)) return null;
    if (!state.isRecording) {
      if (_starting != null) cancel();
      return null;
    }
    return _finish();
  }

  /// Also fences permission replies and prevents them from opening a new
  /// microphone after cancel, navigation or provider teardown.
  void stopForPrivacy() => cancel();

  void cancel({Object? owner}) {
    if (owner != null && !owns(owner)) return;
    _owner = null;
    _interruptStart();
    _lastClip = null;
    _discardRecorder();
    state = const VoiceRecordState();
  }

  void _interruptStart() {
    _gen++;
    final pending = _starting;
    _starting = null;
    pending?.complete();
  }

  VoiceRecorder? _detachRecorder() {
    _poll?.cancel();
    _poll = null;
    _limit?.cancel();
    _limit = null;
    final rec = _rec;
    _rec = null;
    return rec;
  }

  bool _disposeRecorder(VoiceRecorder? rec) {
    try {
      // Disposal stops capture without allocating a clip we will discard.
      rec?.dispose();
      return true;
    } catch (_) {
      devLog(() => 'xVeil[voice]: recorder disposal failed');
      return false;
    }
  }

  void _discardRecorder() => _disposeRecorder(_detachRecorder());

  void _fail() {
    _interruptStart();
    _lastClip = null;
    _discardRecorder();
    devLog(() => 'xVeil[voice]: recorder operation failed');
    state = VoiceRecordState(phase: VoiceRecordPhase.error, owner: _owner);
  }

  VoiceClip? _finish({bool auto = false}) {
    _interruptStart();
    final rec = _detachRecorder();
    if (rec == null) return null;
    VoiceClip? clip;
    var failed = false;
    try {
      clip = rec.stop();
    } catch (_) {
      failed = true;
    } finally {
      if (!_disposeRecorder(rec)) failed = true;
    }
    if (failed) {
      _lastClip = null;
      state = VoiceRecordState(phase: VoiceRecordPhase.error, owner: _owner);
      return null;
    }
    if (auto) {
      _lastClip = clip;
    } else {
      _owner = null;
    }
    state = VoiceRecordState(owner: _owner);
    return clip;
  }

  void _teardown() {
    _owner = null;
    _interruptStart();
    _lastClip = null;
    _discardRecorder();
  }
}

final voiceRecordControllerProvider =
    NotifierProvider<VoiceRecordController, VoiceRecordState>(
      VoiceRecordController.new,
    );
