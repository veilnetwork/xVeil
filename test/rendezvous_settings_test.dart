import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/rendezvous_settings.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/network/rendezvous_settings_tile.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_setting_storage.dart';

class _Store extends FakeSettingStorage {
  @override
  bool get isOpen => true;
}

class _ReadyApp extends AppController {
  @override
  AppState build() => AppState(
    AppPhase.ready,
    identity: Identity(nodeId: NodeId(Uint8List(32))),
  );
}

void main() {
  test('defaults and identity-local pair survive a reload', () async {
    final a = _Store();
    final b = _Store();
    expect((await rendezvousSettingsInSpace(a))!.isDefault, isTrue);
    const choice = RendezvousSettings(name: 'lab-2026', key: 'sample key');
    expect(await setRendezvousSettingsInSpace(a, choice), isTrue);
    expect((await rendezvousSettingsInSpace(a))!.encode(), choice.encode());
    expect((await rendezvousSettingsInSpace(b))!.isDefault, isTrue);
    expect(
      await setRendezvousSettingsInSpace(a, const RendezvousSettings()),
      isTrue,
    );
    expect((await rendezvousSettingsInSpace(a))!.isDefault, isTrue);
  });

  test('invalid saved record never widens discovery', () async {
    final store = _Store();
    store.settings[kRendezvousSettingKey] = 'invalid';
    expect(await rendezvousSettingsInSpace(store), isNull);
    expect(rendezvousMeetingPoints(null, null), ['local_network']);
    expect(rendezvousMeetingPoints([], null), isEmpty);
    expect(rendezvousMeetingPoints(['nostr'], null), isEmpty);
  });

  test('native limits and TOML quoting preserve the exact key', () {
    for (final name in ['Production', 'lab-', 'lab\n', 'a b']) {
      expect(RendezvousSettings(name: name).validName, isFalse);
    }
    expect(RendezvousSettings(key: 'é' * 128).validKey, isTrue);
    expect(RendezvousSettings(key: 'é' * 129).validKey, isFalse);
    final config = const RendezvousSettings(
      name: 'lab-2026',
      key: 'a"b\nc',
    ).applyToToml('[global]\nbootstrap = false\n');
    expect(config, contains('[rendezvous]\nname = "lab-2026"'));
    expect(config, contains(r'key = "a\"b\nc"'));
    expect(config, contains('legacy = false'));
    expect(const RendezvousSettings().applyToToml('base'), 'base');
  });

  testWidgets(
    'edit, obscure, persist and reopen saved network settings',
    (tester) async {
      final store = _Store();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(store),
            appControllerProvider.overrideWith(_ReadyApp.new),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(body: RendezvousSettingsTile()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final tile = find.byKey(const ValueKey('rendezvous-settings'));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('rendezvous-name'));
      final key = find.byKey(const ValueKey('rendezvous-key'));
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: key, matching: find.byType(EditableText)),
            )
            .obscureText,
        isTrue,
      );
      await tester.enterText(name, 'lab-2026');
      await tester.enterText(key, 'local-test-key');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((await rendezvousSettingsInSpace(store))!.key, 'local-test-key');
      expect(find.textContaining('local-test-key'), findsNothing);
      expect(find.textContaining('lab-2026'), findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.enterText(key, '');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((await rendezvousSettingsInSpace(store))!.key, isEmpty);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('switching identity while editing cannot save the old choice', (
    tester,
  ) async {
    final a = _Store();
    final b = _Store();
    final selected = StateProvider<Storage>((_) => a);
    final container = ProviderContainer(
      overrides: [
        storageProvider.overrideWith((ref) => ref.watch(selected)),
        appControllerProvider.overrideWith(_ReadyApp.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(body: RendezvousSettingsTile()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('rendezvous-settings')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('rendezvous-name')),
      'lab-a',
    );
    await tester.enterText(
      find.byKey(const ValueKey('rendezvous-key')),
      'a-key',
    );
    container.read(selected.notifier).state = b;
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(a.settings, isEmpty);
    expect(b.settings, isEmpty);
    expect(find.textContaining('lab-a'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
