import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:xveil/domain/p2p_policy.dart';
import 'package:xveil/features/settings/settings_search.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/l10n/app_localizations_en.dart';
import 'package:xveil/l10n/app_localizations_es.dart';
import 'package:xveil/l10n/app_localizations_ru.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/notifications.dart';
import 'package:xveil/state/p2p_policy_controller.dart';

/// Settings search: it has to find a setting by the word a person knows it by,
/// land on a page that really exists, and offer nothing the settings tree is
/// deliberately hiding.
///
/// Three groups, because the failure modes are different:
///  * the catalogue and the matcher are pure — checked in all three locales;
///  * every route is checked against the paths the app's router declares, so a
///    renamed page cannot leave search pointing at a path that goes nowhere;
///  * the widget is driven end to end: open, type, tap, land — and reopen to
///    prove the query was not kept.
void main() {
  final ru = AppL10nRu();
  final en = AppL10nEn();
  final es = AppL10nEs();

  group('catalogue', () {
    test('every entry routes somewhere the app router declares', () {
      final declared = _declaredRoutePaths();
      // A scan that silently read nothing would "pass" every contains check.
      expect(declared.length, greaterThan(50));
      expect(declared, contains('/settings'));
      for (final l in [ru, en, es]) {
        for (final visibility in const [
          SettingsSearchVisibility(),
          SettingsSearchVisibility(
            identityAnonymous: true,
            selectedContactsOnly: true,
            notificationsEnabled: false,
          ),
        ]) {
          for (final entry in settingsSearchCatalogue(l, visibility)) {
            expect(
              declared,
              contains(entry.route),
              reason: '${entry.route} (${entry.title}) is not a declared route',
            );
          }
        }
      }
    });

    test('nothing hidden or privileged is findable', () {
      const forbidden = {
        '/settings/profiles', // revealed by a deliberate gesture, not browsing
        '/manage-identities',
        '/decoy-master',
        '/add-identity',
      };
      for (final l in [ru, en, es]) {
        final entries = settingsSearchCatalogue(
          l,
          const SettingsSearchVisibility(selectedContactsOnly: true),
        );
        expect(
          entries.map((e) => e.route).toSet().intersection(forbidden),
          isEmpty,
        );
        // The automation API and its bearer tokens are not a search result.
        expect(entries.where((e) => e.title == l.settingsApiTitle), isEmpty);
        expect(
          settingsSearchMatches(
            entries,
            l.settingsApiTitle,
          ).where((e) => e.title == l.settingsApiTitle),
          isEmpty,
        );
      }
    });

    test(
      'titles and details are the localized ones, not English constants',
      () {
        final entries = settingsSearchCatalogue(
          ru,
          const SettingsSearchVisibility(),
        );
        final theme = entries.firstWhere(
          (e) => e.route == '/settings/appearance/theme',
        );
        expect(theme.title, ru.themeTitle);
        expect(theme.detail, ru.themeSubtitle);
        final account = entries.firstWhere(
          (e) => e.route == '/settings/account',
        );
        expect(account.title, ru.settingsCatAccount);
        expect(account.detail, ru.settingsCatAccountHint);
      },
    );

    test('an anonymous identity is not offered devices or a public name', () {
      final open = settingsSearchCatalogue(
        ru,
        const SettingsSearchVisibility(),
      ).map((e) => e.route);
      final anonymous = settingsSearchCatalogue(
        ru,
        const SettingsSearchVisibility(identityAnonymous: true),
      ).map((e) => e.route);
      expect(open, contains('/settings/devices'));
      expect(open, contains('/settings/nickname'));
      expect(anonymous, isNot(contains('/settings/devices')));
      expect(anonymous, isNot(contains('/settings/nickname')));
    });

    test('the contact set appears only under "Only selected"', () {
      List<String> routes(bool selected) => settingsSearchCatalogue(
        ru,
        SettingsSearchVisibility(selectedContactsOnly: selected),
      ).map((e) => e.route).toList();
      expect(routes(false), isNot(contains('/settings/p2p-selected')));
      expect(routes(true), contains('/settings/p2p-selected'));
    });

    test('previews are not offered while notifications are off', () {
      List<String> titles(bool enabled) => settingsSearchCatalogue(
        ru,
        SettingsSearchVisibility(notificationsEnabled: enabled),
      ).map((e) => e.title).toList();
      expect(titles(true), contains(ru.notificationsPreview));
      expect(titles(false), isNot(contains(ru.notificationsPreview)));
    });

    test('the visibility snapshot reads the gates the screens use', () {
      // Master mode with no active identity counts as anonymous, exactly as
      // account settings decides it — not "master, so sovereign".
      final master = ProviderContainer(
        overrides: [
          appControllerProvider.overrideWith(
            () => _StubController(
              true,
              const AppState(
                AppPhase.ready,
                identities: ['alice'],
                activeIdentity: null,
              ),
            ),
          ),
          p2pPolicyProvider.overrideWith(
            () => _StubPolicy(P2PGlobalPolicy.selected),
          ),
          notificationSettingsProvider.overrideWith(
            () => _StubNotifications(false),
          ),
        ],
      );
      addTearDown(master.dispose);
      final v = master.read(settingsSearchVisibilityProvider);
      expect(v.identityAnonymous, isTrue);
      expect(v.selectedContactsOnly, isTrue);
      expect(v.notificationsEnabled, isFalse);
    });
  });

  group('matching', () {
    final entries = settingsSearchCatalogue(
      ru,
      const SettingsSearchVisibility(selectedContactsOnly: true),
    );

    test('an empty query browses the whole catalogue in its own order', () {
      expect(settingsSearchMatches(entries, ''), entries);
      expect(settingsSearchMatches(entries, '   '), entries);
    });

    test('«тема» finds the theme page, which is titled «Оформление»', () {
      final hits = settingsSearchMatches(entries, 'тема');
      expect(hits, isNotEmpty);
      expect(hits.first.route, '/settings/appearance/theme');
    });

    test('synonyms work across languages whatever the UI language', () {
      for (final l in [ru, en, es]) {
        final catalogue = settingsSearchCatalogue(
          l,
          const SettingsSearchVisibility(),
        );
        for (final word in ['idioma', 'язык', 'language']) {
          expect(
            settingsSearchMatches(catalogue, word).map((e) => e.title),
            contains(l.settingsLanguage),
            reason: '"$word" should find Language in ${l.localeName}',
          );
        }
        for (final word in ['tema', 'theme', 'тема']) {
          expect(
            settingsSearchMatches(catalogue, word).first.route,
            '/settings/appearance/theme',
            reason: '"$word" in ${l.localeName}',
          );
        }
      }
    });

    test(
      'case, accents and «ё» are typing accidents, not different searches',
      () {
        expect(
          settingsSearchMatches(entries, 'ТЕМА').first.route,
          '/settings/appearance/theme',
        );
        expect(
          settingsSearchMatches(entries, 'тёмная').first.route,
          '/settings/appearance/theme',
        );
        final esEntries = settingsSearchCatalogue(
          es,
          const SettingsSearchVisibility(),
        );
        // "contraseña" typed without the ñ, and "diseño" without it either.
        expect(
          settingsSearchMatches(esEntries, 'contrasena').map((e) => e.title),
          contains(es.settingsScreenLock),
        );
        expect(
          settingsSearchMatches(esEntries, 'diseno').map((e) => e.title),
          contains(es.settingsAppearance),
        );
      },
    );

    test('a prefix is enough, and more words narrow instead of widening', () {
      expect(
        settingsSearchMatches(entries, 'уведом').map((e) => e.title),
        contains(ru.notificationsEnabled),
      );
      expect(
        settingsSearchMatches(entries, 'оформление тема').map((e) => e.route),
        ['/settings/appearance/theme'],
      );
      expect(settingsSearchMatches(entries, 'тема zzqwxx'), isEmpty);
    });

    test('a title hit outranks a synonym hit', () {
      expect(
        settingsSearchMatches(entries, 'файлы').first.title,
        ru.settingsFiles,
      );
    });

    test('nonsense finds nothing rather than everything', () {
      expect(settingsSearchMatches(entries, 'zzqwxx'), isEmpty);
    });
  });

  group('the button', () {
    testWidgets('is a zero-argument const AppBar action, localized', (
      tester,
    ) async {
      for (final locale in const ['ru', 'en', 'es']) {
        await tester.pumpWidget(_host(locale: locale));
        expect(find.byType(SettingsSearchButton), findsOneWidget);
        expect(
          tester.widget<IconButton>(find.byType(IconButton)).tooltip,
          _l10n(locale).searchHint,
        );
      }
    });

    testWidgets('opens Material search, finds «тема» and lands on the page', (
      tester,
    ) async {
      await tester.pumpWidget(_routedHost(locale: 'ru'));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsOneWidget);
      expect(find.text(ru.searchHint), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'тема');
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('settings-search-result:/settings/appearance/theme'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('destination:/settings/appearance/theme'),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('a hit on a control lands on the page that holds it', (
      tester,
    ) async {
      await tester.pumpWidget(_routedHost(locale: 'es'));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'idioma');
      await tester.pumpAndSettle();
      await tester.tap(find.text(es.settingsLanguage).first);
      await tester.pumpAndSettle();
      expect(find.text('destination:/settings/appearance'), findsOneWidget);
    });

    testWidgets('search opens the direct connection controls inside privacy', (
      tester,
    ) async {
      await tester.pumpWidget(_routedHost(locale: 'ru'));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'p2p');
      await tester.pumpAndSettle();
      await tester.tap(find.text(ru.settingsCommunication));
      await tester.pumpAndSettle();
      expect(find.text('privacy:settings-search'), findsOneWidget);
    });

    testWidgets('the query is not kept between opens', (tester) async {
      await tester.pumpWidget(_routedHost(locale: 'ru'));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'устройства');
      await tester.pumpAndSettle();
      expect(find.text('устройства'), findsOneWidget);

      // Leave without choosing anything.
      await _closeSearch(tester);

      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.text('устройства'), findsNothing);
    });

    testWidgets('says "nothing found" in the UI language', (tester) async {
      for (final locale in const ['ru', 'en', 'es']) {
        await tester.pumpWidget(_host(locale: locale));
        await tester.tap(find.byType(SettingsSearchButton));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'zzqwxx');
        await tester.pumpAndSettle();
        expect(find.text(_l10n(locale).searchNoResults), findsOneWidget);
        await _closeSearch(tester);
      }
    });

    testWidgets('an anonymous identity cannot search its way to devices', (
      tester,
    ) async {
      await tester.pumpWidget(_host(locale: 'ru', anonymous: true));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'устройства');
      await tester.pumpAndSettle();
      expect(find.text(ru.searchNoResults), findsOneWidget);
      expect(find.text(ru.settingsDevices), findsNothing);
    });

    testWidgets('a sovereign identity can', (tester) async {
      await tester.pumpWidget(_host(locale: 'ru'));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'устройства');
      await tester.pumpAndSettle();
      expect(find.text(ru.settingsDevices), findsOneWidget);
    });

    testWidgets('the contact set is not findable under the default policy', (
      tester,
    ) async {
      await tester.pumpWidget(_host(locale: 'ru'));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'избранные');
      await tester.pumpAndSettle();
      expect(find.text(ru.searchNoResults), findsOneWidget);
      expect(find.text(ru.p2pSelectedTitle), findsNothing);
    });

    testWidgets('the contact set is findable under "Only selected"', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(locale: 'ru', policy: P2PGlobalPolicy.selected),
      );
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'избранные');
      await tester.pumpAndSettle();
      expect(find.text(ru.p2pSelectedTitle), findsOneWidget);
    });

    testWidgets('previews disappear from search when notifications are off', (
      tester,
    ) async {
      await tester.pumpWidget(_host(locale: 'ru', notifications: false));
      await tester.tap(find.byType(SettingsSearchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'предпросмотр');
      await tester.pumpAndSettle();
      expect(find.text(ru.searchNoResults), findsOneWidget);
    });
  });
}

AppL10n _l10n(String locale) => switch (locale) {
  'ru' => AppL10nRu(),
  'es' => AppL10nEs(),
  _ => AppL10nEn(),
};

/// Leave the search page without choosing a result. Its leading affordance is
/// the delegate's own IconButton, not a page back button.
Future<void> _closeSearch(WidgetTester tester) async {
  final tooltip = MaterialLocalizations.of(
    tester.element(find.byType(TextField)),
  ).backButtonTooltip;
  await tester.tap(find.byTooltip(tooltip));
  await tester.pumpAndSettle();
}

/// The settings root stand-in: an AppBar carrying the button under test.
Widget _host({
  required String locale,
  bool anonymous = false,
  P2PGlobalPolicy policy = P2PGlobalPolicy.contacts,
  bool notifications = true,
}) {
  return _scope(
    anonymous: anonymous,
    policy: policy,
    notifications: notifications,
    child: MaterialApp(
      locale: Locale(locale),
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: Scaffold(
        appBar: AppBar(actions: const [SettingsSearchButton()]),
        body: const SizedBox.shrink(),
      ),
    ),
  );
}

/// Same, but on a real go_router so a tap has somewhere to actually go. The
/// destinations are stubs: what is under test is that the pushed PATH is the
/// catalogue's, not what the destination draws.
Widget _routedHost({required String locale, bool anonymous = false}) {
  final router = GoRouter(
    initialLocation: '/settings',
    routes: [
      GoRoute(
        path: '/settings',
        builder: (_, _) => Scaffold(
          appBar: AppBar(actions: const [SettingsSearchButton()]),
          body: const SizedBox.shrink(),
        ),
      ),
      GoRoute(
        path: '/settings/privacy',
        builder: (_, state) => Scaffold(body: Text('privacy:${state.extra}')),
      ),
      for (final path in const [
        '/settings/appearance',
        '/settings/appearance/theme',
        '/settings/devices',
      ])
        GoRoute(
          path: path,
          builder: (_, _) =>
              Scaffold(body: Center(child: Text('destination:$path'))),
        ),
    ],
  );
  return _scope(
    anonymous: anonymous,
    policy: P2PGlobalPolicy.contacts,
    notifications: true,
    child: MaterialApp.router(
      routerConfig: router,
      locale: Locale(locale),
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
    ),
  );
}

Widget _scope({
  required Widget child,
  required bool anonymous,
  required P2PGlobalPolicy policy,
  required bool notifications,
}) {
  return ProviderScope(
    overrides: [
      appControllerProvider.overrideWith(() => _StubController(anonymous)),
      p2pPolicyProvider.overrideWith(() => _StubPolicy(policy)),
      notificationSettingsProvider.overrideWith(
        () => _StubNotifications(notifications),
      ),
    ],
    child: child,
  );
}

/// The paths the app's router declares, read from its source.
///
/// Read rather than imported: `router.dart` pulls in the whole screen tree, and
/// this test is about settings search, not about whether every other screen
/// currently compiles. The scan is asserted to have found the tree (see the
/// length check) so a moved or renamed file fails loudly instead of vacuously.
Set<String> _declaredRoutePaths() {
  final source = File('lib/routing/router.dart').readAsStringSync();
  return RegExp(
    r"path:\s*'([^']+)'",
  ).allMatches(source).map((m) => m.group(1)!).toSet();
}

class _StubController extends AppController {
  _StubController([
    this.anonymous = false,
    this.initial = const AppState(AppPhase.ready),
  ]);
  final bool anonymous;
  final AppState initial;

  @override
  AppState build() => initial;

  @override
  bool get singleIdentityAnonymous => anonymous;

  @override
  bool isIdentityAnonymous(String label) => anonymous;
}

class _StubPolicy extends P2PPolicyController {
  _StubPolicy(this.policy);
  final P2PGlobalPolicy policy;

  @override
  P2PGlobalPolicy build() => policy;
}

class _StubNotifications extends NotificationSettingsController {
  _StubNotifications(this.enabled);
  final bool enabled;

  @override
  NotificationSettings build() =>
      NotificationSettings.defaults.copyWith(enabled: enabled);
}
