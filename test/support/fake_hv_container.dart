import 'dart:convert';
import 'dart:typed_data';

import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/file_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';

/// Multi-space fake container for master-mode tests: a password opener and a
/// keys opener that share the same underlying spaces, so a space created by
/// password can be reopened by its exported keys — mirroring the real
/// `HvSpace` create/open/openWithKeys over one container file. Each space gets
/// deterministic 64-byte "SpaceKeys".
class FakeHvContainer {
  final _byKeys = <String, FakeKvLogStore>{};
  final _pwToKeyHex = <String, String>{};

  /// Models the native EXCLUSIVE per-file flock: at most one space open at a
  /// time. Acquiring while held throws (mirrors `HvException.Busy`); a store's
  /// close() releases it.
  bool _locked = false;

  String _hex(Uint8List b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  /// The container's salt. Real space keys are derived from the password AND
  /// this, which is why a repack — which writes a fresh salt — leaves the same
  /// password deriving DIFFERENT keys (hidden-volume documents it as a
  /// defensive property). Modelled here so a test can compact.
  int _salt = 0;

  Uint8List _keysFor(String pw) {
    final base = utf8.encode(pw);
    return Uint8List.fromList(
        List.generate(64, (i) => (base[i % base.length] + i + _salt) & 0xff));
  }

  /// What a repack does to every space: same passwords, new salt, new keys.
  ///
  /// The spaces and their contents survive; only the keys that name them
  /// change. Anything holding a space by KEYS — a master's roster — is stale
  /// afterwards, which is the whole of report27 X27.
  void rotateSalt() {
    _salt += 1;
    final rekeyed = <String, FakeKvLogStore>{};
    for (final entry in _pwToKeyHex.entries) {
      final store = _byKeys[entry.value];
      if (store == null) continue;
      final keys = _keysFor(entry.key);
      rekeyed[_hex(keys)] = store.withKeys(keys);
      _pwToKeyHex[entry.key] = _hex(keys);
    }
    _byKeys
      ..clear()
      ..addAll(rekeyed);
  }

  KvLogStore _acquire(FakeKvLogStore store) {
    if (_locked) {
      throw StateError('container is busy'); // mirrors HvException.Busy
    }
    _locked = true;
    store.onClose = () => _locked = false;
    return store;
  }

  SpaceOpener get passwordOpener =>
      ({required Uint8List password, required bool create}) {
        final pw = utf8.decode(password);
        final existing = _pwToKeyHex[pw];
        if (existing != null) return _acquire(_byKeys[existing]!);
        if (!create) return null; // AuthFailed
        final keys = _keysFor(pw);
        final hex = _hex(keys);
        _pwToKeyHex[pw] = hex;
        return _acquire(_byKeys[hex] = FakeKvLogStore(keys: keys));
      };

  KeysSpaceOpener get keysOpener => (Uint8List keys) {
        final store = _byKeys[_hex(keys)];
        return store == null ? null : _acquire(store);
      };

  /// A fresh storage handle wired to this container's password + keys openers.
  HiddenVolumeStorage storage() =>
      HiddenVolumeStorage(passwordOpener, keysOpener: keysOpener);

  /// The raw store behind the space [password] opens, or null if that password
  /// has never created one. Lets a test reach UNDER the storage API to plant a
  /// blob no writer would ever produce — e.g. a damaged identity record, which
  /// is otherwise unreachable because `saveIdentity` only ever writes good ones.
  FakeKvLogStore? rawStoreFor(String password) {
    final hex = _pwToKeyHex[password];
    return hex == null ? null : _byKeys[hex];
  }
}

/// Stops a group post at the header that publishes its message segment.
class FaultedGroupPublicationStorage extends HiddenVolumeStorage {
  FaultedGroupPublicationStorage() : super(FakeHvContainer().passwordOpener);

  Future<void> Function()? beforePublication;
  bool losePublicationReply = false;
  bool refuseDraftRemoval = false;

  @override
  Future<void> deleteStoredFile(String fileId) async {
    if (refuseDraftRemoval && fileId.startsWith('space.post-draft.v1:')) {
      throw StateError('draft removal refused');
    }
    await super.deleteStoredFile(fileId);
  }

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (name == 'group') await beforePublication?.call();
    await super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
    if (name == 'group' && losePublicationReply) {
      throw StateError('group header committed but the reply was lost');
    }
  }

  @override
  Future<bool> tryStoreFilePair(
    StoredFileWrite prerequisite,
    StoredFileWrite publication, {
    List<String> retireHints = const [],
  }) async {
    final isGroupHeader = publication.name == 'group';
    if (isGroupHeader) await beforePublication?.call();
    final stored = await super.tryStoreFilePair(
      prerequisite,
      publication,
      retireHints: retireHints,
    );
    if (stored && isGroupHeader && losePublicationReply) {
      throw StateError('group header committed but the reply was lost');
    }
    return stored;
  }
}
