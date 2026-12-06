// Video-note playback controller (video-note epic, brick 5). One note plays
// at a time across the app (starting another stops the current).
//
// A/V model (matches the native pull design): the AUDIO section is a
// byte-compatible VOICE_OPUS block, so it plays through the EXISTING voice
// player (decode-to-WAV -> loopback -> platform player — exact position,
// pause for free, and fakeable via voicePlayerFactoryProvider). Video frames
// are pulled from the native VNOTE1 player at that audio position
// (frameAt(ms) decodes forward on demand). A silent note is driven by a
// Stopwatch instead. Frames go out through a ValueNotifier, NOT the Notifier
// state — 12 frames/s must not rebuild every watcher of the play state.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_media/veil_media.dart';

import 'media_ffi.dart';
import 'owned_playback.dart';
import '../core/log.dart';
import 'providers.dart';
import 'voice_play_controller.dart'
    show VoicePlayer, voicePlayerFactoryProvider;

/// Minimal frame-source surface over the native VNOTE1 player (fakeable).
abstract class VnoteFramePlayer {
  int get durationMs;

  /// The embedded VOICE_OPUS block, or null for a silent note.
  Uint8List? audio();

  /// The frame at [ms] (RGBA), or null when nothing decoded yet.
  VeilVideoFrame? frameAt(int ms);
  void dispose();
}

class _NativeVnoteFramePlayer implements VnoteFramePlayer {
  _NativeVnoteFramePlayer(this._p);
  final VeilVnotePlayer _p;

  /// Null when the note cannot be decoded — including because this build has
  /// no engine at all, which the caller already renders as "nothing happens"
  /// rather than as a crash.
  static _NativeVnoteFramePlayer? create(Uint8List bytes) {
    if (!VeilMediaNative.available()) return null;
    final p = VeilMediaNative.guard(() => VeilVnotePlayer.create(bytes));
    return p == null ? null : _NativeVnoteFramePlayer(p);
  }

  @override
  int get durationMs => _p.durationMs;
  @override
  Uint8List? audio() => _p.audio();
  @override
  VeilVideoFrame? frameAt(int ms) => _p.frameAt(ms);
  @override
  void dispose() => _p.dispose();
}

/// Builds a frame player over the note bytes; overridden in tests.
typedef VnoteFramePlayerFactory = VnoteFramePlayer? Function(Uint8List bytes);

final vnoteFramePlayerFactoryProvider = Provider<VnoteFramePlayerFactory>(
  (ref) => _NativeVnoteFramePlayer.create,
);

class VnotePlayState {
  const VnotePlayState({
    this.playingId,
    this.positionMs = 0,
    this.durationMs = 0,
    this.paused = false,
  });

  /// The message id of the note currently loaded (playing or paused), or null.
  final String? playingId;
  final int positionMs;
  final int durationMs;
  final bool paused;

  double get progress =>
      durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;

  bool isActive(String id) => playingId == id;
  bool isPlaying(String id) => playingId == id && !paused;

  VnotePlayState copyWith({
    Object? playingId = _unset,
    int? positionMs,
    int? durationMs,
    bool? paused,
  }) => VnotePlayState(
    playingId: identical(playingId, _unset)
        ? this.playingId
        : playingId as String?,
    positionMs: positionMs ?? this.positionMs,
    durationMs: durationMs ?? this.durationMs,
    paused: paused ?? this.paused,
  );

  static const Object _unset = Object();
}

class VnotePlayController extends Notifier<VnotePlayState> {
  VnoteFramePlayer? _frames;
  VoicePlayer? _audio;
  Stopwatch? _silent;
  final _retirements = PlaybackRetirements<VoicePlayer>((p) => p.dispose());
  Timer? _poll;
  PlaybackAttempt? _attempt;
  PlaybackClaim? _claim;
  PlaybackCoordinator? _coordinator;
  PlaybackAttempt? _ticking;
  String? _openingId;

  final ValueNotifier<VeilVideoFrame?> frame = ValueNotifier(null);
  static const Duration _pollEvery = Duration(milliseconds: 80);

  @override
  VnotePlayState build() {
    ref.onDispose(_teardown);
    return const VnotePlayState();
  }

  bool _current(PlaybackAttempt a) => identical(_attempt, a) && a.active;

  Future<void> toggle(String messageId, String fileKey) async {
    final owned = _attempt;
    if (owned != null && state.isActive(messageId)) {
      await owned.enqueue(() async {
        if (!_current(owned)) return;
        final pause = !state.paused;
        final audio = _audio;
        final ok = audio == null
            ? true
            : await owned.observe(() async {
                if (pause) {
                  await audio.pause();
                } else {
                  await audio.resume();
                }
                return true;
              });
        if (!_current(owned)) return;
        if (ok != true) return _fail(owned);
        if (pause) {
          _silent?.stop();
        } else {
          _silent?.start();
        }
        state = state.copyWith(paused: pause);
      });
      return;
    }
    if (_openingId == messageId) return;
    _stopPlayer();
    final a = _attempt = PlaybackAttempt();
    final coordinator = ref.read(playbackCoordinatorProvider);
    _coordinator = coordinator;
    final claim = _claim = coordinator.acquire(
      revoke: () {
        if (_current(a)) stopForPrivacy();
      },
      drain: _retirements.drain,
    );
    _openingId = messageId;
    state = const VnotePlayState();
    try {
      final storage = ref.read(storageProvider);
      final frameFactory = ref.read(vnoteFramePlayerFactoryProvider);
      final audioFactory = ref.read(voicePlayerFactoryProvider);
      final admitted = await a.observe(
        () => coordinator.waitForAdmission(claim),
      );
      if (!_current(a)) return;
      if (admitted != true) return _fail(a);
      final released = await a.observe(_retirements.drain);
      if (!_current(a)) return;
      if (released != true) return _fail(a);
      final bytes = await a.observe(() => storage.loadFile(fileKey));
      if (!_current(a)) return;
      if (bytes == null) return _fail(a);
      final frames = _frames = frameFactory(bytes);
      if (frames == null) return _fail(a);
      final duration = frames.durationMs;
      final audioBlock = frames.audio();
      if (audioBlock != null) {
        final audio = await a.observe(
          () => audioFactory(audioBlock),
          discardLate: (p) {
            if (p != null) unawaited(_retirements.retire(p));
          },
        );
        if (!_current(a)) {
          if (audio != null) unawaited(_retirements.retire(audio));
          return;
        }
        if (audio == null) return _fail(a);
        _audio = audio;
        final started = await a.observe(audio.start);
        if (!_current(a)) return;
        if (started != true) return _fail(a);
      } else {
        _silent = Stopwatch()..start();
      }
      frame.value = frames.frameAt(0);
      if (!_current(a)) return;
      _openingId = null;
      state = VnotePlayState(playingId: messageId, durationMs: duration);
      if (_current(a)) _poll = Timer.periodic(_pollEvery, (_) => _tick());
    } catch (_) {
      _fail(a);
    }
  }

  Future<void> _tick() async {
    final a = _attempt;
    final frames = _frames;
    if (a == null ||
        frames == null ||
        identical(_ticking, a) ||
        a.hasCommands) {
      return;
    }
    _ticking = a;
    final revision = a.revision;
    try {
      final int pos;
      final bool stillPlaying;
      final audio = _audio;
      if (audio != null) {
        final observed = await a.observe(audio.positionMs);
        if (!_current(a)) return;
        if (observed == null) return _fail(a);
        if (revision != a.revision) return;
        pos = observed;
        // A transient platform pause/buffering event is not end-of-note.
        // As with voice messages, require the actual end position too.
        final duration = audio.durationMs > 0
            ? audio.durationMs
            : frames.durationMs;
        stillPlaying = audio.isPlaying || duration <= 0 || pos < duration - 150;
      } else {
        pos = _silent?.elapsedMilliseconds ?? 0;
        stillPlaying = pos < frames.durationMs;
      }
      final f = frames.frameAt(pos);
      if (f != null) frame.value = f;
      if (!_current(a)) return;
      state = state.copyWith(positionMs: pos);
      if (_current(a) && !stillPlaying && !state.paused) {
        _stopPlayer();
        state = const VnotePlayState();
      }
    } catch (_) {
      _fail(a);
    } finally {
      if (identical(_ticking, a)) _ticking = null;
    }
  }

  void _fail(PlaybackAttempt a) {
    if (!_current(a)) return;
    devLog(() => 'xVeil[playback]: video note operation failed');
    _stopPlayer();
    state = const VnotePlayState();
  }

  void _stopPlayer() {
    _attempt?.retire();
    _attempt = null;
    _openingId = null;
    _poll?.cancel();
    _poll = null;
    final audio = _audio;
    _audio = null;
    if (audio != null) unawaited(_retirements.retire(audio));
    final frames = _frames;
    _frames = null;
    _silent?.stop();
    _silent = null;
    try {
      frames?.dispose();
    } catch (_) {
      devLog(() => 'xVeil[playback]: video note frame disposal failed');
    }
    frame.value = null;
    final claim = _claim;
    _claim = null;
    if (claim != null) _coordinator?.release(claim);
  }

  void stopForPrivacy() {
    _stopPlayer();
    state = const VnotePlayState();
  }

  void _teardown() {
    _stopPlayer();
    frame.dispose();
  }
}

final vnotePlayControllerProvider =
    NotifierProvider<VnotePlayController, VnotePlayState>(
      VnotePlayController.new,
    );
