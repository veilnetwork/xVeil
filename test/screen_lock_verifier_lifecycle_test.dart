import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/screen_lock_controller.dart';
import 'support/fake_setting_storage.dart';

class _Storage extends FakeSettingStorage {
  @override
  bool get isOpen => true;
}

void main() {
  test(
    'consuming a session recognizer prevents matching and serialization',
    () {
      final verifier = ScreenLockVerifier.forPassword('synthetic password');
      expect(verifier.matches('synthetic password'), isTrue);
      verifier.destroy();
      expect(verifier.matches('synthetic password'), isFalse);
      expect(verifier.matches(''), isFalse);
      expect(verifier.toJson, throwsStateError);
      expect(verifier.destroy, returnsNormally);
    },
  );
  test('a retained window requires startup-scoped credentials', () async {
    final first = _Storage(), second = _Storage();
    final container = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(first)],
    );
    addTearDown(container.dispose);
    final verifier = ScreenLockVerifier.forPassword('window password');
    addTearDown(verifier.destroy);
    final lock = container.read(screenLockProvider.notifier);
    expect(lock.guardBackgroundWindow(), isFalse);
    lock.rememberVerifier(verifier);
    const nodes = [0, 1, 2, 5];
    expect(
      await lock.configureQuickUnlock(
        password: 'window password',
        grid: 3,
        nodes: nodes,
        system: false,
        reason: 'test',
      ),
      isTrue,
    );
    expect(lock.guardBackgroundWindow(), isTrue);
    final previousWindow = lock.backgroundWindowSession;
    expect(previousWindow, isNotNull);
    expect(lock.guardBackgroundWindow(), isTrue);
    expect(lock.backgroundWindowSession, isNot(same(previousWindow)));
    expect(lock.tryUnlockPattern(nodes, grid: 3), isFalse);
    expect(lock.tryUnlock('wrong password'), isFalse);

    container.updateOverrides([storageProvider.overrideWithValue(second)]);
    final newView = container.read(screenLockProvider);
    expect(newView.locked, isTrue);
    expect(newView.backgroundReentry, isTrue);
    expect(lock.tryUnlock('window password'), isFalse);
    lock.rememberVerifier(verifier);
    expect(lock.tryUnlock('window password'), isTrue);
    expect(lock.backgroundWindowSession, isNull);
    expect(container.read(screenLockProvider).locked, isFalse);
    await Future<void>.delayed(Duration.zero);
  });
  test(
    'storage rebuild cannot inherit a password without explicit session restoration',
    () async {
      final first = _Storage(), second = _Storage();
      final container = ProviderContainer(
        overrides: [storageProvider.overrideWithValue(first)],
      );
      final verifier = ScreenLockVerifier.forPassword('synthetic master');
      try {
        container.read(screenLockProvider.notifier).rememberVerifier(verifier);
        expect(
          container
              .read(screenLockProvider.notifier)
              .tryUnlock('synthetic master'),
          isTrue,
        );
        await Future<void>.delayed(Duration.zero);
        container.updateOverrides([storageProvider.overrideWithValue(second)]);
        container.read(screenLockProvider);
        expect(
          container
              .read(screenLockProvider.notifier)
              .tryUnlock('synthetic master'),
          isFalse,
        );
        container.read(screenLockProvider.notifier).rememberVerifier(verifier);
        expect(
          container
              .read(screenLockProvider.notifier)
              .tryUnlock('synthetic master'),
          isTrue,
        );
        verifier.destroy();
        expect(
          container
              .read(screenLockProvider.notifier)
              .tryUnlock('synthetic master'),
          isFalse,
        );
        await Future<void>.delayed(Duration.zero);
      } finally {
        verifier.destroy();
        container.dispose();
      }
    },
  );
}
