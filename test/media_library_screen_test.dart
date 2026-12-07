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
import 'package:xveil/domain/range_source.dart';
import 'package:xveil/features/media/media_library_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/media_library_providers.dart';
import 'package:xveil/state/media_library_repository.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';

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

ProviderContainer _providers(MediaLibraryRepository owner) {
  final container = ProviderContainer(
    overrides: [
      appControllerProvider.overrideWith(_ReadyApp.new),
      mediaLibraryRepositoryProvider.overrideWith(
        (ref) => ref.watch(_selected),
      ),
      storageProvider.overrideWith((ref) => ref.watch(_selected)!.storage),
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
