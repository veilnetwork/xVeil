import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/whisper_model_store.dart';
import 'package:xveil/data/translation_github_catalog.dart';
import 'package:xveil/features/common/translation_github_sheet.dart';
import 'package:xveil/features/onboarding/first_model_offer.dart';
import 'package:xveil/state/translation_model_controller.dart';
import 'package:xveil/features/common/whisper_model_tile.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/whisper_model_controller.dart';

/// Whether the tile renders and whether tapping it starts a download.
///
/// Written after trying to check this on a live macOS build and failing: the
/// window stops producing frames, so a screenshot proves nothing about what is
/// on screen, and a blind tap proves nothing about what was hit. This is the
/// deterministic version of the same question.
class _ScriptedStore implements WhisperModelStore {
  bool installedNow = false;
  int pendingOnDisk = 0;
  int downloads = 0;
  int removals = 0;
  Completer<WhisperModelDownload>? pending;

  @override
  Future<bool> isInstalled() async => installedNow;

  @override
  Future<File?> installed() async => null;

  @override
  Future<int> pendingBytes() async => pendingOnDisk;

  @override
  Future<void> remove() async {
    removals++;
    installedNow = false;
  }

  @override
  Future<WhisperModelDownload> download({
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
    Uri? from,
  }) {
    downloads++;
    return (pending = Completer<WhisperModelDownload>()).future;
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The download row, named rather than positional.
///
/// This used to be find.byType(ListTile) — fine when the tile had exactly one.
/// It now has two, since the model can also be installed from a .veilaudio
/// file, and `.first` would go on passing if the order were ever swapped while
/// testing the wrong thing.
Finder downloadRow(WidgetTester tester) => find.ancestor(
      of: find.byIcon(Icons.download_outlined),
      matching: find.byType(ListTile),
    );

void main() {
  late _ScriptedStore store;

  testWidgets('first offer leaves both downloads optional on a narrow phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    store = _ScriptedStore();
    var listings = 0;
    await tester.pumpWidget(ProviderScope(overrides: [
      whisperModelStoreProvider.overrideWithValue(store),
      translationModelsRootProvider.overrideWithValue(() async => null),
      translationGithubCatalogProvider.overrideWithValue(TranslationGithubCatalog(fetcher: (_) async {
        listings++;
        return '[]';
      })),
    ],child: MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () => showDialog<void>(context: context, builder: (_) => const FirstModelOffer()),
        child: const Text('open'),
      ))),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Данные и хранилище'), findsOneWidget);
    expect(find.textContaining('57 МБ'), findsOneWidget);
    await tester.tap(find.text('Позже'));
    await tester.pumpAndSettle();
    expect(find.byType(FirstModelOffer), findsNothing);
    expect(listings, 0);
    expect(store.downloads, 0);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byIcon(Icons.translate));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.translate));
    await tester.pumpAndSettle();
    expect(listings, greaterThan(0));
    expect(store.downloads, 0);
  });

  Future<void> pump(WidgetTester tester, {Locale? locale}) async {
    store = _ScriptedStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [whisperModelStoreProvider.overrideWithValue(store)],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          // Explicit, because a widget test defaults to English and a layout
          // claim about Russian then measures the wrong string entirely.
          locale: locale,
          home: const Scaffold(body: WhisperModelTile()),
        ),
      ),
    );
    await tester.pump();
  }

  AppL10n l(WidgetTester tester) =>
      AppL10n.of(tester.element(find.byType(WhisperModelTile)));

  testWidgets('download offer shows size, starts, reports progress and becomes installed', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text(l(tester).voiceModelDownload), findsOneWidget);
    expect(
      find.text(l(tester).voiceModelSize),
      findsOneWidget,
      reason: '57 MB is the thing a person needs to know before tapping',
    );
    // The part a screenshot could never settle.
    await tester.tap(downloadRow(tester));
    await tester.pump();
    expect(store.downloads, 1);
    expect(find.text(l(tester).voiceModelDownloading), findsOneWidget);
    expect(find.text(l(tester).voiceModelDownload), findsNothing);
    store.pending!.complete(const WhisperModelDownload.ok('/tmp/m'));
    await tester.pump();
    await tester.pump();

    expect(find.text(l(tester).voiceModelInstalled), findsOneWidget);
    expect(find.byTooltip(l(tester).voiceModelRemove), findsOneWidget);
    expect(find.text(l(tester).voiceModelDownload), findsNothing);
  });

  testWidgets('remove asks the store and returns to the offer', (tester) async {
    await pump(tester);
    store.installedNow = true;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(WhisperModelTile)),
    );
    await container.read(whisperModelControllerProvider.notifier).refresh();
    await tester.pump();
    expect(find.text(l(tester).voiceModelInstalled), findsOneWidget);

    await tester.tap(find.byTooltip(l(tester).voiceModelRemove));
    await tester.pump();
    await tester.pump();
    expect(store.removals, 1);
    expect(find.text(l(tester).voiceModelDownload), findsOneWidget);
  });

  testWidgets('a failed download says so and stays tappable', (tester) async {
    await pump(tester);
    await tester.tap(downloadRow(tester));
    store.pending!.complete(
      const WhisperModelDownload.failed('server said 503'),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text(l(tester).voiceModelFailed), findsOneWidget);
    await tester.tap(downloadRow(tester));
    await tester.pump();
    expect(store.downloads, 2, reason: 'a retry is one tap away');
  });

  testWidgets(
    'an interrupted attempt offers to CONTINUE, with how far it got',
    (tester) async {
      // Otherwise a person on mobile data reads "download 57 MB" and declines a
      // transfer that is 80% finished.
      await pump(tester);
      store.pendingOnDisk = (WhisperModelStore.expectedBytes * 0.8).round();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(WhisperModelTile)),
      );
      await container.read(whisperModelControllerProvider.notifier).refresh();
      await tester.pump();

      expect(find.text(l(tester).voiceModelResume), findsOneWidget);
      expect(find.text(l(tester).voiceModelResumeAt(80)), findsOneWidget);
      expect(find.text(l(tester).voiceModelDownload), findsNothing);
    },
  );

  testWidgets('with nothing pending it still offers a plain download', (
    tester,
  ) async {
    await pump(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(WhisperModelTile)),
    );
    await container.read(whisperModelControllerProvider.notifier).refresh();
    await tester.pump();

    expect(find.text(l(tester).voiceModelDownload), findsOneWidget);
    expect(find.text(l(tester).voiceModelResume), findsNothing);
  });

  testWidgets('while downloading there is a way to stop', (tester) async {
    // 57 MB on mobile data. Without this the only exit is leaving the app.
    await pump(tester);
    await tester.tap(downloadRow(tester));
    await tester.pump();
    expect(find.text(l(tester).voiceModelCancel), findsOneWidget);

    await tester.tap(find.text(l(tester).voiceModelCancel));
    store.pendingOnDisk = (WhisperModelStore.expectedBytes * 0.4).round();
    store.pending!.complete(const WhisperModelDownload.cancelled());
    await tester.pump();
    await tester.pump();

    // Back to an offer that admits the bytes are still there — not an error.
    expect(find.text(l(tester).voiceModelResume), findsOneWidget);
    expect(find.text(l(tester).voiceModelFailed), findsNothing);
  });

  testWidgets('the installed row fits a narrow phone', (tester) async {
    // Seen on a real device: a long trailing action squeezed the title into a
    // one-word-per-line column ("Модель / распозн / авания / установ / лена").
    // Russian is the wider language here, so it is the one that must fit.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await pump(tester, locale: const Locale('ru'));
    store.installedNow = true;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(WhisperModelTile)),
    );
    await container.read(whisperModelControllerProvider.notifier).refresh();
    await tester.pump();

    final title = tester.renderObject<RenderBox>(
      find.text(l(tester).voiceModelInstalled),
    );
    expect(
      title.size.height,
      lessThan(80),
      reason: 'a title taller than two lines means it is being crushed',
    );
    expect(tester.takeException(), isNull);
  });
}
