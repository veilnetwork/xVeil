import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/notifications/notification_service.dart';

import 'support/queued_clear_notification_plugin.dart';

class _Backend extends QueuedClearNotificationPlugin {
  final startup = Completer<void>();
  final posting = Completer<void>();
  final posted = Completer<void>();
  final withdrawing = Completer<void>();
  final cancelled = Completer<void>();
  bool holdStartup = false;
  bool holdPost = false;
  bool holdCancel = false;
  int initializations = 0;

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
    onDidReceiveBackgroundNotificationResponse,
  }) async {
    initializations++;
    if (holdStartup) await startup.future;
    return true;
  }

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    NotificationDetails? notificationDetails,
    String? payload,
  }) async {
    if (holdPost) {
      if (!posted.isCompleted) posted.complete();
      await posting.future;
    }
    await super.show(id: id, payload: payload);
  }

  @override
  Future<void> cancel({required int id, String? tag}) async {
    if (holdCancel) {
      if (!cancelled.isCompleted) cancelled.complete();
      await withdrawing.future;
    }
    await super.cancel(id: id, tag: tag);
  }
}

Future<bool> _post(NotificationService service, String body) =>
    service.showIfCurrent(
      isCurrent: () => true,
      id: 1,
      title: 'fixture',
      body: body,
      payload: body,
    );

void main() {
  testWidgets('lost initialization reply releases callers, not native owner', (
    tester,
  ) async {
    final plugin = _Backend()..holdStartup = true;
    final service = NotificationService(plugin: plugin);
    final initializing = service.init(onTap: (_) {});
    final ready = service.waitUntilReady();
    expect(service.waitUntilReady(), same(ready));
    final old = _post(service, 'old');
    await tester.pump(const Duration(seconds: 5));
    expect(await ready, isFalse);
    expect(await old, isFalse);
    expect(await service.waitUntilReady(), isFalse);
    expect(await _post(service, 'another expired alert'), isFalse);
    expect(plugin.posts, 0);
    expect(plugin.initializations, 1);
    plugin.startup.complete();
    await initializing;
    await tester.pump();
    expect(await service.waitUntilReady(), isTrue);
    expect(await _post(service, 'new'), isTrue);
    expect(plugin.visible, {1: 'new'});
  });

  testWidgets('late native post is withdrawn before its id can be reused', (
    tester,
  ) async {
    final plugin = _Backend()
      ..holdPost = true
      ..holdCancel = true;
    final service = NotificationService(plugin: plugin);
    await service.init(onTap: (_) {});
    final old = _post(service, 'old');
    await plugin.posted.future;
    final queued = _post(service, 'queued');
    await tester.pump(const Duration(seconds: 5));
    expect(await old, isFalse);
    expect(await queued, isFalse);
    for (var i = 0; i < 100; i++) {
      expect(await _post(service, 'repeated'), isFalse);
    }
    expect(plugin.posts, 0);
    plugin.posting.complete();
    await plugin.cancelled.future;
    expect(plugin.visible, {1: 'old'});
    expect(await _post(service, 'too soon'), isFalse);
    plugin.withdrawing.complete();
    await tester.pump();
    expect(plugin.visible, isEmpty);
    plugin.holdPost = false;
    plugin.holdCancel = false;
    expect(await _post(service, 'new'), isTrue);
    expect(plugin.visible, {1: 'new'});
    expect(plugin.posts, 2);
  });

  testWidgets('clear timeout is not success and keeps admission closed', (
    tester,
  ) async {
    final plugin = _Backend()..holdFirstClear = true;
    final service = NotificationService(plugin: plugin);
    await service.init(onTap: (_) {});
    final clear = service.cancelAllConfirmed();
    final failure = expectLater(clear, throwsA(isA<TimeoutException>()));
    await plugin.firstClearEntered.future;
    final waiting = _post(service, 'while clearing');
    final readiness = service.waitUntilReady();
    await tester.pump(const Duration(seconds: 5));
    await failure;
    expect(await waiting, isFalse);
    expect(await readiness, isFalse);
    expect(plugin.visible, isEmpty);
    expect(await _post(service, 'still clearing'), isFalse);
    for (var i = 0; i < 20; i++) {
      await expectLater(
        service.cancelAllConfirmed(),
        throwsA(isA<TimeoutException>()),
      );
    }
    expect(plugin.clearCalls, 1);
    plugin.release();
    await tester.pump();
    expect(await service.waitUntilReady(), isTrue);
    expect(await _post(service, 'after clear'), isTrue);
    expect(plugin.visible, {1: 'after clear'});
    await service.cancelAllConfirmed();
    expect(plugin.clearCalls, 2);
    expect(plugin.visible, isEmpty);
  });

  testWidgets('repeated withdrawal shares the still-owned native request', (
    tester,
  ) async {
    final plugin = _Backend()..holdCancel = true;
    final service = NotificationService(plugin: plugin);
    await service.init(onTap: (_) {});
    final first = service.cancelAfterPosts(1);
    await plugin.cancelled.future;
    for (var i = 0; i < 100; i++) {
      expect(service.cancelAfterPosts(1), same(first));
    }
    plugin.withdrawing.complete();
    await first;
    await tester.pump();
    expect(service.cancelAfterPosts(1), isNot(same(first)));
    await tester.pump();
  });

  test('a refused clear is reported and can recover', () async {
    final plugin = _Backend()..refuseClear = true;
    final service = NotificationService(plugin: plugin);
    await service.init(onTap: (_) {});
    plugin.visible[1] = 'old';
    await expectLater(service.cancelAllConfirmed(), throwsStateError);
    expect(plugin.visible, {1: 'old'});
    plugin.refuseClear = false;
    await service.cancelAllConfirmed();
    expect(plugin.visible, isEmpty);
  });
}
