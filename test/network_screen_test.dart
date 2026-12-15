import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/features/network/network_screen.dart';
import 'package:xveil/features/network/peers_screen.dart';
import 'package:xveil/features/network/rendezvous_settings_tile.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/network_reconnect.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/device_delegation_health.dart';

Widget _host(
  NodeStatus status, {
  int? sessions,
  Widget? app,
  SharedPreferences? preferences,
  DeviceDelegationState? delegation,
}) => ProviderScope(
      overrides: [
        nodeStatusProvider.overrideWith((ref) => Stream.value(status)),
        // The card reads the real peer count from sessionCountProvider (not the
        // status snapshot), so the test drives it explicitly.
        if (sessions != null)
          sessionCountProvider.overrideWith((ref) => Stream.value(sessions)),
        if (preferences != null)
          prefsProvider.overrideWith((ref) async => preferences),
        if (delegation != null)
          deviceDelegationHealthProvider.overrideWithValue((
            state: delegation,
            validUntilUnix: null,
          )),
      ],
      child: app ??
          MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: const NetworkScreen(),
          ),
    );

void main() {
  testWidgets('descriptor exhaustion gives a localized recovery action',
      (tester) async {
    await tester.pumpWidget(_host(
      const NodeStatus(
        phase: NodePhase.error,
        message: 'connect failed: failed to create tokio runtime: '
            'Too many open files (os error 24)',
      ),
      sessions: 0,
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.networkFileLimit), findsOneWidget);
    expect(find.textContaining('tokio'), findsNothing);
  });

  testWidgets('future credential says to correct the clock, not renew',
      (tester) async {
    await tester.pumpWidget(_host(
      const NodeStatus(phase: NodePhase.connected, peerCount: 0),
      sessions: 0,
      delegation: DeviceDelegationState.notYetValid,
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.deviceDelegationNotYetValidHeadline), findsOneWidget);
    expect(find.text(l.deviceDelegationNotYetValidDetail), findsOneWidget);
    expect(find.text(l.devicesRenewNow), findsNothing);
    expect(find.text(l.reachOffline), findsNothing);
  });
  testWidgets('expired device explains identity rejection instead of generic offline',
      (tester) async {
    await tester.pumpWidget(_host(
      const NodeStatus(phase: NodePhase.connected, peerCount: 0),
      sessions: 0,
      delegation: DeviceDelegationState.expired,
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.deviceDelegationExpiredHeadline), findsOneWidget);
    expect(find.text(l.deviceDelegationExpiredDetail), findsOneWidget);
    expect(find.text(l.devicesRenewNow), findsOneWidget);
    expect(find.text(l.reachOffline), findsNothing);
  });
  testWidgets('unusable saved identity data is not a seed connectivity fault',
      (tester) async {
    await tester.pumpWidget(_host(
      const NodeStatus(
        phase: NodePhase.error,
        identityMaterialUnavailable: true,
      ),
      sessions: 0,
      delegation: DeviceDelegationState.unavailable,
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.identityMaterialUnavailableDetail), findsOneWidget);
    expect(find.text(l.reachOffline), findsNothing);
    expect(find.text(l.devicesRenewNow), findsNothing);
  });
  testWidgets('Android remembers the choice to use normal discovery', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    Widget host() => _host(NodeStatus.stopped, preferences: preferences);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    final tile = find.widgetWithText(
      SwitchListTile,
      AppL10n.of(tester.element(find.byType(NetworkScreen)))
          .networkMeteredEconomyTitle,
    );
    await tester.scrollUntilVisible(
      tile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(preferences.getBool(mobileDiscoveryEconomyKey), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      tile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('a local calendar warning preserves live holder status', (tester) async {
    await tester.pumpWidget(_host(
      const NodeStatus(phase: NodePhase.connected, peerCount: 1),
      sessions: 1,
      delegation: DeviceDelegationState.expired,
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.deviceDelegationExpiredHeadline), findsOneWidget);
    expect(find.text(l.networkStatusConnected), findsOneWidget);
    expect(find.text(l.networkPeers(1)), findsOneWidget);
  });

  testWidgets('shows Connected + peer count when connected', (tester) async {
    await tester.pumpWidget(_host(
        const NodeStatus(phase: NodePhase.connected, peerCount: 3),
        sessions: 3));
    await tester.pump();

    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.networkStatusConnected), findsOneWidget);
    expect(find.text(l.networkPeers(3)), findsOneWidget);
  });

  testWidgets('shows Connecting while starting', (tester) async {
    await tester
        .pumpWidget(_host(const NodeStatus(phase: NodePhase.starting)));
    await tester.pump();

    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.networkStatusConnecting), findsOneWidget);
  });

  testWidgets('a running node with zero peers is shown offline', (tester) async {
    await tester.pumpWidget(
      _host(const NodeStatus(phase: NodePhase.connected), sessions: 0),
    );
    await tester.pump();

    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    expect(find.text(l.reachOffline), findsOneWidget);
    expect(find.text(l.networkStatusConnected), findsNothing);
  });

  testWidgets('a running node can add its first peer', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const NetworkScreen()),
        GoRoute(path: '/peers', builder: (_, _) => const PeersScreen()),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      _host(
        const NodeStatus(phase: NodePhase.connected),
        sessions: 0,
        app: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    await tester.tap(find.text(l.reachOffline));
    await tester.pumpAndSettle();

    expect(find.text(l.peersEmpty), findsOneWidget);
    await tester.tap(find.text(l.peersAddAction));
    await tester.pumpAndSettle();
    expect(find.text(l.peersAddFieldLabel), findsOneWidget);
  });

  testWidgets('renders the secondary controls (proxy / nodes)', (tester) async {
    await tester.pumpWidget(
        _host(const NodeStatus(phase: NodePhase.connected, peerCount: 1)));
    await tester.pump();
    // Scrolled to, not merely pumped: the list is lazy and these rows sit
    // below the fold on the test surface. They moved further down when the
    // serve-the-network switch was added above them, and a `findsOneWidget`
    // on an unbuilt row fails for a reason that has nothing to do with the
    // row.
    final list = find.byType(Scrollable).first;
    for (final icon in [Icons.vpn_lock_outlined, Icons.dns_outlined]) {
      await tester.scrollUntilVisible(find.byIcon(icon), 200, scrollable: list);
      expect(find.byIcon(icon), findsOneWidget);
    }
    // Lua extensions are not implemented. The row was a chevron leading to a
    // "coming later" snackbar, which reads as a feature that exists and is
    // merely switched off — so it is gone until there is something behind it.
    expect(find.byIcon(Icons.extension_outlined), findsNothing);
  });

  testWidgets(
    'technical options sit collapsed under Advanced, the rest stays out',
    (tester) async {
      await tester.pumpWidget(
        _host(
          const NodeStatus(phase: NodePhase.connected, peerCount: 1),
          sessions: 1,
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
      final list = find.byType(Scrollable).first;

      // The everyday control is still on the screen itself, not behind the tile.
      await tester.scrollUntilVisible(
        find.byType(SharedSeedsSwitch),
        200,
        scrollable: list,
      );
      expect(find.byType(SharedSeedsSwitch), findsOneWidget);

      final advanced = find.byKey(
        const PageStorageKey<String>('network-advanced'),
      );
      await tester.scrollUntilVisible(advanced, 200, scrollable: list);
      expect(find.text(l.settingsAdvanced), findsOneWidget);
      // The header says what is inside, in the same words the rows use.
      expect(
        find.text('${l.rendezvousTitle} · ${l.dhtServeTitle}'),
        findsOneWidget,
      );
      expect(find.byType(RendezvousSettingsTile), findsNothing);
      expect(find.byType(ServeDhtSwitch), findsNothing);

      await tester.tap(find.text(l.settingsAdvanced));
      await tester.pumpAndSettle();
      expect(find.byType(RendezvousSettingsTile), findsOneWidget);
      expect(find.byType(ServeDhtSwitch), findsOneWidget);

      // And it closes again — the rows are hidden, not merely moved.
      await tester.tap(find.text(l.settingsAdvanced));
      await tester.pumpAndSettle();
      expect(find.byType(RendezvousSettingsTile), findsNothing);
      expect(find.byType(ServeDhtSwitch), findsNothing);
    },
  );
}
