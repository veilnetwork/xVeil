import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// A distro-owned optional decoder. The runner never links the optional
/// library; missing GStreamer falls back to the existing native WebM engine.
class LinuxSystemVideoPlayer extends VideoPlayerPlatform {
  LinuxSystemVideoPlayer({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('xveil/system_media');

  final MethodChannel _channel;
  final _players = <int, _SystemPlayer>{};
  static Future<bool>? _availability;
  int _failedPlayerId = -100;

  static Future<bool> installIfAvailable() => _availability ??= () async {
    final platform = LinuxSystemVideoPlayer();
    try {
      if (await platform._channel
              .invokeMethod<bool>('available')
              .timeout(const Duration(seconds: 5)) !=
          true) {
        return false;
      }
      VideoPlayerPlatform.instance = platform;
      return true;
    } catch (_) {
      return false;
    }
  }();

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final source = options.dataSource;
    final uri = source.uri == null ? null : Uri.tryParse(source.uri!);
    if (source.sourceType != DataSourceType.network ||
        uri == null ||
        uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !RegExp(r'^/m/[a-f0-9]{32}$').hasMatch(uri.path)) {
      throw const FormatException(
        'system media requires the owned loopback source',
      );
    }
    int? id;
    try {
      id = await _channel.invokeMethod<int>('create', {'uri': uri.toString()});
    } on PlatformException {
      // The native handler has already torn down a rejected creation.
      // Return a disposable error-only session so video_player completes its
      // creation gate rather than waiting forever in dispose().
    } on MissingPluginException {
      // The optional module disappeared; there is no native player.
    }
    if (id == null) {
      final failed = _SystemPlayer(_failedPlayerId--);
      failed.failed = true;
      _players[failed.id] = failed;
      failed.events.addError(
        PlatformException(
          code: 'system-media',
          message: 'System media initialization failed',
        ),
      );
      return failed.id;
    }
    final player = _SystemPlayer(id);
    _players[id] = player;
    player.timer = Timer.periodic(
      const Duration(milliseconds: 180),
      (_) => unawaited(_poll(player)),
    );
    unawaited(_poll(player));
    return id;
  }

  Future<T?> _call<T>(int id, String method, [Object? value]) =>
      _channel.invokeMethod<T>(method, {'id': id, 'value': ?value});

  Future<void> _command(int id, String method, [Object? value]) async {
    if (await _call<bool>(id, method, value) != true) {
      throw StateError('System media command failed');
    }
  }

  Future<void> _poll(_SystemPlayer player) async {
    if (player.polling || player.retired || player.failed) return;
    player.polling = true;
    try {
      final data = await _call<Map<Object?, Object?>>(player.id, 'poll');
      if (player.retired) return;
      if (data == null || data['error'] == true) {
        throw StateError('System media decoder failed');
      }
      if (!player.initialized && data['ready'] == true) {
        final duration = data['duration'];
        final width = data['width'], height = data['height'];
        if (duration is! int ||
            duration <= 0 ||
            width is! int ||
            height is! int) {
          throw StateError('System media returned invalid metadata');
        }
        player.initialized = true;
        player.events.add(
          VideoEvent(
            eventType: VideoEventType.initialized,
            duration: Duration(milliseconds: duration),
            size: Size(width.toDouble(), height.toDouble()),
          ),
        );
      }
      if (!player.initialized) return;
      final playing = data['playing'] == true;
      if (playing != player.playing) {
        player.playing = playing;
        player.events.add(
          VideoEvent(
            eventType: VideoEventType.isPlayingStateUpdate,
            isPlaying: playing,
          ),
        );
      }
      final ended = data['ended'] == true;
      if (ended && !player.ended) {
        player.events.add(VideoEvent(eventType: VideoEventType.completed));
      }
      player.ended = ended;
    } catch (_) {
      if (!player.retired) {
        player.failed = true;
        player.events.addError(
          PlatformException(
            code: 'system-media',
            message: 'System media decoder failed',
          ),
        );
      }
    } finally {
      player.polling = false;
    }
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      _players[playerId]!.events.stream;

  @override
  Future<void> dispose(int playerId) async {
    final player = _players[playerId];
    if (player == null) return;
    player.retired = true;
    player.timer?.cancel();
    // A failed native retirement remains in the map and can be retried.
    if (playerId >= 0) await _command(playerId, 'dispose');
    _players.remove(playerId);
    unawaited(player.events.close());
  }

  @override
  Future<void> play(int playerId) => _command(playerId, 'play');
  @override
  Future<void> pause(int playerId) => _command(playerId, 'pause');
  @override
  Future<void> setLooping(int playerId, bool looping) =>
      _command(playerId, 'loop', looping);
  @override
  Future<void> setVolume(int playerId, double volume) =>
      _command(playerId, 'volume', volume);
  @override
  Future<void> seekTo(int playerId, Duration position) =>
      _command(playerId, 'seek', position.inMilliseconds);
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) =>
      _command(playerId, 'rate', speed);
  @override
  Future<Duration> getPosition(int playerId) async =>
      Duration(milliseconds: await _call<int>(playerId, 'position') ?? 0);
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setAllowBackgroundPlayback(bool allowBackgroundPlayback) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      Texture(textureId: options.playerId);

  @override
  bool isAudioTrackSupportAvailable() => true;

  Future<List<VideoAudioTrack>> _tracks(int playerId, String method) async {
    final rows = await _call<List<Object?>>(playerId, method) ?? const [];
    return [
      for (final row in rows.take(128))
        if (row is Map && row['id'] is int)
          VideoAudioTrack(
            id: '${row['id']}',
            label: row['title'] as String?,
            language: row['language'] as String?,
            isSelected: row['selected'] == true,
          ),
    ];
  }

  @override
  Future<List<VideoAudioTrack>> getAudioTracks(int playerId) =>
      _tracks(playerId, 'audioTracks');
  @override
  Future<void> selectAudioTrack(int playerId, String trackId) =>
      _command(playerId, 'audioTrack', int.parse(trackId));

  LinuxSystemTextSession? get activeTextSession {
    final player = _players.values
        .where((p) => !p.retired && !p.failed && p.initialized)
        .singleOrNull;
    return player == null ? null : LinuxSystemTextSession._(this, player);
  }
}

class SystemMediaTextTrack {
  const SystemMediaTextTrack({
    required this.id,
    this.label,
    this.language,
    required this.isSelected,
  });
  final String id;
  final String? label, language;
  final bool isSelected;
}

class LinuxSystemTextSession {
  const LinuxSystemTextSession._(this._platform, this._player);
  final LinuxSystemVideoPlayer _platform;
  final _SystemPlayer _player;
  bool get _current =>
      !_player.retired &&
      !_player.failed &&
      identical(_platform._players[_player.id], _player);
  Future<List<SystemMediaTextTrack>> tracks() async {
    if (!_current) return [];
    final values = await _platform._tracks(_player.id, 'textTracks');
    if (!_current) return [];
    return [
      for (final track in values)
        SystemMediaTextTrack(
          id: track.id,
          label: track.label,
          language: track.language,
          isSelected: track.isSelected,
        ),
    ];
  }

  Future<void> select(String? trackId) async {
    if (!_current) throw StateError('System media session retired');
    await _platform._command(
      _player.id,
      'textTrack',
      trackId == null ? -1 : int.parse(trackId),
    );
    if (!_current) throw StateError('System media session retired');
  }
}

class _SystemPlayer {
  _SystemPlayer(this.id);
  final int id;
  final events = StreamController<VideoEvent>();
  Timer? timer;
  bool retired = false,
      polling = false,
      initialized = false,
      failed = false,
      playing = false,
      ended = false;
}
