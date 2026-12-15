import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/settings/data_folder_tile.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  testWidgets('opens only the profile directory and handles launcher refusal', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('профиль #1 ');
    addTearDown(() => folder.deleteSync(recursive: true));
    final launched = <Uri>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dataFolderProvider.overrideWithValue(() async => folder)],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: DataFolderTile(
              open: (uri) async {
                launched.add(uri);
                return launched.length == 1;
              },
            ),
          ),
        ),
      ),
    );
    final l = AppL10n.of(tester.element(find.byType(DataFolderTile)));
    for (var i = 0; i < 2; i++) {
      await tester.runAsync(() async {
        await tester.tap(find.text(l.settingsOpenDataFolder));
        for (var j = 0; j < 100 && launched.length <= i; j++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await tester.pumpAndSettle();
      expect(launched[i], folder.absolute.uri);
      expect(
        find.text(l.settingsDataFolderError),
        i == 0 ? findsNothing : findsOneWidget,
      );
    }
  });
}
