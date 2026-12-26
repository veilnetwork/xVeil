import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/features/settings/yggdrasil_settings.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/p2p_policy_controller.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/domain/p2p_policy.dart';

import 'support/fake_setting_storage.dart';

void main() {
  test('Linux only accepts the executable bundled alongside xveil', () async {
    final root = await Directory.systemTemp.createTemp('xv-linux-worker-');
    addTearDown(() => root.delete(recursive: true));
    final runner = File.fromUri(root.uri.resolve('xveil'));
    final worker = File.fromUri(root.uri.resolve('xveil-yggdrasil'));
    final lookup = EmbeddedYggdrasil.linuxWorkerInBundle;
    await runner.create();
    expect(lookup(runner.path), isNull);
    await worker.create();
    expect(lookup(runner.path), isNull);
    for (final mode in ['775', '757', '4755', '755']) {
      expect((await Process.run('chmod', [mode, worker.path])).exitCode, 0);
      expect(lookup(runner.path), mode == '755' ? worker.path : null);
    }
    expect(lookup('xveil'), isNull);
    expect(lookup(worker.path), isNull);
    await worker.delete();
    await Link(worker.path).create(runner.path);
    expect(lookup(runner.path), isNull);
  }, skip: Platform.isWindows);

  test('Windows mesh worker must be beside the xVeil runner', () async {
    final root = await Directory.systemTemp.createTemp('xv-win-worker-');
    addTearDown(() => root.delete(recursive: true));
    final runner = File.fromUri(root.uri.resolve('xveil.exe'));
    final worker = File.fromUri(root.uri.resolve('xveil-yggdrasil.exe'));
    final lookup = EmbeddedYggdrasil.windowsWorkerInBundle;
    expect(lookup(runner.path), isNull);
    await worker.create();
    expect(lookup('xveil.exe'), isNull);
    expect(lookup(worker.path), isNull);
    expect(lookup(runner.path), worker.path);
    if (!Platform.isWindows) {
      await runner.create();
      await worker.delete();
      await Link(worker.path).create(runner.path);
      expect(lookup(runner.path), isNull);
    }
  });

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

  test(
    'system listener respects profile veto even on explicit opt-in',
    () async {
      final store = FakeSettingStorage();
      store.settings[yggdrasilSetting] = '1';
      store.settings[yggdrasilSystemOnlySetting] = '1';
      Future<String?> permission() =>
          EmbeddedYggdrasil.systemPermission(store, workerPresent: true);
      for (final raw in ['denied', 'unknown', '']) {
        store.settings[kP2PGlobalPolicySettingKey] = raw;
        expect(await permission(), isNull);
      }
      store.settings[kP2PGlobalPolicySettingKey] = 'contacts';
      expect(await permission(), '1');
    },
  );

  test(
    'device discovery requires the current connected listener and mode',
    () async {
      final store = FakeSettingStorage();
      var connected = true;
      final listener = YggdrasilListener.embedded(
        '201::1',
        12345,
        () => connected,
      );
      Future<bool> permitted() =>
          canDiscoverDevices(store, listener, embedded: true);
      expect(await permitted(), isFalse);
      store.settings[yggdrasilSetting] = '1';
      store.settings[yggdrasilSystemOnlySetting] = '0';
      expect(await permitted(), isTrue);
      expect(await canDiscoverDevices(store, null, embedded: true), isFalse);
      connected = false;
      expect(await permitted(), isFalse);
      connected = true;
      for (final mode in ['1', 'invalid']) {
        store.settings[yggdrasilSystemOnlySetting] = mode;
        expect(await permitted(), isFalse);
      }
      store.settings[yggdrasilSystemOnlySetting] = '0';
      store.settings[yggdrasilSetting] = '0';
      expect(await permitted(), isFalse);
    },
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

  test('device discovery requires the original system interface', () async {
    final store = FakeSettingStorage();
    store.settings[yggdrasilSetting] = '1';
    store.settings[yggdrasilSystemOnlySetting] = '1';
    var addresses = <String>['201::5'];
    final listener = await YggdrasilListener.discover(
      anonymous: false,
      lanListen: true,
      setting: () async => '1',
      port: 9000,
      addresses: () async => addresses,
      available: (_, _) async => true,
    );
    Future<bool> permitted() =>
        canDiscoverDevices(store, listener, embedded: false);
    expect(await permitted(), isTrue);
    addresses = [];
    expect(await permitted(), isFalse);
    addresses = ['201::6'];
    expect(await permitted(), isFalse);
    addresses = ['201::5'];
    expect(await permitted(), isTrue);
  });

  for (final action in ['disable', 'mode', 'policy', 'interface']) {
    testWidgets('revoke active system discovery on $action', (tester) async {
      final store = FakeSettingStorage();
      store.settings[yggdrasilSetting] = '1';
      store.settings[yggdrasilSystemOnlySetting] = '1';
      var addresses = ['201::5'];
      final listener = (await YggdrasilListener.discover(
        anonymous: false,
        lanListen: true,
        setting: () async => '1',
        port: 9000,
        addresses: () async => addresses,
        available: (_, _) async => true,
      ))!;
      final stack = _SystemStack(listener);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(store),
            realStackProvider.overrideWith((_) => stack),
          ],
          child: const MaterialApp(
            locale: Locale('ru'),
            supportedLocales: AppL10n.supportedLocales,
            localizationsDelegates: AppL10n.localizationsDelegates,
            home: Scaffold(body: YggdrasilSettings()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(listener.canAdvertise, isTrue);
      final ready = find.textContaining('может сообщить системный адрес');
      expect(ready, findsOneWidget);
      if (action == 'interface') {
        addresses = ['201::6'];
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(ready, findsNothing);
        expect(
          find.textContaining('Нет активного системного адреса'),
          findsOneWidget,
        );
        expect(find.textContaining('закрыть порт xVeil'), findsNothing);
        addresses = ['201::5'];
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(ready, findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      if (action == 'policy') {
        final container = ProviderScope.containerOf(tester.element(ready));
        expect(
          await container
              .read(p2pPolicyProvider.notifier)
              .set(P2PGlobalPolicy.denied),
          isTrue,
        );
      } else {
        await tester.tap(
          find.text(
            action == 'mode' ? 'Использовать системный Yggdrasil' : 'Yggdrasil',
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(ready, findsNothing);
      if (action == 'policy') {
        expect(
          find.textContaining('В этом профиле запрещён P2P'),
          findsOneWidget,
        );
      }
      expect(listener.canAdvertise, isFalse);
      expect(find.textContaining('закрыть порт xVeil'), findsOneWidget);
      expect(
        await canDiscoverDevices(store, listener, embedded: false),
        isFalse,
      );
    });
  }

  for (final seed in [null, 'existing']) {
    testWidgets(
      'missing worker requires explicit system choice (seed: $seed)',
      (tester) async {
        final store = FakeSettingStorage();
        if (seed != null) store.settings['node.yggdrasil.seed.v1'] = seed;
        expect((await EmbeddedYggdrasil.readMode(store)).embedded, isTrue);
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
        expect(
          find.textContaining('встроенный узел недоступен'),
          findsOneWidget,
        );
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
          find.textContaining('Нет активного системного адреса'),
          findsOneWidget,
        );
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
        expect(store.settings['node.yggdrasil.seed.v1'], seed);
      },
    );
  }
}

class _SystemStack extends Fake implements RealVeilStack {
  _SystemStack(this.yggdrasilListener);
  @override
  final YggdrasilListener yggdrasilListener;
  @override
  EmbeddedYggdrasil? get embeddedYggdrasil => null;
}
