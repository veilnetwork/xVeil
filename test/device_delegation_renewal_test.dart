import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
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
  group('calendar continuity before certificate renewal', () {
    final baseline = DateTime.utc(2026, 12, 9, 10);
    for (final offset in [
      const Duration(minutes: 2),
      const Duration(minutes: 5),
      const Duration(minutes: 30),
      const Duration(hours: 1),
      const Duration(days: 1),
      const Duration(days: 365),
      const Duration(days: 3650),
    ]) {
      for (final direction in [-1, 1]) {
        test('detects and confirms calendar jump ${offset * direction}', () {
          var wall = baseline;
          var elapsed = Duration.zero;
          final guard = DelegationCalendarGuard(
            wall: () => wall,
            elapsed: () => elapsed,
          );
          expect(guard.continuous, isTrue);
          elapsed += const Duration(minutes: 10);
          wall = wall.add(elapsed);
          expect(guard.continuous, isTrue);
          wall = wall.add(offset * direction);
          expect(guard.continuous, isFalse);
          final shown = guard.read();
          elapsed += const Duration(seconds: 30);
          wall = wall.add(const Duration(seconds: 30));
          expect(guard.continuous, isFalse);
          expect(guard.confirm(shown), isTrue);
          expect(guard.continuous, isTrue);
        });
      }
    }

    test('a clock correction restores continuity without confirmation', () {
      var wall = baseline;
      var elapsed = Duration.zero;
      final guard = DelegationCalendarGuard(
        wall: () => wall,
        elapsed: () => elapsed,
      );
      expect(guard.continuous, isTrue);
      wall = wall.add(const Duration(days: 3650));
      expect(guard.continuous, isFalse);
      final shown = guard.read();
      elapsed += const Duration(seconds: 10);
      wall = baseline.add(elapsed);
      expect(guard.confirm(shown), isFalse);
      expect(guard.continuous, isTrue);
    });

    test('rejects stale confirmation after another jump', () {
      var wall = baseline;
      final guard = DelegationCalendarGuard(
        wall: () => wall,
        elapsed: () => Duration.zero,
      );
      expect(guard.continuous, isTrue);
      wall = wall.add(const Duration(days: 1));
      final shown = guard.read();
      wall = wall.add(const Duration(hours: 1));
      expect(guard.confirm(shown), isFalse);
      expect(guard.continuous, isFalse);
    });
  });

  test(
    'silent renewal is retried but manual prompts remain once per certificate',
    () {
      final schedule = DelegationRenewalSchedule<String>();
      const expiring = (
        state: DeviceDelegationState.expiring,
        validUntilUnix: 100,
      );
      const expired = (
        state: DeviceDelegationState.expired,
        validUntilUnix: 100,
      );
      DelegationRenewalOffer choose(
        DeviceDelegationHealth health,
        int minutes, {
        bool canPrompt = true,
        String lease = 'one',
      }) => schedule.choose(
        lease: lease,
        health: health,
        canPrompt: canPrompt,
        now: Duration(minutes: minutes),
      );
      expect(choose(expiring, 0), DelegationRenewalOffer.automaticOnly);
      expect(
        choose((
          state: DeviceDelegationState.notYetValid,
          validUntilUnix: 100,
        ), 1),
        DelegationRenewalOffer.none,
      );
      expect(choose(expiring, 29), DelegationRenewalOffer.none);
      expect(choose(expiring, 30), DelegationRenewalOffer.automaticOnly);
      // An active chat can use trust without opening a recovery dialog.
      expect(
        choose(expired, 31, canPrompt: false),
        DelegationRenewalOffer.automaticOnly,
      );
      // The earlier silent attempt does not consume the manual opportunity.
      expect(choose(expired, 32), DelegationRenewalOffer.interactive);
      expect(choose(expired, 33), DelegationRenewalOffer.none);
      expect(choose(expired, 62), DelegationRenewalOffer.automaticOnly);
      expect(
        choose(expired, 63, lease: 'two'),
        DelegationRenewalOffer.interactive,
      );
      schedule.interrupted();
      expect(
        choose(expired, 64, lease: 'two'),
        DelegationRenewalOffer.interactive,
      );
      expect(
        choose(
          (state: DeviceDelegationState.expired, validUntilUnix: 200),
          65,
          lease: 'two',
        ),
        DelegationRenewalOffer.interactive,
      );
    },
  );

  test('publication time permits recovery with a quiet retry budget', () {
    final schedule = DelegationRenewalSchedule<String>();
    DelegationRenewalOffer choose(int until, int minute) => schedule.choose(
      lease: 'active',
      health: (state: DeviceDelegationState.notYetValid, validUntilUnix: until),
      canPrompt: true,
      canVerifyPublicationTime: true,
      now: Duration(minutes: minute),
    );
    expect(choose(100, 0), DelegationRenewalOffer.interactive);
    expect(choose(200, 1), DelegationRenewalOffer.none);
    expect(choose(200, 30), DelegationRenewalOffer.automaticOnly);
  });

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
    'a calendar jump suppresses silent renewal and requires explicit confirmation',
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
      var wall = DateTime(2026, 12, 9);
      final guard = DelegationCalendarGuard(
        wall: () => wall,
        elapsed: () => Duration.zero,
      );
      expect(guard.continuous, isTrue);
      wall = wall.add(const Duration(days: 3650));
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appControllerProvider.overrideWith(_UnlockedApp.new),
              storageProvider.overrideWithValue(storage),
              realStackProvider.overrideWith((_) => stack),
              groupServiceProvider.overrideWithValue(null),
              delegationCalendarGuardProvider.overrideWithValue(guard),
            ],
            child: MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => Column(
                    children: [
                      FilledButton(
                        onPressed: () => unawaited(
                          offerDeviceDelegationRenewal(
                            context,
                            ref,
                            expired: true,
                            automaticOnly: true,
                          ),
                        ),
                        child: const Text('auto'),
                      ),
                      FilledButton(
                        onPressed: () => unawaited(
                          offerDeviceDelegationRenewal(
                            context,
                            ref,
                            expired: true,
                          ),
                        ),
                        child: const Text('manual'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('auto'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(SovereignSecretDialog), findsNothing);
        await tester.tap(find.text('manual'));
        await tester.pumpAndSettle();
        final dialog = tester.element(find.byType(AlertDialog));
        final l = AppL10n.of(dialog);
        expect(find.text(l.deviceDelegationClockChangedTitle), findsOneWidget);
        expect(find.byType(SovereignSecretDialog), findsNothing);
        await tester.tap(
          find.text(MaterialLocalizations.of(dialog).cancelButtonLabel),
        );
        await tester.pumpAndSettle();
        expect(guard.continuous, isFalse);
        expect(find.byType(SovereignSecretDialog), findsNothing);
        await tester.tap(find.text('manual'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l.deviceDelegationClockConfirm));
        await tester.pumpAndSettle();
        expect(guard.continuous, isTrue);
        expect(find.byType(SovereignSecretDialog), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await stack.dispose();
        await storage.close();
      }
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

  testWidgets('unlock waits for confirmed expiry before opening recovery', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'network.background_permission.offer_suppressed.v1': true,
    });
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'fixture', createIfMissing: true);
    final stack = RealVeilStack.overParts(
      controller: StaticNodeController(
        const NodeStatus(phase: NodePhase.connected),
      ),
      transport: LoopbackTransport(),
      myInvite: BootstrapInvite(publicKey: Uint8List(32), nonce: Uint8List(0)),
    );
    final fixtureHealth = StateProvider<DeviceDelegationHealth>(
      (_) => (state: DeviceDelegationState.timeUnavailable, validUntilUnix: 1),
    );
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWith(_UnlockedApp.new),
          singleSpaceStorageProvider.overrideWithValue(storage),
          realStackProvider.overrideWith((_) => stack),
          groupServiceProvider.overrideWithValue(null),
          appUpdateProvider.overrideWith(_NoUpdates.new),
          whisperModelControllerProvider.overrideWith(_NoSpeech.new),
          deviceDelegationHealthProvider.overrideWith(
            (ref) => ref.watch(fixtureHealth),
          ),
        ],
        child: Consumer(
          builder: (context, _, _) {
            container = ProviderScope.containerOf(context);
            return const MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: HomeShell(),
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(SovereignSecretDialog), findsNothing);
    container.read(fixtureHealth.notifier).state = (
      state: DeviceDelegationState.expired,
      validUntilUnix: 1,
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
  testWidgets(
    'expiry behind another route does not consume the recovery prompt',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'network.background_permission.offer_suppressed.v1': true,
      });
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
      final fixtureHealth = StateProvider<DeviceDelegationHealth>(
        (_) => (state: DeviceDelegationState.current, validUntilUnix: 100),
      );
      final navigation = GlobalKey<NavigatorState>();
      late ProviderContainer container;
      Future<void> frame() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appControllerProvider.overrideWith(_UnlockedApp.new),
              singleSpaceStorageProvider.overrideWithValue(storage),
              realStackProvider.overrideWith((_) => stack),
              groupServiceProvider.overrideWithValue(null),
              appUpdateProvider.overrideWith(_NoUpdates.new),
              whisperModelControllerProvider.overrideWith(_NoSpeech.new),
              deviceDelegationHealthProvider.overrideWith(
                (ref) => ref.watch(fixtureHealth),
              ),
            ],
            child: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return MaterialApp(
                  navigatorKey: navigation,
                  localizationsDelegates: AppL10n.localizationsDelegates,
                  supportedLocales: AppL10n.supportedLocales,
                  home: const HomeShell(),
                );
              },
            ),
          ),
        );
        await frame();
        expect(find.byType(SovereignSecretDialog), findsNothing);
        unawaited(
          navigation.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text('active chat')),
            ),
          ),
        );
        await frame();
        container.read(fixtureHealth.notifier).state = (
          state: DeviceDelegationState.expired,
          validUntilUnix: 100,
        );
        await frame();
        expect(find.text('active chat'), findsOneWidget);
        expect(find.byType(SovereignSecretDialog), findsNothing);
        navigation.currentState!.pop();
        await frame();
        await tester.pump(const Duration(minutes: 1));
        await frame();
        expect(find.byType(SovereignSecretDialog), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await stack.dispose();
        await storage.close();
      }
    },
  );
}
