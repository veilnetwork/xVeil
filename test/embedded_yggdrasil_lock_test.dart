import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/notifications/notification_service.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/veil_native.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/data/vpn/vpn_backend.dart';
import 'package:xveil/features/home/menu_tiles_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/background_node_controller.dart';
import 'package:xveil/state/notifications.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/vpn_controller.dart';

class _Ready extends AppController {
  @override
  AppState build() => const AppState(AppPhase.ready);
}

class _Notifications extends NotificationService {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> cancelAllConfirmed() {
    entered.complete();
    return release.future;
  }
}

class _Vpn extends Fake implements VpnBackend {
  @override
  Future<VpnBackendState> status() async =>
      const VpnBackendState(VpnBackendPhase.unsupported);
  @override
  Future<VpnBackendState> probe() => status();
  @override
  Future<VpnBackendState> stop() => status();
}

void main() {
  final worker = Platform.environment['XV_YGG_WORKER_TEST'];
  final veil = Platform.environment['VEIL_FFI_DYLIB'];
  testWidgets(
    'menu lock retires the embedded worker before notification cleanup',
    (tester) async {
      SharedPreferences.setMockInitialValues({'onboarded': true});
      final notifications = _Notifications();
      final ready = _Ready();
      late HiddenVolumeStorage storage;
      late RealVeilStack stack;
      late ProviderContainer app;
      await tester.runAsync(() async {
        expect(ensureVeilClientLoaded(dylibPath: veil!), isTrue);
        expect(ensureHiddenVolumeLoaded(), isTrue);
        final root = await Directory.systemTemp.createTemp('xv-lock-');
        addTearDown(() => root.delete(recursive: true));
        storage = HiddenVolumeStorage.async(
          workerSpaceOpener('${root.path}/profile.hv'),
        );
        addTearDown(() async {
          if (storage.isOpen) await storage.close();
        });
        expect(
          await storage.open(password: 'mesh-lock', createIfMissing: true),
          isTrue,
        );
        await storage.saveNodeConfig(
          await File(
            'test/native/fixtures/ratchet_state_identity_0.toml',
          ).readAsString(),
        );
        await storage.putSetting(yggdrasilSetting, '1');
        final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        final port = socket.port;
        socket.close();
        stack = await RealVeilStack.startDeniable(
          storage: storage,
          runtimeDirBase: '${root.path}/rt',
          lib: DynamicLibrary.open(veil),
          listenPort: port,
          lanListen: true,
          debugMetricsPort: 0,
          useBundledSeeds: false,
          meetingPoints: const [],
          yggdrasilWorkerForTest: worker,
        );
        app = ProviderContainer(
          overrides: [
            singleSpaceStorageProvider.overrideWithValue(storage),
            appControllerProvider.overrideWith(() => ready),
            notificationServiceProvider.overrideWithValue(notifications),
            vpnBackendProvider.overrideWithValue(_Vpn()),
            backgroundServiceProvider.overrideWithValue(
              BackgroundServiceActions(start: () async {}, stop: () async {}),
            ),
          ],
        );
        app.read(realStackProvider.notifier).state = stack;
        addTearDown(() async {
          if (!notifications.release.isCompleted) {
            notifications.release.complete();
          }
          try {
            if (app.read(realStackProvider) != null) await ready.lock();
          } finally {
            app.dispose();
          }
        });
        expect(app.read(appControllerProvider).phase, AppPhase.ready);
        await app.read(prefsProvider.future);
        final mesh = stack.embeddedYggdrasil!;
        await Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return !mesh.listener.canAdvertise;
        }).timeout(const Duration(seconds: 15));
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: const MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: MenuTilesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final label = AppL10n.of(
        tester.element(find.byType(MenuTilesScreen)),
      ).settingsLockNow;
      final mesh = stack.embeddedYggdrasil!;
      expect(mesh.listener.canAdvertise, isTrue);
      final locked = Completer<void>();
      app.listen(appControllerProvider, (_, state) {
        if (state.phase == AppPhase.locked && !locked.isCompleted) {
          locked.complete();
        }
      });
      // Widget callbacks run on the binding's clock. Also let the native
      // process and storage isolate make progress between frames.
      Future<void> waitFor(Completer<void> event) async {
        for (var i = 0; i < 1000 && !event.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(event.isCompleted, isTrue);
      }

      final exited = Completer<void>();
      final subscription = mesh.connectivity.listen(
        (_) {},
        onDone: exited.complete,
      );
      addTearDown(subscription.cancel);
      await tester.tap(find.text(label));
      await waitFor(notifications.entered);
      try {
        expect(mesh.listener.canAdvertise, isFalse);
        expect(mesh.running, isFalse);
        await waitFor(exited);
        final status = await tester.runAsync(
          () => Process.run('/bin/ps', ['-p', '${mesh.pid}', '-o', 'pid=']),
        );
        expect(status!.exitCode, 1);
        expect(status.stdout, isEmpty);
        expect(app.read(realStackProvider), same(stack));
        expect(storage.isOpen, isTrue);
      } finally {
        notifications.release.complete();
        await waitFor(locked);
      }
      expect(ready.lastTeardown.complete, isTrue);
      expect(app.read(realStackProvider), isNull);
      expect(storage.isOpen, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: worker == null || veil == null,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
