import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart' as controller;
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:xveil/state/linux_system_video_player.dart';

String get _uri => 'http://127.0.0.1:18111/m/${'a' * 32}';
VideoCreationOptions _options(String uri) => VideoCreationOptions(
  dataSource: DataSource(sourceType: DataSourceType.network, uri: uri),
  viewType: VideoViewType.textureView,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/xveil/system_media');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('only owned loopback media reaches the system decoder', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return 13;
    });
    final platform = LinuxSystemVideoPlayer(channel: channel);
    for (final uri in [
      'https://example.com/m/${'a' * 32}',
      'http://127.0.0.1:18111/other',
      'http://127.0.0.1:18111/m/${'a' * 32}?q=x',
    ]) {
      await expectLater(
        platform.createWithOptions(_options(uri)),
        throwsFormatException,
      );
    }
    expect(calls, 0);
  });

  test(
    'actual protocol reports initialization, track changes and retirement',
    () async {
      var audio = 0, text = -1, disposed = false, playing = false;
      var pollCount = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        switch (call.method) {
          case 'create':
            expect(args['uri'], _uri);
            return 23;
          case 'poll':
            pollCount++;
            return {
              'ready': true,
              'duration': 8000,
              'position': 1000,
              'width': 320,
              'height': 240,
              'playing': playing,
              'ended': false,
              'error': false,
            };
          case 'audioTracks':
            return [
              for (var i = 0; i < 2; i++)
                {
                  'id': i,
                  'selected': audio == i,
                  'language': i == 0 ? 'en' : 'ru',
                },
            ];
          case 'textTracks':
            return [
              {'id': 0, 'selected': text == 0, 'title': 'Captions'},
            ];
          case 'audioTrack':
            audio = args['value'] as int;
            return true;
          case 'textTrack':
            text = args['value'] as int;
            return true;
          case 'play':
            playing = true;
            return true;
          case 'dispose':
            disposed = true;
            return true;
          default:
            return true;
        }
      });
      final platform = LinuxSystemVideoPlayer(channel: channel);
      final id = (await platform.createWithOptions(_options(_uri)))!;
      final initialized = Completer<VideoEvent>();
      final sub = platform.videoEventsFor(id).listen((event) {
        if (event.eventType == VideoEventType.initialized &&
            !initialized.isCompleted) {
          initialized.complete(event);
        }
      });
      expect((await initialized.future).duration, const Duration(seconds: 8));
      expect((await platform.getAudioTracks(id)).length, 2);
      await platform.selectAudioTrack(id, '1');
      expect((await platform.getAudioTracks(id)).last.isSelected, isTrue);
      final session = platform.activeTextSession!;
      expect((await session.tracks()).single.isSelected, isFalse);
      await session.select('0');
      expect((await session.tracks()).single.isSelected, isTrue);
      await platform.play(id);
      await platform.dispose(id);
      expect(disposed, isTrue);
      expect(platform.activeTextSession, isNull);
      expect(await session.tracks(), isEmpty);
      await expectLater(session.select('0'), throwsStateError);
      final before = pollCount;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(pollCount, before);
      await sub.cancel();
    },
  );

  test('native create refusal leaves controller disposal finite', () async {
    final old = VideoPlayerPlatform.instance;
    addTearDown(() => VideoPlayerPlatform.instance = old);
    var nativeDispose = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') {
        throw PlatformException(code: 'system-media');
      }
      if (call.method == 'dispose') nativeDispose++;
      return true;
    });
    VideoPlayerPlatform.instance = LinuxSystemVideoPlayer(channel: channel);
    final player = controller.VideoPlayerController.networkUrl(Uri.parse(_uri));
    await expectLater(
      player.initialize().timeout(const Duration(seconds: 2)),
      throwsA(isA<PlatformException>()),
    );
    await player.dispose().timeout(const Duration(seconds: 2));
    expect(nativeDispose, 0);
  });
}
