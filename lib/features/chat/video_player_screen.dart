// In-chat video playback (media epic, v1): full-screen player over the
// loopback media server — the blob is served on 127.0.0.1 with Range support,
// so ExoPlayer/AVPlayer can seek and NOTHING plaintext ever touches disk.
// P0-5: it is decrypted RANGE BY RANGE as the player asks, not read whole
// first; opening a large video no longer costs an allocation its size, and a
// viewer who watches ten seconds decrypts ten seconds. Android/iOS/macOS use the official
// video_player backend. Linux has no such backend and ships no OS media stack
// (media_kit/libmpv rejected: LGPL + 40-80 MB); it plays through the NATIVE
// veil_media bricks instead — the WebM is demuxed in Dart, VP8 frames stream
// through the windowed VNOTE1 player and Opus audio through the voice player,
// which doubles as the clock (see NativeVideoPlayer). Same screen, same
// controls; only the playback engine forks.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../core/log.dart';
import '../../l10n/app_localizations.dart';
import '../../data/range_sources.dart';
import '../../data/storage/storage.dart';
import '../../domain/range_source.dart';
import '../../state/media_stream_server.dart';
import '../../state/native_video_player.dart';
import '../../state/owned_playback.dart';
import '../../state/providers.dart';
import '../../state/vnote_play_controller.dart'
    show vnoteFramePlayerFactoryProvider;
import '../../state/voice_play_controller.dart' show voicePlayerFactoryProvider;
import '../calls/video_frame_view.dart';

class VideoPlayerScreen extends ConsumerStatefulWidget {
  const VideoPlayerScreen({
    super.key,
    required this.name,
    required this.ownerStorage,
    this.fileKey,
    this.sourcePath,
  }) : assert((fileKey == null) != (sourcePath == null));

  /// Blob key, exactly like the image preview keys it (fileId when held,
  /// else the contentId — loadFile resolves both).
  final String? fileKey;

  /// User-selected plaintext source. It is accepted only after the content
  /// layer re-hashes the file against the signed content id.
  final String? sourcePath;
  final String name;

  /// The storage captured when the user requested the route, before the
  /// navigator gets a chance to build it under another identity.
  final Storage ownerStorage;

  /// Overrides the platform pick of the playback engine (tests exercise the
  /// native path off-Linux and the plugin path everywhere).
  @visibleForTesting
  static bool? debugUseNative;

  /// Engine pick: Linux has no plugin at all, so it is always native. On the
  /// other desktop/Apple platforms the OS engine (AVFoundation/WMF) cannot
  /// decode VP8/WebM — media_kit used to cover that and was removed — so
  /// WebM/Matroska names route to the codec-stripped native layer instead of
  /// dying with a playback error. Android keeps the plugin everywhere:
  /// ExoPlayer decodes WebM natively.
  static bool prefersNativeEngine({
    required String name,
    required bool isLinux,
    required bool isAndroid,
    bool? override,
  }) {
    if (override != null) return override;
    if (isLinux) return true;
    if (isAndroid) return false;
    final lower = name.toLowerCase();
    return lower.endsWith('.webm') || lower.endsWith('.mkv');
  }

  @override
  ConsumerState<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen> {
  final _server = LocalMediaServer();
  final _retired = Completer<void>();
  final _attempt = PlaybackAttempt();
  late final PlaybackCoordinator _coordinator;
  late final Object _openingEpoch;
  PlaybackClaim? _claim;
  Future<bool>? _releaseConfirmation;
  Future<bool>? _sourceRelease;
  RangeSource? _pendingSource;
  late final Storage _storage;
  VideoPlayerController? _opening;
  VideoPlayerController? _controller;
  NativeVideoPlayer? _native;
  Object? _error;
  bool _unsupported = false;

  bool get _useNative => VideoPlayerScreen.prefersNativeEngine(
    name: widget.name,
    isLinux: Platform.isLinux,
    isAndroid: Platform.isAndroid,
    override: VideoPlayerScreen.debugUseNative,
  );

  @override
  void initState() {
    super.initState();
    _storage = widget.ownerStorage;
    _coordinator = ref.read(playbackCoordinatorProvider);
    _openingEpoch = _coordinator.privacyEpoch;
    ref.listenManual(storageProvider, (_, next) {
      if (identical(next, _storage) || _retired.isCompleted) return;
      _retirePlayback();
      _closeRetiredRoute();
    }, fireImmediately: true);
    // Claiming may notify an inline player's provider. Do not mutate that
    // provider during the route's widget initialization/build.
    scheduleMicrotask(() {
      if (_isCurrent) unawaited(_load());
    });
  }

  void _closeRetiredRoute() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive && !route.isFirst) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  void _superseded() {
    _retirePlayback();
    if (mounted) {
      setState(() {});
      _closeRetiredRoute();
    }
  }

  bool get _isCurrent =>
      mounted &&
      !_retired.isCompleted &&
      _attempt.active &&
      identical(ref.read(storageProvider), _storage);

  /// Open the item as a range source. Never reads it whole: a stored video is
  /// pulled out of the container range by range as the player seeks.
  Future<RangeSource?> _openSource() async {
    if (widget.sourcePath != null) return fileRangeSource(widget.sourcePath!);
    return storageRangeSource(_storage, widget.fileKey!);
  }

  Future<void> _load() async {
    try {
      final claim = _claim = _coordinator.acquire(
        privacyEpoch: _openingEpoch,
        revoke: _superseded,
        drain: () => _releaseConfirmation ?? Future.value(false),
      );
      if (!claim.active) {
        _superseded();
        return;
      }
      final admitted = await _attempt.observe(
        () => _coordinator.waitForAdmission(claim),
      );
      if (!_isCurrent) return;
      if (admitted != true) throw StateError('Previous player did not release');
      if (_useNative) {
        await _loadNative();
        return;
      }
      final VideoPlayerController controller;
      if (widget.sourcePath != null) {
        controller = VideoPlayerController.file(File(widget.sourcePath!));
      } else {
        final source = await _observeSource();
        if (!_isCurrent) {
          if (source != null) unawaited(_release(source.dispose));
          return;
        }
        if (source == null) {
          _fail(StateError('blob missing'));
          return;
        }
        // The server takes ownership and disposes it on stop().
        final guarded = RangeSource(
          size: source.size,
          close: source.dispose,
          read: (offset, length) async {
            if (!_isCurrent) return null;
            final bytes = await _attempt.observe<Uint8List?>(
              () => source.read(offset, length),
            );
            if (!_isCurrent) return null;
            if (bytes == null || bytes.isEmpty) {
              _fail(StateError('Video source read failed'));
              return null;
            }
            return bytes;
          },
        );
        final url = await _attempt.observe(
          () => _server.serve(guarded, name: widget.name),
        );
        if (!_isCurrent) return;
        if (url == null) throw StateError('Media stream did not open');
        controller = VideoPlayerController.networkUrl(url);
      }
      _opening = controller;
      controller.addListener(_platformChanged);
      final initialized = await _attempt.observe(() async {
        await controller.initialize();
        return true;
      });
      if (!_isCurrent) return;
      if (initialized != true) {
        throw StateError('Video player did not initialize');
      }
      setState(() {
        _opening = null;
        _controller = controller;
      });
      await _platformCommand(controller, controller.play);
    } catch (e) {
      _fail(e);
    }
  }

  Future<RangeSource?> _observeSource() => _attempt.observe<RangeSource?>(
    _openSource,
    discardLate: (source) {
      if (source != null) unawaited(_release(source.dispose));
    },
  );

  void _platformChanged() {
    final controller = _opening ?? _controller;
    if (controller == null || !controller.value.hasError || !_attempt.active) {
      return;
    }
    scheduleMicrotask(() {
      if (_attempt.active && identical(_opening ?? _controller, controller)) {
        _fail(StateError('Native video playback error'));
      }
    });
  }

  void _fail(Object error) {
    if (!_attempt.active) return;
    if (_isCurrent) {
      devLog(() => 'xVeil[video]: playback failed (${error.runtimeType})');
      setState(() => _error = error);
    }
    _releasePlayback();
  }

  Future<void> _platformCommand(
    VideoPlayerController controller,
    Future<void> Function() command,
  ) => _attempt.enqueue(() async {
    if (!_isCurrent || !identical(_controller, controller)) return;
    final ok = await _attempt.observe(() async {
      await command();
      return true;
    });
    if (_isCurrent && identical(_controller, controller) && ok != true) {
      _fail(StateError('Video player command failed'));
    }
  });

  Future<void> _togglePlatform(VideoPlayerController controller) =>
      _platformCommand(
        controller,
        () =>
            controller.value.isPlaying ? controller.pause() : controller.play(),
      );

  Future<void> _loadNative() async {
    // The native path demuxes WebM from one buffer, so unlike the HTTP path it
    // cannot stream. Bound it explicitly and refuse loudly: an unbounded read
    // here is the same availability hole the rest of this work removed, and a
    // clear message beats being killed by the OOM reaper.
    final source = await _observeSource();
    if (!_isCurrent) {
      if (source != null) unawaited(_release(source.dispose));
      return;
    }
    if (source == null) {
      _fail(StateError('blob missing'));
      return;
    }
    _pendingSource = source;
    final Uint8List? bytes;
    try {
      final guarded = RangeSource(
        size: source.size,
        read: (offset, length) async => _isCurrent
            ? await _attempt.observe<Uint8List?>(
                () => source.read(offset, length),
              )
            : null,
      );
      bytes = await drainRangeSource(guarded, limit: kNativeVideoMaxBytes);
    } finally {
      if (identical(_pendingSource, source)) {
        _pendingSource = null;
        _sourceRelease = _release(source.dispose);
      }
    }
    if (!_isCurrent) return;
    if (bytes == null) {
      _fail(StateError('blob missing'));
      return;
    }
    final native = await NativeVideoPlayer.open(
      bytes,
      frameFactory: ref.read(vnoteFramePlayerFactoryProvider),
      audioFactory: ref.read(voicePlayerFactoryProvider),
      opening: _attempt,
    );
    if (!_isCurrent) {
      native?.dispose();
      return;
    }
    if (native == null) {
      // Honest boundary: the codec-stripped native layer plays WebM (VP8 +
      // Opus). H.264/mp4 attachments cannot decode on Linux — say so.
      setState(() => _unsupported = true);
      _releasePlayback();
      return;
    }
    setState(() => _native = native);
    await native.play();
  }

  void _retirePlayback() {
    if (_retired.isCompleted) return;
    _retired.complete();
    _releasePlayback();
  }

  void _releasePlayback() {
    if (_releaseConfirmation != null) return;
    _attempt.retire();
    final source = _pendingSource;
    _pendingSource = null;
    final controller = _opening ?? _controller;
    _opening = null;
    _controller = null;
    final native = _native;
    _native = null;
    if (controller != null) controller.removeListener(_platformChanged);
    final releases = <Future<bool>>[
      ?_sourceRelease,
      if (source != null) _release(source.dispose),
      _release(_server.stop),
      if (controller != null) _release(controller.dispose),
    ];
    if (native != null) {
      try {
        native.dispose();
        releases.add(native.waitForRelease());
      } catch (_) {
        releases.add(Future.value(false));
      }
    }
    _releaseConfirmation = Future.wait(releases).then(
      (results) => results.every((released) => released),
      onError: (Object _) => false,
    );
    final claim = _claim;
    _claim = null;
    if (claim != null) _coordinator.release(claim);
  }

  Future<bool> _release(Future<void> Function() close) async {
    try {
      await close();
      return true;
    } catch (error) {
      devLog(
        () => 'xVeil[video]: playback cleanup failed (${error.runtimeType})',
      );
      return false;
    }
  }

  @override
  void dispose() {
    _retirePlayback();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(ref.watch(storageProvider), _storage) ||
        _retired.isCompleted) {
      return Scaffold(appBar: AppBar());
    }
    final l = AppL10n.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.name, overflow: TextOverflow.ellipsis),
      ),
      body: _body(l),
    );
  }

  Widget _body(AppL10n l) {
    if (_error != null || _unsupported) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _unsupported ? l.videoPlayUnsupported : l.videoPlayError,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      );
    }
    final native = _native;
    if (native != null) return _NativeVideoBody(player: native);
    final c = _controller;
    if (c == null) return const Center(child: CircularProgressIndicator());
    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: c.value.aspectRatio == 0
                  ? 16 / 9
                  : c.value.aspectRatio,
              child: GestureDetector(
                onTap: () => unawaited(_togglePlatform(c)),
                child: VideoPlayer(c),
              ),
            ),
          ),
        ),
        // Controls: scrubber + play/pause + position.
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ValueListenableBuilder<VideoPlayerValue>(
                  valueListenable: c,
                  builder: (_, v, _) {
                    if (v.hasError) {
                      return Text(
                        l.videoPlayError,
                        style: const TextStyle(color: Colors.white70),
                      );
                    }
                    return _PlatformVideoControls(
                      value: v,
                      onSeek: (fraction) => unawaited(
                        _platformCommand(
                          c,
                          () => c.seekTo(
                            Duration(
                              milliseconds:
                                  (v.duration.inMilliseconds * fraction)
                                      .round(),
                            ),
                          ),
                        ),
                      ),
                      onToggle: () => unawaited(_togglePlatform(c)),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Commit one seek on drag release, rather than starting an unbounded series
/// of native seek operations from the plugin progress widget.
class _PlatformVideoControls extends StatefulWidget {
  const _PlatformVideoControls({
    required this.value,
    required this.onSeek,
    required this.onToggle,
  });
  final VideoPlayerValue value;
  final ValueChanged<double> onSeek;
  final VoidCallback onToggle;
  @override
  State<_PlatformVideoControls> createState() => _PlatformVideoControlsState();
}

class _PlatformVideoControlsState extends State<_PlatformVideoControls> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    final v = widget.value;
    final duration = v.duration.inMilliseconds;
    final fraction =
        _drag ??
        (duration > 0
            ? (v.position.inMilliseconds / duration).clamp(0.0, 1.0)
            : 0.0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Slider(
          value: fraction,
          onChanged: duration > 0
              ? (value) => setState(() => _drag = value)
              : null,
          onChangeEnd: (value) {
            setState(() => _drag = null);
            widget.onSeek(value);
          },
        ),
        _ControlsRow(
          playing: v.isPlaying,
          position: v.position,
          duration: v.duration,
          onToggle: widget.onToggle,
        ),
      ],
    );
  }
}

/// The Linux body: frames from the native player, transport off its state.
class _NativeVideoBody extends StatefulWidget {
  const _NativeVideoBody({required this.player});

  final NativeVideoPlayer player;

  @override
  State<_NativeVideoBody> createState() => _NativeVideoBodyState();
}

class _NativeVideoBodyState extends State<_NativeVideoBody> {
  /// Non-null while the user drags the scrubber: the slider follows the drag
  /// (not playback), and only the release seeks — a live per-pixel seek would
  /// thrash the native frame windows.
  double? _dragFraction;

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    return AnimatedBuilder(
      animation: p,
      builder: (context, _) {
        if (p.failed) {
          return Center(
            child: Text(
              AppL10n.of(context).videoPlayError,
              style: const TextStyle(color: Colors.white70),
            ),
          );
        }
        final duration = Duration(milliseconds: p.durationMs);
        final position = _dragFraction != null
            ? Duration(milliseconds: (p.durationMs * _dragFraction!).round())
            : Duration(milliseconds: p.positionMs);
        final fraction = _dragFraction != null
            ? _dragFraction!
            : (p.durationMs > 0
                  ? (p.positionMs / p.durationMs).clamp(0.0, 1.0)
                  : 0.0);
        return Column(
          children: [
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: p.aspectRatio == 0 ? 16 / 9 : p.aspectRatio,
                  child: GestureDetector(
                    key: const ValueKey('native-video-surface'),
                    onTap: p.togglePlay,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CallVideoFrameView(
                          frameListenable: p.frame,
                          freshnessToken: 'attachment-video',
                          waitingLabel: '',
                          placeholderIcon: p.hasVideo
                              ? Icons.movie_outlined
                              : Icons.music_note_outlined,
                        ),
                        if (p.ended)
                          const ColoredBox(
                            color: Colors.black38,
                            child: Center(
                              child: Icon(
                                Icons.replay,
                                color: Colors.white,
                                size: 56,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 2,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                      ),
                      child: Slider(
                        value: fraction,
                        onChanged: (v) => setState(() => _dragFraction = v),
                        onChangeEnd: (v) {
                          setState(() => _dragFraction = null);
                          unawaited(p.seekFraction(v));
                        },
                        activeColor: Theme.of(context).colorScheme.primary,
                        inactiveColor: Colors.white24,
                      ),
                    ),
                    _ControlsRow(
                      playing: p.isPlaying,
                      position: position,
                      duration: duration,
                      onToggle: () => unawaited(p.togglePlay()),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Play/pause + position readout, shared by both playback engines.
class _ControlsRow extends StatelessWidget {
  const _ControlsRow({
    required this.playing,
    required this.position,
    required this.duration,
    required this.onToggle,
  });

  final bool playing;
  final Duration position;
  final Duration duration;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        IconButton(
          color: Colors.white,
          icon: Icon(playing ? Icons.pause : Icons.play_arrow),
          onPressed: onToggle,
        ),
        Text(
          '${_fmt(position)} / ${_fmt(duration)}',
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
      ],
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final h = d.inHours;
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
