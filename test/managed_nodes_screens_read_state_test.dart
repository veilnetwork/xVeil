import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/managed_node.dart';
import 'package:xveil/features/network/node_fleet_update_screen.dart';
import 'package:xveil/features/network/node_management_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/managed_nodes_controller.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_setting_storage.dart';

class _ReadyController extends AppController {
  @override
  AppState build() => const AppState(AppPhase.ready);
}

class _DeferredRegistry extends FakeSettingStorage {
  Completer<String?> read = Completer<String?>();

  @override
  Future<String?> getSetting(String key) => read.future;
}

const _node = ManagedNode(
  id: 'known',
  label: 'Known node',
  sshHost: 'example.invalid',
  sshUser: 'owner',
);

void main() {
  for (final (name, screen) in [
    ('detail', const NodeManagementScreen(nodeId: 'known')),
    ('fleet', const NodeFleetUpdateScreen()),
  ]) {
    testWidgets('$name distinguishes loading, failed and recovered registry', (
      tester,
    ) async {
      final storage = _DeferredRegistry();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          storageProvider.overrideWithValue(storage),
          appControllerProvider.overrideWith(_ReadyController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: screen,
          ),
        ),
      );
      final l = AppL10n.of(tester.element(find.byType(Scaffold)));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text(l.nodesEmpty), findsNothing);
      expect(find.text(l.fleetUpdateNothing), findsNothing);

      storage.read.completeError(StateError('read failed'));
      await tester.pumpAndSettle();
      expect(find.text(l.errorLoadFailed), findsOneWidget);
      expect(find.text(l.nodesEmpty), findsNothing);
      expect(find.text(l.fleetUpdateNothing), findsNothing);
      expect(find.text(l.fleetUpdateCheck), findsNothing);
      expect(find.text(l.nodeInventory), findsNothing);

      storage.read = Completer<String?>();
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      storage.read.complete(ManagedNode.encodeList([_node]));
      await tester.pumpAndSettle();
      expect(find.text(l.errorLoadFailed), findsNothing);
      if (name == 'detail') {
        expect(find.text(_node.label), findsOneWidget);
        expect(find.text(l.nodeInventory), findsOneWidget);
      } else {
        final check = tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text(l.fleetUpdateCheck),
            matching: find.byType(OutlinedButton),
          ),
        );
        expect(check.onPressed, isNotNull);
      }

      // A refresh must not show the last snapshot as current.
      storage.read = Completer<String?>();
      container.invalidate(managedNodesProvider);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text(l.nodeInventory), findsNothing);
      expect(find.text(l.fleetUpdateCheck), findsNothing);
      storage.read.completeError(StateError('second read failed'));
      await tester.pumpAndSettle();
      expect(find.text(l.errorLoadFailed), findsOneWidget);
      expect(find.text(_node.label), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
