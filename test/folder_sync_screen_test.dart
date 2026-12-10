@TestOn('!windows')
library;

import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/posix_file_facts.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/storage/folder_sync_store.dart';
import 'package:xveil/domain/folder_sync.dart';
import 'package:xveil/features/storage/folder_sync_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/state/folder_sync_controller.dart';

/// A Storage that only remembers files — everything else a caller reaches for
/// hits noSuchMethod and fails loudly rather than returning a quiet default.
/// Same fake as the root-gate test, for the same reason.
class _FileOnlyStorage implements Storage {
  final files = <String, Uint8List>{};

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    files[fileId] = bytes;
  }

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async =>
      files[fileId];

  @override
  Future<int?> fileSize(String fileId) async => files[fileId]?.length;

  @override
  Future<bool> hasFile(String fileId) async => files.containsKey(fileId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _mode0777 = 0x1FF;
const _mode0755 = 0x1ED;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Directory tempRoot(String prefix) {
    final dir = Directory.systemTemp.createTempSync(prefix);
    // MADE private, not assumed private — the same reason as the root-gate
    // test beside it. The gate walks every step above the root and refuses a
    // group-writable one, and `createTempSync` comes out 0775 on a machine
    // whose umask is 002, so the screen would be showing a refusal that
    // belongs to the machine. Measured on an aarch64 Linux box.
    if (!Platform.isWindows) {
      posixChmod(dir.path, 0x1C0); // 0700
    }
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    return dir;
  }

  /// Mounts the screen with the picker answering [path].
  ///
  /// The widget tests run the same root inspection inline on the test clock.
  /// The production controller runs it in a worker isolate.
  Future<AppL10n> pumpScreen(WidgetTester tester, String path) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderSyncAdmissionProvider.overrideWithValue(true),
          storageProvider.overrideWith((ref) => _FileOnlyStorage()),
          folderSyncRootInspectorProvider.overrideWithValue(inspectFolderSyncRootNow),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: FolderSyncScreen(pickDirectory: () async => path),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return AppL10n.of(tester.element(find.byType(FolderSyncScreen)));
  }

  // A refused folder used to look exactly like a tap that did nothing: the
  // reason came back from `addPair` and was dropped on the floor. What people
  // learn from a button that does nothing is that the app is broken — so they
  // stop trusting the mirror, or they go looking for a folder that "works",
  // which here means one they were being protected from.
  testWidgets('stop an unreadable pair without discarding its history', (tester) async {
    final storage = _FileOnlyStorage();
    final store = FolderSyncStore(storage);
    await store.savePairs(const [FolderSyncPair(id: 'bad', localPath: '/fixture')]);
    final raw = Uint8List.fromList([0xff]);
    const key = 'foldersync.state.v1:bad';
    await storage.storeFile(key, raw);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        folderSyncAdmissionProvider.overrideWithValue(true),
        storageProvider.overrideWithValue(storage),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: FolderSyncScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(FolderSyncScreen)));
    expect(find.text(l.folderSyncHistoryUnreadable), findsOneWidget);
    await tester.tap(find.byTooltip(l.folderSyncRemove));
    await tester.pumpAndSettle();
    expect(find.text(l.folderSyncStopUnreadable), findsOneWidget);
    await tester.tap(find.text(l.actionCancel));
    await tester.pumpAndSettle();
    expect((await store.pairs()).single.id, 'bad');
    await tester.tap(find.byTooltip(l.folderSyncRemove));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l.folderSyncRemove));
    await tester.pumpAndSettle();
    expect(await store.pairs(), isEmpty);
    expect(await storage.loadFile(key), raw);
    expect(find.text(l.folderSyncEmpty), findsOneWidget);
  });

  testWidgets('unreadable registry is not empty and retry restores valid pairs',
      (tester) async {
    final storage = _FileOnlyStorage();
    await storage.storeFile('foldersync.pairs.v1', Uint8List.fromList([0xff]));
    var pickerCalls = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        folderSyncAdmissionProvider.overrideWithValue(true),
        storageProvider.overrideWithValue(storage),
      ],
      child: MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: FolderSyncScreen(pickDirectory: () async {
          pickerCalls++;
          return null;
        }),
      ),
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(FolderSyncScreen)));
    expect(find.text(l.folderSyncRegistryUnreadable), findsOneWidget);
    expect(find.text(l.folderSyncEmpty), findsNothing);
    expect(tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton)).onPressed, isNull);
    expect(pickerCalls, 0);
    await FolderSyncStore(storage).savePairs(const [
      FolderSyncPair(id: 'good', localPath: '/fixture-good'),
      FolderSyncPair(id: 'bad', localPath: '/fixture-bad'),
    ]);
    await storage.storeFile('foldersync.state.v1:bad',
        Uint8List.fromList(utf8.encode('invalid')));
    await tester.tap(find.text(l.startupRetry));
    await tester.pumpAndSettle();
    expect(find.text(l.folderSyncRegistryUnreadable), findsNothing);
    expect(find.text('/fixture-good'), findsOneWidget);
    expect(find.text('/fixture-bad'), findsOneWidget);
    expect(find.text(l.folderSyncHistoryUnreadable), findsOneWidget);
    expect(find.text(l.folderSyncEmpty), findsNothing);
    await FolderSyncStore(storage).saveState('bad', FolderSyncState.empty);
    final controller = ProviderScope.containerOf(
      tester.element(find.byType(FolderSyncScreen)),
    ).read(folderSyncControllerProvider.notifier);
    final reload = controller.reload();
    await tester.runAsync(() async => reload);
    await tester.pumpAndSettle();
    expect(find.text(l.folderSyncHistoryUnreadable), findsNothing);
  });

  testWidgets('a folder another account can write to says WHY it was refused',
      (tester) async {
    final tmp = tempRoot('xveil_sync_screen_open');
    final parent = Directory('${tmp.path}/open')..createSync();
    final root = Directory('${parent.path}/mirror')..createSync();
    expect(posixChmod(root.path, _mode0755), 0);
    expect(posixChmod(parent.path, _mode0777), 0);

    final l = await pumpScreen(tester, root.path);
    await tester.tap(find.widgetWithText(FloatingActionButton, l.folderSyncAdd));
    await tester.pumpAndSettle();

    expect(
      find.text(l.folderSyncNotAddedTitle),
      findsOneWidget,
      reason: 'a refusal nobody is told about is indistinguishable from a bug',
    );
    // The reason itself, on screen — not a paraphrase. It names the step in
    // the chain that is actually open, which is the one part a person cannot
    // guess, and it says what the danger is rather than "refused".
    final shown = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data ?? '')
        .join('\n');
    expect(
      shown,
      contains(parent.path),
      reason: 'the message must name the folder that is actually open',
    );
    expect(
      shown,
      contains('could be redirected somewhere else'),
      reason: 'a person cannot act on the word "refused"',
    );
    // GUARD — stays green with the fix removed. Here to pin that showing the
    // reason did not also quietly configure the pair.
    expect(find.text(root.path), findsNothing);
  });

  testWidgets('the REASON is translated too, not just the frame around it',
      (tester) async {
    // The refusal came back from the controller as an English sentence and was
    // dropped straight into `folderSyncNotAdded`, which IS translated. So a
    // Russian reader got a Russian frame wrapped around an English middle —
    // and the middle is the only part that names the danger and the folder.
    // Nothing catches that shape on its own: every string involved is in the
    // ARB, and the gate that watches for keys with no call site sees a call
    // site. It only shows up by reading the screen in another language, which
    // is what this does.
    final tmp = tempRoot('xveil_sync_screen_ru');
    final parent = Directory('${tmp.path}/open')..createSync();
    final root = Directory('${parent.path}/mirror')..createSync();
    expect(posixChmod(root.path, _mode0755), 0);
    expect(posixChmod(parent.path, _mode0777), 0);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderSyncAdmissionProvider.overrideWithValue(true),
          storageProvider.overrideWith((ref) => _FileOnlyStorage()),
          folderSyncRootInspectorProvider.overrideWithValue(inspectFolderSyncRootNow),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: FolderSyncScreen(pickDirectory: () async => root.path),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(FolderSyncScreen)));

    await tester.tap(find.widgetWithText(FloatingActionButton, l.folderSyncAdd));
    await tester.pumpAndSettle();

    final shown = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data ?? '')
        .join('\n');

    // Taken from the ARB rather than typed out here, so this asserts that the
    // shipped Russian string is what reached the screen and not that some
    // Russian did. The path is dropped from the comparison because the walk
    // reports the RESOLVED step (`/private/var/…` on macOS), which is checked
    // on its own below.
    // A SENTINEL for the path, not the path itself: the walk reports the
    // RESOLVED step, which is not the string the fixture built. What is
    // compared is the translated remainder; the path is checked below.
    const cut = '<<path>>';
    final reasonTail = l.folderSyncRefusedWritable(cut).split(cut).last;
    expect(
      shown,
      contains(reasonTail),
      reason: 'the reason has to be in the same language as the sentence '
          'it is a part of',
    );
    // THE assertion the fix exists for: not one word of the English reason may
    // survive into a Russian sentence.
    expect(
      shown,
      isNot(contains('can be written by other accounts')),
      reason: 'an English middle inside a Russian frame reads as a broken app',
    );
    // GUARD — stays green with the fix removed. The folder is still named,
    // because a translated sentence that lost the path is no better.
    expect(shown, contains(parent.path));
  });

  testWidgets('a shared folder requires confirmation before adding a pair', (
    tester,
  ) async {
    final tmp = tempRoot('xveil_sync_screen_consent');
    final root = Directory('${tmp.path}/mirror')..createSync();
    expect(posixChmod(root.path, _mode0777), 0);
    final l = await pumpScreen(tester, root.path);
    final add = find.widgetWithText(FloatingActionButton, l.folderSyncAdd);

    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text(l.folderSyncAclRisk), findsOneWidget);
    expect(find.textContaining(l.startupAclWrite), findsWidgets);
    await tester.tap(find.text(l.actionCancel));
    await tester.pumpAndSettle();
    expect(find.text(l.folderSyncEmpty), findsOneWidget);

    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.folderSyncAclAccept));
    await tester.pumpAndSettle();
    expect(find.text(root.path), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('an overlapping folder is refused through the SAME path',
      (tester) async {
    // The second reason `addPair` can give. It travels the same way and must
    // arrive the same way — a screen that surfaces one refusal and swallows
    // the other is only half-wired.
    final tmp = tempRoot('xveil_sync_screen_overlap');
    final root = Directory('${tmp.path}/mirror')..createSync();
    expect(posixChmod(root.path, 0x1C0), 0);
    final nested = Directory('${root.path}/inside')..createSync();
    expect(posixChmod(nested.path, 0x1C0), 0);

    // First add succeeds and closes nothing; the second overlaps it.
    late String picked;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderSyncAdmissionProvider.overrideWithValue(true),
          storageProvider.overrideWith((ref) => _FileOnlyStorage()),
          folderSyncRootInspectorProvider.overrideWithValue(inspectFolderSyncRootNow),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: FolderSyncScreen(pickDirectory: () async => picked),
        ),
      ),
    );
    picked = root.path;
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(FolderSyncScreen)));

    await tester.tap(find.widgetWithText(FloatingActionButton, l.folderSyncAdd));
    await tester.pumpAndSettle();
    expect(
      find.text(l.folderSyncNotAddedTitle),
      findsNothing,
      reason: 'a folder that IS accepted must not be reported as refused',
    );
    expect(find.text(root.path), findsOneWidget, reason: 'it was configured');

    picked = nested.path;
    await tester.tap(find.widgetWithText(FloatingActionButton, l.folderSyncAdd));
    await tester.pumpAndSettle();

    expect(find.text(l.folderSyncNotAddedTitle), findsOneWidget);
    final shown = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data ?? '')
        .join('\n');
    expect(shown, contains('overlaps a folder that is already synced'));

    // Dismissing leaves the one good pair and nothing else.
    await tester.tap(find.widgetWithText(TextButton, l.actionDone));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(nested.path), findsNothing);

    final second = Directory('${tmp.path}/another')..createSync();
    expect(posixChmod(second.path, 0x1C0), 0);
    picked = second.path;
    await tester.tap(find.widgetWithText(FloatingActionButton, l.folderSyncAdd));
    await tester.pumpAndSettle();
    final pairs = ProviderScope.containerOf(
      tester.element(find.byType(FolderSyncScreen)),
    ).read(folderSyncControllerProvider);
    expect(pairs.map((view) => view.pair.localPath).toSet(),
      {root.path, second.path});
    final ids = pairs.map((view) => view.pair.id).toSet();
    expect(ids, hasLength(2));
    for (final id in ids) {
      expect(id, matches(RegExp(r'^pair-[0-9a-f-]{36}$')));
    }
  });
}
