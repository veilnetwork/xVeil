import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/state/app_controller.dart'
    show sessionWorkIdentityProvider;
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/incoming_call_policy.dart';
import 'support/fake_setting_storage.dart';

class _Faulty extends FakeSettingStorage {
  bool readable = false;
  @override
  Future<String?> getSetting(String key) async {
    if (!readable) throw StateError('unavailable');
    return super.getSetting(key);
  }

  @override
  Future<void> putSetting(String key, String value) async =>
      throw StateError('full');
}

void main() {
  test(
    'space changes reach followers, preserve overrides and survive restart',
    () async {
      final work = FakeSettingStorage();
      final home = FakeSettingStorage();
      final space = IncomingCallPolicy.forSpace([work, home]);
      final a = IncomingCallPolicy(work, defaults: space);
      final b = IncomingCallPolicy(home, defaults: space);
      await Future.wait([a.ready, b.ready]);
      expect(a.inherits, isTrue);
      await a.update(direct: false);
      await space.update(groups: false);
      expect(a.value, (direct: false, groups: true));
      expect(b.value, (direct: true, groups: false));
      await a.inherit();
      expect(a.value, b.value);
      a.dispose();
      b.dispose();
      space.dispose();
      final restored = IncomingCallPolicy.forSpace([home, work]);
      final child = IncomingCallPolicy(work, defaults: restored);
      await child.ready;
      expect(child.inherits, isTrue);
      expect(child.value, (direct: true, groups: false));
      child.dispose();
      restored.dispose();
      final alone = IncomingCallPolicy(work);
      await alone.ready;
      expect(alone.value, (direct: true, groups: false));
      alone.dispose();
    },
  );

  test('partial space write cannot allow a refused call', () async {
    final good = FakeSettingStorage();
    final bad = _Faulty()..readable = true;
    bad.settings['space_incoming_calls.v1'] = 'none';
    final space = IncomingCallPolicy.forSpace([good, bad]);
    addTearDown(space.dispose);
    await space.ready;
    await space.update(direct: true);
    expect(space.failed, isTrue);
    expect(space.value, (direct: false, groups: false));
  });

  test(
    'switching identity reloads its choices and retires stale callbacks',
    () async {
      final a = FakeSettingStorage();
      final b = FakeSettingStorage();
      final selected = StateProvider<bool>((ref) => true);
      final container = ProviderContainer(
        overrides: [
          sessionWorkIdentityProvider.overrideWith(
            (ref) => NodeId.fromHex((ref.watch(selected) ? 'a' : 'b') * 64),
          ),
          storageProvider.overrideWith((ref) => ref.watch(selected) ? a : b),
        ],
      );
      addTearDown(container.dispose);
      final first = container.read(incomingCallPolicyProvider);
      await first.ready;
      await first.update(direct: false);
      container.read(selected.notifier).state = false;
      final second = container.read(incomingCallPolicyProvider);
      await second.ready;
      expect(first.value, isNull);
      await first.update(direct: true);
      expect(second.value, (direct: true, groups: true));
      await second.update(groups: false);
      container.read(selected.notifier).state = true;
      final restored = container.read(incomingCallPolicyProvider);
      await restored.ready;
      expect(restored.value, (direct: false, groups: true));
    },
  );

  test(
    'call settings survive reopening and stay in the owning storage',
    () async {
      final storage = FakeSettingStorage();
      final first = IncomingCallPolicy(storage);
      await first.ready;
      expect(first.value, (direct: true, groups: true));
      await first.update(groups: false);
      await first.update(direct: false);
      first.dispose();
      final second = IncomingCallPolicy(storage);
      addTearDown(second.dispose);
      await second.ready;
      expect(second.value, (direct: false, groups: false));
      await second.update(groups: true);
      expect(second.value, (direct: false, groups: true));
      final other = IncomingCallPolicy(FakeSettingStorage());
      addTearDown(other.dispose);
      await other.ready;
      expect(other.value, (direct: true, groups: true));
    },
  );

  test(
    'read errors do not enable calls and failed writes retain saved choices',
    () async {
      final storage = _Faulty();
      final policy = IncomingCallPolicy(storage);
      addTearDown(policy.dispose);
      await policy.ready;
      expect(policy.value, isNull);
      expect(policy.failed, isTrue);
      storage.readable = true;
      policy.retry();
      await policy.ready;
      expect(policy.failed, isFalse);
      await policy.update(direct: false);
      expect(policy.failed, isTrue);
      expect(policy.value, (direct: true, groups: true));
    },
  );
}
