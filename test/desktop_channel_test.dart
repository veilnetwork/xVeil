import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/settings/desktop_update_tile.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/desktop_updates.dart';
import 'package:xveil/data/update/install_prefs.dart';

class _Fake extends DesktopUpdates {
  bool safe = false;
  int restarts = 0;
  @override
  DesktopPhase build() {
    version = '1.2.3';
    return DesktopPhase.downloaded;
  }

  @override
  bool get eligible => true;
  @override
  bool get safeToRestart => safe;
  @override
  Future<void> restart() async {
    restarts++;
  }
}

void main() {
  testWidgets(
    'ready update waits for a click even after 30 seconds and defers while busy',
    (tester) async {
      final updates = _Fake();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [desktopUpdates.overrideWith(() => updates)],
          child: const MaterialApp(
            locale: Locale('ru'),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(body: DesktopUpdateButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.text('Обновить · 1.2.3');
      expect(button, findsOneWidget);
      await tester.pump(const Duration(minutes: 1));
      expect(updates.restarts, 0);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(updates.restarts, 0);
      expect(find.textContaining('звонки'), findsOneWidget);
      updates.safe = true;
      await tester.tap(button);
      await tester.pump();
      expect(updates.restarts, 1);
    },
  );
  test(
    'desktop respects previous opt out and peer discovery needs separate consent',
    () {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = InstallUpdatePrefs.pathIn(dir.path);
      final prefs = InstallUpdatePrefs(path);
      expect(prefs.desktopAutomatic, true);
      expect(prefs.discoverUpdateMirrors, false);
      File(path).writeAsStringSync('{"other":17,"enabled":false}');
      expect(prefs.desktopAutomatic, false);
      expect(prefs.configureDesktop(dht: true, automatic: true), isTrue);
      expect(InstallUpdatePrefs(path).discoverUpdateMirrors, isTrue);
      expect(prefs.desktopAutomatic, isTrue);
      expect(prefs.configureDesktop(dht: false, automatic: false), isTrue);
      expect(jsonDecode(File(path).readAsStringSync())['other'], 17);
      File(path).writeAsStringSync('{');
      expect(prefs.desktopAutomatic, isFalse);
      expect(prefs.discoverUpdateMirrors, isFalse);
    },
  );
}
