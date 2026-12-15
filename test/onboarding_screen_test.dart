import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:file_picker/src/platform/file_picker_method_channel.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/secure_screen.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/features/onboarding/onboarding_screen.dart';
import 'package:xveil/features/onboarding/archive_restore_step.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/providers.dart';

import 'support/onboarding_walk.dart';

/// A node controller with no timers (FakeNodeController uses delayed/periodic
/// timers that leak past a widget test).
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

/// A phrase shaped the way the native generator hands one over.
///
/// Injected explicitly because the screen now REFUSES to create an identity
/// when the generator has nothing to give. It used to substitute 24 words of
/// its own and carry on, which is also why most of these tests passed without
/// ever naming a generator: they were exercising that substitute, not the path
/// a person takes.
String _phraseOf24() => List.generate(24, (i) => 'word${i + 1}').join(' ');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'a password protected onboarding archive can be retried on the selected file',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('xveil_restore_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/archive.xveilbk');
      const password = 'fixture archive password';

      final config =
          '[identity]\n'
          'public_key = "${base64Encode(Uint8List(32))}"\n'
          'nonce = "${base64Encode(Uint8List(8))}"\n'
          'algo = "ed25519"';
      Future<void> writeArchive(
        String nodeId,
        String password, {
        int createdMs = 1,
      }) async {
        final bytes = BytesBuilder();
        final writer = await DataTransferWriter.open(
          sink: (chunk) async => bytes.add(chunk),
          header: TransferHeader(
            createdMs: createdMs,
            nodeIdHex: nodeId,
            includesIdentity: true,
            includesFiles: false,
          ),
          password: password,
          cost: TransferSeal(
            salt: Uint8List(16),
            memoryKib: 32,
            iterations: 1,
            parallelism: 1,
            chunkBytes: 1024,
          ),
        );
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.identity,
            payload: utf8.encode(config),
          ),
        );
        await writer.close();
        file.writeAsBytesSync(bytes.takeBytes());
      }

      final originalNodeId = ArchivePreview(
        nodeIdHex: '',
        createdMs: 1,
        includesIdentity: true,
        sealed: false,
        identityToml: config,
      ).deviceNodeIdHex!;
      await writeArchive(originalNodeId, password, createdMs: 8640000000000001);
      final picker = MethodChannelFilePicker();
      final savedPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = picker;
      final messenger = tester.binding.defaultBinaryMessenger;
      var pickCalls = 0;
      messenger.setMockMethodCallHandler(picker.methodChannel, (_) async {
        pickCalls++;
        return [
          {
            'name': 'archive.xveilbk',
            'path': file.path,
            'size': file.lengthSync(),
          },
        ];
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(picker.methodChannel, null);
        FilePickerPlatform.instance = savedPicker;
      });

      await tester.binding.setSurfaceSize(const Size(800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: OnboardingScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      AppL10n l() => AppL10n.of(tester.element(find.byType(OnboardingScreen)));
      expect(find.byTooltip(l().loginHint), findsOneWidget);
      expect(find.text(l().loginSetup), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text(l().loginSetup), findsNothing);
      expect(find.text(l().storageHiddenTitle), findsNothing);
      await tester.tap(find.byTooltip(l().loginHint));
      await tester.pumpAndSettle();
      final restore = find.text(l().onboardRestoreFromArchive);
      Future<void> startRestore() async {
        await tester.ensureVisible(restore);
        await tester.pumpAndSettle();
        await tester.tap(restore);
        await tester.pumpAndSettle();
        await tester.tap(find.text(l().onboardArchivePick));
      }

      Future<void> waitForText(String text) async {
        final finder = find.text(text);
        for (var i = 0; i < 75 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(finder, findsOneWidget);
        await tester.pumpAndSettle();
      }

      await startRestore();
      await waitForText(l().transferCorrupt);
      expect(find.text(l().onboardArchiveUnlock), findsNothing);
      expect(tester.takeException(), isNull);

      file.writeAsStringSync('$kDataTransferMagic\n{"v":2}\n');
      await tester.tap(find.text(l().onboardArchivePick));
      await waitForText(l().transferUnsupportedVersion);
      expect(find.text(l().transferCorrupt), findsNothing);
      await writeArchive(originalNodeId, password);
      await tester.tap(find.text(l().onboardArchivePick));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(restore, findsOneWidget);
      await startRestore();
      await waitForText(l().onboardArchiveUnlock);
      expect(find.text(l().onboardArchiveBad), findsNothing);
      file.renameSync('${directory.path}/original.xveilbk');
      await writeArchive('bc' * 32, 'replacement password');
      final field = find.byType(TextField);
      await tester.enterText(field, 'wrong password');
      await tester.pump();
      await tester.tap(find.text(l().onboardArchiveUnlock));
      await waitForText(l().transferBadPassword);
      await tester.enterText(field, password);
      await tester.pump();
      await tester.tap(find.text(l().onboardArchiveUnlock));
      await waitForText(l().onboardArchiveNoCredential);
      expect(
        find.textContaining(originalNodeId.substring(0, 16)),
        findsOneWidget,
      );
      expect(find.textContaining('bc' * 8), findsNothing);
      expect(find.text(l().onboardArchiveUnlock), findsNothing);
      expect(pickCalls, 4);
      await tester.tap(find.text(l().onboardArchiveContinue));
      await tester.pumpAndSettle();
      expect(find.text(l().onboardArchiveTitle), findsNothing);
      expect(find.text(l().actionContinue), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('create-identity wizard completes into a ready session', (
    tester,
  ) async {
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
        child: Consumer(
          builder: (ctx, ref, _) {
            container = ProviderScope.containerOf(ctx);
            return MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: OnboardingScreen(
                generatePhrase: _phraseOf24,
                mintIdentity: fakeMintedIdentity,
                saveCertificate: fakeSaveCertificate,
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    AppL10n l() => AppL10n.of(tester.element(find.byType(OnboardingScreen)));

    // 0 welcome -> Continue
    await tester.tap(find.text(l().actionContinue));
    await tester.pumpAndSettle();
    // No dead "import backup" affordance: recovery phrase is the only restore
    // path until a deniable export/import format actually exists.
    expect(find.byIcon(Icons.file_open_outlined), findsNothing);
    // 1 choose -> Create a new identity
    await tester.tap(find.text(l().onboardCreateIdentity));
    await tester.pumpAndSettle();
    // 2 recovery -> confirm checkbox, Continue. Both sit below word 24 in
    // the step's own scroll now, so the walk scrolls to them.
    await confirmRecoveryPhrase(tester, continueLabel: l().actionContinue);
    // 3 storage -> Continue (default hidden space)
    await tester.tap(find.text(l().actionContinue));
    await tester.pumpAndSettle();
    // 7 network entry -> Continue (default: keep the shared seed nodes)
    await tester.tap(find.text(l().actionContinue));
    await tester.pumpAndSettle();
    // 4 password -> enter + repeat + Done
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'test123');
    await tester.enterText(fields.at(1), 'test123');
    await tester.tap(find.text(l().actionDone));
    // The submit button shows a spinner and (in the real app) the router
    // navigates away on ready — here we just pump bounded frames for the
    // async completeOnboarding to finish, then assert.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(container.read(appControllerProvider).phase, AppPhase.ready);
  });

  group('linking to a device you already use', () {
    // A second device joins an existing device group. It must NOT be walked
    // through the sovereign ritual: the 24 words it would be told to write
    // down restore an identity it never owns, and the person already has the
    // real phrase on the device they are linking from. What it needs is a
    // temporary identity good enough to reach the network and be adopted.

    Future<ProviderContainer> pump(WidgetTester tester) async {
      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
          child: Consumer(
            builder: (ctx, ref, _) {
              container = ProviderScope.containerOf(ctx);
              return MaterialApp(
                localizationsDelegates: AppL10n.localizationsDelegates,
                supportedLocales: AppL10n.supportedLocales,
                home: OnboardingScreen(
                  generatePhrase: _phraseOf24,
                  mintIdentity: fakeMintedIdentity,
                  saveCertificate: fakeSaveCertificate,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    AppL10n l(WidgetTester tester) =>
        AppL10n.of(tester.element(find.byType(OnboardingScreen)));

    Future<void> toChoosePath(WidgetTester tester) async {
      await tester.tap(find.text(l(tester).loginSetup));
      await tester.pumpAndSettle();
    }

    testWidgets('the link path reaches ready and asks for no phrase', (
      tester,
    ) async {
      final container = await pump(tester);
      await toChoosePath(tester);
      await tester.tap(find.text(l(tester).onboardLinkDevice));
      await tester.pumpAndSettle();

      expect(find.text(l(tester).linkSetupTitle), findsOneWidget);
      expect(find.text(l(tester).onboardCertFreshTitle), findsNothing);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.byKey(const Key('onboarding-network-auto')), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding-network-auto')));
      await tester.pumpAndSettle();
      expect(find.text(l(tester).linkManualHint), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding-network-auto')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(l(tester).settingsAdvanced));
      await tester.tap(find.text(l(tester).settingsAdvanced));
      await tester.pumpAndSettle();
      expect(find.text(l(tester).storageTitle), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'discard');
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l(tester).onboardLinkDevice));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(tester.widget<TextField>(fields.first).controller!.text, isEmpty);
      await tester.enterText(fields.at(0), 'test123');
      await tester.enterText(fields.at(1), 'test123');
      await tester.ensureVisible(find.text(l(tester).actionContinue));
      await tester.tap(find.text(l(tester).actionContinue));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(container.read(appControllerProvider).phase, AppPhase.ready);
      expect(
        container.read(pendingDeviceLinkProvider),
        isTrue,
        reason:
            'the session must open on the device-link screen; without '
            'this the user lands on chats as a stranger to their own account',
      );
    });

    testWidgets('the create path does NOT arm the device-link handoff', (
      tester,
    ) async {
      // Guards the flag against firing for everyone: a create-path user
      // hijacked onto the link screen would be told to approve a device from
      // an account that does not exist yet.
      final container = await pump(tester);
      await toChoosePath(tester);
      await tester.tap(find.text(l(tester).onboardCreateIdentity));
      await tester.pumpAndSettle();
      await confirmRecoveryPhrase(
        tester,
        continueLabel: l(tester).actionContinue,
      );
      await tester.tap(find.text(l(tester).actionContinue));
      await tester.pumpAndSettle();
      // 7 network entry -> Continue (default: keep the shared seed nodes)
      await tester.tap(find.text(l(tester).actionContinue));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'test123');
      await tester.enterText(fields.at(1), 'test123');
      await tester.tap(find.text(l(tester).actionDone));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(container.read(appControllerProvider).phase, AppPhase.ready);
      expect(container.read(pendingDeviceLinkProvider), isFalse);
    });

    testWidgets('backing out of link and creating instead clears the intent', (
      tester,
    ) async {
      // The intent is a field that outlives the step. Someone who opens the
      // link path, changes their mind, and creates an identity would otherwise
      // finish as a device sitting on the join screen waiting for an approval
      // that is never coming.
      final container = await pump(tester);
      await toChoosePath(tester);
      await tester.tap(find.text(l(tester).onboardLinkDevice));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();

      expect(
        find.text(l(tester).onboardCreateIdentity),
        findsOneWidget,
        reason: 'back from the link step lands on the path choice, not welcome',
      );
      await tester.tap(find.text(l(tester).onboardCreateIdentity));
      await tester.pumpAndSettle();
      await confirmRecoveryPhrase(
        tester,
        continueLabel: l(tester).actionContinue,
      );
      await tester.tap(find.text(l(tester).actionContinue));
      await tester.pumpAndSettle();
      // 7 network entry -> Continue (default: keep the shared seed nodes)
      await tester.tap(find.text(l(tester).actionContinue));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'test123');
      await tester.enterText(fields.at(1), 'test123');
      await tester.tap(find.text(l(tester).actionDone));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(container.read(appControllerProvider).phase, AppPhase.ready);
      expect(container.read(pendingDeviceLinkProvider), isFalse);
    });
  });

  group('the password step is the last chance to get it right', () {
    // There is no recovery path for the container password: no reset, no
    // escrow, nothing to email. A password accepted here that is not the one
    // the person thinks they chose costs them everything they will ever put in
    // the app, on the very first screen. Both guards below existed and neither
    // was covered -- the whole suite passed with the confirmation check
    // deleted.

    /// Walk the create-identity wizard as far as the password step.
    Future<ProviderContainer> reachPasswordStep(WidgetTester tester) async {
      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
          child: Consumer(
            builder: (ctx, ref, _) {
              container = ProviderScope.containerOf(ctx);
              return MaterialApp(
                localizationsDelegates: AppL10n.localizationsDelegates,
                supportedLocales: AppL10n.supportedLocales,
                home: OnboardingScreen(
                  generatePhrase: _phraseOf24,
                  mintIdentity: fakeMintedIdentity,
                  saveCertificate: fakeSaveCertificate,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      AppL10n l() => AppL10n.of(tester.element(find.byType(OnboardingScreen)));
      await tester.tap(find.text(l().actionContinue));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l().onboardCreateIdentity));
      await tester.pumpAndSettle();
      await confirmRecoveryPhrase(tester, continueLabel: l().actionContinue);
      await tester.tap(find.text(l().actionContinue));
      await tester.pumpAndSettle();
      // 7 network entry -> Continue (default: keep the shared seed nodes)
      await tester.tap(find.text(l().actionContinue));
      await tester.pumpAndSettle();
      return container;
    }

    Future<void> submit(WidgetTester tester, String pw, String repeat) async {
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), pw);
      await tester.enterText(fields.at(1), repeat);
      await tester.tap(
        find.text(
          AppL10n.of(tester.element(find.byType(OnboardingScreen))).actionDone,
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('a mistyped confirmation does NOT create the container', (
      tester,
    ) async {
      final container = await reachPasswordStep(tester);
      final l = AppL10n.of(tester.element(find.byType(OnboardingScreen)));
      await submit(tester, 'correct-horse', 'correct-hosre');

      expect(
        container.read(appControllerProvider).phase,
        isNot(AppPhase.ready),
        reason:
            'the container would be sealed with a password they never '
            'chose, and nothing can open it afterwards',
      );
      expect(find.text(l.onboardPasswordMismatch), findsOneWidget);
    });

    testWidgets('a too-short password does NOT create the container', (
      tester,
    ) async {
      final container = await reachPasswordStep(tester);
      final l = AppL10n.of(tester.element(find.byType(OnboardingScreen)));
      await submit(tester, '123', '123');

      expect(
        container.read(appControllerProvider).phase,
        isNot(AppPhase.ready),
      );
      expect(find.text(l.onboardPasswordTooShort), findsOneWidget);
    });

    testWidgets('correcting the mistake then proceeds', (tester) async {
      // Without this the pair above would also pass on a step that can never
      // succeed at all -- "it refused" has to be distinguishable from "it is
      // broken".
      final container = await reachPasswordStep(tester);
      await submit(tester, 'correct-horse', 'correct-hosre');
      expect(
        container.read(appControllerProvider).phase,
        isNot(AppPhase.ready),
      );

      await submit(tester, 'correct-horse', 'correct-horse');
      expect(container.read(appControllerProvider).phase, AppPhase.ready);
    });
  });

  testWidgets('a device that cannot make a phrase creates no identity', (
    tester,
  ) async {
    // The generator answers null when the native library cannot produce a
    // phrase. That used to be papered over: the screen handed out 24 words of
    // its own, showed a warning beside them, and let the person carry on —
    // they wrote down something that looks exactly like a recovery phrase,
    // confirmed it, and got an identity those words restore NOTHING of. The
    // one failure a recovery phrase exists to prevent, wearing the ordinary
    // path's clothes.
    //
    // ASKED FOR, not inherited from the environment: this used to reach that
    // path by the library being absent, which is true in CI and false in
    // production. A path this important is chosen, not hoped for.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: OnboardingScreen(
            validatePhrase: (_) => true,
            generatePhrase: () => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    AppL10n l() => AppL10n.of(tester.element(find.byType(OnboardingScreen)));

    await tester.tap(find.text(l().actionContinue));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l().onboardCreateIdentity));
    await tester.pumpAndSettle();

    // WHERE THE REFUSAL LIVES NOW. The ceremony no longer shows words, so
    // there is no phrase step to be kept away from — the mint itself refuses
    // when the generator has nothing to give, and the step says so and offers
    // no way past. The invariant is the same one: a device that cannot make a
    // real key does not get an identity.
    expect(find.text(l().onboardCertFreshFailed), findsOneWidget);
    expect(
      find.text(l().devicesSaveCertificate),
      findsNothing,
      reason:
          'nothing was minted, so there is nothing to offer for saving — the '
          'step explains itself either way, which is why the explanation is '
          'not what tells these two apart',
    );

    // And there is no way onward. Pressing whatever is there must not reach
    // storage: an identity nothing can restore is not one to walk past.
    final onward = find.text(l().onboardCertContinue);
    if (onward.evaluate().isNotEmpty) {
      await tester.ensureVisible(onward);
      await tester.pumpAndSettle();
      await tester.tap(onward, warnIfMissed: false);
      await tester.pumpAndSettle();
    }
    expect(find.text(l().storageTitle), findsNothing);
  });

  testWidgets('CONTROL: with a generator the same tap goes on to the phrase', (
    tester,
  ) async {
    // Vacuity guard: a screen that refused every create would satisfy the
    // assertions above while making the app unusable.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: OnboardingScreen(
            validatePhrase: (_) => true,
            generatePhrase: _phraseOf24,
            mintIdentity: fakeMintedIdentity,
            saveCertificate: fakeSaveCertificate,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    AppL10n l() => AppL10n.of(tester.element(find.byType(OnboardingScreen)));

    await tester.tap(find.text(l().actionContinue));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l().onboardCreateIdentity));
    await tester.pumpAndSettle();

    // Vacuity guard for the test above: with a working mint the same tap
    // arrives at a certificate that can be saved. A screen that refused every
    // create would satisfy the refusal assertions and make the app unusable.
    expect(find.text(l().onboardCertFreshTitle), findsOneWidget);
    expect(find.text(l().onboardCertFreshFailed), findsNothing);
    expect(
      find.text(l().devicesSaveCertificate),
      findsOneWidget,
      reason: 'the identity was minted and its only copy can be kept',
    );
  });

  group('the 24 words are kept off any screenshot', () {
    // The recovery step shows, in plain words, everything needed to become this
    // person — and nothing in the app had ever asked the platform not to
    // capture the screen (audit X-11). Asserted on the REAL wizard rather than
    // on the guard widget alone, because the thing that can silently regress is
    // the wiring: the guard staying behind while the step moves.

    late List<bool> secureCalls;

    setUp(() {
      secureCalls = [];
      secureScreen.debugReset();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(SecureScreen.channelName),
            (call) async {
              if (call.method == 'setSecure') {
                secureCalls.add((call.arguments as Map)['secure'] as bool);
              }
              return null;
            },
          );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(SecureScreen.channelName),
            null,
          );
      secureScreen.debugReset();
    });

    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [nodeControllerProvider.overrideWithValue(_NoopNode())],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: OnboardingScreen(
              validatePhrase: (_) => true,
              generatePhrase: _phraseOf24,
              mintIdentity: fakeMintedIdentity,
              saveCertificate: fakeSaveCertificate,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    AppL10n l(WidgetTester tester) =>
        AppL10n.of(tester.element(find.byType(OnboardingScreen)));

    testWidgets(
      'the phrase step secures the screen and the next one frees it',
      (tester) async {
        await pump(tester);
        await tester.tap(find.text(l(tester).actionContinue));
        await tester.pumpAndSettle();
        expect(
          secureCalls,
          isEmpty,
          reason:
              'the welcome and path steps carry nothing worth securing — a '
              'flag held app-wide would black out this app\'s own screen share',
        );

        await tester.tap(find.text(l(tester).onboardCreateIdentity));
        await tester.pumpAndSettle();
        // The certificate step, which is where creating an identity goes now.
        // It shows a whole recovery capability at once — the file and the code
        // that opens it — so it is the screen that must not reach a recording.
        expect(find.text(l(tester).onboardCertFreshTitle), findsOneWidget);
        expect(
          secureCalls,
          [true],
          reason: 'the certificate and its code are on screen unprotected',
        );

        // Off the step -> the flag goes back, so sharing works again.
        await confirmRecoveryPhrase(
          tester,
          continueLabel: l(tester).actionContinue,
        );
        expect(find.text(l(tester).storageTitle), findsOneWidget);
        expect(secureCalls, [true, false]);
      },
    );
  });
}
