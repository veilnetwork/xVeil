// Voice playback controller (voice epic, brick 5): plays a stored voice clip
// by decoding the Opus natively to a RIFF/WAV in RAM (AVFoundation cannot
// decode Opus), serving it over the loopback LocalMediaServer and driving the
// platform player via video_player — the same canon-clean path in-chat video
// uses. Riding the host's real media session (instead of a standalone
// playout-only ADM, which the Flutter macOS host never pulls) makes playback
// work inside the app and gives exact seeking for free. One player at a time
// across the whole app (starting a new clip stops the current one), so the
// bubble UI can show a single live progress + play/pause and cycle speed.
//
// On Linux there is no video_player implementation at all, so the loopback
// path is dead there; playback instead uses libveil_media's OWN native player
// (the pre-loopback voice path, still shipped on every platform): Opus -> PCM
// in RAM -> the WebRTC default ADM (PulseAudio/ALSA, dlopen'd at runtime).
// Same canon (nothing plaintext on disk), same [VoicePlayer] surface.
//
// The player is behind a small [VoicePlayer] interface with an injectable
// factory, so widget tests drive the flow with a fake.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_media/veil_media.dart';
import 'package:video_player/video_player.dart';

import '../domain/range_source.dart';
import 'media_ffi.dart';
import 'media_stream_server.dart';
import 'owned_playback.dart';
import '../core/log.dart';
import 'providers.dart';

/// Minimal player surface the controller drives (fakeable in tests).
abstract class VoicePlayer {
  Future<bool> start();
  Future<void> pause();
  Future<void> resume();
  Future<void> seekMs(int ms);
  Future<void> setSpeed(double speed);
  Future<int> positionMs();
  int get durationMs;
  bool get isPlaying;
  Future<void> dispose();
}

/// Optional per-player volume, implemented by engines which can change
/// playback gain without touching the operating system's master volume.
abstract interface class VolumeVoicePlayer implements VoicePlayer {
  bool get supportsVolume;
  Future<bool> setVolume(double volume);
}

/// The real player: native Opus->WAV decode, loopback serve, video_player.
class _WavVoicePlayer implements VolumeVoicePlayer {
  _WavVoicePlayer._(this._server, this._c);

  final LocalMediaServer _server;
  final VideoPlayerController _c;
  Future<void>? _disposing;

  static Future<_WavVoicePlayer?> create(Uint8List voiceOpus) async {
    // The Opus decode is native, so this path needs the engine on EVERY
    // platform, not only the Linux one below — the loopback/video_player half
    // is fed by libveil_media.
    if (!VeilMediaNative.available()) return null;
    final wav = VeilMediaNative.guard(() => decodeVoiceWav(voiceOpus));
    if (wav == null) return null;
    final server = LocalMediaServer();
    VideoPlayerController? controller;
    try {
      // Already decoded in RAM and small (a voice message), so it is handed
      // over as an in-memory source rather than read from anywhere.
      final url = await server.serve(bytesRangeSource(wav), name: 'voice.wav');
      final c = controller = VideoPlayerController.networkUrl(url);
      await c.initialize().timeout(PlaybackAttempt.deadline);
      return _WavVoicePlayer._(server, c);
    } catch (_) {
      // Revoking the decoded bytes must not wait for a hung plugin close.
      try {
        await server.stop();
      } catch (_) {}
      if (controller != null) {
        unawaited(
          controller.dispose().catchError((Object _) {
            devLog(
              () => 'xVeil[playback]: failed player initialization cleanup',
            );
          }),
        );
      }
      return null;
    }
  }

  @override
  Future<bool> start() async {
    await _c.play();
    return true;
  }

  @override
  Future<void> pause() => _c.pause();
  @override
  Future<void> resume() => _c.play();
  @override
  Future<void> seekMs(int ms) => _c.seekTo(Duration(milliseconds: ms));
  @override
  Future<void> setSpeed(double speed) => _c.setPlaybackSpeed(speed);
  @override
  bool get supportsVolume => true;
  @override
  Future<bool> setVolume(double volume) async {
    await _c.setVolume(volume);
    return true;
  }

  @override
  Future<int> positionMs() async =>
      (await _c.position ?? _c.value.position).inMilliseconds;

  @override
  int get durationMs => _c.value.duration.inMilliseconds;
  @override
  bool get isPlaying => _c.value.isPlaying;

  @override
  Future<void> dispose() {
    final pending = _disposing;
    if (pending != null) return pending;
    // Stop serving plaintext immediately, even if the OS player's dispose
    // fails or never acknowledges its request.
    final closing = Future.wait<void>([
      Future<void>.sync(_server.stop),
      Future<void>.sync(_c.dispose),
    ]).then<void>((_) {});
    _disposing = closing;
    return closing;
  }
}

/// Native fallback for platforms without a video_player implementation
/// (Linux): play through libveil_media's own decoder + ADM speaker — the
/// clip is decoded to PCM in RAM and pulled by the platform audio thread,
/// so nothing plaintext touches disk and no OS media framework is needed.
class _NativeVoicePlayer implements VolumeVoicePlayer {
  _NativeVoicePlayer._(this._p);

  final VeilAudioPlayer _p;

  static Future<VoicePlayer?> create(Uint8List voiceOpus) async {
    if (!VeilMediaNative.available()) return null;
    final p = VeilMediaNative.guard(() => VeilAudioPlayer.create(voiceOpus));
    return p == null ? null : _NativeVoicePlayer._(p);
  }

  @override
  Future<bool> start() async => _p.start();
  @override
  Future<void> pause() async => _p.pause();
  @override
  Future<void> resume() async => _p.resume();
  @override
  Future<void> seekMs(int ms) async => _p.seekMs(ms);
  @override
  Future<void> setSpeed(double speed) async {
    if (!_p.setSpeed(speed)) throw StateError('native playback rate rejected');
  }

  @override
  bool get supportsVolume => _p.supportsVolume;
  @override
  Future<bool> setVolume(double volume) async => _p.setVolume(volume);
  @override
  Future<int> positionMs() async => _p.positionMs;
  @override
  int get durationMs => _p.durationMs;
  @override
  bool get isPlaying => _p.isPlaying;
  @override
  Future<void> dispose() async => _p.dispose();
}

/// Builds a player over the clip [bytes]; overridden in tests.
typedef VoicePlayerFactory = Future<VoicePlayer?> Function(Uint8List bytes);

final voicePlayerFactoryProvider = Provider<VoicePlayerFactory>(
  (ref) => Platform.isLinux || Platform.isWindows
      ? _NativeVoicePlayer.create
      : _WavVoicePlayer.create,
);

/// The available speeds, cycled by the bubble's speed chip.
const List<double> kVoiceSpeeds = [1.0, 1.5, 2.0];

class VoicePlayState {
  const VoicePlayState({
    this.playingId,
    this.positionMs = 0,
    this.durationMs = 0,
    this.paused = false,
    this.speed = 1.0,
  });

  /// The message id of the clip currently loaded (playing or paused), or null.
  final String? playingId;
  final int positionMs;
  final int durationMs;
  final bool paused;
  final double speed;

  double get progress =>
      durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;

  bool isActive(String id) => playingId == id;
  bool isPlaying(String id) => playingId == id && !paused;

  VoicePlayState copyWith({
    Object? playingId = _unset,
    int? positionMs,
    int? durationMs,
    bool? paused,
    double? speed,
  }) => VoicePlayState(
    playingId: identical(playingId, _unset)
        ? this.playingId
        : playingId as String?,
    positionMs: positionMs ?? this.positionMs,
    durationMs: durationMs ?? this.durationMs,
    paused: paused ?? this.paused,
    speed: speed ?? this.speed,
  );

  static const Object _unset = Object();
}

class VoicePlayController extends Notifier<VoicePlayState> {
  VoicePlayer? _player;
  final _retirements = PlaybackRetirements<VoicePlayer>((p) => p.dispose());
  Timer? _poll;
  double _speed = 1.0;
  PlaybackAttempt? _attempt;
  PlaybackClaim? _claim;
  PlaybackCoordinator? _coordinator;
  PlaybackAttempt? _ticking;
  String? _openingId;

  static const Duration _pollEvery = Duration(milliseconds: 100);
  static const int _endSlackMs = 150;

  @override
  VoicePlayState build() {
    ref.onDispose(_teardown);
    return const VoicePlayState();
  }

  Future<void> toggle(String messageId, String fileKey) async {
    try {
      final storage = ref.read(storageProvider);
      await _toggle(messageId, () => storage.loadFile(fileKey));
    } catch (_) {
      devLog(() => 'xVeil[playback]: voice source unavailable');
    }
  }

  Future<void> toggleBytes(String messageId, Uint8List bytes) =>
      _toggle(messageId, () async => bytes);

  bool _current(PlaybackAttempt a) => identical(_attempt, a) && a.active;

  Future<void> _toggle(
    String messageId,
    Future<Uint8List?> Function() load,
  ) async {
    final owned = _attempt;
    final currentPlayer = _player;
    if (owned != null && currentPlayer != null && state.isActive(messageId)) {
      await owned.enqueue(() async {
        if (!_current(owned)) return;
        final pause = !state.paused;
        final ok = await owned.observe(() async {
          if (pause) {
            await currentPlayer.pause();
          } else {
            await currentPlayer.resume();
          }
          return true;
        });
        if (!_current(owned)) return;
        if (ok != true) {
          _fail(owned);
        } else {
          state = state.copyWith(paused: pause);
        }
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
    state = VoicePlayState(speed: _speed);
    try {
      final factory = ref.read(voicePlayerFactoryProvider);
      final admitted = await a.observe(
        () => coordinator.waitForAdmission(claim),
      );
      if (!_current(a)) return;
      if (admitted != true) return _fail(a);
      final released = await a.observe(_retirements.drain);
      if (!_current(a)) return;
      if (released != true) return _fail(a);
      final bytes = await a.observe(load);
      if (!_current(a)) return;
      if (bytes == null) return _fail(a);
      final player = await a.observe(
        () => factory(bytes),
        discardLate: (p) {
          if (p != null) unawaited(_retirements.retire(p));
        },
      );
      if (!_current(a)) {
        if (player != null) unawaited(_retirements.retire(player));
        return;
      }
      if (player == null) return _fail(a);
      _player = player; // owns it BEFORE native start can park
      final started = await a.observe(player.start);
      if (!_current(a)) return;
      if (started != true) return _fail(a);
      final speed = _speed;
      final applied = await a.observe(() async {
        await player.setSpeed(speed);
        return true;
      });
      if (!_current(a)) return;
      if (applied != true) return _fail(a);
      _openingId = null;
      state = VoicePlayState(
        playingId: messageId,
        durationMs: player.durationMs,
        speed: speed,
      );
      if (_current(a)) _poll = Timer.periodic(_pollEvery, (_) => _tick());
    } catch (_) {
      _fail(a);
    }
  }

  Future<void> seekTo(String messageId, double fraction) async {
    final a = _attempt;
    final p = _player;
    if (a == null ||
        p == null ||
        !state.isActive(messageId) ||
        !fraction.isFinite) {
      return;
    }
    await a.enqueue(() async {
      if (!_current(a)) return;
      final ms = (state.durationMs * fraction.clamp(0.0, 1.0)).round();
      final ok = await a.observe(() async {
        await p.seekMs(ms);
        return true;
      });
      if (!_current(a)) return;
      if (ok != true) return _fail(a);
      state = state.copyWith(positionMs: ms);
    });
  }

  Future<void> seekOrStart(
    String messageId,
    String fileKey,
    double fraction,
  ) async {
    if (!state.isActive(messageId)) {
      final opening = toggle(messageId, fileKey);
      final request = _attempt;
      await opening;
      if (request == null || !_current(request) || !state.isActive(messageId)) {
        return;
      }
    }
    await seekTo(messageId, fraction);
  }

  void cycleSpeed() {
    final i = kVoiceSpeeds.indexOf(_speed);
    final speed = _speed = kVoiceSpeeds[(i + 1) % kVoiceSpeeds.length];
    final a = _attempt;
    final p = _player;
    if (a != null && p != null && state.playingId != null) {
      unawaited(
        a.enqueue(() async {
          final ok = await a.observe(() async {
            await p.setSpeed(speed);
            return true;
          });
          if (!_current(a)) return;
          if (ok != true) _fail(a);
        }),
      );
    }
    state = state.copyWith(speed: speed);
  }

  @visibleForTesting
  Future<void> debugTick() => _tick();

  Future<void> _tick() async {
    final a = _attempt;
    final p = _player;
    if (a == null || p == null || identical(_ticking, a) || a.hasCommands) {
      return;
    }
    _ticking = a;
    final revision = a.revision;
    try {
      final pos = await a.observe(p.positionMs);
      if (!_current(a)) return;
      if (pos == null) return _fail(a);
      if (revision != a.revision) return;
      final dur = p.durationMs > 0 ? p.durationMs : state.durationMs;
      state = state.copyWith(positionMs: pos, durationMs: dur);
      if (_current(a) &&
          dur > 0 &&
          pos >= dur - _endSlackMs &&
          !p.isPlaying &&
          !state.paused) {
        _stopPlayer();
        state = VoicePlayState(speed: _speed);
      }
    } catch (_) {
      _fail(a);
    } finally {
      if (identical(_ticking, a)) _ticking = null;
    }
  }

  void _fail(PlaybackAttempt a) {
    if (!_current(a)) return;
    devLog(() => 'xVeil[playback]: voice operation failed');
    _stopPlayer();
    state = VoicePlayState(speed: _speed);
  }

  void _stopPlayer() {
    _attempt?.retire();
    _attempt = null;
    _openingId = null;
    _poll?.cancel();
    _poll = null;
    final p = _player;
    _player = null;
    if (p != null) unawaited(_retirements.retire(p));
    final claim = _claim;
    _claim = null;
    if (claim != null) _coordinator?.release(claim);
  }

  void stopForPrivacy() {
    _stopPlayer();
    state = const VoicePlayState();
  }

  void _teardown() => _stopPlayer();
}

final voicePlayControllerProvider =
    NotifierProvider<VoicePlayController, VoicePlayState>(
      VoicePlayController.new,
    );
