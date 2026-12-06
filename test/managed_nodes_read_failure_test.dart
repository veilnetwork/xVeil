import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/managed_node.dart';
import 'package:xveil/state/managed_nodes_controller.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_setting_storage.dart';

const _key = 'managed_nodes';
const _original = ManagedNode(id: 'existing', label: 'Existing');
const _new = ManagedNode(id: 'new', label: 'New');

class _ReadStorage extends FakeSettingStorage {
  bool fail = false;
  Completer<String?>? pending;

  @override
  Future<String?> getSetting(String key) async {
    if (fail) throw StateError('registry unavailable');
    if (pending != null) return pending!.future;
    return super.getSetting(key);
  }
}

void main() {
  late _ReadStorage storage;
  late ProviderContainer container;

  setUp(() {
    storage = _ReadStorage();
    storage.settings[_key] = ManagedNode.encodeList([_original]);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [storageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
  });

  test('an early mutation awaits the complete initial registry', () async {
    final original = storage.settings[_key];
    final pending = storage.pending = Completer<String?>();
    final controller = container.read(managedNodesProvider.notifier);
    final write = controller.upsert(_new);
    await Future<void>.delayed(Duration.zero);
    expect(storage.settings[_key], original);
    pending.complete(original);
    expect(await write, isNull);
    expect(ManagedNode.decodeList(storage.settings[_key]).map((n) => n.id), [
      'existing',
      'new',
    ]);
  });

  test(
    'all mutations preserve the registry on read failure; retry recovers',
    () async {
      storage.fail = true;
      final original = storage.settings[_key];
      final controller = container.read(managedNodesProvider.notifier);
      await expectLater(
        container.read(managedNodesProvider.future),
        throwsA(isA<StateError>()),
      );
      expect(
        knownManagedNodeCount(container.read(managedNodesProvider)),
        isNull,
      );
      expect(await controller.upsert(_new), isNotNull);
      expect(
        await controller.updateById(
          _original.id,
          (n) => n.copyWith(label: 'changed'),
        ),
        isNotNull,
      );
      expect(await controller.remove(_original.id), isNotNull);
      expect(storage.settings[_key], original);
      storage.fail = false;
      container.invalidate(managedNodesProvider);
      await container.read(managedNodesProvider.future);
      expect(
        await container.read(managedNodesProvider.notifier).upsert(_new),
        isNull,
      );
      expect(ManagedNode.decodeList(storage.settings[_key]).map((n) => n.id), [
        'existing',
        'new',
      ]);
    },
  );

  test('a partially malformed list must not be rewritten', () async {
    final encoded = ManagedNode.encodeList([_original]);
    final raw = '${encoded.substring(0, encoded.length - 1)},null]';
    storage.settings[_key] = raw;
    final controller = container.read(managedNodesProvider.notifier);
    await expectLater(
      container.read(managedNodesProvider.future),
      throwsA(isA<FormatException>()),
    );
    expect(await controller.upsert(_new), isNotNull);
    expect(storage.settings[_key], raw);
  });
}
