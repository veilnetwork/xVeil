@Timeout(Duration(minutes: 3))
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/identity/veil_identity.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/veil_stack.dart';

import '../support/fake_hv_container.dart';

/// The provenance contract of the deniable boot's config step (phrase epic
/// P4): a FRESH provision records [kIdentityOriginSetting] ('phrase' or
/// 'mined'), while a space with an existing config keeps its marker state
/// untouched — a legacy space (config present, marker absent) must stay
/// honestly "no phrase" forever. Env-gated on VEIL_FFI_DYLIB.
class _MemStorage implements Storage {
  String? config;
  final settings = <String, String>{};

  @override
  Future<String?> loadNodeConfig() async => config;
  @override
  Future<void> saveNodeConfig(String configToml) async {
    configWrites++;
    config = configToml;
  }

  @override
  Future<void> putSetting(String key, String value) async =>
      settings[key] = value;
  @override
  Future<String?> getSetting(String key) async => settings[key];

  int configWrites = 0;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async => null;
  @override
  Future<int?> fileSize(String fileId) async => null;
  @override
  Future<bool> hasFile(String fileId) async => false;

  // ensureNodeConfig touches nothing else on Storage.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hasDylib = dylib?.isNotEmpty ?? false;
  final skip = hasDylib ? false : 'set VEIL_FFI_DYLIB to libveilclient_ffi';

  // Public BIP-39 zero-entropy test vector. A fixed input keeps the real
  // worker's canonical proof-of-work repeatable across nightly runs.
  // Random phrase generation is covered by veil_bip39_live_test.dart.
  final fixturePhrase = [...List.filled(23, 'abandon'), 'art'].join(' ');

  test(
    'fresh provision from a phrase works with open storage and a worker isolate',
    () async {
      final storage = FakeHvContainer().storage();
      expect(
        await storage.open(password: 'fixture', createIfMissing: true),
        isTrue,
      );
      addTearDown(storage.close);
      final toml = await RealVeilStack.ensureNodeConfig(
        storage,
        identityPhrase: fixturePhrase,
      );
      expect(toml, isNotEmpty);
      expect(await storage.loadNodeConfig(), toml, reason: 'config persisted');
      expect(await storage.getSetting(kIdentityOriginSetting), 'phrase');
    },
    skip: skip,
  );

  // Only this case must perform an unpredictable full-difficulty search.
  test(
    'fresh provision without a phrase records origin=mined',
    () async {
      final lib = DynamicLibrary.open(dylib!);
      final storage = _MemStorage();
      await RealVeilStack.ensureNodeConfig(storage, lib: lib);
      expect(storage.settings[kIdentityOriginSetting], 'mined');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 8)),
  );

  test('two simultaneous first boots persist only one config', () async {
    final lib = DynamicLibrary.open(dylib!);
    final storage = _MemStorage();
    final configs = await Future.wait([
      RealVeilStack.ensureNodeConfig(
        storage,
        identityPhrase: fixturePhrase,
        lib: lib,
      ),
      RealVeilStack.ensureNodeConfig(
        storage,
        identityPhrase: veilGeneratePhrase()!,
        lib: lib,
      ),
    ]);
    expect(configs[0], configs[1]);
    expect(storage.config, configs.first);
    expect(storage.configWrites, 1);
    expect(storage.settings[kIdentityOriginSetting], 'phrase');
  }, skip: skip);

  test('an existing config short-circuits: nothing rewritten, a legacy space '
      'never gains a marker (stays honestly "no phrase")', () async {
    final lib = DynamicLibrary.open(dylib!);
    final storage = _MemStorage()..config = 'stored = "legacy"';
    final toml = await RealVeilStack.ensureNodeConfig(
      storage,
      identityPhrase: veilGeneratePhrase()!,
      lib: lib,
    );
    expect(toml, 'stored = "legacy"');
    expect(storage.settings, isEmpty);
  }, skip: skip);
}
