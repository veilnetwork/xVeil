import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/screen_lock.dart';
import 'package:xveil/state/screen_lock_controller.dart';
import 'package:xveil/state/providers.dart';

const _quickUnlockKey = 'screen_lock_quick.v1';

/// The screen-lock timeout decides whether the app covers itself in the
/// switcher and how soon it asks for a password again.
///
/// Several loads of it run at once by design: `build` starts one while the
/// container is still shut, `reloadTimeout` starts another the moment it
/// opens, and an all-online switch starts a third. Nothing ordered them, so
/// the one that finished LAST won — and a late `off` read out of A's storage
/// could replace B's `immediately`, leaving B's screen uncovered (report17
/// XV17-M4).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<HiddenVolumeStorage> opened(
    String password, {
    FakeKvLogStore? backing,
  }) async {
    final store = backing ?? FakeKvLogStore();
    final storage = HiddenVolumeStorage(
      ({required Uint8List password, required bool create}) => store,
    );
    await storage.open(password: password, createIfMissing: true);
    return storage;
  }

  for (final damagedKey in [kScreenLockTimeoutSettingKey, _quickUnlockKey]) {
    test(
      'a corrupt $damagedKey leaves the other lock setting readable',
      () async {
        final backing = FakeKvLogStore();
        final storage = await opened('a', backing: backing);
        await storage.putSetting(
          kScreenLockTimeoutSettingKey,
          ScreenLockTimeout.immediately.name,
        );
        await storage.putSetting(_quickUnlockKey, '{"system":true}');
        backing.commit([
          PutOp(
            Ns.settings,
            Uint8List.fromList(utf8.encode('set:$damagedKey')),
            Uint8List.fromList([0xff]),
          ),
        ]);
        final container = ProviderContainer(
          overrides: [storageProvider.overrideWithValue(storage)],
        );
        addTearDown(container.dispose);
        final controller = container.read(screenLockProvider.notifier);
        await controller.reloadTimeout();
        controller.rememberPassword('a');

        final current = container.read(screenLockProvider);
        if (damagedKey == _quickUnlockKey) {
          expect(current.timeout, ScreenLockTimeout.immediately);
          controller.onLeftForeground();
          expect(container.read(screenLockProvider).locked, isTrue);
        } else {
          expect(current.systemAuthentication, isTrue);
        }
      },
    );
  }

  for (final readKey in [kScreenLockTimeoutSettingKey, _quickUnlockKey]) {
    test(
      'a quick-unlock save keeps both settings with $readKey delayed',
      () async {
        final storage = _GatedStorage(await opened('a'), readKey: readKey);
        await storage.inner.putSetting(
          kScreenLockTimeoutSettingKey,
          ScreenLockTimeout.immediately.name,
        );
        final container = ProviderContainer(
          overrides: [storageProvider.overrideWithValue(storage)],
        );
        addTearDown(container.dispose);
        final controller = container.read(screenLockProvider.notifier);
        controller.rememberPassword('a');
        await pumpEventQueue();
        expect(storage.parked, 1);
        expect(
          await controller.configureQuickUnlock(
            password: 'a',
            grid: 3,
            nodes: [0, 1, 2, 5],
            system: false,
            reason: '',
          ),
          isTrue,
        );

        storage.release(0);
        await pumpEventQueue();
        final current = container.read(screenLockProvider);
        expect(current.timeout, ScreenLockTimeout.immediately);
        expect(current.patternGrid, 3);
      },
    );
  }

  test('a load asked of A does not weaken B', () async {
    final a = _GatedStorage(await opened('a'));
    final b = await opened('b');
    await a.inner.putSetting(
      kScreenLockTimeoutSettingKey,
      ScreenLockTimeout.off.name,
    );
    await b.putSetting(
      kScreenLockTimeoutSettingKey,
      ScreenLockTimeout.immediately.name,
    );
    Storage active = a;

    final container = ProviderContainer(
      overrides: [storageProvider.overrideWith((ref) => active)],
    );
    addTearDown(container.dispose);

    container.read(screenLockProvider);
    await Future<void>.delayed(Duration.zero);

    // The identity moves while A's read is still parked.
    active = b;
    container.invalidate(storageProvider);
    container.read(screenLockProvider);
    await Future<void>.delayed(Duration.zero);

    // A's read comes back now, after the switch, with A's answer.
    a.release(0);
    await Future<void>.delayed(Duration.zero);

    expect(
      container.read(screenLockProvider).timeout,
      ScreenLockTimeout.immediately,
      reason:
          "A's 'off' landed after the switch and replaced B's "
          "'immediately' — B's screen is no longer covered in the switcher",
    );
  });

  test('a timeout saved for A cannot override B after switching', () async {
    final a = _GatedStorage(await opened('a'));
    final b = await opened('b');
    await b.putSetting(
      kScreenLockTimeoutSettingKey,
      ScreenLockTimeout.immediately.name,
    );
    Storage active = a;
    final container = ProviderContainer(
      overrides: [storageProvider.overrideWith((ref) => active)],
    );
    addTearDown(container.dispose);
    final controller = container.read(screenLockProvider.notifier);
    await pumpEventQueue();
    a.release(0);

    final writeGate = a.timeoutWriteGate = Completer<void>();
    final save = controller.setTimeout(ScreenLockTimeout.fifteenMinutes);
    active = b;
    container.invalidate(storageProvider);
    container.read(screenLockProvider);
    await pumpEventQueue();
    expect(
      container.read(screenLockProvider).timeout,
      ScreenLockTimeout.immediately,
    );

    writeGate.complete();
    expect(await save, isTrue);
    expect(
      container.read(screenLockProvider).timeout,
      ScreenLockTimeout.immediately,
    );
    expect(
      await a.inner.getSetting(kScreenLockTimeoutSettingKey),
      'fifteenMinutes',
    );
  });

  test('a timeout saved while away applies to that background visit', () async {
    final storage = _GatedStorage(await opened('a'));
    final container = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
    final controller = container.read(screenLockProvider.notifier);
    controller.rememberPassword('a');
    await pumpEventQueue();
    final writeGate = storage.timeoutWriteGate = Completer<void>();
    final save = controller.setTimeout(ScreenLockTimeout.immediately);
    controller.onLeftForeground();
    expect(container.read(screenLockProvider).locked, isFalse);

    writeGate.complete();
    expect(await save, isTrue);
    expect(container.read(screenLockProvider).locked, isTrue);
    // The older read completes with the value it captured before the write.
    storage.release(0);
    await pumpEventQueue();
    expect(
      container.read(screenLockProvider).timeout,
      ScreenLockTimeout.immediately,
    );
  });

  test('and the later of two loads of ONE identity wins', () async {
    // `build` reads a shut container and `reloadTimeout` reads it once it
    // opens. The second is the one that can answer, so it must not be
    // overwritten by the first arriving late — and "late" is the ordinary
    // case here, because the first read is the one that had to wait.
    final storage = _GatedStorage(await opened('a'));
    await storage.inner.putSetting(
      kScreenLockTimeoutSettingKey,
      ScreenLockTimeout.off.name,
    );

    final container = ProviderContainer(
      overrides: [storageProvider.overrideWith((ref) => storage)],
    );
    addTearDown(container.dispose);

    container.read(screenLockProvider);
    await Future<void>.delayed(Duration.zero);
    expect(storage.parked, 1, reason: 'the first read did not park');

    // What the container answers once it is open.
    await storage.inner.putSetting(
      kScreenLockTimeoutSettingKey,
      ScreenLockTimeout.immediately.name,
    );
    final reload = container.read(screenLockProvider.notifier).reloadTimeout();
    await Future<void>.delayed(Duration.zero);
    expect(storage.parked, 2, reason: 'the second read did not park');

    // The second lands first, then the first arrives with its stale answer.
    storage.release(1);
    await reload;
    storage.release(0);
    await Future<void>.delayed(Duration.zero);

    expect(
      container.read(screenLockProvider).timeout,
      ScreenLockTimeout.immediately,
      reason:
          'the first, stale read landed on top of the second, so the '
          'screen lock is off when the person set it to immediately',
    );
  });
}

/// A storage whose reads take their answer NOW and hand it back later.
///
/// Both halves matter. Parking the read models the race; capturing the value
/// at call time is what makes two parked reads able to disagree — without it
/// they both come back with whatever the store holds at release, and a test
/// that cannot tell them apart proves nothing about which one won.
class _GatedStorage implements Storage {
  _GatedStorage(this.inner, {this.readKey = kScreenLockTimeoutSettingKey});

  final HiddenVolumeStorage inner;
  final String readKey;
  final List<Completer<void>> _gates = [];
  Completer<void>? timeoutWriteGate;

  /// Let the `n`-th parked read finish.
  void release(int n) {
    if (n < _gates.length && !_gates[n].isCompleted) _gates[n].complete();
  }

  int get parked => _gates.length;

  @override
  Future<String?> getSetting(String key) async {
    final answer = await inner.getSetting(key);
    if (key != readKey) return answer;
    final gate = Completer<void>();
    _gates.add(gate);
    await gate.future;
    return answer;
  }

  @override
  Future<void> putSetting(String key, String value) async {
    if (key == kScreenLockTimeoutSettingKey) await timeoutWriteGate?.future;
    await inner.putSetting(key, value);
  }

  /// Touched by the controller's dispose hook, which is what makes the
  /// provider rebuild on a switch.
  @override
  bool get isOpen => inner.isOpen;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply((inner as dynamic).noSuchMethod, [invocation]);
}
