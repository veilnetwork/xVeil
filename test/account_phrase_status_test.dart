// What Settings → Account says brings this identity back.
//
// The row used to read the config's ORIGIN alone — "was this derived from a
// phrase" — and say "created without a recovery phrase, protect your data by
// other means" for anything else. Since creating an identity stopped handing
// out words that is every new identity, and the sentence is wrong twice over:
// it announces an absence where a recovery certificate exists, and tells the
// person to improvise a backup while they are holding one. Asked from the
// field: "зачем теперь эта информация? она как будто не особо уже нужна".
//
// Recovery states distinguish missing data from unverified data. Each is checked
// here because each is a different promise to a person who cannot verify it
// for themselves.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/features/settings/account_settings_screen.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<AppL10n> pump(
    WidgetTester tester,
    ({IdentityRecoveryState state, bool saved})? recovery,
  ) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const AccountSettingsScreen()),
        GoRoute(
          path: '/settings/transfer',
          builder: (_, state) => Text(state.uri.toString()),
        ),
        GoRoute(
          path: '/settings/devices',
          builder: (_, state) => Text(state.uri.toString()),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          identityRecoveryProvider.overrideWith((ref) async => recovery),
        ],
        child: MaterialApp.router(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return AppL10n.of(tester.element(find.byType(AccountSettingsScreen)));
  }

  Future<void> details(
    WidgetTester tester,
    AppL10n l,
    String status,
    String help,
  ) async {
    expect(find.text(status), findsOneWidget);
    expect(find.textContaining(help), findsNothing);
    await tester.tap(
      find.byTooltip('${l.navHelp}: ${l.settingsRecoveryTitle}'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining(help), findsOneWidget);
  }

  testWidgets('recovery row opens certificate backup directly', (tester) async {
    final l = await pump(tester, (
      state: IdentityRecoveryState.certificate,
      saved: false,
    ));
    await tester.tap(find.text(l.settingsRecoveryTitle));
    await tester.pumpAndSettle();
    expect(find.text('/settings/devices?recovery=1'), findsOneWidget);
  });

  testWidgets('missing credentials lead to archive backup', (tester) async {
    final l = await pump(tester, (
      state: IdentityRecoveryState.nothing,
      saved: false,
    ));
    await tester.tap(find.text(l.settingsRecoveryTitle));
    await tester.pumpAndSettle();
    expect(find.text('/settings/transfer'), findsOneWidget);
  });

  testWidgets('background computation requires explicit confirmation', (
    tester,
  ) async {
    final l = await pump(tester, null);
    await tester.tap(find.byKey(const ValueKey('account-details')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(l.settingsLazyMining));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.settingsLazyMining));
    await tester.pumpAndSettle();
    expect(find.text(l.settingsMiningDetails), findsOneWidget);
    await tester.tap(find.text(l.actionCancel));
    await tester.pumpAndSettle();
    expect(find.text(l.settingsLazyMiningDisabledHint), findsOneWidget);
  });

  testWidgets('a certificate identity is told what brings it back', (
    tester,
  ) async {
    final l = await pump(tester, (
      state: IdentityRecoveryState.certificate,
      saved: true,
    ));
    expect(find.text(l.settingsRecoveryTitle), findsOneWidget);
    await details(
      tester,
      l,
      l.settingsRecoverySaved,
      l.settingsRecoveryByCertificate,
    );
    expect(
      find.text(l.settingsRecoveryNothing),
      findsNothing,
      reason: 'an identity with a certificate is not one nothing can restore',
    );
  });

  testWidgets('an untouched onion switch describes its current state', (
    tester,
  ) async {
    final l = await pump(tester, null);
    expect(find.text(l.settingsAnonymousRouting), findsOneWidget);
    expect(find.text(l.securityCenterAnonymousOff), findsOneWidget);
    expect(find.text(l.settingsAnonymousDisabledHint), findsNothing);
  });

  testWidgets('an unrecorded export does not claim the backup is missing', (
    tester,
  ) async {
    final l = await pump(tester, (
      state: IdentityRecoveryState.certificate,
      saved: false,
    ));
    await details(
      tester,
      l,
      l.settingsRecoveryCheck,
      l.settingsRecoveryCertificateMissing,
    );
    expect(
      find.textContaining(l.settingsRecoveryCertificateMissing),
      findsOneWidget,
      reason: 'the status must explain what the device actually knows',
    );
  });

  testWidgets('a phrase-wrapped credential is not called a backup', (
    tester,
  ) async {
    // The state that used to read as reassuring: the words open the credential,
    // so the old row said "your phrase restores it". It does not — half the
    // key exists only inside this device.
    final l = await pump(tester, (
      state: IdentityRecoveryState.bundleNoCopy,
      saved: false,
    ));
    await details(
      tester,
      l,
      l.settingsRecoveryNeedsCopy,
      l.settingsRecoveryBundleNoCopy,
    );
  });

  testWidgets('a classic identity IS restored by its words, and is told so', (
    tester,
  ) async {
    // The one case where words are the whole answer, and the row must not
    // frighten those people into thinking otherwise.
    final l = await pump(tester, (
      state: IdentityRecoveryState.phraseOnly,
      saved: false,
    ));
    await details(
      tester,
      l,
      l.settingsRecoveryWords,
      l.settingsRecoveryPhraseOnly,
    );
  });

  testWidgets('an identity nothing restores is told plainly', (tester) async {
    final l = await pump(tester, (
      state: IdentityRecoveryState.nothing,
      saved: false,
    ));
    await details(
      tester,
      l,
      l.settingsRecoveryBackupNeeded,
      l.settingsRecoveryNothing,
    );
  });

  testWidgets('unverifiable recovery data is not called a backup', (
    tester,
  ) async {
    final l = await pump(tester, (
      state: IdentityRecoveryState.unavailable,
      saved: false,
    ));
    await details(
      tester,
      l,
      l.settingsRecoveryUnknown,
      l.settingsRecoveryUnavailable,
    );
    expect(find.text(l.settingsRecoveryPhraseOnly), findsNothing);
    expect(find.text(l.settingsRecoveryNothing), findsNothing);
  });

  group('recovery provider before the group service is available', () {
    Future<({IdentityRecoveryState state, bool saved})?> recovery({
      Uint8List? credential,
      String? origin,
      bool groupExists = false,
      bool documentExists = false,
      bool configExists = true,
      bool saved = false,
    }) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'fixture', createIfMissing: true);
      addTearDown(storage.close);
      if (credential != null) {
        await storage.storeFile(kSovereignBundleSetting, credential);
      }
      if (origin != null) {
        await storage.putSetting(kIdentityOriginSetting, origin);
        if (configExists) await storage.saveNodeConfig('fixture config');
      }
      if (groupExists) {
        await storage.putSetting('devices.gid', 'fixture');
      }
      if (documentExists) {
        await writeSovereignMaterial(storage, 'fixture material');
      }
      if (saved) {
        await storage.putSetting(kRecoveryCertificateSavedSetting, '1');
      }
      final container = ProviderContainer(overrides: [
        storageProvider.overrideWithValue(storage),
        groupServiceProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);
      final sub = container.listen(identityRecoveryProvider, (_, _) {});
      try {
        return await container.read(identityRecoveryProvider.future);
      } finally {
        sub.close();
      }
    }

    test('reads a stored certificate without a group service', () async {
      expect(
        await recovery(
          credential: Uint8List.fromList('XVRCfixture'.codeUnits),
          origin: 'phrase',
          saved: true,
        ),
        (state: IdentityRecoveryState.certificate, saved: true),
      );
    });

    test('does not mistake a stored hybrid bundle for phrase-only recovery',
        () async {
      expect(
        await recovery(
          credential: Uint8List.fromList('XVSBfixture'.codeUnits),
          origin: 'phrase',
        ),
        (state: IdentityRecoveryState.bundleNoCopy, saved: false),
      );
    });

    test('a corrupt or unknown credential is not absence', () async {
      for (final bytes in [Uint8List(0), Uint8List.fromList([1, 2, 3, 4, 5])]) {
        expect(
          await recovery(credential: bytes, origin: 'phrase', saved: true),
          (state: IdentityRecoveryState.unavailable, saved: false),
        );
      }
    });

    test('an unread group may contain the only credential copy', () async {
      expect(
        await recovery(origin: 'phrase', groupExists: true),
        (state: IdentityRecoveryState.unavailable, saved: false),
      );
    });

    test('stored identity material requires verification before claiming phrase-only',
        () async {
      expect(
        await recovery(origin: 'phrase', documentExists: true),
        (state: IdentityRecoveryState.unavailable, saved: false),
      );
    });

    test('origin without the previously saved config is not proof of recovery',
        () async {
      expect(
        await recovery(origin: 'phrase', configExists: false),
        (state: IdentityRecoveryState.unavailable, saved: false),
      );
    });

    test('a genuine legacy phrase identity keeps its recovery description',
        () async {
      expect(
        await recovery(origin: 'phrase'),
        (state: IdentityRecoveryState.phraseOnly, saved: false),
      );
    });
  });

  testWidgets('an unreadable answer shows no row at all', (tester) async {
    // A wrong claim about the one thing a person cannot check for themselves
    // is worse than silence.
    final l = await pump(tester, null);
    expect(find.text(l.settingsRecoveryTitle), findsNothing);
  });
}
