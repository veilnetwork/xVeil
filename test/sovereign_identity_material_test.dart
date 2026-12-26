// The identity material that has to outlive the runtime directory.
//
// The node reads its identity from `veil_dir`, and ours is created fresh under
// a random name on every boot and deleted on the way down. The document and the
// device key cannot live there: the document is published under this identity's
// node_id and names this device's key, so re-minting either one each boot would
// orphan every peer's copy. They are provisioned once, stored in the container,
// and laid back out before each start.
//
// Which makes the encoding load-bearing in a quiet way. A stored entry that
// silently decodes to "almost everything" is worse than one that fails: the
// node does not complain about a missing document, it builds a DEGENERATE one
// where master == device — and that is exactly the state in which two devices
// restored from one phrase collapse into a single node.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';

import 'support/fake_setting_storage.dart';

class _ConcurrentMaterialStore extends FakeSettingStorage {
  int reads = 0;
  bool refuse = false;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    reads++;
    if (reads == 1 || refuse) return null;
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

Map<String, Uint8List> _material({
  Uint8List? document,
  Uint8List? deviceSk,
  Uint8List? instanceId,
  Uint8List? sigKeyIdx,
}) => {
  kIdentityDocumentFile: document ?? Uint8List.fromList([1, 2, 3]),
  kDeviceIdentitySkFile: deviceSk ?? Uint8List.fromList(List.filled(32, 7)),
  kInstanceIdFile: instanceId ?? Uint8List.fromList([9, 9]),
  kDeviceSigKeyIdxFile: ?sigKeyIdx,
};

void main() {
  test('strict lookup rechecks newly visible identity material once', () async {
    final store = _ConcurrentMaterialStore();
    final current = encodeSovereignIdentity(_material());
    store.settings[kSovereignIdentitySetting] = 'stale';
    store.files[kSovereignIdentitySetting] = utf8.encode(current);
    expect(await readSovereignMaterial(store, strict: true), current);
    expect(store.reads, 2);
  });

  test('strict lookup never falls back after a refused read', () async {
    for (final refuse in [true, false]) {
      final store = _ConcurrentMaterialStore()..refuse = refuse;
      store.settings[kSovereignIdentitySetting] = 'stale';
      store.files[kSovereignIdentitySetting] = Uint8List(0);
      await expectLater(
        readSovereignMaterial(store, strict: true),
        throwsFormatException,
      );
      expect(store.reads, 2);
    }
  });

  group('encode/decode', () {
    test('round-trips arbitrary bytes', () {
      // Real material is a signed document and a 32-byte key seed: binary,
      // including bytes that are not valid UTF-8. Anything that goes through a
      // string on the way to the container has to survive them.
      final files = _material(
        document: Uint8List.fromList([0, 255, 128, 0xC3, 0x28, 10, 13]),
        deviceSk: Uint8List.fromList(List.generate(32, (i) => i * 8 % 256)),
      );
      final decoded = decodeSovereignIdentity(encodeSovereignIdentity(files));
      expect(decoded, isNotNull);
      for (final name in files.keys) {
        expect(decoded![name], orderedEquals(files[name]!), reason: name);
      }
    });

    test('carries a file this build does not know about', () {
      // The whole reason for a self-describing map: a later veil that writes a
      // fourth file must not shift the meaning of the first three.
      final withExtra = {
        ..._material(),
        'something_new.bin': Uint8List.fromList([4, 2]),
      };
      final decoded = decodeSovereignIdentity(
        encodeSovereignIdentity(withExtra),
      );
      expect(decoded!['something_new.bin'], orderedEquals([4, 2]));
    });

    test('encodes deterministically so a re-save is a no-op write', () {
      // The container shields byte-identical writes; that shield only works if
      // the same material encodes to the same string, whatever order the map
      // was built in.
      final a = <String, Uint8List>{
        kInstanceIdFile: Uint8List.fromList([9]),
        kIdentityDocumentFile: Uint8List.fromList([1]),
        kDeviceIdentitySkFile: Uint8List.fromList([2]),
      };
      final b = <String, Uint8List>{
        kDeviceIdentitySkFile: Uint8List.fromList([2]),
        kIdentityDocumentFile: Uint8List.fromList([1]),
        kInstanceIdFile: Uint8List.fromList([9]),
      };
      expect(encodeSovereignIdentity(a), encodeSovereignIdentity(b));
    });

    // A corrupt entry must not come back as a half-populated directory: the
    // node would take the missing document as "not provisioned" and mint a
    // degenerate identity without a word.
    test('refuses anything that is not a map of base64', () {
      expect(decodeSovereignIdentity('not json at all'), isNull);
      expect(decodeSovereignIdentity('[1,2,3]'), isNull);
      expect(decodeSovereignIdentity('"a string"'), isNull);
      expect(decodeSovereignIdentity(jsonEncode({'a': 5})), isNull);
      expect(
        decodeSovereignIdentity(jsonEncode({'a': '!!not base64!!'})),
        isNull,
      );
    });

    test('an empty map decodes to nothing, not to null', () {
      // Distinct from corruption: it decodes, and then fails the completeness
      // check below. Collapsing the two would report a decode error for a
      // truthful "nothing was provisioned".
      final decoded = decodeSovereignIdentity(jsonEncode(<String, String>{}));
      expect(decoded, isNotNull);
      expect(missingSovereignIdentityFiles(decoded!), hasLength(3));
    });
  });

  group('missingSovereignIdentityFiles', () {
    test('complete material is missing nothing', () {
      expect(missingSovereignIdentityFiles(_material()), isEmpty);
    });

    test('the subkey index is optional', () {
      // Absent while this device is the only one; written once a delegation
      // puts another device's key in the document. Requiring it would refuse
      // every freshly provisioned device.
      expect(
        missingSovereignIdentityFiles(_material()),
        isEmpty,
        reason: 'material without device_sig_key_idx.bin is complete',
      );
      expect(kSovereignIdentityFiles, contains(kDeviceSigKeyIdxFile));
      expect(
        kRequiredSovereignIdentityFiles,
        isNot(contains(kDeviceSigKeyIdxFile)),
      );
    });

    test('names each required file that is absent', () {
      final files = _material()..remove(kDeviceIdentitySkFile);
      expect(missingSovereignIdentityFiles(files), [kDeviceIdentitySkFile]);
      files.remove(kIdentityDocumentFile);
      expect(
        missingSovereignIdentityFiles(files),
        containsAll([kIdentityDocumentFile, kDeviceIdentitySkFile]),
      );
    });

    // An empty file is the shape a truncated write leaves behind, and the node
    // treats it as a broken document rather than as an absent one — which is a
    // hard failure, not a fallback. Catch it here instead.
    test('an empty file counts as missing', () {
      final files = _material(document: Uint8List(0));
      expect(missingSovereignIdentityFiles(files), [kIdentityDocumentFile]);
    });
  });

  group('collect and materialise', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('xveil-sovereign-test-');
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('a laid-out directory reads back as what was written', () async {
      final files = _material(sigKeyIdx: Uint8List.fromList([0, 1]));
      await materialiseSovereignIdentity(tmp.path, files);
      final read = await collectSovereignIdentity(tmp.path);
      expect(read.keys, unorderedEquals(files.keys));
      for (final name in files.keys) {
        expect(read[name], orderedEquals(files[name]!), reason: name);
      }
    });

    // The runtime directory also holds sockets and the deployment PSK. Sweeping
    // it wholesale into the container would put per-launch ephemera — and a
    // deployment secret — into permanent storage.
    test('collect takes only the identity files', () async {
      await materialiseSovereignIdentity(tmp.path, _material());
      await File('${tmp.path}/obfs4_psk.b64').writeAsString('a-shared-secret');
      await File('${tmp.path}/veil.sock').writeAsString('');
      final read = await collectSovereignIdentity(tmp.path);
      expect(read.keys, unorderedEquals(kRequiredSovereignIdentityFiles));
    });

    test('materialise writes only the identity files', () async {
      await materialiseSovereignIdentity(tmp.path, {
        ..._material(),
        'obfs4_psk.b64': Uint8List.fromList(utf8.encode('nope')),
      });
      expect(await File('${tmp.path}/obfs4_psk.b64').exists(), isFalse);
      expect(await File('${tmp.path}/$kIdentityDocumentFile').exists(), isTrue);
    });

    test('creates the directory when it is not there yet', () async {
      final nested = '${tmp.path}/not/created/yet';
      await materialiseSovereignIdentity(nested, _material());
      expect(await File('$nested/$kIdentityDocumentFile').exists(), isTrue);
    });

    test(
      'an absent directory collects to nothing rather than throwing',
      () async {
        expect(
          await collectSovereignIdentity('${tmp.path}/never-made'),
          isEmpty,
        );
      },
    );

    // The device key is a secret sitting in a directory the node also fills
    // with sockets. It gets 0600 rather than whatever the umask hands out.
    test('the device key is not readable by anyone else', () async {
      if (Platform.isWindows) {
        markTestSkipped('POSIX permission bits do not apply on Windows');
        return;
      }
      await materialiseSovereignIdentity(tmp.path, _material());
      // Read the bits rather than shelling out. `stat -f %Lp` is the BSD
      // spelling: on Linux `-f` asks about the FILE SYSTEM and prints
      // `File: "…"`, so this assertion compared a path against '600' and
      // failed on CI while passing on every developer's Mac.
      final mode =
          File('${tmp.path}/$kDeviceIdentitySkFile').statSync().mode & 0x1FF;
      expect(
        mode.toRadixString(8).padLeft(3, '0'),
        '600',
        reason:
            'the device secret key shares a directory with sockets the '
            'node creates; the umask is not allowed to decide who reads it',
      );
    });
  });

  group('material that belongs to another identity of this device', () {
    // A re-read takes a Storage and writes what it finds into a runtime
    // directory, and the two arguments come from different places: the storage
    // from the group service of the identity that received a document, the
    // directory from a provider an all-online switch re-points. Between them,
    // one identity's document — secret device key included — was written into
    // ANOTHER identity's private runtime directory (report17 XV17-M13).
    //
    // The instance id is what tells them apart: this device's id WITHIN one
    // identity, stable across document merges, different for every identity
    // the device holds.

    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('xveil_belongs_'));
    tearDown(() => dir.deleteSync(recursive: true));

    void layOut(List<int> instanceId) =>
        File('${dir.path}/$kInstanceIdFile').writeAsBytesSync(instanceId);

    test('is refused', () {
      layOut([9, 9, 9, 9]);

      expect(
        sovereignMaterialBelongsHere(
          dir.path,
          _material(instanceId: Uint8List.fromList([1, 1, 1, 1])),
        ),
        isFalse,
        reason:
            'the device key of one identity would be written into the private '
            'runtime directory of another',
      );
    });

    test('and so is a truncated prefix of ours', () {
      // Length first: a shorter file that matches as far as it goes is not the
      // same id.
      layOut([1, 1, 1, 1]);

      expect(
        sovereignMaterialBelongsHere(
          dir.path,
          _material(instanceId: Uint8List.fromList([1, 1, 1])),
        ),
        isFalse,
      );
    });

    test('and material with no instance id at all', () {
      layOut([1, 1, 1, 1]);
      final files = _material();
      files.remove(kInstanceIdFile);

      expect(
        sovereignMaterialBelongsHere(dir.path, files),
        isFalse,
        reason: 'unattributable material must not be written over ours',
      );
    });

    test('CONTROL: our own material is accepted', () {
      // Vacuity guard: a check that refused everything would stop the running
      // node ever re-reading a merged document, and this device would announce
      // merges its own registry does not reflect.
      layOut([1, 1, 1, 1]);

      expect(
        sovereignMaterialBelongsHere(
          dir.path,
          _material(instanceId: Uint8List.fromList([1, 1, 1, 1])),
        ),
        isTrue,
      );
    });

    test('a live refresh requires an existing instance id', () {
      expect(sovereignMaterialBelongsHere(dir.path, _material()), isFalse);
    });
  });

  test('the container key is versioned', () {
    // A later layout must not be read as a corrupt copy of this one.
    expect(kSovereignIdentitySetting, endsWith('.v1'));
  });
}
