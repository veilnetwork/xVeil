import 'dart:typed_data';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/media_library.dart';
import 'package:xveil/domain/media_playback_queue.dart';
import 'package:xveil/features/chat/video_player_screen.dart';
import 'package:xveil/features/media/media_queue_dialog.dart';
import 'package:xveil/state/voice_play_controller.dart';
import 'package:xveil/state/vnote_play_controller.dart';
import 'package:xveil/domain/range_source.dart';
import 'package:xveil/features/media/media_library_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/media_library_providers.dart';
import 'package:xveil/state/media_library_repository.dart';
import 'package:xveil/state/owned_playback.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';
import 'support/music_tag_fixture.dart';
import 'support/webm_test_builder.dart';

class _ReadyApp extends AppController {
  @override
  AppState build() => const AppState(AppPhase.ready);
}

Future<MediaLibraryRepository> _repo(String name, LibraryMediaKind kind) async {
  final storage = FakeHvContainer().storage();
  await storage.open(password: 'test', createIfMissing: true);
  final repo = MediaLibraryRepository(storage);
  await repo.importLocal(
    name: '$name.${kind == LibraryMediaKind.video ? 'mp4' : 'mp3'}',
    source: RangeSource(
      size: 100,
      read: (_, length) async => Uint8List(length),
    ),
  );
  return repo;
}

final _selected = StateProvider<MediaLibraryRepository?>((ref) => null);

ProviderContainer _providers(
  MediaLibraryRepository owner, {
  List<_QueueAudio>? players,
}) {
  final container = ProviderContainer(
    overrides: [
      appControllerProvider.overrideWith(_ReadyApp.new),
      mediaLibraryRepositoryProvider.overrideWith(
        (ref) => ref.watch(_selected),
      ),
      storageProvider.overrideWith((ref) => ref.watch(_selected)!.storage),
      if (players != null) ...[
        voicePlayerFactoryProvider.overrideWithValue((_) async {
          final player = _QueueAudio();
          players.add(player);
          return player;
        }),
        vnoteFramePlayerFactoryProvider.overrideWithValue((_) => null),
      ],
      cloudItemsProvider.overrideWith((ref) async* {
        yield [
          CloudItem(
            id: 'cloud-song',
            kind: CloudItemKind.file,
            name: 'remote.mp3',
            contentId: 'a' * 64,
            size: 1000,
            createdAtMs: 1,
            modifiedAtMs: 1,
            revision: 1,
            deleted: false,
            mime: 'audio/mpeg',
          ),
        ];
      }),
      mediaLibraryChannelsProvider.overrideWith((ref, limit) async* {
        yield LibraryChannelPage([], hasMore: true);
      }),
    ],
  );
  container.read(_selected.notifier).state = owner;
  return container;
}

Widget _host(ProviderContainer container, LibraryMediaKind kind) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: MediaLibraryScreen(kind: kind),
      ),
    );

class _QueueAudio implements VoicePlayer {
  bool disposed = false;
  bool playing = false;
  int position = 0;
  @override
  int get durationMs => 60000;
  @override
  bool get isPlaying => playing;
  @override
  Future<bool> start() async {
    playing = true;
    return true;
  }

  @override
  Future<void> pause() async {
    playing = false;
  }

  @override
  Future<void> resume() async {
    playing = true;
  }

  @override
  Future<void> seekMs(int ms) async {
    position = ms;
  }

  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<int> positionMs() async => position;
  @override
  Future<void> dispose() async {
    disposed = true;
    playing = false;
  }
}

Future<void> _pumpPlayer(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Picker extends FilePickerPlatform {
  _Picker(this.path);
  final String path;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async {
    expect(withData, isFalse);
    expect(allowedExtensions, contains('mp4'));
    return FilePickerResult([
      PlatformFile(name: 'selected.mp4', size: 100, path: path),
    ]);
  }
}

void main() {
  testWidgets('history lists the last played track first after clock rollback', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'test', createIfMissing: true);
    var wall = DateTime.utc(2036);
    final repo = MediaLibraryRepository(storage, wallClock: () => wall);
    final tracks = <LibraryMediaItem>[];
    for (final name in ['first.mp3', 'second.mp3']) {
      tracks.add(await repo.importLocal(name: name, source: RangeSource(
        size: 100,
        read: (_, length) async => Uint8List(length),
      )));
    }
    await repo.recordPlayback(tracks[0], 10, 1000);
    wall = DateTime.utc(2016);
    await repo.recordPlayback(tracks[1], 20, 1000);
    final container = _providers(repo);
    addTearDown(container.dispose);
    await tester.pumpWidget(_host(container, LibraryMediaKind.audio));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
    await tester.tap(find.widgetWithText(ChoiceChip, l.mediaHistory));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('second.mp3')).dy,
      lessThan(tester.getTopLeft(find.text('first.mp3')).dy));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.close();
  });

  testWidgets('music categories use tags and index only held remote tracks', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'test', createIfMissing: true);
    final repo = MediaLibraryRepository(storage);
    for (final track in [
      (title: 'Local Jazz', artist: 'Альфа', genre: 'Jazz'),
      (title: 'Local Rock', artist: 'Beta', genre: 'Rock'),
    ]) {
      final data = taggedMp3(
        title: track.title,
        artist: track.artist,
        genre: track.genre,
      );
      await repo.importLocal(
        name: '${track.artist}.mp3',
        source: RangeSource(
          size: data.length,
          read: (offset, length) async =>
              Uint8List.sublistView(data, offset, offset + length),
        ),
      );
    }
    final remote = taggedMp3(title: 'Cloud Jazz', artist: 'Gamma');
    final remoteBytes = Uint8List(1000)..setRange(0, remote.length, remote);
    await storage.storeFile('a' * 64, remoteBytes, name: 'remote.mp3');
    final container = _providers(repo);
    try {
      await tester.pumpWidget(_host(container, LibraryMediaKind.audio));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
      expect(find.text('Local Jazz'), findsOneWidget);
      expect(find.text('Local Rock'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music-category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('${l.mediaMusicGenre}: Jazz').last);
      await tester.pumpAndSettle();
      expect(find.text('Local Jazz'), findsOneWidget);
      expect(find.text('Local Rock'), findsNothing);
      await tester.tap(find.byTooltip(l.mediaLibrarySettings));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.mediaMusicIndexTags));
      await tester.pumpAndSettle();
      expect(find.text('Cloud Jazz'), findsOneWidget);
      final indexed = await repo.read();
      expect(indexed.musicTags['cloud:cloud-song']?.info.artist, 'Gamma');
      expect(find.text('Local Rock'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await repo.close();
      await storage.close();
    }
  });

  testWidgets('music queue supports next, edit, jump and persisted resume', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'test', createIfMissing: true);
    final repo = MediaLibraryRepository(storage);
    final media = buildTestWebm(
      includeVideo: false,
      includeAudio: true,
      durationTicks: 60000,
      clusterBodies: [
        clusterBody(0, [
          simpleBlock(kTestAudioTrack, 0, [0xf8, 0xff, 0xfe]),
        ]),
      ],
    );
    final items = <LibraryMediaItem>[];
    for (final name in ['01.webm', '02.webm', '03.webm']) {
      items.add(
        await repo.importLocal(
          name: name,
          mime: 'audio/webm',
          source: RangeSource(
            size: media.length,
            read: (offset, length) async =>
                Uint8List.sublistView(media, offset, offset + length),
          ),
        ),
      );
    }
    await repo.savePlaybackOptions(
      LibraryMediaKind.audio,
      const LibraryPlaybackOptions(
        sort: LibrarySort.title,
        repeat: LibraryRepeat.all,
      ),
    );
    final players = <_QueueAudio>[];
    final container = _providers(repo, players: players);
    addTearDown(container.dispose);
    VideoPlayerScreen.debugUseNative = true;
    addTearDown(() => VideoPlayerScreen.debugUseNative = null);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host(container, LibraryMediaKind.audio));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
    await tester.tap(find.widgetWithText(ChoiceChip, l.mediaDevice));
    await tester.pumpAndSettle();
    await tester.tap(find.text('01.webm'));
    await _pumpPlayer(tester);
    expect(
      tester.widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen)).name,
      '01.webm',
    );
    expect(players.single.playing, isTrue);
    await tester.tap(find.byTooltip(l.mediaMinimizeMusic));
    await _pumpPlayer(tester);
    expect(find.byTooltip(l.mediaExpandMusic), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, l.mediaDevice), findsOneWidget);
    expect(players.single.playing, isTrue);
    expect(
      tester
          .widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen))
          .compactMusic,
      isTrue,
    );
    await tester.tap(find.byTooltip(l.mediaNext));
    await _pumpPlayer(tester);
    expect(
      tester.widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen)).name,
      '02.webm',
    );
    expect(players.first.disposed, isTrue);
    expect(players.last.playing, isTrue);
    expect(
      tester
          .widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen))
          .compactMusic,
      isTrue,
    );
    await tester.tap(find.byTooltip(l.mediaExpandMusic));
    await _pumpPlayer(tester);
    expect(players.length, 2);
    expect(players.last.playing, isTrue);

    await tester.tap(find.byTooltip(l.mediaPlaybackSettings));
    await _pumpPlayer(tester);
    await tester.tap(find.text(l.mediaQueue));
    await _pumpPlayer(tester);
    expect(find.byType(MediaQueueDialog), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, '01.webm'),
        matching: find.byTooltip(l.actionRemove),
      ),
    );
    await _pumpPlayer(tester);
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, '03.webm'),
        matching: find.byTooltip(l.mediaPlayNow),
      ),
    );
    await _pumpPlayer(tester);
    expect(
      tester.widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen)).name,
      '03.webm',
    );
    final saved = (await repo.read()).queues[LibraryMediaKind.audio]!;
    expect(saved.currentKey, items[2].key);
    expect(saved.entries.map((e) => e.key), [items[1].key, items[2].key]);
    expect(players.where((p) => p.playing), hasLength(1));

    await tester.tap(find.byTooltip(l.mediaCloseMusic));
    await _pumpPlayer(tester);
    expect(find.text(l.mediaResumeQueue), findsOneWidget);
    await tester.tap(find.text(l.mediaResumeQueue));
    await _pumpPlayer(tester);
    expect(
      tester.widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen)).name,
      '03.webm',
    );
    // End the resumed last item: repeat-all wraps to the first remaining one.
    players.last.position = players.last.durationMs;
    players.last.playing = false;
    await _pumpPlayer(tester);
    expect(
      tester.widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen)).name,
      '02.webm',
    );
    expect(
      (await repo.read()).queues[LibraryMediaKind.audio]!.currentKey,
      items[1].key,
    );
    await tester.tap(find.byTooltip(l.mediaCloseMusic));
    await _pumpPlayer(tester);
    expect(players.every((p) => p.disposed), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('minimized music can switch queues and stops on privacy cover', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'test', createIfMissing: true);
    final repo = MediaLibraryRepository(storage);
    final bytes = buildTestWebm(
      includeVideo: false,
      includeAudio: true,
      durationTicks: 60000,
      clusterBodies: [
        clusterBody(0, [
          simpleBlock(kTestAudioTrack, 0, [0xf8, 0xff, 0xfe]),
        ]),
      ],
    );
    for (final name in ['alpha.webm', 'beta.webm']) {
      await repo.importLocal(
        name: name,
        mime: 'audio/webm',
        source: RangeSource(
          size: bytes.length,
          read: (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
        ),
      );
    }
    final players = <_QueueAudio>[];
    final container = _providers(repo, players: players);
    VideoPlayerScreen.debugUseNative = true;
    addTearDown(() => VideoPlayerScreen.debugUseNative = null);
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    try {
      await tester.pumpWidget(_host(container, LibraryMediaKind.audio));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
      await tester.enterText(find.byType(TextField), 'alpha');
      await tester.pumpAndSettle();
      await tester.tap(find.text('alpha.webm'));
      await _pumpPlayer(tester);
      await tester.tap(find.byTooltip(l.mediaMinimizeMusic));
      await _pumpPlayer(tester);
      expect(players.single.playing, isTrue);
      await tester.enterText(find.byType(TextField), 'beta');
      await tester.pumpAndSettle();
      await tester.tap(find.text('beta.webm'));
      await _pumpPlayer(tester);
      expect(players.first.disposed, isTrue);
      expect(players.last.playing, isTrue);
      expect(
        tester.widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen)).name,
        'beta.webm',
      );
      await tester.tap(find.byTooltip(l.mediaMinimizeMusic));
      await _pumpPlayer(tester);
      container.read(playbackCoordinatorProvider).cover();
      await _pumpPlayer(tester);
      expect(players.every((p) => p.disposed), isTrue);
      expect(find.byType(VideoPlayerScreen), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await repo.close();
      await storage.close();
    }
  });

  testWidgets(
    'background music is opt-in and never survives identity privacy cover',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'test', createIfMissing: true);
      final repo = MediaLibraryRepository(storage);
      final bytes = buildTestWebm(
        includeVideo: false,
        includeAudio: true,
        durationTicks: 60000,
        clusterBodies: [
          clusterBody(0, [
            simpleBlock(kTestAudioTrack, 0, [0xf8, 0xff, 0xfe]),
          ]),
        ],
      );
      final item = await repo.importLocal(
        name: 'music.webm',
        mime: 'audio/webm',
        source: RangeSource(
          size: bytes.length,
          read: (o, n) async => Uint8List.sublistView(bytes, o, o + n),
        ),
      );
      final players = <_QueueAudio>[];
      final container = _providers(repo, players: players);
      VideoPlayerScreen.debugUseNative = true;
      addTearDown(() => VideoPlayerScreen.debugUseNative = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      try {
        await tester.pumpWidget(_host(container, LibraryMediaKind.audio));
        await tester.pumpAndSettle();
        final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
        await tester.tap(find.widgetWithText(ChoiceChip, l.mediaDevice));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(item.key)));
        await _pumpPlayer(tester);
        expect(players.last.playing, isTrue);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _pumpPlayer(tester);
        expect(players.last.playing, isFalse);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pumpPlayer(tester);
        expect(players.last.playing, isTrue);
        await tester.tap(find.byTooltip(l.mediaCloseMusic));
        await _pumpPlayer(tester);
        await repo.savePlaybackOptions(
          LibraryMediaKind.audio,
          const LibraryPlaybackOptions(backgroundMusic: true),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(item.key)));
        await _pumpPlayer(tester);
        expect(
          tester
              .widget<VideoPlayerScreen>(find.byType(VideoPlayerScreen))
              .allowBackgroundMusic,
          isTrue,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _pumpPlayer(tester);
        expect(players.last.playing, isTrue);
        container.read(playbackCoordinatorProvider).cover();
        await _pumpPlayer(tester);
        expect(players.last.disposed, isTrue);
        // Hidden apps need not draw new frames; the privacy claim has already
        // stopped audio. The panel is removed before returning to the UI.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pumpPlayer(tester);
        expect(find.byType(VideoPlayerScreen), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await repo.close();
        await storage.close();
      }
    },
  );

  testWidgets(
    'file picker imports a private copy and narrow layout stays usable',
    (tester) async {
      final repo = await _repo('local', LibraryMediaKind.video);
      final container = _providers(repo);
      addTearDown(container.dispose);
      final dir = Directory.systemTemp.createTempSync('xveil-media-picker-');
      final file = File('${dir.path}/selected.mp4')
        ..writeAsBytesSync(List.filled(100, 7));
      addTearDown(() => dir.deleteSync(recursive: true));
      final previous = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _Picker(file.path);
      addTearDown(() => FilePickerPlatform.instance = previous);
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_host(container, LibraryMediaKind.video));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
      await tester.tap(find.byTooltip(l.mediaImport));
      // Real descriptor I/O completes outside the widget clock; allow both
      // event loops to drain before asserting on the committed catalogue.
      for (
        var i = 0;
        i < 100 && find.text('selected.mp4').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(find.text('selected.mp4'), findsOneWidget);
      final item = (await repo.read()).local.singleWhere(
        (item) => item.title == 'selected.mp4',
      );
      expect(
        await repo.storage.readFileRange(item.contentId!, 0, 100),
        List.filled(100, 7),
      );
      expect(file.existsSync(), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'music presents real sources, filters, favorites and playlist editing',
    (tester) async {
      final repo = await _repo('local', LibraryMediaKind.audio);
      final container = _providers(repo);
      addTearDown(container.dispose);
      await tester.pumpWidget(_host(container, LibraryMediaKind.audio));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
      expect(find.text('local.mp3'), findsOneWidget);
      expect(find.text('remote.mp3'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, l.mediaDevice));
      await tester.pumpAndSettle();
      expect(find.text('local.mp3'), findsOneWidget);
      expect(find.text('remote.mp3'), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, 'local.mp3'),
          matching: find.byWidgetPredicate((w) => w is PopupMenuButton),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.mediaAddFavorite));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, l.mediaFavorites));
      await tester.pumpAndSettle();
      expect(find.text('local.mp3'), findsOneWidget);
      expect((await repo.read()).favorites, hasLength(1));

      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, 'local.mp3'),
          matching: find.byWidgetPredicate((w) => w is PopupMenuButton),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.mediaAddToPlaylist));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.mediaNewPlaylist).last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Road');
      await tester.tap(find.text(l.actionSave));
      await tester.pumpAndSettle();
      expect((await repo.read()).playlists.single.keys, hasLength(1));
      expect(
        find.widgetWithText(DropdownButton<String>, 'Road'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip(l.mediaEditPlaylist));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Travel');
      await tester.tap(find.text(l.actionSave));
      await tester.pumpAndSettle();
      expect((await repo.read()).playlists.single.title, 'Travel');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'identity replacement retires old library and open playlist dialog',
    (tester) async {
      final a = await _repo('first-private', LibraryMediaKind.video);
      final b = await _repo('second-private', LibraryMediaKind.video);
      final p = await a.createPlaylist('first-list', LibraryMediaKind.video);
      final item = (await a.read()).local.single;
      await a.updatePlaylist(p.withKeys([item.key]));
      final container = _providers(a);
      addTearDown(container.dispose);
      await tester.pumpWidget(_host(container, LibraryMediaKind.video));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(MediaLibraryScreen)));
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('first-list').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(l.mediaEditPlaylist));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      container.read(_selected.notifier).state = b;
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('first-private.mp4'), findsNothing);
      expect(find.text('first-list'), findsNothing);
      expect(find.text('second-private.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
