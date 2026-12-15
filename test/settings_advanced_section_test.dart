import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/storage/managed_fs_contract.dart';
import 'package:xveil/domain/clear_request.dart';
import 'package:xveil/features/settings/app_update_tile.dart';
import 'package:xveil/features/settings/settings_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/storage_router_providers.dart';

/// The settings root keeps its technical tail — the build details and the error
/// report — inside a collapsed "Advanced" group. These pin both halves of that
/// deal: the group really collapses (a folded section that still painted its
/// children would be no simplification at all), and nothing a person needs
/// because it is a WARNING, a COUNT or a daily category got folded in with it.
///
/// Routes are stubs on a real GoRouter because every tile here pushes one; a
/// bare `MaterialApp(home:)` would make those taps throw instead of navigate.

/// Where each category is meant to land. Keyed by the l10n title it shows.
const _routes = <String, String>{
  'account': '/settings/account',
  'privacy': '/settings/privacy',
  'chats': '/settings/chats',
  'clearRequests': '/settings/clear-requests',
  'storage': '/settings/storage',
  'appearance': '/settings/appearance',
  'network': '/network',
  'peers': '/peers',
  'nodes': '/nodes',
  'routing': '/route',
  'profiles': '/settings/profiles',
};

PendingClearRequest _request(String peer, int seq) => PendingClearRequest(
  chatHex: peer,
  requesterHex: peer,
  atMs: 1,
  seq: seq,
  watermark: const {'a': 1},
);

Widget _host({List<PendingClearRequest> pending = const []}) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SettingsScreen()),
      for (final path in _routes.values)
        GoRoute(
          path: path,
          builder: (_, _) => Scaffold(
            // An AppBar so the automatic back affordance exists for pageBack().
            appBar: AppBar(),
            body: Text('route:$path'),
          ),
        ),
    ],
  );
  return ProviderScope(
    overrides: [
      pendingClearRequestsProvider.overrideWith((ref) => Stream.value(pending)),
      startupAcceptedAccessWarningsProvider.overrideWithValue([
        ManagedStorageAclWarning(
          path: '/reviewed',
          fingerprint: 'fixture',
          grants: [],
        ),
      ]),
    ],
    child: MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
    ),
  );
}

/// Tall enough that the whole list is laid out, so an assertion about a tile
/// below the fold is about the tree and not about a viewport.
Future<AppL10n> _pump(
  WidgetTester tester, {
  List<PendingClearRequest> pending = const [],
}) async {
  await tester.binding.setSurfaceSize(const Size(1000, 2600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(_host(pending: pending));
  await tester.pumpAndSettle();
  return AppL10n.of(tester.element(find.byType(SettingsScreen)));
}

Future<void> _expand(WidgetTester tester, AppL10n l) async {
  await tester.tap(find.text(l.settingsAdvanced));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Advanced is a labeled group, collapsed by default', (
    tester,
  ) async {
    final l = await _pump(tester);

    expect(find.text(l.settingsAdvanced), findsOneWidget);
    // It says what is inside: the fold must not become a hunt.
    expect(find.text(l.settingsAdvancedHint), findsOneWidget);

    // Collapsed for real — ExpansionTile drops its children from the tree.
    expect(find.text(l.settingsAbout), findsNothing);
    expect(find.byIcon(Icons.bug_report_outlined), findsNothing);
  });

  testWidgets('unfolding it reaches the build details and the error report', (
    tester,
  ) async {
    final l = await _pump(tester);
    await _expand(tester, l);

    expect(find.text(l.settingsAbout), findsOneWidget);
    expect(find.byIcon(Icons.bug_report_outlined), findsOneWidget);

    // Same dialog as before, from inside the group: app name, version, and the
    // native revisions a support conversation is actually about.
    await tester.tap(find.text(l.settingsAbout));
    await tester.pumpAndSettle();
    expect(find.text('xVeil'), findsOneWidget);
    expect(find.textContaining('veil:'), findsOneWidget);
    expect(find.textContaining('hidden-volume:'), findsOneWidget);
  });

  testWidgets('nothing a person needs daily hides behind the fold', (
    tester,
  ) async {
    final l = await _pump(tester);

    // Categories stay on the face of the screen, unexpanded.
    expect(find.text(l.settingsCatAccount), findsOneWidget);
    expect(find.text(l.settingsCatPrivacy), findsOneWidget);
    expect(find.text(l.settingsCatChats), findsOneWidget);
    expect(find.text(l.settingsCatData), findsOneWidget);
    expect(find.text(l.settingsAppearance), findsOneWidget);

    // The update check is an opt-out of an outbound connection; folding it
    // away would make turning it off hard to find.
    expect(find.text(l.updateSectionTitle), findsOneWidget);
    expect(find.byType(AppUpdateTile), findsOneWidget);

    // So is the accepted-access warning, and it is still in the header, not
    // filed under Advanced.
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byIcon(Icons.warning_amber_rounded),
      ),
      findsOneWidget,
    );
    expect(find.text(l.clearRequestsTitle), findsNothing);
    expect(find.text(l.settingsConnectionTitle), findsOneWidget);
    expect(find.text(l.peersTitle), findsNothing);
    await _expand(tester, l);
    expect(find.text(l.clearRequestsTitle), findsOneWidget);
  });

  testWidgets('a pending clear request is visible without unfolding anything', (
    tester,
  ) async {
    final l = await _pump(
      tester,
      pending: [_request('aa', 1), _request('bb', 2)],
    );

    // The count is what makes the tile findable, and it is a promise that a
    // chat set to ask will actually ask. Hidden in a collapsed group it would
    // be neither.
    expect(find.byType(Badge), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    await _expand(tester, l);
    expect(find.text(l.clearRequestsTitle), findsOneWidget);
  });

  testWidgets('every tile still goes to the route it always did', (
    tester,
  ) async {
    final l = await _pump(tester);

    final targets = <String, String>{
      l.settingsCatAccount: _routes['account']!,
      l.settingsCatPrivacy: _routes['privacy']!,
      l.settingsCatChats: _routes['chats']!,
      l.settingsConnectionTitle: _routes['network']!,
      l.settingsCatData: _routes['storage']!,
      l.settingsAppearance: _routes['appearance']!,
    };
    await _expand(tester, l);
    targets.addAll({
      l.clearRequestsTitle: _routes['clearRequests']!,
      l.peersTitle: _routes['peers']!,
      l.networkNodesTitle: _routes['nodes']!,
      l.networkRouteTitle: _routes['routing']!,
    });
    for (final entry in targets.entries) {
      await tester.tap(find.text(entry.key));
      await tester.pumpAndSettle();
      expect(
        find.text('route:${entry.value}'),
        findsOneWidget,
        reason: '${entry.key} no longer pushes ${entry.value}',
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('unfolding Advanced does not hand out the profile switcher', (
    tester,
  ) async {
    final l = await _pump(tester);
    await _expand(tester, l);

    // Profiles is still the three-taps-on-the-title gesture, and it still
    // lives outside the group — a section header is not a second way in.
    expect(find.text(l.profileTitle), findsNothing);
    expect(
      find.text(_routes['profiles']!),
      findsNothing,
      reason: 'the profiles route must not appear in the collapsed group',
    );
  });
}
