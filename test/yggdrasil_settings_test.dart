import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/features/settings/yggdrasil_settings.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_setting_storage.dart';

void main() {
  test(
    'bundle lookup rejects redirects and missing helpers',
    () async {
      final root = await Directory.systemTemp.createTemp('xv-worker-path-');
      addTearDown(() => root.delete(recursive: true));
      final contents = '${root.path}/xveil.app/Contents';
      final helpers = Directory('$contents/Helpers');
      await helpers.create(recursive: true);
      final path = '${helpers.path}/xveil-yggdrasil';
      final other = File('${root.path}/xveil-yggdrasil');
      await other.create();
      String? lookup() =>
          EmbeddedYggdrasil.workerInBundle('$contents/MacOS/xveil');
      expect(lookup(), isNull);
      await File(path).create();
      expect(lookup(), path);
      await File(path).delete();
      await Link(path).create(other.path);
      expect(lookup(), isNull);
      await Link(path).delete();
      await helpers.delete();
      await Link(helpers.path).create(root.path);
      expect(lookup(), isNull);
      await Link(helpers.path).delete();
    },
    skip: Platform.isWindows,
  );

  test('old system profiles and embedded preferences stay distinct', () async {
    final store = FakeSettingStorage();
    store.settings[yggdrasilSetting] = '1';
    Future<String?> permission() =>
        EmbeddedYggdrasil.systemPermission(store, workerPresent: false);
    expect(
      (await EmbeddedYggdrasil.readMode(store)).embedded,
      EmbeddedYggdrasil.configured,
    );
    expect(await permission(), EmbeddedYggdrasil.configured ? null : '1');
    store.settings[yggdrasilSystemOnlySetting] = '0';
    expect(await permission(), isNull);
    store.settings[yggdrasilSystemOnlySetting] = 'invalid';
    await expectLater(EmbeddedYggdrasil.readMode(store), throwsStateError);
    expect(await permission(), isNull);
  });

  testWidgets('missing worker requires explicit choice before system use', (
    tester,
  ) async {
    final store = FakeSettingStorage();
    store.settings['node.yggdrasil.seed.v1'] = 'existing';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [storageProvider.overrideWithValue(store)],
        child: const MaterialApp(
          locale: Locale('ru'),
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: AppL10n.localizationsDelegates,
          home: Scaffold(body: YggdrasilSettings()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final system = find.text('Использовать системный Yggdrasil');
    expect(system, findsOneWidget);
    expect(find.textContaining('встроенный узел недоступен'), findsOneWidget);
    final power = find.text('Yggdrasil');
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(store.settings[yggdrasilSetting], isNull);
    await tester.tap(system);
    await tester.pumpAndSettle();
    expect(store.settings[yggdrasilSystemOnlySetting], '1');
    expect(store.settings[yggdrasilSetting], isNull);
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(
      await EmbeddedYggdrasil.systemPermission(store, workerPresent: false),
      '1',
    );
    await tester.tap(system);
    await tester.pumpAndSettle();
    expect(store.settings[yggdrasilSystemOnlySetting], '0');
    expect(
      await EmbeddedYggdrasil.systemPermission(store, workerPresent: false),
      isNull,
    );
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(store.settings[yggdrasilSetting], '0');
    expect(store.settings['node.yggdrasil.seed.v1'], 'existing');
  });
}
