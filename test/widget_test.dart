import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:xveil/app.dart';
import 'package:xveil/features/splash/splash_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/routing/router.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/model_exchange_service.dart';
import 'package:xveil/state/public_directory_providers.dart';
import 'package:xveil/state/public_directory_service.dart';
import 'package:xveil/state/folder_sync_controller.dart';

import 'support/fake_messaging.dart';
import 'support/fake_setting_storage.dart';

class _DirectoryBootProbe extends Fake implements PublicDirectoryService {
  final changes = StreamController<PublicDirectoryStatus>.broadcast();
  int starts = 0;
  @override
  Stream<PublicDirectoryStatus> get statusChanges => changes.stream;
  @override
  PublicDirectoryStatus get status => const PublicDirectoryStatus();
  @override
  Future<void> start() async {
    starts++;
  }
}

class _FolderSyncBootProbe extends FolderSyncController {
  int builds = 0;
  @override
  List<FolderSyncPairView> build() {
    builds++;
    return const [];
  }
}

void main() {
  testWidgets('configured desktop folder sync starts without opening settings', (
    tester,
  ) async {
    final controller = _FolderSyncBootProbe();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderSyncAutomationProvider.overrideWithValue(true),
          folderSyncControllerProvider.overrideWith(() => controller),
        ],
        child: const XVeilApp(),
      ),
    );
    await tester.pump();
    expect(controller.builds, 1);
    await tester.pumpWidget(const SizedBox());
  });


  testWidgets('public directory starts without visiting cloud storage', (
    tester,
  ) async {
    final directory = _DirectoryBootProbe();
    addTearDown(directory.changes.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          publicDirectoryServiceProvider.overrideWithValue(directory),
        ],
        child: const XVeilApp(),
      ),
    );
    await tester.pump();
    expect(directory.starts, 1);
    await tester.pumpWidget(const SizedBox());
  });


  testWidgets('a failed identity selection is reported on the current screen', (
    tester,
  ) async {
    final controller = _SelectionController();
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => const Scaffold())],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWith(() => controller),
          routerProvider.overrideWithValue(router),
        ],
        child: const XVeilApp(),
      ),
    );
    await tester.pump();
    final l = AppL10n.of(tester.element(find.byType(Scaffold)));
    controller.fail(IdentitySelectionFailure.unreadableProfile);
    await tester.pumpAndSettle();
    expect(find.text(l.identitySelectionUnreadable), findsOneWidget);
    controller.fail(IdentitySelectionFailure.damagedProfile);
    await tester.pumpAndSettle();
    expect(find.text(l.identitySelectionDamaged), findsOneWidget);
  });

  testWidgets(
    'model inventory responder is attached without visiting settings',
    (tester) async {
      final messaging = FakeMessagingForModels();
      var constructed = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            modelExchangeServiceProvider.overrideWith((ref) {
              constructed++;
              final service = ModelExchangeService(
                messaging: messaging,
                storage: FakeSettingStorage(),
                translateRoot: () async => null,
                speechRoot: () async => null,
              );
              ref.onDispose(service.dispose);
              return service;
            }),
          ],
          child: const XVeilApp(),
        ),
      );
      await tester.pump();
      expect(constructed, 1);
      expect(messaging.onModelInventoryRequest, isNotNull);
      expect(messaging.onModelInventoryOffer, isNotNull);
      expect(find.byType(SplashScreen), findsOneWidget);
    },
  );

  testWidgets('boots to the splash screen', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: XVeilApp()));
    await tester.pump();
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SplashScreen),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
  });
}

class _SelectionController extends AppController {
  @override
  AppState build() => const AppState(AppPhase.ready);

  void fail(IdentitySelectionFailure failure) {
    state = state.copyWith(identitySelectionFailure: failure);
  }
}
