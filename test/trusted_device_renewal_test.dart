import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/state/group_service.dart' show NativeSovereignGroupSigner;
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/state/trusted_device_renewal.dart';

class _Vault extends TrustedRenewalVault {
  final keys = <String, String>{};
  bool failDelete = false;
  bool failWrite = false;
  Completer<void>? readGate;
  Completer<void>? writeGate;
  Completer<void>? writeEntered;
  Completer<void>? removedLateKey;

  @override
  Future<String?> read(String id) async {
    await readGate?.future;
    return keys[id];
  }

  @override
  Future<void> write(String id, String value) async {
    if (failWrite) throw StateError('vault unavailable');
    if (writeGate case final gate?) {
      writeEntered?.complete();
      await gate.future;
    }
    keys[id] = value;
  }

  @override
  Future<void> delete(String id) async {
    if (failDelete) throw StateError('vault unavailable');
    final removed = keys.remove(id);
    if (removed != null && removedLateKey?.isCompleted == false) {
      removedLateKey!.complete();
    }
  }
}

class _RecordWriteGateStorage extends HiddenVolumeStorage {
  _RecordWriteGateStorage() : super.fromStore(FakeKvLogStore());

  final entered = Completer<void>();
  final release = Completer<void>();
  final settled = Completer<void>();
  bool gateNext = true;
  int writes = 0;

  @override
  Future<void> putSetting(String key, String value) async {
    if (key != trustedDeviceRenewalSetting) return super.putSetting(key, value);
    writes++;
    if (gateNext) {
      gateNext = false;
      entered.complete();
      await release.future;
      try {
        await super.putSetting(key, value);
      } finally {
        settled.complete();
      }
      return;
    }
    return super.putSetting(key, value);
  }
}

void main() {
  const binding = 'synthetic identity:synthetic device';
  const secret = 'test fixture recovery secret';
  bool current() => true;
  late HiddenVolumeStorage storage;
  late _Vault vault;
  late TrustedDeviceRenewalStore store;

  setUp(() {
    storage = HiddenVolumeStorage.fromStore(FakeKvLogStore());
    vault = _Vault();
    store = TrustedDeviceRenewalStore(vault);
  });

  test(
    'enrollment matches recovery certificate to the active identity',
    () {
      final phrase = veil.generateMasterPhrase();
      final bundle = veil.createHybrid512SovereignBundle(phrase);
      final code = veil.generateSovereignRecoveryCode();
      final certificate = veil.exportSovereignRecoveryCertificate(
        bundle,
        phrase,
        code,
      );
      final signer = NativeSovereignGroupSigner.openRecoveryCertificate(
        certificate,
        code,
      );
      final owner = signer.nodeId;
      signer.close();
      expect(
        verifiesTrustedRenewalSecret(
          secret: code,
          identity: owner,
          credential: certificate,
        ),
        isTrue,
      );
      expect(
        verifiesTrustedRenewalSecret(
          secret: veil.generateSovereignRecoveryCode(),
          identity: owner,
          credential: certificate,
        ),
        isFalse,
      );
      expect(
        verifiesTrustedRenewalSecret(
          secret: code,
          identity: NodeId(Uint8List(32)),
          credential: certificate,
        ),
        isFalse,
      );
    },
    skip: Platform.environment['VEIL_FFI_DYLIB'] == null,
  );

  test(
    'explicit enrollment survives restart and is bound to this device',
    () async {
      expect(
        await store.status(storage, binding, current: current),
        TrustedDeviceState.off,
      );
      expect(await store.read(storage, binding, current: current), isNull);
      expect(
        await store.enable(storage, binding, secret, current: current),
        isTrue,
      );
      final record = (await storage.getSetting(trustedDeviceRenewalSetting))!;
      expect(record, isNot(contains(secret)));
      expect(vault.keys.values.single, isNot(contains(secret)));
      final reopened = TrustedDeviceRenewalStore(vault);
      expect(
        await reopened.status(storage, binding, current: current),
        TrustedDeviceState.trusted,
      );
      expect(
        await reopened.status(storage, null, current: current),
        TrustedDeviceState.unavailable,
      );
      expect(
        (await reopened.read(storage, binding, current: current))?.secret,
        secret,
      );
      expect(
        await reopened.read(storage, 'other device', current: current),
        isNull,
      );
      expect(
        await TrustedDeviceRenewalStore(
          _Vault(),
        ).read(storage, binding, current: current),
        isNull,
      );
    },
  );

  test('altered ciphertext is rejected', () async {
    expect(
      await store.enable(storage, binding, secret, current: current),
      isTrue,
    );
    final row =
        jsonDecode((await storage.getSetting(trustedDeviceRenewalSetting))!)
            as Map;
    final cipher = base64Decode(row['cipher'] as String);
    cipher[0] ^= 1;
    row['cipher'] = base64Encode(cipher);
    await storage.putSetting(trustedDeviceRenewalSetting, jsonEncode(row));
    expect(
      await store.status(storage, binding, current: current),
      TrustedDeviceState.unavailable,
    );
    expect(await store.read(storage, binding, current: current), isNull);
  });

  test(
    'revoking trust immediately retires existing access and vault key',
    () async {
      expect(
        await store.enable(storage, binding, secret, current: current),
        isTrue,
      );
      final access = (await store.read(storage, binding, current: current))!;
      final removal = store.disable(storage, current: current);
      expect(access.stillTrusted(), isFalse);
      expect(await removal, isTrue);
      expect(vault.keys, isEmpty);
      expect(
        await TrustedDeviceRenewalStore(
          vault,
        ).read(storage, binding, current: current),
        isNull,
      );
      expect(
        await store.status(storage, binding, current: current),
        TrustedDeviceState.off,
      );
    },
  );

  test('unconfirmed vault deletion leaves durable disabled record', () async {
    expect(
      await store.enable(storage, binding, secret, current: current),
      isTrue,
    );
    vault.failDelete = true;
    expect(await store.disable(storage, current: current), isFalse);
    final reopened = TrustedDeviceRenewalStore(vault);
    expect(await reopened.read(storage, binding, current: current), isNull);
    expect(
      await reopened.status(storage, binding, current: current),
      TrustedDeviceState.unavailable,
    );
    vault.failDelete = false;
    expect(await reopened.disable(storage, current: current), isTrue);
    expect(vault.keys, isEmpty);
  });

  test(
    'replacement cannot publish active trust if old vault key removal fails',
    () async {
      expect(
        await store.enable(storage, binding, secret, current: current),
        isTrue,
      );
      final oldKey = vault.keys.keys.single;
      final access = (await store.read(storage, binding, current: current))!;
      vault.failDelete = true;
      expect(
        await store.enable(storage, binding, 'replacement', current: current),
        isFalse,
      );
      expect(access.stillTrusted(), isFalse);
      expect(vault.keys.keys, [oldKey]);
      final reopened = TrustedDeviceRenewalStore(vault);
      expect(await reopened.read(storage, binding, current: current), isNull);
      expect(
        await reopened.status(storage, binding, current: current),
        TrustedDeviceState.unavailable,
      );
      final row =
          jsonDecode((await storage.getSetting(trustedDeviceRenewalSetting))!)
              as Map;
      expect(row['disabled'], isTrue);
      expect(row['id'], oldKey);
      expect(row.containsKey('cipher'), isFalse);
      vault.failDelete = false;
      expect(
        await reopened.enable(
          storage,
          binding,
          'replacement',
          current: current,
        ),
        isTrue,
      );
      expect(vault.keys, hasLength(1));
      expect(vault.keys.containsKey(oldKey), isFalse);
      expect(
        (await reopened.read(storage, binding, current: current))?.secret,
        'replacement',
      );
    },
  );

  test('late record write cannot overtake a replacement enrollment', () async {
    final gated = _RecordWriteGateStorage();
    final first = TrustedDeviceRenewalStore(
      vault,
      deadline: const Duration(milliseconds: 30),
    );
    final second = TrustedDeviceRenewalStore(
      vault,
      deadline: const Duration(milliseconds: 30),
    );
    final pending = first.enable(gated, binding, secret, current: current);
    try {
      await gated.entered.future.timeout(const Duration(seconds: 2));
      expect(await pending, isFalse);
      expect(vault.keys, isEmpty);
      expect(
        await second.status(gated, binding, current: current),
        TrustedDeviceState.unavailable,
      );
      expect(
        await second.enable(gated, binding, 'replacement', current: current),
        isFalse,
      );
      expect(await second.disable(gated, current: current), isFalse);
      expect(
        gated.writes,
        1,
        reason: 'only the accepted old write can still complete',
      );
    } finally {
      gated.release.complete();
      await gated.settled.future;
      await Future<void>.delayed(Duration.zero);
    }
    // The late record cannot authorize renewal because its key is retired.
    expect(await second.read(gated, binding, current: current), isNull);
    expect(
      await second.enable(gated, binding, 'replacement', current: current),
      isTrue,
    );
    expect(
      (await first.read(gated, binding, current: current))?.secret,
      'replacement',
    );
    expect(vault.keys, hasLength(1));
    expect(await first.disable(gated, current: current), isTrue);
  });

  test('a late vault write is retired without publishing trust', () async {
    final gate = vault.writeGate = Completer<void>();
    final entered = vault.writeEntered = Completer<void>();
    final retired = vault.removedLateKey = Completer<void>();
    final bounded = TrustedDeviceRenewalStore(
      vault,
      deadline: const Duration(milliseconds: 30),
    );
    final pending = bounded.enable(storage, binding, secret, current: current);
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      expect(await pending, isFalse);
      expect(await storage.getSetting(trustedDeviceRenewalSetting), isNull);
      expect(vault.keys, isEmpty);
    } finally {
      gate.complete();
    }
    await retired.future.timeout(const Duration(seconds: 2));
    expect(vault.keys, isEmpty);
    expect(await bounded.read(storage, binding, current: current), isNull);
  });

  test('vault refusal does not publish an enrollment', () async {
    vault.failWrite = true;
    expect(
      await store.enable(storage, binding, secret, current: current),
      isFalse,
    );
    expect(await store.read(storage, binding, current: current), isNull);
    expect(
      await store.status(storage, binding, current: current),
      TrustedDeviceState.off,
    );
  });

  test('a pending vault read cannot cross a lock or identity switch', () async {
    expect(
      await store.enable(storage, binding, secret, current: current),
      isTrue,
    );
    var active = true;
    vault.readGate = Completer<void>();
    final read = store.read(storage, binding, current: () => active);
    await Future<void>.delayed(Duration.zero);
    active = false;
    vault.readGate!.complete();
    expect(await read, isNull);
  });
}
