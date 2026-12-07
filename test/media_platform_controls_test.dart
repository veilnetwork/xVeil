import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:xveil/features/chat/video_player_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';

class _PlatformPlayer extends VideoPlayerPlatform {
  double speed = 1;
  double volume = 1;
  String selected = 'first';
  bool trackSupport = true;
  bool acceptSelection = true;
  bool playing = false;
  bool disposed = false;

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 1;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final controller = StreamController<VideoEvent>.broadcast();
    controller.onListen = () => controller.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 2),
        size: const Size(640, 360),
      ),
    );
    controller.onCancel = () => unawaited(controller.close());
    return controller.stream;
  }

  @override
  Future<void> dispose(int playerId) async {
    disposed = true;
  }

  @override
  Future<void> play(int playerId) async {
    playing = true;
  }

  @override
  Future<void> pause(int playerId) async {
    playing = false;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double value) async {
    volume = value;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double value) async {
    speed = value;
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<Duration> getPosition(int playerId) async =>
      const Duration(seconds: 2);
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const ColoredBox(color: Colors.black);
  @override
  bool isAudioTrackSupportAvailable() => trackSupport;
  @override
  Future<List<VideoAudioTrack>> getAudioTracks(int playerId) async => [
    VideoAudioTrack(
      id: 'first',
      language: 'en',
      label: 'Original',
      isSelected: selected == 'first',
    ),
    VideoAudioTrack(
      id: 'second',
      language: 'ru',
      label: 'Dub',
      isSelected: selected == 'second',
    ),
  ];
  @override
  Future<void> selectAudioTrack(int playerId, String id) async {
    if (acceptSelection) selected = id;
  }
}

void main() {
  testWidgets(
    'platform settings operate real controller APIs and confirm track choice',
    (tester) async {
      final previous = VideoPlayerPlatform.instance;
      final engine = _PlatformPlayer();
      VideoPlayerPlatform.instance = engine;
      VideoPlayerScreen.debugUseNative = false;
      addTearDown(() {
        VideoPlayerPlatform.instance = previous;
        VideoPlayerScreen.debugUseNative = null;
      });
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'test', createIfMissing: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storageProvider.overrideWithValue(storage)],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: VideoPlayerScreen(
              name: 'video.mp4',
              ownerStorage: storage,
              sourcePath: '/fixture/video.mp4',
            ),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(engine.playing, isTrue);
      final l = AppL10n.of(tester.element(find.byType(VideoPlayerScreen)));
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byType(DropdownButton<double>));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('1.5×').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Dub · ru').last);
      await tester.pump(const Duration(milliseconds: 350));
      final volumeSlider = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Slider),
      );
      final rect = tester.getRect(volumeSlider);
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text(l.actionDone));
      await tester.pump(const Duration(milliseconds: 350));
      expect(engine.speed, 1.5);
      expect(engine.volume, closeTo(.5, .1));
      expect(engine.selected, 'second');
      expect(engine.playing, isTrue);

      engine.acceptSelection = false;
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Original · en').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text(l.actionDone));
      await tester.pump(const Duration(milliseconds: 350));
      expect(engine.selected, 'second');
      expect(engine.playing, isTrue);
      expect(find.text(l.mediaPlaybackSettingFailed), findsOneWidget);

      engine.trackSupport = false;
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(DropdownButton<String>), findsNothing);
      await tester.tap(find.text(l.actionCancel));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 10 && !engine.disposed; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(engine.disposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
