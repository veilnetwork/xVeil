import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/ids.dart';
import '../data/node/sovereign_identity_material.dart'
    show isRecoveryCertificate;
import '../data/storage/storage.dart';
import 'group_service.dart' show NativeSovereignGroupSigner;

/// Local-only, deliberately excluded from both the settings sync and the
/// transfer archive. The record contains ciphertext, not the recovery secret.
/// A copy on another device cannot be opened without its OS vault key.
const trustedDeviceRenewalSetting = 'identity.trusted_renewal.v1';

enum TrustedDeviceState { off, trusted, unavailable }

class TrustedRenewalVault {
  const TrustedRenewalVault();
  static const _vault = FlutterSecureStorage(
    aOptions: AndroidOptions(
      storageNamespace: 'xveil_trusted_renewal_v1',
      resetOnError: false,
    ),
    iOptions: IOSOptions(
      accountName: 'xveil.trusted.renewal.v1',
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    mOptions: MacOsOptions(
      accountName: 'xveil.trusted.renewal.v1',
      usesDataProtectionKeychain: false,
      synchronizable: false,
    ),
  );

  // Random handles disclose neither the identity address nor its recovery
  // secret. The key alone cannot recover an identity.
  String _key(String id) => 'xveil.trusted.renewal.v1.$id';
  Future<String?> read(String id) => _vault.read(key: _key(id));
  Future<void> write(String id, String value) =>
      _vault.write(key: _key(id), value: value);
  Future<void> delete(String id) => _vault.delete(key: _key(id));
}

final trustedRenewalVaultProvider = Provider<TrustedRenewalVault>(
  (_) => const TrustedRenewalVault(),
);
final trustedDeviceRenewalStoreProvider = Provider<TrustedDeviceRenewalStore>(
  (ref) => TrustedDeviceRenewalStore(ref.read(trustedRenewalVaultProvider)),
);

/// Best-effort trust enrollment during onboarding must not roll back an
/// already restored identity. This notice is shown only for that identity.
final trustedDeviceEnrollmentIssueProvider = StateProvider<NodeId?>(
  (_) => null,
);

/// Check the typed recovery secret independently of the current validity
/// window. An already fresh certificate may refuse a redundant renewal.
bool verifiesTrustedRenewalSecret({
  required String secret,
  required NodeId identity,
  required Uint8List? credential,
}) {
  if (secret.isEmpty) return false;
  NativeSovereignGroupSigner? signer;
  try {
    signer = credential == null
        ? NativeSovereignGroupSigner.openRecoveryPhrase(secret)
        : isRecoveryCertificate(credential)
        ? NativeSovereignGroupSigner.openRecoveryCertificate(credential, secret)
        : NativeSovereignGroupSigner.openBundle(credential, secret);
    return signer.nodeId == identity;
  } catch (_) {
    return false;
  } finally {
    signer?.close();
  }
}

/// An observation carries an in-process revocation fence as well as the
/// caller's admitted identity lease. The recovery secret is never a provider
/// state, a log message, or an exported setting.
class TrustedRenewalAccess {
  const TrustedRenewalAccess(this.secret, this.stillTrusted);
  final String secret;
  final bool Function() stillTrusted;
}

class TrustedDeviceRenewalStore {
  TrustedDeviceRenewalStore(
    this.vault, {
    this.deadline = const Duration(seconds: 10),
  });
  final TrustedRenewalVault vault;
  final Duration deadline;
  static const _maxRecord = 2048;
  static final _idPattern = RegExp(r'^[a-f0-9]{32}$');
  // Ownership follows the open storage, not a particular provider or screen.
  // A recreated store must observe in-flight writes and revocations too.
  static final _epochs = Expando<Object>();
  static final _blocked = Expando<bool>();
  static final _tails = Expando<Future<void>>();
  static final _pendingRecordWrites = Expando<Future<void>>();

  Object _epoch(Storage storage) => _epochs[storage] ??= Object();
  Object _nextEpoch(Storage storage) => _epochs[storage] = Object();

  Future<T> _serialized<T>(Storage storage, Future<T> Function() task) {
    final result = (_tails[storage] ?? Future<void>.value()).then(
      (_) => task(),
    );
    _tails[storage] = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<T> _wait<T>(Future<T> operation) => operation.timeout(deadline);

  /// A timeout retires a logical wait, not an accepted storage write. A
  /// second mutation must not publish a record that the first can overwrite
  /// later. Keep the real flight until it settles; a caller may retry.
  Future<void> _writeRecord(Storage storage, String value) {
    if (_pendingRecordWrites[storage] != null) {
      return Future.error(StateError('trust record write pending'));
    }
    late final Future<void> actual;
    actual =
        Future<void>.sync(
          () => storage.putSetting(trustedDeviceRenewalSetting, value),
        ).whenComplete(() {
          if (identical(_pendingRecordWrites[storage], actual)) {
            _pendingRecordWrites[storage] = null;
          }
        });
    _pendingRecordWrites[storage] = actual;
    return _wait(actual);
  }

  static Uint8List _random(int count) {
    final random = Random.secure();
    return Uint8List.fromList(List.generate(count, (_) => random.nextInt(256)));
  }

  static String _handle() =>
      _random(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static List<int> _aad(String binding, String id) =>
      utf8.encode('xveil.trusted.renewal.v1:$binding:$id');

  static Map<String, dynamic>? _parse(String? raw) {
    if (raw == null || raw.isEmpty || raw == '0') return null;
    if (raw.length > _maxRecord) throw const FormatException('trust record');
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value['v'] != 1 ||
        value['id'] is! String ||
        !_idPattern.hasMatch(value['id'] as String)) {
      throw const FormatException('trust record');
    }
    return value;
  }

  static Uint8List _decode(
    Map<String, dynamic> row,
    String field,
    int max, {
    int? exact,
  }) {
    final value = row[field];
    if (value is! String || value.length > (max + 2) ~/ 3 * 4) {
      throw const FormatException('trust value');
    }
    final bytes = base64Decode(value);
    if (bytes.length > max || (exact != null && bytes.length != exact)) {
      throw const FormatException('trust value');
    }
    return bytes;
  }

  Future<Uint8List> _readKey(String id) async {
    final raw = await _wait(vault.read(id));
    if (raw == null || raw.length != 44) {
      throw const FormatException('trust key unavailable');
    }
    final key = base64Decode(raw);
    if (key.length != 32) throw const FormatException('trust key unavailable');
    return key;
  }

  static Future<List<int>> _decrypt(
    Map<String, dynamic> row,
    String binding,
    Uint8List key,
  ) => AesGcm.with256bits().decrypt(
    SecretBox(
      _decode(row, 'cipher', 1024),
      nonce: _decode(row, 'nonce', 12, exact: 12),
      mac: Mac(_decode(row, 'tag', 16, exact: 16)),
    ),
    secretKey: SecretKey(key),
    aad: _aad(binding, row['id'] as String),
  );

  static void _wipe(List<int>? plaintext) {
    if (plaintext is SensitiveBytes) {
      plaintext.destroy();
    } else {
      plaintext?.fillRange(0, plaintext.length, 0);
    }
  }

  Future<TrustedDeviceState> status(
    Storage storage,
    String? binding, {
    required bool Function() current,
  }) async {
    final epoch = _epoch(storage);
    bool unchanged() => current() && identical(_epoch(storage), epoch);
    try {
      if (_pendingRecordWrites[storage] != null) {
        return TrustedDeviceState.unavailable;
      }
      final row = _parse(
        await _wait(storage.getSetting(trustedDeviceRenewalSetting)),
      );
      if (!unchanged() || _pendingRecordWrites[storage] != null) {
        return TrustedDeviceState.unavailable;
      }
      if (row == null) return TrustedDeviceState.off;
      if (binding == null ||
          _blocked[storage] == true ||
          row['disabled'] == true ||
          row['binding'] != binding) {
        return TrustedDeviceState.unavailable;
      }
      final key = await _readKey(row['id'] as String);
      List<int>? plaintext;
      try {
        if (!unchanged() || _blocked[storage] == true) {
          return TrustedDeviceState.unavailable;
        }
        // Merely finding a vault entry is not proof it opens our record.
        // Verify the MAC without converting the recovered bytes to a String.
        plaintext = await _decrypt(row, binding, key);
        return unchanged() && _blocked[storage] != true && plaintext.isNotEmpty
            ? TrustedDeviceState.trusted
            : TrustedDeviceState.unavailable;
      } finally {
        key.fillRange(0, key.length, 0);
        _wipe(plaintext);
      }
    } catch (_) {
      return TrustedDeviceState.unavailable;
    }
  }

  Future<TrustedRenewalAccess?> read(
    Storage storage,
    String binding, {
    required bool Function() current,
  }) async {
    final epoch = _epoch(storage);
    bool valid() =>
        current() &&
        identical(_epoch(storage), epoch) &&
        _blocked[storage] != true &&
        _pendingRecordWrites[storage] == null;
    if (!valid()) return null;
    Uint8List? key;
    List<int>? plaintext;
    try {
      final row = _parse(
        await _wait(storage.getSetting(trustedDeviceRenewalSetting)),
      );
      if (!valid() ||
          row == null ||
          row['disabled'] == true ||
          row['binding'] != binding) {
        return null;
      }
      final id = row['id'] as String;
      key = await _readKey(id);
      if (!valid()) return null;
      plaintext = await _decrypt(row, binding, key);
      if (!valid()) return null;
      final secret = utf8.decode(plaintext);
      return secret.isEmpty ? null : TrustedRenewalAccess(secret, valid);
    } catch (_) {
      return null;
    } finally {
      key?.fillRange(0, key.length, 0);
      _wipe(plaintext);
    }
  }

  /// The caller has just validated the recovery secret for this identity.
  /// A failed/late vault write cannot publish a usable trust record.
  Future<bool> enable(
    Storage storage,
    String binding,
    String secret, {
    required bool Function() current,
  }) {
    final epoch = _nextEpoch(storage);
    _blocked[storage] = true;
    bool valid() => current() && identical(_epoch(storage), epoch);
    return _serialized(storage, () async {
      if (!valid() || secret.isEmpty || _pendingRecordWrites[storage] != null) {
        return false;
      }
      final value = Uint8List.fromList(utf8.encode(secret));
      if (value.length > 1024) {
        value.fillRange(0, value.length, 0);
        return false;
      }
      final key = _random(32);
      final id = _handle();
      var committed = false;
      var keyWriteAttempted = false;
      try {
        final old = _parse(
          await _wait(storage.getSetting(trustedDeviceRenewalSetting)),
        );
        if (!valid()) return false;
        // Retire the old authority before publishing a replacement. If its
        // key cannot be removed, preserve its disabled handle for a retry;
        // never report a failed setup while a different new key is active.
        if (old != null && !await _retireRecord(storage, old, valid)) {
          return false;
        }
        if (!valid()) return false;
        final box = await AesGcm.with256bits().encrypt(
          value,
          secretKey: SecretKey(key),
          aad: _aad(binding, id),
        );
        if (!valid()) return false;
        final encodedKey = base64Encode(key);
        keyWriteAttempted = true;
        await _writeKey(id, encodedKey);
        if (!valid() || await _wait(vault.read(id)) != encodedKey) return false;
        if (!valid()) return false;
        final row = jsonEncode({
          'v': 1,
          'id': id,
          'binding': binding,
          'nonce': base64Encode(box.nonce),
          'cipher': base64Encode(box.cipherText),
          'tag': base64Encode(box.mac.bytes),
        });
        if (row.length > _maxRecord) return false;
        await _writeRecord(storage, row);
        if (!valid() ||
            await _wait(storage.getSetting(trustedDeviceRenewalSetting)) !=
                row ||
            !valid()) {
          return false;
        }
        committed = true;
        _blocked[storage] = false;
        return true;
      } catch (_) {
        return false;
      } finally {
        value.fillRange(0, value.length, 0);
        key.fillRange(0, key.length, 0);
        if (!committed && keyWriteAttempted) await _forgetKey(id);
      }
    });
  }

  Future<void> _writeKey(String id, String value) async {
    final actual = Future<void>.sync(() => vault.write(id, value));
    try {
      await _wait(actual);
    } on TimeoutException {
      // The random handle was never committed to the profile. If the OS
      // operation finishes later (even partially), retire its orphan key
      // again then. A successful later enrollment uses a different handle.
      unawaited(
        actual.then<void>(
          (_) async {
            await _forgetKey(id);
          },
          onError: (Object _, StackTrace _) async {
            await _forgetKey(id);
          },
        ),
      );
      rethrow;
    }
  }

  Future<bool> _forgetKey(String id) async {
    try {
      await _wait(vault.delete(id));
      return await _wait(vault.read(id)) == null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _retireRecord(
    Storage storage,
    Map<String, dynamic> row,
    bool Function() valid,
  ) async {
    if (!valid()) return false;
    final id = row['id'] as String;
    final disabled = jsonEncode({'v': 1, 'id': id, 'disabled': true});
    try {
      await _writeRecord(storage, disabled);
    } catch (_) {
      // A refused local write is not a reason to retain the vault key.
    }
    final removed = await _forgetKey(id);
    if (!removed || !valid()) return false;
    // Even if the tombstone write was refused, the deleted key makes the old
    // ciphertext unreadable. Clear the handle only after confirmed removal.
    await _writeRecord(storage, '0');
    return valid() &&
        await _wait(storage.getSetting(trustedDeviceRenewalSetting)) == '0' &&
        valid();
  }

  /// First retire the local ciphertext, then remove the OS key. If removal
  /// cannot be confirmed, retain only the opaque handle for a later retry;
  /// a disabled record never authorizes renewal.
  Future<bool> disable(Storage storage, {required bool Function() current}) {
    final epoch = _nextEpoch(storage);
    _blocked[storage] = true;
    bool valid() => current() && identical(_epoch(storage), epoch);
    return _serialized(storage, () async {
      if (!valid()) return false;
      try {
        final raw = await _wait(
          storage.getSetting(trustedDeviceRenewalSetting),
        );
        if (!valid()) return false;
        Map<String, dynamic>? row;
        try {
          row = _parse(raw);
        } on FormatException {
          // No trustworthy vault handle. Remove the unusable local record,
          // but report that key removal could not be confirmed.
          await _writeRecord(storage, '0');
          return false;
        }
        if (row == null) return _pendingRecordWrites[storage] == null;
        return await _retireRecord(storage, row, valid);
      } catch (_) {
        return false;
      }
    });
  }
}
