import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/managed_fs_contract.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/settings/settings_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/storage_router_providers.dart';

import 'support/fake_hv_container.dart';

class _NoopNode implements NodeController {
  @override
  NodeStatus get current => const NodeStatus(phase: NodePhase.connected);
  @override
  Stream<NodeStatus> status() => const Stream.empty();
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> setEconomyMode(bool economy) async {}
}

class _TwoIdentities extends AppController {
  @override
  AppState build() => AppState(
    AppPhase.ready,
    identity: Identity(nodeId: NodeId.fromHex('ab' * 32)),
    identities: const ['Home', 'Work'],
    activeIdentity: 'Home',
  );

  @override
  bool isIdentityAnonymous(String label) => false;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'compact screen follows live peers and switches identities from the card',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FakeHvContainer().storage();
      await store.open(password: 'pw', createIfMissing: true);
      final peers = StreamController<int>.broadcast();
      addTearDown(peers.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appControllerProvider.overrideWith(_TwoIdentities.new),
            storageProvider.overrideWithValue(store),
            nodeControllerProvider.overrideWithValue(_NoopNode()),
            sessionCountProvider.overrideWith((_) => peers.stream),
          ],
          child: MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(1.3)),
              child: child!,
            ),
            home: const SettingsScreen(),
          ),
        ),
      );
      final l = AppL10n.of(tester.element(find.byType(SettingsScreen)));
      peers.add(0);
      await tester.pumpAndSettle();
      expect(find.text(l.networkStatusOffline), findsOneWidget);
      peers.add(3);
      await tester.pumpAndSettle();
      expect(find.textContaining(l.networkPeers(3)), findsOneWidget);
      expect(find.text(l.settingsCatAccount), findsOneWidget);
      await tester.tap(find.byTooltip(l.settingsSwitchIdentity));
      await tester.pumpAndSettle();
      expect(find.text('Work'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await store.close();
    },
  );

  testWidgets('settings header opens accepted access warnings', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          startupAcceptedAccessWarningsProvider.overrideWithValue([
            ManagedStorageAclWarning(
              path: '/reviewed',
              fingerprint: 'fixture',
              grants: [],
            ),
          ]),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final warning = find.descendant(
      of: find.byType(AppBar),
      matching: find.byIcon(Icons.warning_amber_rounded),
    );
    expect(warning, findsOneWidget);
    await tester.tap(warning);
    await tester.pumpAndSettle();
    expect(find.text('/reviewed'), findsOneWidget);
  });

  testWidgets('shows the identity of the ready session', (tester) async {
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
        child: Consumer(
          builder: (ctx, ref, _) {
            container = ProviderScope.containerOf(ctx);
            return const MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: SettingsScreen(),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Enter a ready session with a known identity.
    await container
        .read(appControllerProvider.notifier)
        .completeOnboarding(
          displayName: 'Nat',
          password: 'pw',
          mode: StorageMode.hiddenSpace,
        );
    await tester.pump();
    await tester.pump();

    expect(find.text('Nat'), findsOneWidget);
    // The node id on screen is the transport's, not one onboarding invented
    // (audit XV-06).
    final nodeId = await container.read(veilTransportProvider).nodeId();
    expect(find.text(nodeId.hex), findsNothing);
    final advanced = find.byKey(const ValueKey('settings-advanced'));
    await tester.ensureVisible(advanced);
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    expect(find.text(nodeId.hex), findsOneWidget);

    // "Lock now" moved to the navigation drawer (see folder_panel_test) — the
    // settings screen must NOT offer it anymore.
    expect(find.text('Lock now'), findsNothing);
  });
}
