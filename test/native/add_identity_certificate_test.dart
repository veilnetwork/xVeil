@Timeout(Duration(minutes: 4))
library;

import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/managed_fs_platform.dart';
import 'package:xveil/data/storage/profile_storage_router.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/sovereign_recovery.dart';
import 'package:xveil/domain/storage_protection.dart';
import 'package:xveil/features/onboarding/recovery_certificate_step.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/storage_router_providers.dart';

import '../support/fake_hv_container.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'certificate restores its address into a separate encrypted child before roster publication',
    () async {
      SharedPreferences.setMockInitialValues({});
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final fixture = Directory.systemTemp.createTempSync('xv-add-cert-');
      final profile = '${fixture.path}/profile';
      expect(const ManagedFsPlatform().createPrivateDirectory(profile), isTrue);
      final legacy = FakeHvContainer();
      final router = await ProfileStorageRouter.open(
        profileDirectory: profile,
        legacyFactory: legacy.storage,
      );
      final c = ProviderContainer(
        overrides: [
          profileStorageRouterProvider.overrideWithValue(router),
          singleSpaceStorageProvider.overrideWith((ref) {
            ref.watch(storageRouteRevisionProvider);
            return router.storage;
          }),
          deniableBootProvider.overrideWithValue(
            DeniableBootConfig(runtimeDir: profile),
          ),
        ],
      );
      try {
        final ctrl = c.read(appControllerProvider.notifier);
        ctrl.debugDeniableStackStarter = (_) async =>
            throw StateError('offline test');
        await c.read(prefsProvider.future);
        await Future<void>.delayed(Duration.zero);
        await ctrl.completeOnboarding(
          password: 'source',
          mode: StorageMode.plain,
          protection: StorageProtection.encrypted,
        );
        final original = mintSovereignIdentity();
        final cert = SovereignRecoveryCertificate.parse(original.certificate);
        expect(
          await ctrl.addIdentity(
            masterPassword: 'space',
            label: 'restored',
            password: 'child',
            certificate: (
              bytes: cert.bytes,
              secret: original.code,
              fromFile: true,
            ),
            anonymous: true,
          ),
          isTrue,
        );
        expect(ctrl.isIdentityAnonymous('restored'), isTrue);
        expect(
          await router.storage.getSetting(kRecoveryCertificateSavedSetting),
          '1',
        );
        final files = decodeSovereignIdentity(
          (await readSovereignMaterial(router.storage, strict: true))!,
        )!;
        expect(
          EmbeddedNode.identityDocumentNodeId(files[kIdentityDocumentFile]!),
          original.nodeId.bytes,
        );
        await ctrl.lock();
        await ctrl.unlock('space');
        expect(c.read(appControllerProvider).identities, contains('restored'));
        await ctrl.lock();
      } finally {
        c.dispose();
        await router.close();
        fixture.deleteSync(recursive: true);
      }
    },
    skip: Platform.environment['VEIL_FFI_DYLIB'] == null,
  );
}
