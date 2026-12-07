// Full-size video playback over the native ABI (media epic: the Linux player).
//
// Linux deliberately ships NO OS media stack (media_kit/libmpv rejected) — but
// the deployed libveil_media.so already plays VNOTE1 video (VP8, pull-decoded
// by position, keyframe rewind) and VOICE_OPUS audio (Opus → PCM → the WebRTC
// default ADM: PulseAudio/ALSA). This controller turns those two bricks into a
// full-size attachment player, reusing the exact video-note A/V model:
//
//   WebM bytes ──demux (pure Dart)──► VP8 frames + Opus packets
//     frames  → windowed VNOTE1 containers → VnoteFramePlayer.frameAt(ms)
//     packets → one VOICE_OPUS block      → VoicePlayer (the audio CLOCK)
//
// Frames are pulled at the audio position so A/V can never drift; a silent (or
// audio-dead: headless machines have no playout device) file runs on a
// stopwatch clock instead.
//
// RAM model — the part that makes long videos work:
//  * Nothing is ever fully decoded: the native player holds ONE decoded frame;
//    Dart holds the compressed source (exactly like the loopback server does
//    on the other platforms) plus one RGBA copy of the current frame.
//  * The native player COPIES whatever container it is given, so it is fed a
//    WINDOW of whole GOPs (~64 MB), not the entire film; playback crossing the
//    window edge (or a far seek) swaps in a new window starting at a keyframe.
//  * Seeks map to the cheap native path: backward = the player's own keyframe
//    rewind; far forward = a fresh window at the target's keyframe (the native
//    forward walk decodes EVERY skipped frame on the UI isolate — that walk is
//    kept under ~one GOP by construction).
//
// The screen owns one controller per open video (unlike the app-global
// voice/vnote singletons) and injects the two factories from the existing
// providers, so tests drive this with the same fakes the vnote tests use.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;

import '../domain/webm_media.dart';
import '../core/log.dart';
import 'owned_playback.dart';
import 'vnote_play_controller.dart'
    show VnoteFramePlayer, VnoteFramePlayerFactory;
import 'voice_play_controller.dart'
    show VoicePlayer, VoicePlayerFactory, VolumeVoicePlayer;

/// Compressed budget of one native frame window (whole GOPs). The native
/// player copies its container, so this caps native RAM regardless of the
/// video's size; a window swap is a bounded memcpy, not a decode.
const int kNativeVideoWindowBytes = 64 << 20;

/// Largest item the NATIVE path will open (P0-5).
///
/// [kNativeVideoWindowBytes] caps what the native player holds AFTER the
/// container is parsed, but `demuxWebm` needs the whole compressed file in one
/// buffer first — so without this an arbitrarily large attachment is still an
/// arbitrarily large allocation. The HTTP path streams and has no such limit;
/// this bounds only the demuxer that cannot.
const int kNativeVideoMaxBytes = 512 << 20;

/// A forward seek that would walk-decode more than this many frames inside
/// the current window is done by swapping to a fresh window at the target's
/// keyframe instead (the walk runs on the UI isolate — keep it ~one GOP).
const int kNativeVideoForwardWalkFrames = 90;

/// Full-size video player over the native VNOTE1 + VOICE_OPUS bricks.
///
/// Lifecycle: [open] → [play]/[pause]/[seekMs] → [dispose]. Position, playing
/// and ended state notify listeners; decoded frames go out through [frame]
/// (a ValueNotifier, NOT notifyListeners — 20 frames/s must not rebuild every
/// listener of the transport state).
class NativeVideoPlayer extends ChangeNotifier {
  NativeVideoPlayer._(
    this._x,
    this._frameFactory,
    this._audio,
    this._durationMs,
  ) : _clockIsAudio = _audio != null;

  final WebmExtract _x;
  final VnoteFramePlayerFactory _frameFactory;
  VoicePlayer? _audio;
  final int _durationMs;

  VnoteFramePlayer? _frames;
  int _windowStart = 0; // global frame index of the active window
  int _windowEnd = 0; // exclusive; always a keyframe index (or EOF)
  int _windowBudget = kNativeVideoWindowBytes;
  List<int> _keyIndexes = const [];

  bool _clockIsAudio;
  bool _audioStarted = false;
  final Stopwatch _silent = Stopwatch();
  int _silentBaseMs = 0;
  double _speed = 1.0;
  double _volume = 1.0;

  Timer? _poll;
  bool _ticking = false;
  bool _paused = true;
  bool _ended = false;
  bool _disposed = false;
  bool _failed = false;
  bool _frameReleaseFailed = false;
  final _operations = PlaybackAttempt();
  final _audioRetirements = PlaybackRetirements<VoicePlayer>(
    (p) => p.dispose(),
  );
  int _positionMs = 0;
  int _lastFramePollMs = -1;

  /// The current decoded frame; the video surface repaints off this.
  final ValueNotifier<VeilVideoFrame?> frame = ValueNotifier(null);

  static const Duration _pollEvery = Duration(milliseconds: 50);
  static const int _endSlackMs = 900;

  /// Demuxes [bytes] and builds the native pair. Null when the container is
  /// not WebM or carries neither VP8 video nor Opus audio — the caller shows
  /// the honest "unsupported format" state. [windowBudgetBytes] is test-only.
  static Future<NativeVideoPlayer?> open(
    Uint8List bytes, {
    required VnoteFramePlayerFactory frameFactory,
    required VoicePlayerFactory audioFactory,
    int windowBudgetBytes = kNativeVideoWindowBytes,
    PlaybackAttempt? opening,
  }) async {
    final admission = opening ?? PlaybackAttempt();
    final x = demuxWebm(bytes);
    if (x == null || !admission.active) return null;
    VoicePlayer? audio;
    NativeVideoPlayer? player;
    final retirements = PlaybackRetirements<VoicePlayer>((p) => p.dispose());
    try {
      if (x.hasAudio) {
        final vop1 = buildVoiceOpus(x);
        if (vop1 != null) {
          final opened = await admission.observe(
            () async => (player: await audioFactory(vop1)),
            discardLate: (result) {
              final late = result.player;
              if (late != null) unawaited(retirements.retire(late));
            },
          );
          audio = opened?.player;
          if (!admission.active) {
            if (audio != null) unawaited(retirements.retire(audio));
            return null;
          }
          if (opened == null) {
            throw StateError('Audio player did not initialize');
          }
        }
      }
      final durationMs = [
        x.durationMs,
        audio?.durationMs ?? 0,
      ].reduce((a, b) => a > b ? a : b);
      final p = player = NativeVideoPlayer._(
        x,
        frameFactory,
        audio,
        durationMs,
      );
      p._windowBudget = windowBudgetBytes;
      if (x.hasVideo) {
        p._keyIndexes = [
          for (var i = 0; i < x.videoFrames.length; i++)
            if (x.videoFrames[i].key) i,
        ];
        p._rebuildWindow(0);
      }
      if ((x.hasVideo && p._frames == null) ||
          (p._frames == null && audio == null)) {
        p.dispose();
        return null;
      }
      final f = p._frames?.frameAt(0);
      if (f != null) {
        p.frame.value = f;
        p._lastFramePollMs = 0;
      }
      if (!admission.active) {
        p.dispose();
        return null;
      }
      return p;
    } catch (_) {
      if (player != null) {
        player.dispose();
      } else if (audio != null) {
        unawaited(retirements.retire(audio));
      }
      rethrow;
    } finally {
      if (opening == null) admission.retire();
    }
  }

  int get positionMs => _positionMs;
  int get durationMs => _durationMs;
  double get speed => _speed;
  double? get volume {
    final audio = _audio;
    return audio is VolumeVoicePlayer && audio.supportsVolume ? _volume : null;
  }

  bool get isPlaying => _operations.active && !_paused && !_ended;
  bool get ended => _ended;
  bool get failed => _failed;
  bool get hasVideo => _x.hasVideo;

  /// Source aspect ratio, or 0 when unknown (caller picks a fallback).
  double get aspectRatio =>
      _x.width > 0 && _x.height > 0 ? _x.width / _x.height : 0;

  /// Commands are serialized, and a lost platform reply cannot keep the
  /// transport UI waiting forever. Retirement revokes every queued command.
  Future<void> play() => _command(_play);
  Future<void> pause() => _command(_pause);
  Future<void> togglePlay() => _command(() => isPlaying ? _pause() : _play());
  Future<void> seekMs(int ms) => _command(() => _seek(ms));
  Future<bool> setSpeed(double value) async {
    if (!value.isFinite || value < 0.5 || value > 2.0) return false;
    var applied = false;
    await _command(() async {
      if (!_operations.active) return;
      if (value == _speed) {
        applied = true;
        return;
      }
      final audio = _audio;
      if (audio != null) {
        final ok = await _operations.observe(() async {
          await audio.setSpeed(value);
          return true;
        });
        if (ok != true) return;
      }
      if (!_operations.active) return;
      if (!_clockIsAudio) {
        // Anchor in media time using the OLD speed before changing it.
        // Otherwise every rate change jumps relative to the last seek.
        _positionMs = _silentPosition();
        _speed = value;
        _startSilentFrom(_positionMs);
      } else {
        _speed = value;
      }
      applied = true;
      notifyListeners();
    });
    return applied;
  }

  Future<bool> setVolume(double value) async {
    if (!value.isFinite || value < 0 || value > 1) return false;
    var changed = false;
    await _command(() async {
      final audio = _audio;
      if (!_operations.active ||
          audio is! VolumeVoicePlayer ||
          !audio.supportsVolume) {
        return;
      }
      final applied = await _operations.observe(() => audio.setVolume(value));
      if (applied == true && _operations.active) {
        _volume = value;
        changed = true;
        notifyListeners();
      }
    });
    return changed;
  }

  Future<void> seekFraction(double fraction) => fraction.isFinite
      ? seekMs((_durationMs * fraction.clamp(0.0, 1.0)).round())
      : Future.value();

  Future<void> _command(Future<void> Function() run) =>
      _operations.enqueue(() async {
        try {
          await run();
        } catch (_) {
          _markFailed();
        }
      });

  Future<bool> _audioCommand(Future<void> Function() action) async {
    final ok = await _operations.observe(() async {
      await action();
      return true;
    });
    if (ok != true && _operations.active) _markFailed();
    return ok == true && _operations.active;
  }

  Future<void> _play() async {
    if (!_operations.active) return;
    if (_ended) await _seek(0);
    if (!_operations.active) return;
    final audio = _audio;
    if (_clockIsAudio && audio != null) {
      if (!_audioStarted) {
        final started = await _operations.observe(audio.start);
        if (!_operations.active) return;
        if (started == null) return _markFailed();
        _audioStarted = started;
        if (!started) {
          // Only an explicit refusal permits the silent fallback. A lost
          // reply is not proof that the audio device never started.
          _audio = null;
          final released = await _operations.observe(
            () => _audioRetirements.retire(audio),
          );
          if (!_operations.active) return;
          if (released != true) return _markFailed();
          _clockIsAudio = false;
        }
      } else if (!await _audioCommand(audio.resume)) {
        return;
      }
    }
    if (!_operations.active) return;
    _paused = false;
    _ended = false;
    if (!_clockIsAudio) _startSilentFrom(_positionMs);
    _poll ??= Timer.periodic(_pollEvery, (_) => _tick());
    notifyListeners();
  }

  Future<void> _pause() async {
    if (!_operations.active || _paused) return;
    final audio = _audio;
    if (audio != null && !await _audioCommand(audio.pause)) return;
    if (!_operations.active) return;
    if (!_clockIsAudio) _positionMs = _silentPosition();
    _paused = true;
    _startSilentFrom(_positionMs);
    notifyListeners();
  }

  Future<void> _seek(int ms) async {
    if (!_operations.active) return;
    final target = ms.clamp(0, _durationMs);
    final audio = _audio;
    if (audio != null) {
      if (!await _audioCommand(() => audio.seekMs(target))) return;
      final audioDur = audio.durationMs;
      _clockIsAudio = audioDur <= 0 || target < audioDur;
      if (_clockIsAudio &&
          !_paused &&
          _audioStarted &&
          !await _audioCommand(audio.resume)) {
        return;
      }
    }
    if (!_operations.active) return;
    _positionMs = target;
    if (target < _durationMs) _ended = false;
    if (!_clockIsAudio) _startSilentFrom(target);
    _retargetFrames(target);
    if (_operations.active) notifyListeners();
  }

  int _silentPosition() =>
      (_silentBaseMs + (_silent.elapsedMicroseconds * _speed / 1000).round())
          .clamp(0, _durationMs);

  void _startSilentFrom(int ms) {
    _silentBaseMs = ms;
    _silent
      ..reset()
      ..stop();
    if (!_paused) _silent.start();
  }

  Future<void> _tick() async {
    if (!_operations.active || _ticking || _operations.hasCommands) return;
    _ticking = true;
    final revision = _operations.revision;
    try {
      int pos;
      final audio = _audio;
      if (_clockIsAudio && audio != null) {
        final observed = await _operations.observe(audio.positionMs);
        if (!_operations.active) return;
        if (observed == null) return _markFailed();
        if (revision != _operations.revision) return;
        pos = observed;
        final audioDuration = audio.durationMs;
        // A buffer stall at the middle of the audio track does NOT signal
        // the end and must not permanently move the video to a silent clock.
        final audioEnded =
            audioDuration > 0 && pos >= audioDuration - 150 && !audio.isPlaying;
        if (audioEnded && !_paused) {
          if (pos >= _durationMs - _endSlackMs) {
            _finish();
            return;
          }
          _clockIsAudio = false;
          _startSilentFrom(pos);
        }
      } else {
        pos = _silentPosition();
        if (pos >= _durationMs && !_paused) {
          _finish();
          return;
        }
      }
      if (pos > _durationMs) pos = _durationMs;
      _positionMs = pos;
      _advanceWindowIfNeeded(pos);
      _pullFrame(pos);
      if (_operations.active) notifyListeners();
    } catch (_) {
      _markFailed();
    } finally {
      _ticking = false;
    }
  }

  void _markFailed() {
    if (!_operations.active) return;
    _failed = true;
    _paused = true;
    _operations.retire();
    _releaseResources();
    frame.value = null;
    devLog(() => 'xVeil[video]: native playback failed');
    if (!_disposed) notifyListeners();
  }

  void _finish() {
    _positionMs = _durationMs;
    _ended = true;
    _paused = true;
    _silent.stop();
    _poll?.cancel();
    _poll = null;
    // Show the closing frame; the last decoded one stays on screen.
    _pullFrame(_durationMs);
    notifyListeners();
  }

  void _pullFrame(int ms) {
    final frames = _frames;
    if (frames == null || ms == _lastFramePollMs) return;
    // Past the last frame (audio outliving a shorter video track): the shown
    // frame can no longer change — skip the per-tick RGBA copy.
    final lastTs = _x.videoFrames.last.tsMs;
    if (ms > lastTs && _lastFramePollMs >= lastTs) return;
    final f = frames.frameAt(ms);
    _lastFramePollMs = ms;
    if (f != null) frame.value = f;
  }

  // ── Frame windows ─────────────────────────────────────────────────────────

  /// Index into [_keyIndexes] of the last keyframe at/before [ms] (ts order).
  int _keyAtOrBefore(int ms) {
    final frames = _x.videoFrames;
    var lo = 0, hi = _keyIndexes.length - 1, best = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (frames[_keyIndexes[mid]].tsMs <= ms) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return _keyIndexes[best];
  }

  /// Count of frames with ts in ([fromMs], [toMs]] — the native forward-walk
  /// cost of seeking without a window swap.
  int _framesBetween(int fromMs, int toMs) {
    final frames = _x.videoFrames;
    var lo = 0, hi = frames.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (frames[mid].tsMs <= fromMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final start = lo;
    lo = 0;
    hi = frames.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (frames[mid].tsMs <= toMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - start;
  }

  void _retargetFrames(int ms) {
    if (!_x.hasVideo || _keyIndexes.isEmpty) return;
    final targetKey = _keyAtOrBefore(ms);
    if (_frames == null ||
        targetKey < _windowStart ||
        targetKey >= _windowEnd) {
      _rebuildWindow(targetKey);
    } else if (ms > _lastFramePollMs &&
        _x.videoFrames[targetKey].tsMs > _lastFramePollMs &&
        _framesBetween(_lastFramePollMs, ms) > kNativeVideoForwardWalkFrames) {
      // Far forward inside the window: a fresh window starting at the target
      // keyframe turns an every-frame decode walk into one bounded GOP.
      _rebuildWindow(targetKey);
    }
    _lastFramePollMs = -1; // force the pull even at an identical ms
    _pullFrame(ms);
  }

  /// Playback crossed the window's edge: swap in the next window. [_windowEnd]
  /// is a keyframe index by construction, so the swap opens on a keyframe.
  void _advanceWindowIfNeeded(int pos) {
    final frames = _x.videoFrames;
    if (_frames == null ||
        _windowEnd >= frames.length ||
        pos < frames[_windowEnd].tsMs) {
      return;
    }
    _rebuildWindow(_keyAtOrBefore(pos));
  }

  /// Builds the window of whole GOPs from keyframe index [fromKey] within the
  /// compressed-byte budget (always at least one GOP).
  void _rebuildWindow(int fromKey) {
    final frames = _x.videoFrames;
    var end = fromKey;
    var bytes = 0;
    while (end < frames.length) {
      // Extend GOP by GOP: [end, nextKey) is one GOP.
      var nextKey = end + 1;
      var gopBytes = 9 + frames[end].length;
      while (nextKey < frames.length && !frames[nextKey].key) {
        gopBytes += 9 + frames[nextKey].length;
        nextKey++;
      }
      if (end > fromKey && bytes + gopBytes > _windowBudget) break;
      bytes += gopBytes;
      end = nextKey;
    }
    final previous = _frames;
    _frames = null;
    previous?.dispose();
    _frames = _frameFactory(
      buildVnote1Video(_x, fromFrame: fromKey, toFrame: end),
    );
    if (_frames == null && previous != null) {
      throw StateError('Frame window failed to open');
    }
    _windowStart = fromKey;
    _windowEnd = end;
  }

  void _releaseResources() {
    _poll?.cancel();
    _poll = null;
    _silent.stop();
    final audio = _audio;
    _audio = null;
    if (audio != null) unawaited(_audioRetirements.retire(audio));
    final frames = _frames;
    _frames = null;
    try {
      frames?.dispose();
    } catch (_) {
      _frameReleaseFailed = true;
      devLog(() => 'xVeil[video]: frame window disposal failed');
    }
  }

  /// Disposal initiates native release synchronously; a successor may wait
  /// for the audio backend's actual completion without keeping this UI alive.
  Future<bool> waitForRelease() async {
    final audioReleased = await _audioRetirements.drain();
    return _disposed && audioReleased && !_frameReleaseFailed;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _operations.retire();
    _releaseResources();
    frame.dispose();
    super.dispose();
  }
}
