// VideoPlayerScreen platform fork: the SAME screen drives video_player on the
// mainstream platforms and the native brick pair on Linux. The native branch
// is forced via debugUseNative and driven with the vnote-style fakes; controls
// (play/pause + scrubber) are asserted, plus the honest unsupported-format
// message for what the codec-stripped native layer cannot decode.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/range_source.dart';
import 'package:xveil/domain/media_subtitles.dart';
import 'package:xveil/features/chat/video_player_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/owned_playback.dart';
import 'package:xveil/state/vnote_play_controller.dart';
import 'package:xveil/state/voice_play_controller.dart';

import 'support/fake_hv_container.dart';
import 'support/webm_test_builder.dart';

class _FakeFrames implements VnoteFramePlayer {
  bool disposed = false;
  @override
  int get durationMs => 240;
  @override
  Uint8List? audio() => null;
  @override
  VeilVideoFrame? frameAt(int ms) =>
      VeilVideoFrame(rgba: Uint8List(2 * 2 * 4), width: 2, height: 2);
  @override
  void dispose() => disposed = true;
}

class _MemoryVideo implements Storage {
  _MemoryVideo(this.bytes, {this.firstRead});

  final Uint8List? bytes;
  final Future<void>? firstRead;
  int reads = 0;
  int sizeQueries = 0;

  @override
  Future<int?> fileSize(String fileId) async {
    sizeQueries++;
    return bytes?.length;
  }

  @override
  Future<Uint8List?> readFileRange(
    String fileId,
    int offset,
    int length,
  ) async {
    if (++reads == 1) await firstRead;
    return Uint8List.sublistView(bytes!, offset, offset + length);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _videoRoute(ProviderContainer providers, Storage owner) =>
    UncontrolledProviderScope(
      container: providers,
      child: MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: VideoPlayerScreen(
          fileKey: 'vid',
          name: 'clip.webm',
          ownerStorage: owner,
        ),
      ),
    );

Future<Widget> _host(
  Uint8List blob, {
  int initialPositionMs = 0,
  void Function(int, int)? onProgress,
  VoidCallback? onCompleted,
  List<MediaSubtitleTrack> subtitleTracks = const [],
  List<MediaSubtitleOption> subtitleOptions = const [],
}) async {
  final storage = FakeHvContainer().storage();
  await storage.open(password: 'pw', createIfMissing: true);
  await storage.storeFile('vid', blob, name: 'clip.webm');
  return ProviderScope(
    overrides: [
      singleSpaceStorageProvider.overrideWithValue(storage),
      vnoteFramePlayerFactoryProvider.overrideWithValue((_) => _FakeFrames()),
      voicePlayerFactoryProvider.overrideWithValue((_) async => null),
    ],
    child: MaterialApp(
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: VideoPlayerScreen(
        fileKey: 'vid',
        name: 'clip.webm',
        ownerStorage: storage,
        initialPositionMs: initialPositionMs,
        onProgress: onProgress,
        onCompleted: onCompleted,
        subtitleTracks: subtitleTracks,
        subtitleOptions: subtitleOptions,
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  // The native player runs a periodic poll — pumpAndSettle would never settle.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUp(() => VideoPlayerScreen.debugUseNative = true);
  tearDown(() => VideoPlayerScreen.debugUseNative = null);

  testWidgets('native branch: surface, scrubber and transport controls', (
    tester,
  ) async {
    // A long container duration: the silent-playback clock is a REAL
    // Stopwatch, so a 240 ms clip can reach its end before the assertions
    // run on a slow machine and the pause affordance would already be gone.
    final host = await _host(
      buildStandardWebm(frameCount: 6, keyEvery: 3, durationTicks: 60000),
    );
    await tester.pumpWidget(host);
    await _settle(tester);

    expect(find.byKey(const ValueKey('native-video-surface')), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    // Autoplaying → the pause affordance is up.
    expect(find.byIcon(Icons.pause), findsOneWidget);
    expect(find.textContaining('/ 01:00'), findsOneWidget);

    // Tap the surface: pause.
    await tester.tap(find.byKey(const ValueKey('native-video-surface')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);

    // The transport button resumes.
    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byIcon(Icons.pause), findsOneWidget);

    await tester.pumpWidget(const SizedBox()); // unmount → dispose the player
  });

  testWidgets('a silent clip runs to its end and offers replay', (
    tester,
  ) async {
    final host = await _host(buildStandardWebm(frameCount: 6, keyEvery: 3));
    await tester.pumpWidget(host);
    await _settle(tester);
    // The silent clock is a REAL Stopwatch — let wall time cross the 240 ms
    // end, then pump so the poll tick observes it.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 450)),
    );
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byIcon(Icons.replay), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('library resume is applied before reporting a playback mark', (
    tester,
  ) async {
    final positions = <int>[];
    final host = await _host(
      buildStandardWebm(frameCount: 6, keyEvery: 3, durationTicks: 60000),
      initialPositionMs: 30000,
      onProgress: (position, duration) {
        expect(duration, 60000);
        positions.add(position);
      },
    );
    await tester.pumpWidget(host);
    await _settle(tester);
    expect(positions, isNotEmpty);
    expect(positions.every((p) => p >= 30000), isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('completion reports the end once and notifies the queue once', (
    tester,
  ) async {
    var completed = 0;
    final marks = <(int, int)>[];
    final host = await _host(
      buildStandardWebm(frameCount: 6, keyEvery: 3),
      onProgress: (position, duration) => marks.add((position, duration)),
      onCompleted: () => completed++,
    );
    await tester.pumpWidget(host);
    await _settle(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 450)),
    );
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    expect(completed, 1);
    expect(marks.last.$1, marks.last.$2);
    await tester.pumpWidget(const SizedBox());
    expect(completed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'advanced native controls change rate and render chosen captions',
    (tester) async {
      final host = await _host(
        buildStandardWebm(frameCount: 6, keyEvery: 3, durationTicks: 60000),
        subtitleTracks: [
          MediaSubtitleTrack(
            label: 'English.srt',
            cues: const [MediaSubtitleCue(0, 60000, 'Selected subtitle')],
          ),
        ],
      );
      await tester.pumpWidget(host);
      await _settle(tester);
      final l = AppL10n.of(tester.element(find.byType(VideoPlayerScreen)));
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byType(DropdownButton<double>));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('1.5×').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byType(DropdownButton<int>));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('English.srt').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text(l.actionDone));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Selected subtitle'), findsOneWidget);
      await tester.tap(find.byTooltip(l.mediaFullView));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(AppBar), findsNothing);
      expect(find.byTooltip(l.mediaExitFullView), findsOneWidget);
      await tester.tap(find.byTooltip(l.mediaExitFullView));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(AppBar), findsOneWidget);
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        tester
            .widget<DropdownButton<double>>(find.byType(DropdownButton<double>))
            .value,
        1.5,
      );
      await tester.tap(find.text(l.actionCancel));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deferred subtitle selection is cancelled when the player retires',
    (tester) async {
      final delayed = Completer<MediaSubtitleTrack?>();
      final cancellation = Completer<void>();
      var loads = 0;
      final host = await _host(
        buildStandardWebm(frameCount: 6, keyEvery: 3, durationTicks: 60000),
        subtitleOptions: [
          MediaSubtitleOption(
            label: 'Remote.srt',
            load: (cancelled) {
              loads++;
              unawaited(cancelled.then((_) => cancellation.complete()));
              return delayed.future;
            },
          ),
        ],
      );
      await tester.pumpWidget(host);
      await _settle(tester);
      final l = AppL10n.of(tester.element(find.byType(VideoPlayerScreen)));
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byType(DropdownButton<int>));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Remote.srt').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text(l.actionDone));
      await tester.pump(const Duration(milliseconds: 350));
      expect(loads, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(cancellation.isCompleted, isTrue);
      delayed.complete(
        MediaSubtitleTrack(
          label: 'Remote.srt',
          cues: const [MediaSubtitleCue(0, 60000, 'Retired caption')],
        ),
      );
      await tester.pump();
      expect(find.text('Retired caption'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'playlist completion is deferred while playback settings are open',
    (tester) async {
      var completed = 0;
      final host = await _host(
        buildStandardWebm(frameCount: 6, keyEvery: 3, durationTicks: 1200),
        onCompleted: () => completed++,
      );
      await tester.pumpWidget(host);
      await _settle(tester);
      final l = AppL10n.of(tester.element(find.byType(VideoPlayerScreen)));
      await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1400)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(completed, 0);
      await tester.tap(find.text(l.actionCancel));
      await tester.pump(const Duration(milliseconds: 350));
      expect(completed, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('switching identity retires a video that is already playing', (
    tester,
  ) async {
    final a = _MemoryVideo(
      buildStandardWebm(frameCount: 6, keyEvery: 3, durationTicks: 60000),
    );
    var active = a;
    final frames = <_FakeFrames>[];
    final providers = ProviderContainer(
      overrides: [
        storageProvider.overrideWith((_) => active),
        vnoteFramePlayerFactoryProvider.overrideWithValue((_) {
          final player = _FakeFrames();
          frames.add(player);
          return player;
        }),
        voicePlayerFactoryProvider.overrideWithValue((_) async => null),
      ],
    );
    addTearDown(providers.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: providers,
        child: MaterialApp(
          navigatorKey: navigator,
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: const Scaffold(body: Text('Conversation')),
        ),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => VideoPlayerScreen(
            fileKey: 'vid',
            name: 'clip.webm',
            ownerStorage: a,
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('native-video-surface')), findsOneWidget);
    expect(find.byIcon(Icons.pause), findsOneWidget);

    active = _MemoryVideo(null);
    providers.invalidate(storageProvider);
    await _settle(tester);
    final surfaceRetired = find
        .byKey(const ValueKey('native-video-surface'))
        .evaluate()
        .isEmpty;
    final enginesDisposed = frames.every((frame) => frame.disposed);
    final titleRetired = find.text('clip.webm').evaluate().isEmpty;
    final viewerClosed = !navigator.currentState!.canPop();

    active = a;
    providers.invalidate(storageProvider);
    await _settle(tester);
    final reopened = find
        .byKey(const ValueKey('native-video-surface'))
        .evaluate()
        .isNotEmpty;
    await tester.pumpWidget(const SizedBox());

    expect(surfaceRetired, isTrue);
    expect(enginesDisposed, isTrue);
    expect(titleRetired, isTrue);
    expect(viewerClosed, isTrue);
    expect(reopened, isFalse);
  });

  testWidgets('a retired video requests no more ranges from storage', (
    tester,
  ) async {
    final release = Completer<void>();
    final a = _MemoryVideo(
      Uint8List(kRangeChunkBytes + 1),
      firstRead: release.future,
    );
    var active = a;
    final providers = ProviderContainer(
      overrides: [storageProvider.overrideWith((_) => active)],
    );
    addTearDown(providers.dispose);
    await tester.pumpWidget(_videoRoute(providers, a));
    await _settle(tester);
    expect(a.reads, 1);

    active = _MemoryVideo(null);
    providers.invalidate(storageProvider);
    await tester.pump();
    release.complete();
    await _settle(tester);
    await tester.pumpWidget(const SizedBox());
    expect(a.reads, 1);
  });

  testWidgets('a lost source read becomes a visible playback error', (
    tester,
  ) async {
    final release = Completer<void>();
    final storage = _MemoryVideo(
      Uint8List(kRangeChunkBytes + 1),
      firstRead: release.future,
    );
    final providers = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(storage)],
    );
    addTearDown(providers.dispose);
    await tester.pumpWidget(_videoRoute(providers, storage));
    await _settle(tester);
    expect(storage.reads, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(PlaybackAttempt.deadline);
    await tester.pump();
    expect(find.text('Could not play this video'), findsOneWidget);
    release.complete();
    await tester.pump();
    expect(storage.reads, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a late viewer does not read the new identity’s storage', (
    tester,
  ) async {
    final owner = _MemoryVideo(Uint8List(20));
    final active = _MemoryVideo(Uint8List(20));
    final providers = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(active)],
    );
    addTearDown(providers.dispose);
    await tester.pumpWidget(_videoRoute(providers, owner));
    await _settle(tester);
    expect(find.text('clip.webm'), findsNothing);
    expect(active.sizeQueries, 0);
    expect(owner.sizeQueries, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unsupported bytes show the honest Linux codec message', (
    tester,
  ) async {
    final host = await _host(Uint8List.fromList(List.filled(80, 3)));
    await tester.pumpWidget(host);
    await _settle(tester);
    expect(
      find.text(
        "The built-in decoder cannot play this format. On Linux, system GStreamer codecs can enable additional formats.",
      ),
      findsOneWidget,
    );
    expect(find.byType(Slider), findsNothing);
  });

  testWidgets('the plugin branch stays the default off-Linux', (tester) async {
    VideoPlayerScreen.debugUseNative = false;
    final host = await _host(buildStandardWebm(frameCount: 6, keyEvery: 3));
    await tester.pumpWidget(host);
    // The loopback server is real IO — let it run outside the fake clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    // No video_player implementation under flutter_test → the generic error
    // state, never the native surface (proves the fork boundary).
    expect(find.text('Could not play this video'), findsOneWidget);
    expect(find.byKey(const ValueKey('native-video-surface')), findsNothing);
  });

  test('engine pick routes WebM to the native layer off-Android', () {
    bool pick(String name, {bool linux = false, bool android = false}) =>
        VideoPlayerScreen.prefersNativeEngine(
          name: name,
          isLinux: linux,
          isAndroid: android,
        );
    // Linux is always native (no plugin exists there at all).
    expect(pick('movie.mp4', linux: true), isTrue);
    // Apple/Windows: AVFoundation/WMF cannot decode VP8 — WebM/MKV go native,
    // OS-native containers stay on the plugin.
    expect(pick('clip.webm'), isTrue);
    expect(pick('CLIP.MKV'), isTrue);
    expect(pick('movie.mp4'), isFalse);
    // Android ExoPlayer decodes WebM natively — plugin everywhere.
    expect(pick('clip.webm', android: true), isFalse);
    // The test override wins over any platform reasoning.
    expect(
      VideoPlayerScreen.prefersNativeEngine(
        name: 'clip.webm',
        isLinux: false,
        isAndroid: false,
        override: false,
      ),
      isFalse,
    );
  });
}
