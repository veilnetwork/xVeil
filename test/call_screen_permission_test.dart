import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/calls/call_screen_permission.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('xveil/call_screen');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Map<String, Object?> status({
    bool? fullScreen = true,
    bool configurable = true,
    String? notifications = 'enabled',
  }) => {
    'fullScreen': fullScreen,
    'fullScreenConfigurable': configurable,
    'notifications': notifications,
  };

  Future<AppL10n> mount(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(body: CallScreenPermission()),
      ),
    );
    await tester.pumpAndSettle();
    return AppL10n.of(tester.element(find.byType(CallScreenPermission)));
  }

  Future<void> resume(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }

  testWidgets('a late permission reply cannot replace a newer check', (
    tester,
  ) async {
    final old = Completer<Map<String, Object?>>();
    var checks = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'status');
      return ++checks == 1 ? old.future : status();
    });
    final l = await mount(tester);
    await resume(tester);
    expect(checks, 2);
    expect(find.text(l.callLockScreenAllowed), findsOneWidget);
    old.complete(status(fullScreen: false, notifications: 'appBlocked'));
    await tester.pumpAndSettle();
    expect(find.text(l.callLockScreenAllowed), findsOneWidget);
    expect(find.text(l.callAlertSettingsEnabled), findsOneWidget);
  });

  testWidgets('incoming alerts and full-screen calls have separate settings', (
    tester,
  ) async {
    var current = status(notifications: 'appBlocked');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'status') return current;
      expect(call.method, 'request');
      calls.add(call.arguments['target'] as String);
      return true;
    });
    final l = await mount(tester);
    expect(calls, isEmpty);
    expect(find.text(l.callAlertSettingsAppBlocked), findsOneWidget);
    expect(find.text(l.callLockScreenAllowed), findsOneWidget);

    await tester.tap(find.text(l.callAlertSettingsTitle));
    await tester.pumpAndSettle();
    expect(calls, ['notifications']);
    current = status(fullScreen: false, notifications: 'channelBlocked');
    await resume(tester);
    expect(find.text(l.callAlertSettingsChannelBlocked), findsOneWidget);
    expect(find.text(l.callLockScreenPermissionHint), findsOneWidget);

    await tester.tap(find.text(l.callLockScreenTitle));
    await tester.pumpAndSettle();
    expect(calls, ['notifications', 'fullScreen']);
    current = status(notifications: 'channelReduced');
    await resume(tester);
    expect(find.text(l.callAlertSettingsChannelReduced), findsOneWidget);
    expect(find.text(l.callLockScreenAllowed), findsOneWidget);
  });

  testWidgets('an unavailable screen check preserves the known alert state', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => status(fullScreen: null, notifications: 'channelBlocked'),
    );
    final l = await mount(tester);
    expect(find.text(l.callLockScreenPermissionUnknown), findsOneWidget);
    expect(find.text(l.callLockScreenPermissionHint), findsNothing);
    expect(find.text(l.callAlertSettingsChannelBlocked), findsOneWidget);
  });

  testWidgets(
    'Android without special screen access still opens alert settings',
    (tester) async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'status') return status(configurable: false);
        calls.add(call.arguments['target'] as String);
        return false;
      });
      final l = await mount(tester);
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, l.callLockScreenTitle),
            )
            .onTap,
        isNull,
      );
      await tester.tap(find.text(l.callAlertSettingsTitle));
      await tester.pumpAndSettle();
      expect(calls, ['notifications']);
      expect(find.text(l.callLockScreenSettingsFailed), findsOneWidget);
    },
  );
}
