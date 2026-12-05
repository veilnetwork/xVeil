import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/storage_compaction_policy.dart';
import 'package:xveil/data/update/app_update.dart';
import 'package:xveil/features/home/home_shell.dart';
import 'package:xveil/features/settings/device_delegation_renewal.dart';
import 'package:xveil/features/settings/sovereign_secret_dialog.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/app_update_controller.dart';
import 'package:xveil/state/device_delegation_health.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/whisper_model_controller.dart';

import 'support/fake_hv_container.dart';

class _UnlockedApp extends AppController {
  @override
  AppState build() => AppState(
    AppPhase.ready,
    identity: Identity(nodeId: NodeId(Uint8List(32))),
  );

  @override
  Future<String?> containerHardeningWarning() async => null;

  @override
  Future<({CompactionOfferVerdict verdict, CompactionEstimate estimate})?>
  compactionOffer({DateTime? now}) async => null;
}

class _NoUpdates extends AppUpdateController {
  @override
  Future<void> checkIfDue({DateTime? now, AppUpdateChecker? checker}) async {}
}

class _NoSpeech extends WhisperModelController {
  @override
  WhisperModelState build() => const WhisperModelState();
  @override
  Future<void> ensureDownloadedInBackground() async {}
}

void main() {
  test(
    'durable renewal and live-node acknowledgement are different outcomes',
    () async {
      var applied = 0;
      Future<bool> apply(bool result) async {
        applied++;
        return result;
      }

      expect(
        await renewAndApplyDeviceDelegation(
          renew: () async => false,
          apply: () => apply(true),
          stillCurrent: () => true,
        ),
        DeviceRenewalOutcome.failed,
      );
      expect(applied, 0);
      expect(
        await renewAndApplyDeviceDelegation(
          renew: () async => true,
          apply: () => apply(false),
          stillCurrent: () => true,
        ),
        DeviceRenewalOutcome.savedRestartRequired,
      );
      expect(
        await renewAndApplyDeviceDelegation(
          renew: () async => true,
          apply: () async => throw StateError('ack lost'),
          stillCurrent: () => true,
        ),
        DeviceRenewalOutcome.savedRestartRequired,
      );
      expect(
        await renewAndApplyDeviceDelegation(
          renew: () async => true,
          apply: () => apply(true),
          stillCurrent: () => true,
        ),
        DeviceRenewalOutcome.applied,
      );
      expect(applied, 2);
    },
  );

  test(
    'identity switched while saving cannot apply to replacement stack',
    () async {
      var current = true;
      final saved = Completer<bool>();
      final renewal = renewAndApplyDeviceDelegation(
        renew: () => saved.future,
        apply: () async => throw StateError('must not apply after switch'),
        stillCurrent: () => current,
      );
      current = false;
      saved.complete(true);
      expect(await renewal, DeviceRenewalOutcome.sessionEnded);
    },
  );

  testWidgets(
    'expiry prompt explains why and asks for recovery secret, not unlock password',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Builder(
            builder: (context) {
              final l = AppL10n.of(context);
              return SovereignSecretDialog(
                title: l.deviceDelegationExpiredHeadline,
                explanation: l.deviceDelegationExpiredDetail,
                confirmLabel: l.devicesRenewNow,
                fieldLabel: l.devicesRecoveryCode,
                helperText: l.devicesRecoveryCodeHint,
                isRecoveryCode: true,
              );
            },
          ),
        ),
      );
      final l = AppL10n.of(tester.element(find.byType(SovereignSecretDialog)));
      expect(find.text(l.deviceDelegationExpiredHeadline), findsOneWidget);
      expect(find.text(l.deviceDelegationExpiredDetail), findsOneWidget);
      expect(find.text(l.devicesRecoveryCode), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText,
        isTrue,
      );
      expect(find.text(l.devicesRenewNow), findsOneWidget);
    },
  );

  testWidgets(
    'recovery can be offered before the group signer is available, once',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'fixture', createIfMissing: true);
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(
          const NodeStatus(phase: NodePhase.connected),
        ),
        transport: LoopbackTransport(),
        myInvite: BootstrapInvite(
          publicKey: Uint8List(32),
          nonce: Uint8List(0),
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appControllerProvider.overrideWith(_UnlockedApp.new),
            storageProvider.overrideWithValue(storage),
            realStackProvider.overrideWith((_) => stack),
            groupServiceProvider.overrideWithValue(null),
          ],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => FilledButton(
                  onPressed: () {
                    unawaited(
                      offerDeviceDelegationRenewal(context, ref, expired: true),
                    );
                    unawaited(
                      offerDeviceDelegationRenewal(context, ref, expired: true),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(SovereignSecretDialog)));
      expect(find.byType(SovereignSecretDialog), findsOneWidget);
      expect(find.text(l.deviceDelegationExpiredDetail), findsOneWidget);
      expect(find.text(l.devicesPhrase), findsOneWidget);
      await tester.tap(
        find.text(
          MaterialLocalizations.of(
            tester.element(find.byType(SovereignSecretDialog)),
          ).cancelButtonLabel,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SovereignSecretDialog), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await stack.dispose();
      await storage.close();
    },
  );

  testWidgets('unlock home automatically opens the expired credential prompt', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'fixture', createIfMissing: true);
    final stack = RealVeilStack.overParts(
      controller: StaticNodeController(
        const NodeStatus(phase: NodePhase.connected),
      ),
      transport: LoopbackTransport(),
      myInvite: BootstrapInvite(publicKey: Uint8List(32), nonce: Uint8List(0)),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWith(_UnlockedApp.new),
          singleSpaceStorageProvider.overrideWithValue(storage),
          realStackProvider.overrideWith((_) => stack),
          groupServiceProvider.overrideWithValue(null),
          appUpdateProvider.overrideWith(_NoUpdates.new),
          whisperModelControllerProvider.overrideWith(_NoSpeech.new),
          deviceDelegationHealthProvider.overrideWithValue((
            state: DeviceDelegationState.expired,
            validUntilUnix: 1,
          )),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: HomeShell(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(SovereignSecretDialog), findsOneWidget);
    final l = AppL10n.of(tester.element(find.byType(SovereignSecretDialog)));
    expect(find.text(l.deviceDelegationExpiredDetail), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await stack.dispose();
    await storage.close();
  });
}
