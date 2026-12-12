import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_win/video_player_win_method_channel.dart';
import 'package:video_player_win/video_player_win_platform_interface.dart';
import 'package:video_player_win/video_player_win_plugin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('video_player_win');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  test(
    'Windows track capability uses verified native selection, not a fake label',
    () async {
      var selected = 1, accept = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'clearAll':
            return null;
          case 'getAudioTracks':
            return [
              for (final id in [1, 2])
                {
                  'id': '$id',
                  'selected': selected == id,
                  'language': id == 1 ? 'en' : 'ru',
                },
            ];
          case 'selectAudioTrack':
            if (!accept) return false;
            selected = (call.arguments as Map)['stream'] as int;
            return true;
        }
        throw PlatformException(code: 'unexpected');
      });
      // Reading the singleton for the first time sends clearAll in debug.
      // Register its handler before that read and drain it within this test.
      final old = VideoPlayerWinPlatform.instance;
      addTearDown(() async {
        VideoPlayerWinPlatform.instance = old;
        await messenger.platformMessagesFinished;
        messenger.setMockMethodCallHandler(channel, null);
      });
      await messenger.platformMessagesFinished;
      VideoPlayerWinPlatform.instance = MethodChannelVideoPlayerWin();
      final player = WindowsVideoPlayer();
      expect(player.isAudioTrackSupportAvailable(), isTrue);
      final tracks = await player.getAudioTracks(42);
      expect(tracks.map((t) => t.language), ['en', 'ru']);
      await player.selectAudioTrack(42, '2');
      expect((await player.getAudioTracks(42)).last.isSelected, isTrue);
      accept = false;
      await expectLater(player.selectAudioTrack(42, '1'), throwsStateError);
      expect((await player.getAudioTracks(42)).last.isSelected, isTrue);
    },
  );
}
