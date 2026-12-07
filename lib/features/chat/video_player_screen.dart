// In-chat video playback (media epic, v1): full-screen player over the
// loopback media server — the blob is served on 127.0.0.1 with Range support,
// so ExoPlayer/AVPlayer can seek and NOTHING plaintext ever touches disk.
// P0-5: it is decrypted RANGE BY RANGE as the player asks, not read whole
// first; opening a large video no longer costs an allocation its size, and a
// viewer who watches ten seconds decrypts ten seconds. Android/iOS/macOS use
// the official video_player backend, Windows uses Media Foundation. Linux
// optionally uses distro GStreamer. Without it, no OS codec stack is
// bundled (media_kit/libmpv rejected); playback uses the NATIVE
// veil_media bricks instead — the WebM is demuxed in Dart, VP8 frames stream
// through the windowed VNOTE1 player and Opus audio through the voice player,
// which doubles as the clock (see NativeVideoPlayer). Same screen, same
// controls; only the playback engine forks.

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../core/log.dart';
import '../../l10n/app_localizations.dart';
import '../../data/range_sources.dart';
import '../../data/storage/storage.dart';
import '../../domain/range_source.dart';
import '../../domain/media_subtitles.dart';
import '../../domain/media_playback_queue.dart';
import '../media/media_queue_dialog.dart';
import '../../state/media_stream_server.dart';
import '../../state/linux_system_video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    show VideoPlayerPlatform;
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
    this.sourceName,
    this.fileKey,
    this.sourcePath,
    this.audioOnly = false,
    this.initialPositionMs = 0,
    this.onProgress,
    this.onCompleted,
    this.subtitleTracks = const [],
    this.subtitleOptions = const [],
    this.playbackQueue,
    this.queueLabels = const {},
    this.onQueueChanged,
    this.onQueueNavigate,
    this.compactMusic = false,
    this.allowBackgroundMusic = false,
    this.onToggleMusicPanel,
    this.onDismissMusic,
  }) : assert((fileKey == null) != (sourcePath == null));

  /// Blob key, exactly like the image preview keys it (fileId when held,
  /// else the contentId — loadFile resolves both).
  final String? fileKey;

  /// User-selected plaintext source. It is accepted only after the content
  /// layer re-hashes the file against the signed content id.
  final String? sourcePath;
  final String name;
  final String? sourceName;
  final bool audioOnly;
  final int initialPositionMs;
  final void Function(int positionMs, int durationMs)? onProgress;
  final VoidCallback? onCompleted;
  final List<MediaSubtitleTrack> subtitleTracks;
  final List<MediaSubtitleOption> subtitleOptions;
  final LibraryPlaybackQueue? playbackQueue;
  final Map<String, String> queueLabels;
  final Future<void> Function()? onQueueChanged;
  final bool Function(LibraryQueueNavigation)? onQueueNavigate;

  /// An identity-owned music panel can change presentation without disposing
  /// this player or its native source.
  final bool compactMusic, allowBackgroundMusic;
  final VoidCallback? onToggleMusicPanel, onDismissMusic;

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

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen>
    with WidgetsBindingObserver {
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
  int _lastReportedPosition = -1;
  final _reportClock = Stopwatch()..start();
  bool _reportedCompletion = false;
  bool _progressReady = false;
  bool _resumeNativeWhenVisible = false;
  bool _visible = true;
  bool _fullView = false;
  bool _settingsOpen = false;
  bool _queueLeaving = false;
  Route<dynamic>? _settingsRoute;
  late final List<MediaSubtitleOption> _captionTracks = [
    ...widget.subtitleTracks.map(MediaSubtitleOption.loaded),
    ...widget.subtitleOptions,
  ];
  MediaSubtitleTrack? _caption;
  MediaSubtitleOption? _captionChoice;
  MediaSubtitleOption? _captionPending;
  Completer<void>? _captionCancel;
  final Map<MediaSubtitleOption, MediaSubtitleTrack> _loadedCaptions = {};

  void _cancelCaptionLoad() {
    final cancel = _captionCancel;
    _captionCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  void _selectCaption(MediaSubtitleOption? option) {
    if (!_isCurrent) return;
    if (identical(option, _captionPending) && _captionCancel != null) return;
    _cancelCaptionLoad();
    if (option == null || _loadedCaptions.containsKey(option)) {
      setState(() {
        _captionPending = null;
        _captionChoice = option;
        _caption = _loadedCaptions[option];
      });
      return;
    }
    final cancel = Completer<void>();
    _captionCancel = cancel;
    setState(() => _captionPending = option);
    final l = AppL10n.of(context);
    unawaited(() async {
      try {
        final track = await option.load(cancel.future);
        if (!_isCurrent || !identical(_captionCancel, cancel)) return;
        if (track == null) {
          _playerMessage(l.mediaSubtitleUnavailable);
        } else {
          setState(() {
            _loadedCaptions[option] = track;
            _captionChoice = option;
            _caption = track;
          });
        }
      } catch (_) {
        if (_isCurrent && identical(_captionCancel, cancel)) {
          _playerMessage(l.mediaSubtitleUnavailable);
        }
      } finally {
        if (_isCurrent && identical(_captionCancel, cancel)) {
          _captionCancel = null;
          setState(() => _captionPending = null);
        }
      }
    }());
  }

  void _toggleFullView() {
    if (_isCurrent) setState(() => _fullView = !_fullView);
  }

  Future<void> _loadSubtitleFile() async {
    if (!_isCurrent) return;
    final l = AppL10n.of(context);
    try {
      if (_captionTracks.length >= 16) {
        _playerMessage(l.mediaSubtitleFailed);
        return;
      }
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['srt', 'vtt'],
        allowMultiple: false,
        withData: false,
      );
      if (!_isCurrent || result == null || result.files.isEmpty) return;
      final file = result.files.single;
      if (file.path == null) throw const FormatException('subtitle path');
      final source = await fileRangeSource(file.path!);
      if (source == null) throw const FormatException('subtitle unavailable');
      try {
        if (!_isCurrent) return;
        if (source.size <= 0 || source.size > maxMediaSubtitleBytes) {
          throw const FormatException('subtitle size');
        }
        final bytes = await source.read(0, source.size);
        if (!_isCurrent) return;
        if (bytes == null || bytes.length != source.size) {
          throw const FormatException('subtitle read');
        }
        final parsed = MediaSubtitleTrack.parse(file.name, bytes);
        setState(() {
          final option = MediaSubtitleOption.loaded(parsed);
          _captionTracks.add(option);
          _loadedCaptions[option] = parsed;
          _captionChoice = option;
          _captionPending = null;
          _caption = parsed;
          _cancelCaptionLoad();
        });
      } finally {
        await source.dispose();
      }
    } catch (_) {
      if (_isCurrent) _playerMessage(l.mediaSubtitleFailed);
    }
  }

  void _playerMessage(String message) {
    if (mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _editQueue() async {
    final queue = widget.playbackQueue;
    if (!_isCurrent || queue == null || !mounted) return;
    final edit = await showDialog<LibraryQueueEdit>(
      context: context,
      builder: (dialog) {
        _settingsRoute = ModalRoute.of(dialog);
        return Consumer(
          builder: (context, dialogRef, _) {
            if (!identical(dialogRef.watch(storageProvider), _storage) ||
                _retired.isCompleted) {
              return const SizedBox.shrink();
            }
            return MediaQueueDialog(queue: queue, labels: widget.queueLabels);
          },
        );
      },
    );
    _settingsRoute = null;
    if (!_isCurrent || edit == null) return;
    queue.edit(edit.order, edit.options);
    await widget.onQueueChanged?.call();
    if (!_isCurrent) return;
    setState(() {});
    final key = edit.playKey;
    if (key != null && widget.onQueueNavigate != null) {
      _queueLeaving = true;
      _queueLeaving = widget.onQueueNavigate!(
        LibraryQueueNavigation(LibraryQueueMove.jump, key: key),
      );
    }
  }

  void _navigateQueue(LibraryQueueMove move) {
    if (!_isCurrent || _settingsOpen || _queueLeaving) return;
    final queue = widget.playbackQueue;
    if (queue == null) return;
    if (move == LibraryQueueMove.next && !queue.canNext ||
        move == LibraryQueueMove.previous && !queue.canPrevious) {
      return;
    }
    if (widget.onQueueNavigate != null) {
      _queueLeaving = true;
      _queueLeaving = widget.onQueueNavigate!(LibraryQueueNavigation(move));
    }
  }

  Future<void> _openSettings() async {
    if (!_isCurrent || _settingsOpen) return;
    final c = _controller;
    final n = _native;
    if (c == null && n == null) return;
    _settingsOpen = true;
    final l = AppL10n.of(context);
    try {
      List<VideoAudioTrack> tracks = [];
      List<SystemMediaTextTrack> embeddedTracks = [];
      final platform = VideoPlayerPlatform.instance;
      final linux = platform is LinuxSystemVideoPlayer
          ? platform.activeTextSession
          : null;
      if (c != null) {
        try {
          if (c.isAudioTrackSupportAvailable()) {
            final unique = <String>{};
            tracks =
                (await _attempt.observe(c.getAudioTracks) ??
                        <VideoAudioTrack>[])
                    .where((track) => unique.add(track.id))
                    .take(128)
                    .toList();
          }
        } catch (_) {
          // Optional metadata must not prevent the other playback controls.
        }
      }
      if (c != null && linux != null && !widget.audioOnly) {
        try {
          embeddedTracks = await _attempt.observe(linux.tracks) ?? [];
        } catch (_) {}
      }
      if (!_isCurrent || !mounted) return;
      final selectedEmbedded = embeddedTracks
          .where((track) => track.isSelected)
          .firstOrNull
          ?.id;
      final selected = tracks.where((t) => t.isSelected).firstOrNull?.id;
      final initial = _PlayerOptions(
        speed: c?.value.playbackSpeed ?? n!.speed,
        volume: c?.value.volume ?? n?.volume,
        audioTrack: selected,
        caption: _captionPending ?? _captionChoice,
        embeddedCaption: selectedEmbedded,
      );
      final result = await showDialog<_PlayerOptions>(
        context: context,
        builder: (dialog) {
          _settingsRoute = ModalRoute.of(dialog);
          return Consumer(
            builder: (context, dialogRef, _) {
              if (!identical(dialogRef.watch(storageProvider), _storage) ||
                  _retired.isCompleted) {
                return const SizedBox.shrink();
              }
              return _PlayerSettingsDialog(
                initial: initial,
                tracks: tracks,
                captions: _captionTracks,
                embeddedTracks: embeddedTracks,
                audioOnly: widget.audioOnly,
                hasQueue: widget.playbackQueue != null,
              );
            },
          );
        },
      );
      _settingsRoute = null;
      if (!_isCurrent || result == null) return;
      if (linux == null || c == null) {
        _selectCaption(result.caption);
      } else {
        final target = result.loadCaption || result.caption != null
            ? null
            : result.embeddedCaption;
        if (target != selectedEmbedded ||
            result.loadCaption ||
            result.caption != null) {
          final ok = await _attempt.observe(() async {
            await linux.select(target);
            final confirmed = await linux.tracks();
            return target == null
                ? !confirmed.any((t) => t.isSelected)
                : confirmed.any((t) => t.id == target && t.isSelected);
          });
          if (!_isCurrent) return;
          if (ok != true) {
            _playerMessage(l.mediaPlaybackSettingFailed);
            return;
          }
        }
        _selectCaption(result.caption);
      }
      if (n != null && identical(n, _native)) {
        final rateApplied = await n.setSpeed(result.speed);
        if (_isCurrent && !rateApplied) {
          _playerMessage(l.mediaPlaybackSettingFailed);
        }
        if (_isCurrent &&
            result.volume != null &&
            result.volume != n.volume &&
            !await n.setVolume(result.volume!)) {
          if (_isCurrent) _playerMessage(l.mediaPlaybackSettingFailed);
        }
      } else if (c != null && identical(c, _controller)) {
        // Optional settings must not stop an otherwise working player merely
        // because its backend refuses a track/rate/volume change.
        await _attempt.enqueue(() async {
          if (!_isCurrent || !identical(c, _controller)) return;
          bool stillCurrent() => _isCurrent && identical(c, _controller);
          Future<bool> apply(
            Future<void> Function() change, {
            Future<void> Function()? rollback,
          }) async {
            if (!stillCurrent()) return false;
            final ok = await _attempt.observe(() async {
              try {
                await change();
                return true;
              } catch (_) {
                // video_player updates its ValueNotifier before the host
                // acknowledges. Restore the previous value on explicit
                // refusal; do not send a rollback against a retired player.
                if (rollback != null && stillCurrent()) {
                  try {
                    await rollback();
                  } catch (_) {}
                }
                return false;
              }
            });
            return ok == true && stillCurrent();
          }

          final oldRate = c.value.playbackSpeed;
          final oldVolume = c.value.volume;
          var ok = true;
          if (result.speed != oldRate) {
            ok = await apply(
              () => c.setPlaybackSpeed(result.speed),
              rollback: () => c.setPlaybackSpeed(oldRate),
            );
          }
          if (ok && result.volume != null && result.volume != oldVolume) {
            ok = await apply(
              () => c.setVolume(result.volume!),
              rollback: () => c.setVolume(oldVolume),
            );
          }
          if (ok &&
              result.audioTrack != null &&
              result.audioTrack != selected) {
            ok = await apply(() => c.selectAudioTrack(result.audioTrack!));
            if (ok) {
              final refreshed = await _attempt.observe(c.getAudioTracks);
              ok =
                  refreshed?.any(
                    (t) => t.id == result.audioTrack && t.isSelected,
                  ) ==
                  true;
            }
          }
          if (stillCurrent() && !ok) {
            _playerMessage(l.mediaPlaybackSettingFailed);
          }
        });
      }
      if (_isCurrent && result.loadCaption) await _loadSubtitleFile();
      if (_isCurrent && result.openQueue) await _editQueue();
    } catch (_) {
      if (_isCurrent) _playerMessage(l.mediaPlaybackSettingFailed);
    } finally {
      _settingsOpen = false;
      _settingsRoute = null;
      // A playlist item can finish while its settings dialog or subtitle
      // picker has focus. Deliver completion only after those close.
      if (_isCurrent) {
        final value = _controller?.value;
        final player = _native;
        if (value?.isCompleted == true) {
          _reportProgress(
            value!.position.inMilliseconds,
            value.duration.inMilliseconds,
            ended: true,
          );
        } else if (player?.ended == true) {
          _reportProgress(player!.positionMs, player.durationMs, ended: true);
        }
      }
    }
  }

  void _reportProgress(
    int position,
    int duration, {
    bool ended = false,
    bool force = false,
    bool notifyCompletion = true,
    bool retiring = false,
  }) {
    if (widget.onProgress == null && widget.onCompleted == null) return;
    if (!_progressReady || duration <= 0) return;
    // The storage listener synchronously retires this claim on identity
    // replacement. During dispose Riverpod's WidgetRef is already unusable.
    if (retiring) {
      if (_retired.isCompleted ||
          !_attempt.active ||
          !identical(_coordinator.privacyEpoch, _openingEpoch)) {
        return;
      }
    } else if (!_isCurrent) {
      return;
    }
    if (ended) position = duration;
    if (widget.onProgress != null &&
        (force ||
            ended ||
            _lastReportedPosition < 0 ||
            _reportClock.elapsed >= const Duration(seconds: 15)) &&
        _lastReportedPosition != position) {
      _lastReportedPosition = position;
      _reportClock.reset();
      widget.onProgress!(position.clamp(0, duration), duration);
    }
    if (notifyCompletion &&
        ended &&
        !_settingsOpen &&
        !_queueLeaving &&
        !_reportedCompletion &&
        widget.onCompleted != null) {
      scheduleMicrotask(() {
        if (_isCurrent &&
            !_settingsOpen &&
            !_queueLeaving &&
            !_reportedCompletion) {
          _reportedCompletion = true;
          widget.onCompleted!();
        }
      });
    }
  }

  void _nativeChanged() {
    final player = _native;
    if (player != null && !player.failed) {
      _reportProgress(
        player.positionMs,
        player.durationMs,
        ended: player.ended,
      );
    }
  }

  bool get _useNative => VideoPlayerScreen.prefersNativeEngine(
    name: widget.sourceName ?? widget.name,
    isLinux: Platform.isLinux,
    isAndroid: Platform.isAndroid,
    override: VideoPlayerScreen.debugUseNative,
  );

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _visible =
        lifecycle != AppLifecycleState.hidden &&
        lifecycle != AppLifecycleState.paused &&
        lifecycle != AppLifecycleState.detached;
    WidgetsBinding.instance.addObserver(this);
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

  bool get _backgroundMusic => widget.audioOnly && widget.allowBackgroundMusic;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    final visible = state == AppLifecycleState.resumed;
    if (_visible == visible) return;
    _visible = visible;
    if (_backgroundMusic || !_isCurrent) return;
    final native = _native;
    if (native == null) return;
    if (!visible) {
      _resumeNativeWhenVisible = native.isPlaying;
      if (native.isPlaying) unawaited(native.pause());
    } else if (_resumeNativeWhenVisible) {
      _resumeNativeWhenVisible = false;
      unawaited(native.play());
    }
  }

  void _closeRetiredRoute() {
    if (widget.onDismissMusic != null) {
      // A hidden app may not draw another frame. Finish the owning queue
      // once the current synchronous privacy transition has completed.
      scheduleMicrotask(() {
        if (mounted) widget.onDismissMusic?.call();
      });
      return;
    }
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
      final linuxSystem =
          Platform.isLinux &&
          VideoPlayerScreen.debugUseNative == null &&
          await LinuxSystemVideoPlayer.installIfAvailable();
      if (!_isCurrent) return;
      if (_useNative && !linuxSystem) {
        await _loadNative();
        return;
      }
      final VideoPlayerController controller;
      if (widget.sourcePath != null && !linuxSystem) {
        controller = VideoPlayerController.file(
          File(widget.sourcePath!),
          videoPlayerOptions: _backgroundMusic
              ? VideoPlayerOptions(allowBackgroundPlayback: true)
              : null,
        );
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
          () => _server.serve(guarded, name: widget.sourceName ?? widget.name),
        );
        if (!_isCurrent) return;
        if (url == null) throw StateError('Media stream did not open');
        controller = VideoPlayerController.networkUrl(
          url,
          videoPlayerOptions: _backgroundMusic
              ? VideoPlayerOptions(allowBackgroundPlayback: true)
              : null,
        );
      }
      _opening = controller;
      controller.addListener(_platformChanged);
      final initialized = await _attempt.observe(() async {
        await controller.initialize();
        return true;
      });
      if (!_isCurrent) return;
      if (initialized != true || !controller.value.isInitialized) {
        throw StateError('Video player did not initialize');
      }
      setState(() {
        _opening = null;
        _controller = controller;
      });
      if (widget.initialPositionMs > 0 &&
          widget.initialPositionMs < controller.value.duration.inMilliseconds) {
        await _platformCommand(
          controller,
          () => controller.seekTo(
            Duration(milliseconds: widget.initialPositionMs),
          ),
        );
      }
      if (!_isCurrent) return;
      _progressReady = true;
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
    if (controller == null || !_attempt.active) return;
    final value = controller.value;
    if (!value.hasError) {
      if (identical(_controller, controller) && value.isInitialized) {
        _reportProgress(
          value.position.inMilliseconds,
          value.duration.inMilliseconds,
          ended: value.isCompleted,
        );
      }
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
    native.addListener(_nativeChanged);
    if (widget.initialPositionMs > 0 &&
        widget.initialPositionMs < native.durationMs) {
      await native.seekMs(widget.initialPositionMs);
    }
    if (_isCurrent) {
      _progressReady = true;
      if (_backgroundMusic || _visible) {
        await native.play();
      } else {
        _resumeNativeWhenVisible = true;
      }
    }
  }

  void _retirePlayback() {
    if (_retired.isCompleted) return;
    _retired.complete();
    final dialog = _settingsRoute;
    _settingsRoute = null;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }

    _releasePlayback();
  }

  void _releasePlayback() {
    if (_releaseConfirmation != null) return;
    _attempt.retire();
    _cancelCaptionLoad();
    _captionPending = null;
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
        native.removeListener(_nativeChanged);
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
    WidgetsBinding.instance.removeObserver(this);
    final c = _controller;
    final n = _native;
    if (c != null && c.value.isInitialized && !c.value.hasError) {
      _reportProgress(
        c.value.position.inMilliseconds,
        c.value.duration.inMilliseconds,
        ended: c.value.isCompleted,
        force: true,
        notifyCompletion: false,
        retiring: true,
      );
    } else if (n != null && !n.failed) {
      _reportProgress(
        n.positionMs,
        n.durationMs,
        ended: n.ended,
        force: true,
        notifyCompletion: false,
        retiring: true,
      );
    }
    _retirePlayback();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(ref.watch(storageProvider), _storage) ||
        _retired.isCompleted) {
      return widget.onDismissMusic != null
          ? const SizedBox.shrink()
          : Scaffold(appBar: AppBar());
    }
    final l = AppL10n.of(context);
    if (widget.compactMusic && widget.onToggleMusicPanel != null) {
      return _compactMusic(l);
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: _fullView
          ? null
          : AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: Text(widget.name, overflow: TextOverflow.ellipsis),
              automaticallyImplyLeading: widget.onToggleMusicPanel == null,
              leading: widget.onToggleMusicPanel == null
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.keyboard_arrow_down),
                      tooltip: l.mediaMinimizeMusic,
                      onPressed: widget.onToggleMusicPanel,
                    ),
              actions: [
                if (widget.onDismissMusic != null)
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: l.mediaCloseMusic,
                    onPressed: widget.onDismissMusic,
                  ),
              ],
            ),
      body: SafeArea(
        top: _fullView,
        bottom: false,
        child: Column(
          children: [
            if (_captionPending != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l.mediaLoadingSubtitles,
                        style: const TextStyle(color: Colors.white70),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      tooltip: l.actionCancel,
                      onPressed: () {
                        _cancelCaptionLoad();
                        setState(() => _captionPending = null);
                      },
                    ),
                  ],
                ),
              ),
            Expanded(child: _body(l)),
          ],
        ),
      ),
    );
  }

  Widget _compactMusic(AppL10n l) {
    Widget controls(
      bool playing,
      int position,
      int duration,
      VoidCallback? toggle,
    ) {
      return Material(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        elevation: 6,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (duration > 0)
                LinearProgressIndicator(
                  value: (position / duration).clamp(0.0, 1.0),
                ),
              ListTile(
                dense: true,
                title: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: _error != null || _unsupported
                    ? Text(
                        l.videoPlayError,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
                onTap: widget.onToggleMusicPanel,
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: l.mediaCloseMusic,
                  onPressed: widget.onDismissMusic,
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.skip_previous),
                    tooltip: l.mediaPrevious,
                    onPressed: widget.playbackQueue?.canPrevious == true
                        ? () => _navigateQueue(LibraryQueueMove.previous)
                        : null,
                  ),
                  IconButton(
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                    tooltip: playing ? l.mediaPause : l.mediaPlayNow,
                    onPressed: toggle,
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next),
                    tooltip: l.mediaNext,
                    onPressed: widget.playbackQueue?.canNext == true
                        ? () => _navigateQueue(LibraryQueueMove.next)
                        : null,
                  ),
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_up),
                    tooltip: l.mediaExpandMusic,
                    onPressed: widget.onToggleMusicPanel,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final p = _native;
    if (p != null) {
      return AnimatedBuilder(
        animation: p,
        builder: (_, _) => controls(
          p.isPlaying,
          p.positionMs,
          p.durationMs,
          p.failed ? null : p.togglePlay,
        ),
      );
    }
    final c = _controller;
    if (c != null) {
      return ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: c,
        builder: (_, value, _) => controls(
          value.isPlaying,
          value.position.inMilliseconds,
          value.duration.inMilliseconds,
          value.hasError ? null : () => unawaited(_togglePlatform(c)),
        ),
      );
    }
    return controls(false, 0, 0, null);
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
    if (native != null) {
      return _NativeVideoBody(
        player: native,
        caption: _caption,
        fullView: _fullView,
        onSettings: _openSettings,
        onFullView: widget.audioOnly ? null : _toggleFullView,
        showQueue: widget.playbackQueue != null,
        onPrevious: widget.playbackQueue?.canPrevious == true
            ? () => _navigateQueue(LibraryQueueMove.previous)
            : null,
        onNext: widget.playbackQueue?.canNext == true
            ? () => _navigateQueue(LibraryQueueMove.next)
            : null,
      );
    }
    final c = _controller;
    if (c == null) return const Center(child: CircularProgressIndicator());
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: c.value.aspectRatio == 0
                      ? 16 / 9
                      : c.value.aspectRatio,
                  child: GestureDetector(
                    onTap: () => unawaited(_togglePlatform(c)),
                    child: widget.audioOnly
                        ? const Icon(
                            Icons.music_note_outlined,
                            size: 100,
                            color: Colors.white70,
                          )
                        : VideoPlayer(c),
                  ),
                ),
              ),
              if (!widget.audioOnly && _caption != null)
                ValueListenableBuilder<VideoPlayerValue>(
                  valueListenable: c,
                  builder: (_, value, _) => _SubtitleOverlay(
                    text: _caption?.textAt(value.position.inMilliseconds) ?? '',
                  ),
                ),
            ],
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
                      onSettings: _openSettings,
                      onFullView: widget.audioOnly ? null : _toggleFullView,
                      fullView: _fullView,
                      showQueue: widget.playbackQueue != null,
                      onPrevious: widget.playbackQueue?.canPrevious == true
                          ? () => _navigateQueue(LibraryQueueMove.previous)
                          : null,
                      onNext: widget.playbackQueue?.canNext == true
                          ? () => _navigateQueue(LibraryQueueMove.next)
                          : null,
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
    required this.onSettings,
    required this.onFullView,
    required this.fullView,
    required this.showQueue,
    this.onPrevious,
    this.onNext,
  });
  final VideoPlayerValue value;
  final ValueChanged<double> onSeek;
  final VoidCallback onToggle, onSettings;
  final VoidCallback? onFullView;
  final bool showQueue;
  final VoidCallback? onPrevious, onNext;
  final bool fullView;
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
          onSettings: widget.onSettings,
          onFullView: widget.onFullView,
          fullView: widget.fullView,
          showQueue: widget.showQueue,
          onPrevious: widget.onPrevious,
          onNext: widget.onNext,
        ),
      ],
    );
  }
}

/// The Linux body: frames from the native player, transport off its state.
class _NativeVideoBody extends StatefulWidget {
  const _NativeVideoBody({
    required this.player,
    required this.caption,
    required this.fullView,
    required this.onSettings,
    required this.onFullView,
    required this.showQueue,
    this.onPrevious,
    this.onNext,
  });

  final NativeVideoPlayer player;
  final MediaSubtitleTrack? caption;
  final bool showQueue;
  final VoidCallback? onPrevious, onNext;
  final bool fullView;
  final VoidCallback onSettings;
  final VoidCallback? onFullView;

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
                        if (widget.caption != null)
                          _SubtitleOverlay(
                            text: widget.caption!.textAt(p.positionMs),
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
                      onSettings: widget.onSettings,
                      onFullView: widget.onFullView,
                      fullView: widget.fullView,
                      showQueue: widget.showQueue,
                      onPrevious: widget.onPrevious,
                      onNext: widget.onNext,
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
    required this.onSettings,
    required this.onFullView,
    required this.fullView,
    required this.showQueue,
    this.onPrevious,
    this.onNext,
  });

  final bool playing;
  final Duration position;
  final Duration duration;
  final VoidCallback onToggle, onSettings;
  final VoidCallback? onFullView;
  final bool showQueue;
  final VoidCallback? onPrevious, onNext;
  final bool fullView;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final time = Text(
      '${_fmt(position)} / ${_fmt(duration)}',
      style: const TextStyle(color: Colors.white70, fontSize: 12),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final controls = Row(
      mainAxisAlignment: showQueue
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      children: [
        if (showQueue)
          IconButton(
            color: Colors.white,
            tooltip: l.mediaPrevious,
            icon: const Icon(Icons.skip_previous),
            onPressed: onPrevious,
          ),
        IconButton(
          color: Colors.white,
          icon: Icon(playing ? Icons.pause : Icons.play_arrow),
          onPressed: onToggle,
        ),
        if (showQueue)
          IconButton(
            color: Colors.white,
            tooltip: l.mediaNext,
            icon: const Icon(Icons.skip_next),
            onPressed: onNext,
          ),
        if (!showQueue) Expanded(child: time),
        IconButton(
          color: Colors.white,
          icon: const Icon(Icons.settings_outlined),
          tooltip: l.mediaPlaybackSettings,
          onPressed: onSettings,
        ),
        if (onFullView != null)
          IconButton(
            color: Colors.white,
            tooltip: fullView ? l.mediaExitFullView : l.mediaFullView,
            icon: Icon(fullView ? Icons.fullscreen_exit : Icons.fullscreen),
            onPressed: onFullView,
          ),
      ],
    );
    return showQueue
        ? Column(mainAxisSize: MainAxisSize.min, children: [time, controls])
        : controls;
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final h = d.inHours;
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}

class _SubtitleOverlay extends StatelessWidget {
  const _SubtitleOverlay({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Align(
      alignment: Alignment.bottomCenter,
      child: text.isEmpty
          ? const SizedBox.shrink()
          : Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              color: Colors.black87,
              child: Text(
                text,
                textAlign: TextAlign.center,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
    ),
  );
}

class _PlayerOptions {
  const _PlayerOptions({
    required this.speed,
    this.volume,
    this.audioTrack,
    this.caption,
    this.embeddedCaption,
    this.loadCaption = false,
    this.openQueue = false,
  });
  final double speed;
  final double? volume;
  final String? audioTrack;
  final MediaSubtitleOption? caption;
  final String? embeddedCaption;
  final bool loadCaption, openQueue;
}

class _PlayerSettingsDialog extends StatefulWidget {
  const _PlayerSettingsDialog({
    required this.initial,
    required this.tracks,
    required this.captions,
    required this.embeddedTracks,
    required this.audioOnly,
    required this.hasQueue,
  });
  final _PlayerOptions initial;
  final List<VideoAudioTrack> tracks;
  final List<MediaSubtitleOption> captions;
  final List<SystemMediaTextTrack> embeddedTracks;
  final bool audioOnly, hasQueue;
  @override
  State<_PlayerSettingsDialog> createState() => _PlayerSettingsDialogState();
}

class _PlayerSettingsDialogState extends State<_PlayerSettingsDialog> {
  late double _speed = widget.initial.speed;
  late double? _volume = widget.initial.volume;
  late String? _audioTrack = widget.initial.audioTrack;
  late MediaSubtitleOption? _caption = widget.initial.caption;
  late String? _embeddedCaption = widget.initial.embeddedCaption;

  _PlayerOptions _result({bool loadCaption = false, bool openQueue = false}) =>
      _PlayerOptions(
        speed: _speed,
        volume: _volume,
        audioTrack: _audioTrack,
        caption: _caption,
        embeddedCaption: _embeddedCaption,
        loadCaption: loadCaption,
        openQueue: openQueue,
      );

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final speeds = <double>{0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, _speed}.toList()
      ..sort();
    return AlertDialog(
      title: Text(l.mediaPlaybackSettings),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.mediaPlaybackSpeed),
              DropdownButton<double>(
                isExpanded: true,
                value: _speed,
                items: [
                  for (final speed in speeds)
                    DropdownMenuItem(value: speed, child: Text('$speed×')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _speed = value);
                },
              ),
              if (_volume != null) ...[
                Text('${l.mediaPlaybackVolume} · ${(_volume! * 100).round()}%'),
                Slider(
                  value: _volume!.clamp(0.0, 1.0),
                  onChanged: (value) => setState(() => _volume = value),
                ),
              ],
              if (widget.tracks.length > 1) ...[
                Text(l.mediaAudioTrack),
                DropdownButton<String>(
                  isExpanded: true,
                  value: _audioTrack,
                  hint: Text(l.mediaAudioTrack),
                  items: [
                    for (final (i, track) in widget.tracks.indexed)
                      DropdownMenuItem(
                        value: track.id,
                        child: Text(
                          [
                            if (track.label?.isNotEmpty == true)
                              track.label!
                            else
                              l.mediaTrackNumber(i + 1),
                            if (track.language?.isNotEmpty == true)
                              track.language!,
                          ].join(' · '),
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() => _audioTrack = value),
                ),
              ],
              if (widget.hasQueue)
                OutlinedButton.icon(
                  icon: const Icon(Icons.queue_music),
                  label: Text(l.mediaQueue),
                  onPressed: () =>
                      Navigator.pop(context, _result(openQueue: true)),
                ),
              if (!widget.audioOnly) ...[
                Text(l.mediaSubtitles),
                if (widget.captions.isNotEmpty ||
                    widget.embeddedTracks.isNotEmpty)
                  DropdownButton<int>(
                    isExpanded: true,
                    value: _embeddedCaption != null
                        ? widget.captions.length +
                              widget.embeddedTracks.indexWhere(
                                (t) => t.id == _embeddedCaption,
                              ) +
                              1
                        : _caption == null
                        ? 0
                        : widget.captions.indexOf(_caption!) + 1,
                    items: [
                      DropdownMenuItem(
                        value: 0,
                        child: Text(l.mediaSubtitlesOff),
                      ),
                      for (final (index, track) in widget.captions.indexed)
                        DropdownMenuItem(
                          value: index + 1,
                          child: Text(
                            track.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      for (final (index, track)
                          in widget.embeddedTracks.indexed)
                        DropdownMenuItem(
                          value: widget.captions.length + index + 1,
                          child: Text(
                            [
                              l.mediaEmbeddedSubtitles,
                              track.label ?? l.mediaTrackNumber(index + 1),
                              if (track.language != null) track.language!,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() {
                          _caption =
                              value > 0 && value <= widget.captions.length
                              ? widget.captions[value - 1]
                              : null;
                          _embeddedCaption = value > widget.captions.length
                              ? widget
                                    .embeddedTracks[value -
                                        widget.captions.length -
                                        1]
                                    .id
                              : null;
                        });
                      }
                    },
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.subtitles_outlined),
                  onPressed: () =>
                      Navigator.pop(context, _result(loadCaption: true)),
                  label: Text(l.mediaLoadSubtitles),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _result()),
          child: Text(l.actionDone),
        ),
      ],
    );
  }
}
