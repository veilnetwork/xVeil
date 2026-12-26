import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xveil/core/posix_file_facts.dart' show posixChmod;
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/sovereign_secret.dart'
    show kMaxSovereignCredentialBytes;

import 'device_delegation_health.dart';

export 'package:xveil/domain/sovereign_secret.dart'
    show kMaxSovereignCredentialBytes;

/// The per-device sovereign identity material: what `identity restore` writes
/// into a node directory, and what has to survive a restart.
///
/// WHY THIS IS PERSISTED AT ALL.
///
/// The node reads its identity from `veil_dir`. Ours is the RUNTIME directory
/// — created fresh under a random name on every boot and deleted on the way
/// down, because it holds sockets and other identity-free ephemera. Anything
/// written there is gone by the next launch. The identity document and the
/// device key are the opposite of ephemeral: the document is published under
/// this identity's `node_id` and names this device's key, so re-minting it
/// each boot would orphan every peer's copy and change the device's
/// `instance_id` under it.
///
/// So the material is provisioned ONCE, stored in the deniable container
/// alongside the node config (same settings namespace, same deniability — the
/// device key is secret exactly like the routing key already there), and
/// materialised into the runtime directory before each boot.
///
/// WHY THE NODE NEEDS IT. Without `identity_document.bin` the runtime builds a
/// DEGENERATE document in which master == device: `node_id == device_id`. That
/// is correct for one device and fatal for two — restoring the same phrase on
/// a second device produces the same node, not a second device of one
/// identity, which is why linking answers "self device".
///
/// See also [instanceIdFrom], which pulls THIS device's instance id back out of
/// the stored blob — the value that tells two devices of one identity apart
/// once their invites stopped doing it.

/// The document that names this identity and its device keys. Public.
const kIdentityDocumentFile = 'identity_document.bin';

/// This device's own signing key under the master. SECRET — a 32-byte seed.
const kDeviceIdentitySkFile = 'device_identity_sk.bin';

/// This device's stable instance id.
const kInstanceIdFile = 'instance_id';

/// Which of the document's device keys is ours. Absent while this device is
/// the only one (index 0 is the default); written once a delegation adds
/// another device ahead of, or alongside, this one.
const kDeviceSigKeyIdxFile = 'device_sig_key_idx.bin';

/// Everything a provisioned device directory may contain, in the order the
/// files are written back out.
const kSovereignIdentityFiles = <String>[
  kIdentityDocumentFile,
  kDeviceIdentitySkFile,
  kInstanceIdFile,
  kDeviceSigKeyIdxFile,
  'initial-mailbox-v1', // Local authorization bound to the initial document.
];

/// Without these three the node cannot load a sovereign identity and falls
/// back to the degenerate document — silently, which is the failure this
/// whole mechanism exists to prevent.
const kRequiredSovereignIdentityFiles = <String>[
  kIdentityDocumentFile,
  kDeviceIdentitySkFile,
  kInstanceIdFile,
];

/// The master signing key, base64, kept apart from the node config.
///
/// Today the config carries it: a phrase-provisioned config key IS the master.
/// That stops being true the moment a device gets a transport key of its own,
/// and admitting a further device still needs the master — days later, from a
/// Devices screen, with the phrase long gone. Storing it here changes no
/// exposure: the same 32 bytes already live in the same container, inside the
/// config, and the container is what protects them either way.
const kMasterKeySetting = 'node.master_key.v1';

/// The phrase-derived node config, kept by a device that does NOT boot on it.
///
/// A restored device runs on a key of its own, so its own config cannot say who
/// the identity is. But an invite carries a public key AND its anti-sybil
/// nonce, and the address a contact writes down is the hash of that key — so a
/// device handing out its own key would have contacts addressing the DEVICE
/// while it collects mail under the IDENTITY. Nothing would ever arrive.
///
/// This is where the master's key and nonce come from. Mined alongside the
/// device's own config rather than after it: two minings in parallel cost about
/// what one costs on any machine with a spare core.
const kMasterConfigSetting = 'node.master_config.v1';

/// Container key. Versioned: a later layout change must not be read as a
/// corrupt copy of this one.
const kSovereignIdentitySetting = 'node.sovereign_identity.v1';

/// Where the identity's ENCRYPTED sovereign credential is stored.
///
/// Declared here, with the other identity material, rather than beside the
/// code that writes it: the boot reads it to decide which identity a phrase
/// names — a credential means the hybrid master, none means the classic
/// Ed25519 one — and two copies of a storage key drift into two different
/// keys, which here would mean silently provisioning the wrong identity.
const kSovereignBundleSetting = 'devices.sovereign.bundle.v1';

/// Read this device's sovereign material, wherever it lives.
///
/// It lives in the CHUNKED FILE STORE, not in a setting, and the difference is
/// not cosmetic: a single setting record holds about 2-3 KiB, and a hybrid
/// identity's material is past that — its master public key alone is 929 bytes
/// and every delegation carries a hybrid certificate. Stored as a setting it
/// throws `PayloadTooLarge` at provisioning time, the node falls back to a
/// degenerate document, and the identity quietly becomes the classic one.
///
/// This project has been bitten by that limit four times now, and every time
/// the closed-loop tests were green: the in-memory store enforces no cap, so
/// the failure only exists against a real container. It was found here by
/// running a real daemon, not by a test.
///
/// The setting is still read as a fallback, because material written by an
/// earlier build lives there and an identity must not lose its device key to
/// an upgrade.
/// Authorization callers set [strict] so an unreadable current file cannot
/// fall back to a stale legacy setting or be mistaken for absent material.
Future<String?> readSovereignMaterial(
  Storage storage, {
  bool strict = false,
}) async {
  try {
    final bytes = await storage.loadFile(kSovereignIdentitySetting);
    if (bytes != null) {
      if (strict && bytes.isEmpty) {
        throw const FormatException('Empty sovereign material');
      }
      if (bytes.isNotEmpty) return utf8.decode(bytes);
    } else if (strict &&
        (await storage.fileSize(kSovereignIdentitySetting) != null ||
            await storage.hasFile(kSovereignIdentitySetting))) {
      // A concurrent commit can make the file visible between the read and
      // the existence check. Re-read once from the same authoritative store.
      // Never use legacy settings if the file is still unreadable.
      final current = await storage.loadFile(kSovereignIdentitySetting);
      if (current != null && current.isNotEmpty) return utf8.decode(current);
      throw const FormatException('Unreadable sovereign material');
    }
  } catch (_) {
    if (strict) rethrow;
    // Fall through to the legacy home rather than fail: a missing or
    // unreadable file is exactly the pre-upgrade state.
  }
  return storage.getSetting(kSovereignIdentitySetting);
}

/// Write this device's sovereign material.
///
/// To the file store, always — the size that broke this is the ordinary size
/// of a hybrid identity, not an edge case. The legacy setting is cleared in
/// the same breath so there is ONE copy: two, with a reader that prefers the
/// file, is a stale record that still looks authoritative.
Future<void> writeSovereignMaterial(Storage storage, String encoded) async {
  await storage.storeFile(
    kSovereignIdentitySetting,
    Uint8List.fromList(utf8.encode(encoded)),
    name: 'sovereign-identity',
  );
  try {
    await storage.putSetting(kSovereignIdentitySetting, '');
  } catch (_) {
    // Best effort: an uncleared legacy record is dead weight, not a fault.
  }
}

/// The identity's encrypted sovereign credential, wherever it lives.
///
/// ONE reader, because the two that existed did not agree. The credential's
/// PRESENCE is what decides which identity a phrase names — hybrid with one,
/// classic without — so a reader that misses a copy does not fail, it
/// provisions a DIFFERENT identity under a different address, silently.
///
/// It lives in the chunked file store for the same reason the material does:
/// the hybrid blob is ~3.1 KiB base64 and a single settings record holds about
/// 4 KiB, so the settings path threw `PayloadTooLarge` on every store (found
/// live 2026-07-25, on the first real link ceremony). The legacy settings key
/// is still read, base64-decoded, so a store that DID persist a credential
/// there keeps opening it.
///
/// `corrupt` is not `bundle == null`: an unreadable or absurdly sized
/// credential must never be taken for "this identity has none".
Future<({Uint8List? bundle, bool corrupt})> readSovereignCredential(
  Storage storage,
) async {
  Uint8List? file;
  try {
    file = await storage.loadFile(
      kSovereignBundleSetting,
      maxBytes: kMaxSovereignCredentialBytes,
    );
    if (file == null &&
        (await storage.fileSize(kSovereignBundleSetting) != null ||
            await storage.hasFile(kSovereignBundleSetting))) {
      return (bundle: null, corrupt: true);
    }
  } catch (_) {
    return (bundle: null, corrupt: true);
  }
  if (file != null) {
    if (file.isEmpty || file.length > kMaxSovereignCredentialBytes) {
      return (bundle: null, corrupt: true);
    }
    return (bundle: Uint8List.fromList(file), corrupt: false);
  }
  final raw = await storage.getSetting(kSovereignBundleSetting);
  if (raw == null || raw.isEmpty) return (bundle: null, corrupt: false);
  try {
    final value = Uint8List.fromList(base64Decode(raw));
    if (value.isEmpty || value.length > kMaxSovereignCredentialBytes) {
      return (bundle: null, corrupt: true);
    }
    return (bundle: value, corrupt: false);
  } catch (_) {
    return (bundle: null, corrupt: true);
  }
}

/// The wire name of a master algorithm byte, as an invite spells it.
///
/// One place, because the byte and the string are two spellings of one fact and
/// they travel in different directions: veil writes the byte into the document,
/// the invite carries the string, and `SovereignGroupSigner.algorithm` compares
/// against the string. A mismatch would not fail loudly — it would produce an
/// invite that parses and names the wrong thing.
///
/// The bytes are veil's (`veil-proto/src/identity_document.rs`), and Ed25519 is
/// ZERO — not one. Taken from the error text next door on the first pass, which
/// said "1 = Ed25519" and had been saying it for a while; the test below caught
/// it on its first run. A guessed constant reads exactly like a known one.
String sovereignMasterAlgoName(int algo) => switch (algo) {
  0 => 'ed25519',
  2 => 'falcon512',
  3 => 'ed25519+falcon512',
  4 => 'ed25519+falcon1024',
  // Refused rather than guessed: an invite is a long-lived string, and a
  // wrong algorithm in one is a contact who cannot verify anything it signs.
  _ => throw ArgumentError.value(algo, 'algo', 'unknown master algorithm'),
};

/// Whether this credential is a recovery CERTIFICATE rather than a bundle.
///
/// The two are unlocked by different secrets and it is not a detail: an XVSB is
/// wrapped under the identity's phrase, an XVRC is re-wrapped under a
/// high-entropy code of its own — deliberately, so the file someone exports and
/// carries is not openable by the twenty-four words. Every place that opens a
/// credential has to ask this first, and the ones that did not simply failed:
/// a device holding a certificate provisioned NOTHING and booted without a
/// sovereign document (measured 2026-09-12).
///
/// One function because there were three copies of the same four-byte compare
/// and the fourth was about to be written.
bool isRecoveryCertificate(Uint8List credential) {
  if (credential.length < 4) return false;
  return credential[0] == 0x58 && // X
      credential[1] == 0x56 && // V
      credential[2] == 0x52 && // R
      credential[3] == 0x43; //  C
}

/// A restore that was told WHICH identity to come back as, and could not.
///
/// Thrown rather than swallowed, and only for a recovery certificate. Every
/// other provisioning failure leaves a device that still works — the
/// one-device case, which is what it was before any of this existed. A
/// certificate failure does not: the boot has already mined a device key, so
/// carrying on produces a running app at a BRAND NEW address, with the
/// certificate that would have restored the real identity sitting beside an
/// install that looks finished. Reported from the field as "код восстановления
/// могу ввести любой (первый раз ввел фразу и получил другую личность)".
///
/// Reachable only while a secret is in hand, which is one boot: the onboarding
/// code is spent by `takePendingIdentityPhrase`, and a later boot without one
/// returns before provisioning is attempted. So this fails the ceremony —
/// which rolls the container back — and cannot wedge an installed app.
class SovereignRestoreRefused implements Exception {
  const SovereignRestoreRefused(this.message);
  final String message;
  @override
  String toString() => 'SovereignRestoreRefused: $message';
}

/// A basic envelope check before carrying a credential into or out of an
/// archive. The native opener still authenticates it with the recovery secret.
bool hasSovereignCredentialEnvelope(Uint8List bytes) {
  if (bytes.length <= 4 || bytes.length > kMaxSovereignCredentialBytes) {
    return false;
  }
  final magic = String.fromCharCodes(bytes.take(4));
  return magic == 'XVSB' || magic == 'XVRC';
}

/// Classifies the stored envelope, not whether the secret decrypts it.
/// Only genuine absence has no kind. A damaged envelope cannot be treated
/// as a classic identity that the phrase alone restores.
String? sovereignCredentialKindOf(Uint8List? bytes) {
  if (bytes == null) return null;
  if (!hasSovereignCredentialEnvelope(bytes)) {
    throw const IdentityMaterialUnavailable();
  }
  if (!isRecoveryCertificate(bytes)) return 'phrase';
  if (bytes.length >= 6 && bytes[4] == 2) {
    if (bytes[5] == 2) return 'certificate-password';
    if (bytes[5] == 3) return 'certificate-file';
    throw const IdentityMaterialUnavailable();
  }
  return 'certificate';
}

/// Records a verified file export or a restore from a certificate file in this
/// identity's local container. It cannot tell whether that file still exists,
/// or whether another device holds a copy.
const kRecoveryCertificateSavedSetting =
    'identity.recovery_certificate.saved.v1';

/// Whether [files] belong to the identity whose material is ALREADY laid out
/// in [dir].
///
/// The instance id is what tells one identity's device from another's: it is
/// this device's id WITHIN one identity, stable across document merges and
/// different for every identity the device holds. A running node's directory
/// already has its own copy, put there by the boot that materialised it.
///
/// A directory without a matching instance id cannot accept a live refresh.
///
/// This exists because a re-read takes a Storage and writes into a directory,
/// and the two arguments used to come from different places: an all-online
/// switch between them meant one identity's document — secret device key
/// included — was written into another identity's private runtime directory
/// (report17 XV17-M13).
bool sovereignMaterialBelongsHere(String dir, Map<String, Uint8List> files) {
  final here = File('$dir/$kInstanceIdFile');
  if (!here.existsSync()) return false;
  final mine = here.readAsBytesSync();
  final incoming = files[kInstanceIdFile];
  if (incoming == null || incoming.isEmpty) return false;
  if (mine.length != incoming.length) return false;
  for (var i = 0; i < mine.length; i++) {
    if (mine[i] != incoming[i]) return false;
  }
  return true;
}

/// The names required but not present in [files].
///
/// Pure, so the "is this material usable" decision is testable without a
/// filesystem — and so the boot can state WHICH file is missing instead of
/// falling back to a degenerate identity without saying why.
List<String> missingSovereignIdentityFiles(Map<String, Uint8List> files) => [
  for (final name in kRequiredSovereignIdentityFiles)
    if (!files.containsKey(name) || files[name]!.isEmpty) name,
];

/// Encode for the container: a JSON object of name → base64.
///
/// Deliberately not a tar or a concatenation with lengths — the set is four
/// small files, and a self-describing map is what lets an added file be read
/// by an older build (it ignores names it does not know) instead of shifting
/// every offset after it.
String encodeSovereignIdentity(Map<String, Uint8List> files) {
  final sorted = files.keys.toList()..sort();
  return jsonEncode({for (final k in sorted) k: base64.encode(files[k]!)});
}

/// Inverse of [encodeSovereignIdentity]. Returns null when the stored value is
/// not a map of base64 strings — a corrupt entry must not be handed to the
/// node as a half-populated directory.
Map<String, Uint8List>? decodeSovereignIdentity(String encoded) {
  final Object? raw;
  try {
    raw = jsonDecode(encoded);
  } on FormatException {
    return null;
  }
  if (raw is! Map) return null;
  final out = <String, Uint8List>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! String) return null;
    try {
      out[key] = base64.decode(value);
    } on FormatException {
      return null;
    }
  }
  return out;
}

/// Read whatever a freshly provisioned directory holds.
///
/// Reads only the names we know: a provisioning run leaves nothing else there
/// today, but the runtime directory this may later be pointed at holds sockets
/// and a PSK, and none of that belongs in the container.
Future<Map<String, Uint8List>> collectSovereignIdentity(String dir) async {
  final out = <String, Uint8List>{};
  for (final name in kSovereignIdentityFiles) {
    final file = File('$dir/$name');
    if (!await file.exists()) continue;
    out[name] = await file.readAsBytes();
  }
  return out;
}

/// Write the material into a node directory ahead of a boot.
///
/// The device key is a secret, so it is written 0600 rather than inheriting
/// the umask. The directory itself is already private (the runtime lease
/// creates it 0700), which is what protects the rest.
///
/// The mode goes on through libc, never `Process.run('chmod', …)`: a bare
/// command name is resolved through PATH, and on iOS a subprocess does not run
/// at all. Best-effort by design — a host whose libc cannot answer still gets
/// the key, inside a directory that is already 0700.
Future<void> materialiseSovereignIdentity(
  String dir,
  Map<String, Uint8List> files, {
  bool createDirectory = true,
}) async {
  if (createDirectory) await Directory(dir).create(recursive: true);
  for (final name in kSovereignIdentityFiles) {
    final bytes = files[name];
    if (bytes == null) continue;
    final path = '$dir/$name';
    await File(path).writeAsBytes(bytes, flush: true);
    if (name == kDeviceIdentitySkFile && !Platform.isWindows) {
      posixChmod(path, 0x180); // 0600
    }
  }
}

/// THIS device's instance id, out of the stored sovereign blob.
///
/// The value that tells two devices of one identity apart. Their invites no
/// longer can: an invite names the identity, deliberately, so every device of
/// it hands out the same string. Null when the blob is absent or carries no
/// instance — an identity with no sovereign material has one device by
/// definition, and the caller falls back to comparing node ids.
///
/// Takes the stored STRING rather than a Storage: the decoding is the whole
/// job, and a pure function of it can be tested without a container.
Uint8List? instanceIdFrom(String? encoded) {
  if (encoded == null || encoded.isEmpty) return null;
  final files = decodeSovereignIdentity(encoded);
  final id = files?[kInstanceIdFile];
  return (id == null || id.isEmpty) ? null : id;
}
