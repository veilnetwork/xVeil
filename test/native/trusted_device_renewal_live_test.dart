import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/log.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/settings/device_delegation_renewal.dart';
import 'package:xveil/features/settings/sovereign_secret_dialog.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/trusted_device_renewal.dart';

import '../e2e/e2e_env.dart' show freePort;

/// The native node and profile storage are real. Only the platform keychain
/// is represented by an isolated in-memory vault; a Flutter widget test has
/// no native platform plugin and must not touch a real user's keychain.
class _FixtureVault extends TrustedRenewalVault {
  final keys = <String, String>{};

  @override
  Future<String?> read(String id) async => keys[id];
  @override
  Future<void> write(String id, String value) async => keys[id] = value;
  @override
  Future<void> delete(String id) async => keys.remove(id);
}

class _FixtureApp extends AppController {
  _FixtureApp(this.owner);
  final NodeId owner;

  @override
  AppState build() =>
      AppState(AppPhase.ready, identity: Identity(nodeId: owner));
}

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['XVEIL_HV_DYLIB'];
  final skip = dylib == null || hv == null;

  testWidgets(
    'trusted certificate renewal runs against the real node without a secret dialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      Directory? root;
      HiddenVolumeStorage? storage;
      RealVeilStack? stack;
      late int previousUntil;
      late String binding;
      late _FixtureVault vault;
      late NodeId owner;

      try {
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('trusted-renewal-');
          final profile = storage = HiddenVolumeStorage.async(
            workerSpaceOpener('${root!.path}/store.hv'),
          );
          expect(
            await profile.open(password: 'fixture', createIfMissing: true),
            isTrue,
          );
          final lib = DynamicLibrary.open(dylib!);
          final phrase = veil.generateMasterPhrase();
          final bundle = veil.createHybrid512SovereignBundle(phrase);
          final code = veil.generateSovereignRecoveryCode();
          final certificate = veil.exportSovereignRecoveryCertificate(
            bundle,
            phrase,
            code,
          );
          // A distinct, valid local signing key for this test device.
          await profile.saveNodeConfig(
            EmbeddedNode.configFromPhrase(
              veil.generateMasterPhrase(),
              lib: lib,
            ),
          );
          await profile.storeFile(kSovereignBundleSetting, certificate);
          final live = stack = await RealVeilStack.startDeniable(
            storage: profile,
            runtimeDirBase: '${root!.path}/runtime',
            lib: lib,
            identityPhrase: code,
            restoringIdentity: true,
            listenPort: await freePort(),
            debugMetricsPort: await freePort(),
            useBundledSeeds: false,
            meetingPoints: const [],
          );
          owner = live.myInvite.nodeId;
          expect(owner, NodeId(certificate.sublist(6, 38)));
          binding = live.trustedRenewalBinding!;
          previousUntil = live
              .ownDeviceDelegationHealth(lib: lib)
              .validUntilUnix!;
          vault = _FixtureVault();
          expect(
            verifiesTrustedRenewalSecret(
              secret: code,
              identity: owner,
              credential: certificate,
            ),
            isTrue,
          );
          expect(
            await TrustedDeviceRenewalStore(
              vault,
            ).enable(profile, binding, code, current: () => true),
            isTrue,
          );
          // Close the first node and the native HV worker. Reopen the same
          // profile using only its ordinary unlock password, not the code.
          await live.dispose();
          stack = null;
          await profile.close();
          storage = null;
          final reopened = storage = HiddenVolumeStorage.async(
            workerSpaceOpener('${root!.path}/store.hv'),
          );
          expect(
            await reopened.open(password: 'fixture', createIfMissing: false),
            isTrue,
          );
          final restarted = stack = await RealVeilStack.startDeniable(
            storage: reopened,
            runtimeDirBase: '${root!.path}/runtime',
            lib: lib,
            listenPort: await freePort(),
            debugMetricsPort: await freePort(),
            useBundledSeeds: false,
            meetingPoints: const [],
          );
          expect(restarted.myInvite.nodeId, owner);
          expect(restarted.trustedRenewalBinding, binding);
          expect(
            restarted.ownDeviceDelegationHealth(lib: lib).validUntilUnix,
            previousUntil,
          );
          // Native certificate lifetimes are stamped in whole seconds.
          await Future<void>.delayed(const Duration(seconds: 2));
        });
        final live = stack!;
        final profile = storage!;
        late BuildContext pageContext;
        late WidgetRef pageRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appControllerProvider.overrideWith(() => _FixtureApp(owner)),
              storageProvider.overrideWithValue(profile),
              realStackProvider.overrideWith((_) => live),
              groupServiceProvider.overrideWithValue(null),
              trustedRenewalVaultProvider.overrideWithValue(vault),
            ],
            child: MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    pageContext = context;
                    pageRef = ref;
                    return const Text('test identity');
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Use the production automatic path after rebuilding the store from
        // the persisted record, not a direct native renewal with the code.
        await tester.runAsync(() async {
          await offerDeviceDelegationRenewal(
            pageContext,
            pageRef,
            automaticOnly: true,
          ).timeout(const Duration(seconds: 30));
        });
        await tester.pumpAndSettle();
        final l = AppL10n.of(pageContext);
        expect(find.byType(SovereignSecretDialog), findsNothing);
        expect(
          find.text(l.trustedDeviceRenewed),
          findsOneWidget,
          reason:
              'Visible renewal result: '
              '${tester.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text))).map((widget) => widget.data).toList()}; '
              'identity trace: ${devLogSnapshot(limit: 150).lines.where((line) => line.contains("xVeil[identity]")).toList()}',
        );
        await tester.runAsync(() async {
          final after = live.ownDeviceDelegationHealth();
          expect(after.validUntilUnix, greaterThan(previousUntil));
          expect(live.myInvite.nodeId, owner);
          expect(live.trustedRenewalBinding, binding);
          final bytes = await RealVeilStack.sovereignReceiveAddress(profile);
          expect(NodeId(bytes!), owner);
        });
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await stack?.dispose();
          await storage?.close();
          if (root != null) await root!.delete(recursive: true);
        });
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
