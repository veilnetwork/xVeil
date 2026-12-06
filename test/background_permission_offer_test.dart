import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/features/network/background_permission_offer.dart';
import 'package:xveil/features/network/network_screen.dart';
import 'package:xveil/features/settings/chats_settings_screen.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/l10n/app_localizations_en.dart';
import 'package:xveil/state/background_node_controller.dart';
import 'package:xveil/state/providers.dart';

void main() {
  group('shouldOfferBackgroundPermission', () {
    test('an OS exemption alone does not enable the background node', () {
      expect(
        shouldOfferBackgroundPermission(
          onAndroid: true,
          exempt: true,
          suppressed: false,
        ),
        isTrue,
      );
    });

    test('unknown OS status does not repeat an already accepted offer', () {
      expect(shouldOfferBackgroundPermission(
        onAndroid: true, exempt: null, suppressed: false,
        backgroundEnabled: true,
      ), false);
      expect(shouldOfferBackgroundPermission(
        onAndroid: true, exempt: null, suppressed: false,
      ), true);
    });

    test('only offers unfinished setup without an explicit opt-out', () {
      for (final android in [false, true]) {
        for (final exempt in [false, true]) {
          for (final suppressed in [false, true]) {
            for (final enabled in <bool?>[null, false, true]) {
              final expected =
                  android &&
                  !suppressed &&
                  (enabled == null || (enabled && !exempt));
              expect(
                shouldOfferBackgroundPermission(
                  onAndroid: android,
                  exempt: exempt,
                  suppressed: suppressed,
                  backgroundEnabled: enabled,
                ),
                expected,
                reason:
                    'android=$android exempt=$exempt '
                    'suppressed=$suppressed enabled=$enabled',
              );
            }
          }
        }
      }
    });
  });

  Future<Future<void> Function()> mountOffer(
    WidgetTester tester, {
    required Future<void> Function() enable,
    required Future<void> Function() request,
    required Future<void> Function() settings,
    Future<void> Function()? suppress,
    bool Function()? stillCurrent,
  }) async {
    late BuildContext home;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              home = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final done = showBackgroundPermissionOffer(
      home,
      enableBackground: enable,
      requestExemption: request,
      openSettings: settings,
      suppress: suppress,
      stillCurrent: stillCurrent,
    );
    await tester.pumpAndSettle();
    return () => done;
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const permissions = MethodChannel('xveil/background_permissions');
  const lifecycle = MethodChannel('veil_flutter/lifecycle');
  final android = TargetPlatformVariant({TargetPlatform.android});

  Future<void> mountAndroidSettings(
    WidgetTester tester,
    Widget screen, {
    bool enabled = false,
    Future<void> Function()? stop,
  }) async {
    SharedPreferences.setMockInitialValues({
      kKeepNodeBackgroundPrefKey: enabled,
    });
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(permissions, null);
      messenger.setMockMethodCallHandler(lifecycle, null);
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backgroundServiceProvider.overrideWithValue(
            BackgroundServiceActions(
              start: () async {},
              stop: stop ?? () async {},
            ),
          ),
          nodeStatusProvider.overrideWith(
            (_) => Stream.value(const NodeStatus(phase: NodePhase.connected)),
          ),
          sessionCountProvider.overrideWith((_) => Stream.value(1)),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: screen,
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }

  testWidgets('an unanswered permission check becomes unknown, not a hang',
      (tester) async {
    final gate = Completer<bool>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(permissions, (_) => gate.future);
    addTearDown(() => messenger.setMockMethodCallHandler(permissions, null));
    final result = expectLater(backgroundExemptionStatus(), completion(isNull));
    await tester.pump(kBackgroundPermissionTimeout +
        const Duration(milliseconds: 10));
    await result;
    gate.complete(true);
    await tester.pump();
  }, variant: android);

  testWidgets('an unanswered system request gives the user the settings option',
      (tester) async {
    final gate = Completer<bool>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(permissions, (_) async => false);
    messenger.setMockMethodCallHandler(lifecycle, (call) async {
      if (call.method == 'requestIgnoreBatteryOptimizations') return gate.future;
      return true;
    });
    await mountAndroidSettings(tester, const ChatsSettingsScreen());
    final l = AppL10n.of(tester.element(find.byType(ChatsSettingsScreen)));
    await tester.tap(find.widgetWithText(SwitchListTile,
        l.settingsKeepNodeBackground));
    await tester.pump();
    await tester.pump(kBackgroundPermissionTimeout +
        const Duration(milliseconds: 10));
    await tester.pumpAndSettle();
    expect(find.text(l.networkBackgroundRequestUnavailable), findsOneWidget);
    gate.complete(true);
    await tester.pump();
  }, variant: android);

  void returnFromSystemSettings(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  testWidgets(
    'network settings recheck the battery exemption after returning',
    (tester) async {
      final oldProbe = Completer<bool>();
      var checks = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        permissions,
        (call) async {
          expect(call.method, 'status');
          return switch (++checks) {
            1 => false,
            2 => oldProbe.future,
            _ => true,
          };
        },
      );
      await mountAndroidSettings(tester, const NetworkScreen(), enabled: true);
      final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
      final tile = find.widgetWithText(ListTile, l.networkBackgroundAllowTitle);
      expect(
        find.descendant(
          of: tile,
          matching: find.byIcon(Icons.warning_amber_rounded),
        ),
        findsOneWidget,
      );
      expect(checks, 1);

      returnFromSystemSettings(tester);
      await tester.pumpAndSettle();
      returnFromSystemSettings(tester);
      await tester.pumpAndSettle();
      expect(checks, 3);
      oldProbe.complete(false);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: tile, matching: find.byIcon(Icons.info_outline)),
        findsOneWidget,
      );
      expect(find.text(l.networkBackgroundPermissionGranted), findsOneWidget);
    },
    variant: android,
  );

  testWidgets('the chats switch reports a refused service change', (
    tester,
  ) async {
    await mountAndroidSettings(
      tester,
      const ChatsSettingsScreen(),
      enabled: true,
      stop: () async => throw PlatformException(code: 'refused'),
    );
    final l = AppL10n.of(tester.element(find.byType(ChatsSettingsScreen)));
    final tile = find.widgetWithText(
      SwitchListTile,
      l.settingsKeepNodeBackground,
    );
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(l.networkBackgroundServiceChangeFailed), findsOneWidget);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(
      (await SharedPreferences.getInstance()).getBool(
        kKeepNodeBackgroundPrefKey,
      ),
      isFalse,
    );
  }, variant: android);

  testWidgets(
    'disabling during a delayed battery check cancels the prompt',
    (tester) async {
      final status = Completer<bool>();
      var queries = 0, requests = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(permissions, (call) {
        queries++;
        return status.future;
      });
      messenger.setMockMethodCallHandler(lifecycle, (call) async {
        if (call.method == 'requestIgnoreBatteryOptimizations') requests++;
        return true;
      });
      await mountAndroidSettings(tester, const ChatsSettingsScreen());
      final l = AppL10n.of(tester.element(find.byType(ChatsSettingsScreen)));
      final tile = find.widgetWithText(
        SwitchListTile,
        l.settingsKeepNodeBackground,
      );
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(queries, 1);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      status.complete(false);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(requests, 0);
    },
    variant: android,
  );

  testWidgets(
    'a refused battery request offers a link to Android settings',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(permissions, (_) async => false);
      final calls = <String>[];
      messenger.setMockMethodCallHandler(lifecycle, (call) async {
        calls.add(call.method);
        return call.method == 'openBackgroundSettings';
      });
      await mountAndroidSettings(tester, const ChatsSettingsScreen());
      final l = AppL10n.of(tester.element(find.byType(ChatsSettingsScreen)));
      final tile = find.widgetWithText(
        SwitchListTile,
        l.settingsKeepNodeBackground,
      );
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(calls, ['requestIgnoreBatteryOptimizations']);
      expect(find.text(l.networkBackgroundRequestUnavailable), findsOneWidget);
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      await tester.tap(find.text(l.networkBackgroundOpenSettings));
      await tester.pumpAndSettle();
      expect(calls, [
        'requestIgnoreBatteryOptimizations',
        'openBackgroundSettings',
      ]);
    },
    variant: android,
  );

  testWidgets('network settings request the exemption after confirmation', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(permissions, (_) async => false);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(lifecycle, (call) async {
      calls.add(call.method);
      return true;
    });
    await mountAndroidSettings(tester, const NetworkScreen());
    final l = AppL10n.of(tester.element(find.byType(NetworkScreen)));
    await tester.tap(
      find.widgetWithText(SwitchListTile, l.networkBackgroundTitle),
    );
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(
      find.widgetWithText(FilledButton, l.networkBackgroundAllowGrant),
    );
    await tester.pumpAndSettle();
    expect(calls, ['requestIgnoreBatteryOptimizations']);
  }, variant: android);

  testWidgets(
    'Allow persists the real node choice before requesting exemption',
    (tester) async {
      final container = ProviderContainer();
      Object? enableError;
      bool? persistedAtRequest;
      bool? stateAtRequest;
      addTearDown(container.dispose);
      var requested = false;
      var settings = false;
      final done = await mountOffer(
        tester,
        enable: () async {
          try {
            await container.read(backgroundNodeProvider.notifier).set(true);
          } catch (e) {
            enableError = e;
            rethrow;
          }
        },
        request: () async {
          final prefs = await SharedPreferences.getInstance();
          persistedAtRequest = prefs.getBool(kKeepNodeBackgroundPrefKey);
          stateAtRequest = container.read(backgroundNodeProvider);
          requested = true;
        },
        settings: () async {
          settings = true;
        },
      );
      expect(
        (await SharedPreferences.getInstance()).getBool(
          kKeepNodeBackgroundPrefKey,
        ),
        isNull,
      );
      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      await done();
      expect(enableError, isNull);
      expect(persistedAtRequest, isTrue);
      expect(stateAtRequest, isTrue);
      expect(requested, isTrue);
      expect(settings, isFalse);
    },
  );

  testWidgets('OS request waits for enabling; dismissing cannot enable twice', (
    tester,
  ) async {
    final enabled = Completer<void>();
    var calls = 0;
    var requested = false;
    final done = await mountOffer(
      tester,
      enable: () {
        calls++;
        return enabled.future;
      },
      request: () async {
        requested = true;
      },
      settings: () async {},
    );
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(requested, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
    enabled.complete();
    await tester.pumpAndSettle();
    await done();
    expect(requested, isTrue);
    expect(calls, 1);
  });

  for (final action in ['Later', "Don't ask again", 'App settings']) {
    testWidgets('$action never opts into the background service', (
      tester,
    ) async {
      var enabled = false;
      var requested = false;
      var settings = false;
      final done = await mountOffer(
        tester,
        enable: () async {
          enabled = true;
        },
        request: () async {
          requested = true;
        },
        settings: () async {
          settings = true;
        },
      );
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      await done();
      expect(enabled, isFalse);
      expect(requested, isFalse);
      expect(settings, action == 'App settings');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kKeepNodeBackgroundPrefKey), isNull);
      expect(await backgroundOfferSuppressed(), action == "Don't ask again");
    });
  }

  testWidgets('a retired startup offer cannot suppress the next profile',
      (tester) async {
    var current = true;
    var suppressed = false;
    final done = await mountOffer(tester, enable: () async {},
      request: () async {}, settings: () async {},
      suppress: () async { suppressed = true; },
      stillCurrent: () => current);
    current = false;
    await tester.tap(find.text("Don't ask again"));
    await tester.pumpAndSettle();
    await done();
    expect(suppressed, false);
  });

  testWidgets('preference refusal shows the unsaved-choice reason',
      (tester) async {
    var requested = false;
    final done = await mountOffer(tester,
      enable: () async { throw const BackgroundPreferenceWriteFailed(); },
      request: () async { requested = true; },
      settings: () async {},
    );
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    await done();
    expect(requested, false);
    expect(find.text(AppL10nEn().networkBackgroundPreferenceNotSaved),
      findsOneWidget);
  });

  testWidgets('barrier dismissal does not change either choice', (
    tester,
  ) async {
    var called = false;
    final done = await mountOffer(
      tester,
      enable: () async {
        called = true;
      },
      request: () async {
        called = true;
      },
      settings: () async {
        called = true;
      },
    );
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await done();
    expect(called, isFalse);
    expect(await backgroundOfferSuppressed(), isFalse);
  });

  testWidgets(
    'a failed start surfaces a fixed message without exception data',
    (tester) async {
      var requested = false;
      final done = await mountOffer(
        tester,
        enable: () async {
          throw StateError('private-path-and-identity');
        },
        request: () async {
          requested = true;
        },
        settings: () async {},
      );
      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      await done();
      expect(requested, isFalse);
      expect(find.textContaining('private-path-and-identity'), findsNothing);
      expect(
        find.text(
          'Could not finish setting up background operation. '
          'Check it in the network settings.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
