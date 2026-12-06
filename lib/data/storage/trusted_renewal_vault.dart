import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Device-local OS storage for the random wrapping key only.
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
