import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/permission_request_gate.dart';
import 'package:xveil/data/notifications/notification_service.dart';
import 'package:xveil/state/mac_media_permissions.dart';

class _NotificationPlugin implements FlutterLocalNotificationsPlugin {
  @override
  T? resolvePlatformSpecificImplementation<
    T extends FlutterLocalNotificationsPlatform
  >() => MacOSFlutterLocalNotificationsPlugin() as T;

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
    onDidReceiveBackgroundNotificationResponse,
  }) async => true;

  @override
  Future<NotificationAppLaunchDetails?>
  getNotificationAppLaunchDetails() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('one OS request owns the slot through timeout and late reply', (
    tester,
  ) async {
    final gate = PermissionRequestGate<bool?>(
      deadline: const Duration(seconds: 2),
      unavailable: null,
    );
    final native = Completer<bool?>();
    var launches = 0;
    Future<bool?> launch() {
      launches++;
      return native.future;
    }

    final first = gate.request(launch);
    expect(gate.request(launch), same(first));
    await tester.pump(const Duration(seconds: 2));
    expect(await first, isNull);
    expect(await gate.request(launch), isNull);
    expect(launches, 1);
    native.complete(true);
    await tester.pump();
    expect(await gate.request(launch), isTrue);
    expect(launches, 2);
  });

  testWidgets('native error frees the permission slot', (tester) async {
    final gate = PermissionRequestGate<bool?>(
      deadline: const Duration(seconds: 2),
      unavailable: null,
    );
    expect(await gate.request(() => throw StateError('no reply')), isNull);
    expect(await gate.request(() async => false), isFalse);
  });

  testWidgets(
    'media request timeout does not grant capture or repeat the sheet',
    (tester) async {
      const channel = MethodChannel('xveil/media_permissions');
      final messenger = tester.binding.defaultBinaryMessenger;
      final native = Completer<Object?>();
      var requests = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'status') return native.future;
        requests++;
        return requests == 1 ? native.future : 'restricted';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final request = MacMediaPermissions.requestMicrophoneAccess();
      final status = MacMediaPermissions.microphoneStatus();
      await tester.pump(const Duration(seconds: 3));
      expect(await status, 'error');
      await tester.pump(const Duration(minutes: 2));
      expect(await request, MediaPermissionStatus.unavailable);
      expect(
        await MacMediaPermissions.requestMicrophoneAccess(),
        MediaPermissionStatus.unavailable,
      );
      expect(requests, 1);
      native.complete(true);
      await tester.pump();
      expect(
        await MacMediaPermissions.requestMicrophoneAccess(),
        MediaPermissionStatus.restricted,
      );
      expect(requests, 2);
    },
    skip: !MacMediaPermissions.hasPermissionBridge,
  );

  testWidgets(
    'notification timeout reports unknown and ignores stale status',
    (tester) async {
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      final stale = Completer<Object?>();
      final prompt = Completer<Object?>();
      var checks = 0;
      var requests = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'checkPermissions') {
          checks++;
          return checks == 1 ? stale.future : {'isEnabled': true};
        }
        if (call.method != 'requestPermissions') return null;
        requests++;
        return requests == 1 ? await prompt.future : false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final service = NotificationService(plugin: _NotificationPlugin());
      await service.init(onTap: (_) {});
      final first = service.permissionStatus();
      await tester.pump(const Duration(seconds: 3));
      expect(await first, isNull);
      expect(service.permissionIssue, NotificationPermissionIssue.unavailable);
      expect(await service.permissionStatus(), isTrue);
      expect(service.permissionIssue, isNull);
      stale.complete(null);
      await tester.pump();
      expect(service.permissionIssue, isNull);

      final requested = service.requestPermission();
      await tester.pump();
      expect(requests, 1);
      await tester.pump(const Duration(minutes: 2));
      expect(requests, 1);
      expect(await requested, isNull);
      expect(service.permissionIssue, NotificationPermissionIssue.unavailable);
      expect(await service.requestPermission(), isNull);
      expect(requests, 1);
      prompt.complete(true);
      await tester.pump();
      expect(await service.requestPermission(), isFalse);
      expect(service.permissionIssue, isNull);
      expect(requests, 2);
    },
    skip: !Platform.isMacOS,
  );
}
