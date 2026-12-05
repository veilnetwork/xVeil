// Provisioning happens ONCE per device, and the reason is not tidiness.
//
// The identity document is published under this identity's node_id and names
// this device's key. Minting a second device key replaces the key the network
// has already been told about, so every peer holding the earlier document is
// pointing at a device that no longer signs. The material is therefore
// provisioned once, stored, and only ever laid back out.
//
// Which makes "was the native call reached?" the thing to assert, not "did the
// result look right" — a run that re-provisions and then happens to produce
// usable material passes every check on the returned value.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/veil_stack.dart';

import 'support/fake_hv_container.dart';
import 'support/fake_setting_storage.dart';

/// The shared fake answers settings and nothing else, on purpose. Adoption also
/// reads the node config — the master authority it delegates with — so this one
/// adds exactly that and no more.
class _ConfigStorage extends FakeSettingStorage {
  String? config;

  @override
  Future<String?> loadNodeConfig() async => config;
}

Map<String, Uint8List> _material({int keyByte = 7}) => {
  kIdentityDocumentFile: Uint8List.fromList([1, 2, 3]),
  kDeviceIdentitySkFile: Uint8List.fromList(List.filled(32, keyByte)),
  kInstanceIdFile: Uint8List.fromList([9, 9]),
};

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('xveil-provision-test-');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  /// A stand-in for the native call that records how often it ran and lays out
  /// material the way `identity restore` does.
  ({Future<void> Function(String, String) fn, List<String> dirs}) recorder({
    int keyByte = 7,
    bool writeNothing = false,
  }) {
    final dirs = <String>[];
    return (
      dirs: dirs,
      fn: (phrase, dir) async {
        dirs.add(dir);
        if (writeNothing) return;
        await materialiseSovereignIdentity(dir, _material(keyByte: keyByte));
      },
    );
  }

  test('provisions once and stores what it made', () async {
    final storage = FakeSettingStorage();
    final rec = recorder();
    final out = await RealVeilStack.ensureSovereignIdentity(
      storage,
      stagingBase: tmp.path,
      identityPhrase: 'a master phrase',
      provision: rec.fn,
    );
    expect(rec.dirs, hasLength(1));
    expect(missingSovereignIdentityFiles(out!), isEmpty);
    expect(await readSovereignMaterial(storage), isNotNull);
  });

  // THE INVARIANT. A second boot must read, never re-mint.
  test('a second call does not touch the native side', () async {
    final storage = FakeSettingStorage();
    final first = recorder(keyByte: 7);
    await RealVeilStack.ensureSovereignIdentity(
      storage,
      stagingBase: tmp.path,
      identityPhrase: 'a master phrase',
      provision: first.fn,
    );
    final stored = await readSovereignMaterial(storage);

    // Same phrase, same container, second boot — and a provisioner that would
    // mint a DIFFERENT key if it were reached, so a re-provision cannot hide
    // behind material that happens to look the same.
    final second = recorder(keyByte: 42);
    final out = await RealVeilStack.ensureSovereignIdentity(
      storage,
      stagingBase: tmp.path,
      identityPhrase: 'a master phrase',
      provision: second.fn,
    );
    expect(second.dirs, isEmpty, reason: 'the native call must not be reached');
    expect(out![kDeviceIdentitySkFile], everyElement(7));
    expect(await readSovereignMaterial(storage), stored);
  });

  // A container entry that will not decode is NOT a licence to start over:
  // the published document is not recoverable from a fresh key, whereas the
  // material itself is recoverable from the phrase.
  test(
    'a corrupt entry refuses to connect under another identity rather than re-minting',
    () async {
      final storage = FakeSettingStorage();
      await writeSovereignMaterial(storage, 'not json at all');
      final rec = recorder();
      await expectLater(
        RealVeilStack.ensureSovereignIdentity(
          storage,
          stagingBase: tmp.path,
          identityPhrase: 'a master phrase',
          provision: rec.fn,
        ),
        throwsA(isA<IdentityMaterialUnavailable>()),
      );
      expect(rec.dirs, isEmpty);
      expect(await readSovereignMaterial(storage), 'not json at all');
    },
  );

  test('material missing a required file is treated the same way', () async {
    final storage = FakeSettingStorage();
    final partial = _material()..remove(kDeviceIdentitySkFile);
    await writeSovereignMaterial(storage, encodeSovereignIdentity(
      partial,
    ));
    final rec = recorder();
    await expectLater(
      RealVeilStack.ensureSovereignIdentity(
        storage,
        stagingBase: tmp.path,
        identityPhrase: 'a master phrase',
        provision: rec.fn,
      ),
      throwsA(isA<IdentityMaterialUnavailable>()),
    );
    expect(rec.dirs, isEmpty);
  });

  // A mined identity has no master behind it, so there is nothing to provision
  // and the degenerate document the node builds is the truthful description of
  // a single device. Every identity already in the field takes this path.
  test('no phrase means no provisioning and no complaint', () async {
    final storage = FakeSettingStorage();
    final rec = recorder();
    for (final phrase in [null, '']) {
      final out = await RealVeilStack.ensureSovereignIdentity(
        storage,
        stagingBase: tmp.path,
        identityPhrase: phrase,
        provision: rec.fn,
      );
      expect(out, isNull, reason: 'phrase=$phrase');
    }
    expect(rec.dirs, isEmpty);
    expect(storage.settings, isEmpty);
  });

  // Provisioning that produces nothing usable must not be stored: a stored
  // half-set would be read on the next boot as "already provisioned" and the
  // device would never get a document at all.
  test('incomplete provisioning is not stored', () async {
    final storage = FakeSettingStorage();
    final rec = recorder(writeNothing: true);
    await expectLater(
      RealVeilStack.ensureSovereignIdentity(
        storage,
        stagingBase: tmp.path,
        identityPhrase: 'a master phrase',
        provision: rec.fn,
      ),
      throwsA(isA<IdentityMaterialUnavailable>()),
    );
    expect(rec.dirs, hasLength(1));
    expect(await readSovereignMaterial(storage), isNull);
  });

  // The staging directory holds MASTER-derived material for as long as it
  // exists. It is this call's to create and this call's to remove — on the
  // failure paths too, which is where a leftover would otherwise sit.
  // The staging directory is PRIVATE while it exists, not merely short-lived.
  //
  // What is written into it is `device_identity_sk.bin` — this device's
  // signing key, in the clear, for as long as the call runs. The renewal path
  // was given `createTemp` (mkdtemp, 0700) and the other five built their path
  // by hand and created it with the ordinary call, so the mode was whatever
  // the umask said: on a host with a permissive umask, any local user could
  // read the key out of it. A fix applied at one site instead of to the
  // operation.
  //
  // Checked from INSIDE the provisioner, because the directory is gone by the
  // time the call returns — which is exactly why this went unnoticed.
  /// The base may not exist yet, and that must not end the boot.
  ///
  /// The node hands its runtime directory in as the staging base, and
  /// provisioning can run before anything has claimed it. `mkdir` does not
  /// make parents, so the first version of the private-staging helper ended a
  /// whole boot on ENOENT — reported from the app as
  /// `node failed to start: could not create a private staging directory`.
  /// The child is still created with its mode stated outright; the base is a
  /// container.
  test('a staging base that does not exist yet is created, not fatal', () async {
    if (Platform.isWindows) {
      markTestSkipped('POSIX modes do not apply');
      return;
    }
    final storage = FakeSettingStorage();
    final missing = '${tmp.path}/not-yet/claimed-at-boot';
    expect(Directory(missing).existsSync(), isFalse, reason: 'fixture');

    int? mode;
    await RealVeilStack.ensureSovereignIdentity(
      storage,
      stagingBase: missing,
      identityPhrase: 'a master phrase',
      provision: (phrase, dir) async {
        mode = Directory(dir).statSync().mode & 0x1FF;
        await materialiseSovereignIdentity(dir, _material());
      },
    );
    expect(mode, isNotNull, reason: 'the provisioner must have run');
    expect(
      mode! & 0x3F,
      0,
      reason: 'and the directory it ran in is still owner-only',
    );
  });

  test('the staging directory is private while the key is in it', () async {
    if (Platform.isWindows) {
      markTestSkipped('POSIX modes do not apply');
      return;
    }
    final storage = FakeSettingStorage();
    int? mode;
    await RealVeilStack.ensureSovereignIdentity(
      storage,
      stagingBase: tmp.path,
      identityPhrase: 'a master phrase',
      provision: (phrase, dir) async {
        mode = Directory(dir).statSync().mode & 0x1FF; // 0777
        await materialiseSovereignIdentity(dir, _material());
      },
    );
    expect(mode, isNotNull, reason: 'the provisioner must have run');
    expect(
      mode! & 0x3F, // group and other bits
      0,
      reason:
          'the directory holding this device\'s signing key must be owner-only '
          '(got ${mode!.toRadixString(8)})',
    );
  });

  test('the staging directory never outlives the call', () async {
    final storage = FakeSettingStorage();
    final rec = recorder();
    await RealVeilStack.ensureSovereignIdentity(
      storage,
      stagingBase: tmp.path,
      identityPhrase: 'a master phrase',
      provision: rec.fn,
    );
    expect(await Directory(rec.dirs.single).exists(), isFalse);

    final storage2 = FakeSettingStorage();
    final dirs = <String>[];
    await expectLater(
      RealVeilStack.ensureSovereignIdentity(
        storage2,
        stagingBase: tmp.path,
        identityPhrase: 'a master phrase',
        provision: (phrase, dir) async {
          dirs.add(dir);
          await materialiseSovereignIdentity(dir, _material());
          throw StateError('native side failed after writing the key');
        },
      ),
      throwsA(isA<IdentityMaterialUnavailable>()),
    );
    expect(await Directory(dirs.single).exists(), isFalse);
    expect(await readSovereignMaterial(storage2), isNull);
  });

  // ── adopting another device's document ──────────────────────────────────
  //
  // The half of multi-device that cannot be done alone. Two devices set up from
  // one phrase each hold a document naming only themselves and BOTH carry the
  // same node_id, because node_id is BLAKE3 of the master key they both
  // derived. Both publish under it, the later publisher displaces the earlier,
  // and the displaced device stays online believing it is reachable.

  group('adoptSovereignDocument', () {
    Future<_ConfigStorage> provisioned({int keyByte = 7}) async {
      final storage = _ConfigStorage()..config = 'unused by the fake delegate';
      await writeSovereignMaterial(storage, encodeSovereignIdentity(
        _material(keyByte: keyByte),
      ));
      return storage;
    }

    /// THE CEREMONY RULE, which is a different question from the merge's own.
    ///
    /// A refusal used to be the same `false` as "we already hold this
    /// document", and all three link paths read it that way and carried on. A
    /// device could finish linking to a family whose document it does not
    /// hold: publishing a registry naming itself alone, sealing for nobody.
    /// The usual reason for a refusal is that the document does not name this
    /// device's key, or is not this family's document at all — which is what a
    /// substituted ceremony produces.
    test('a refused document ends the ceremony', () async {
      final storage = await provisioned();
      await expectLater(
        adoptCeremonyDocument(
          storage,
          document: Uint8List.fromList([4, 5, 6, 7]),
          stagingBase: tmp.path,
          // The native side's refusal: it wipes the staging copy rather than
          // writing a document, so nothing usable comes back.
          merge: (toml, dir, doc) async {
            await Directory(dir).delete(recursive: true);
            await Directory(dir).create(recursive: true);
          },
        ),
        throwsA(isA<SovereignDocumentRefused>()),
      );
    });

    test('a document already held lets the ceremony go on', () async {
      final storage = await provisioned();
      final held = decodeSovereignIdentity(
        (await readSovereignMaterial(storage))!,
      )!;
      final onward = await adoptCeremonyDocument(
        storage,
        document: Uint8List.fromList([4, 5, 6, 7]),
        stagingBase: tmp.path,
        // Writes back exactly what this device already holds.
        merge: (toml, dir, doc) async =>
            materialiseSovereignIdentity(dir, held),
      );
      expect(
        onward,
        isFalse,
        reason:
            'nothing changed, so the node has nothing to be handed — but '
            'the ceremony is not stopped either',
      );
    });

    test('merges and keeps what the delegation produced', () async {
      final storage = await provisioned();
      final seen = <String>[];
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([4, 5, 6, 7]),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async {
          seen.add(dir);
          // What the native side does: rewrite the document in place.
          await materialiseSovereignIdentity(dir, {
            ..._material(),
            kIdentityDocumentFile: Uint8List.fromList(List.filled(200, 1)),
          });
        },
      );
      expect(ok, SovereignDocumentAdoption.adopted);
      expect(seen, hasLength(1));
      final kept = decodeSovereignIdentity(
        (await readSovereignMaterial(storage))!,
      )!;
      expect(kept[kIdentityDocumentFile], hasLength(200));
    });

    test(
      'concurrent device documents merge into the latest stored version',
      () async {
        final storage = await provisioned();
        final otherIdentity = await provisioned();
        final firstStaged = Completer<void>();
        final resume = Completer<void>();
        final secondStaged = Completer<void>();

        Future<SovereignDocumentAdoption> merge(
          _ConfigStorage destination,
          int device, {
          Future<void> Function()? onStaged,
        }) => RealVeilStack.adoptSovereignDocument(
          destination,
          document: Uint8List.fromList([device]),
          stagingBase: tmp.path,
          merge: (_, dir, incoming) async {
            final files = await collectSovereignIdentity(dir);
            await onStaged?.call();
            files[kIdentityDocumentFile] = Uint8List.fromList([
              ...files[kIdentityDocumentFile]!,
              ...incoming,
            ]);
            await materialiseSovereignIdentity(dir, files);
          },
        );

        final first = merge(
          storage,
          4,
          onStaged: () async {
            firstStaged.complete();
            await resume.future;
          },
        );
        await firstStaged.future;
        final second = merge(
          storage,
          5,
          onStaged: () async {
            secondStaged.complete();
          },
        );
        try {
          expect(
            await merge(otherIdentity, 6).timeout(const Duration(seconds: 3)),
            SovereignDocumentAdoption.adopted,
          );
          expect(secondStaged.isCompleted, isFalse);
        } finally {
          resume.complete();
          await Future.wait([first, second]);
        }

        expect(await RealVeilStack.storedSovereignDocument(storage), [
          1,
          2,
          3,
          4,
          5,
        ]);
        expect(await RealVeilStack.storedSovereignDocument(otherIdentity), [
          1,
          2,
          3,
          6,
        ]);
      },
    );

    test('storage close joins an amendment staged for that space', () async {
      final storage = FakeHvContainer().storage();
      expect(await storage.open(password: 'fixture', createIfMissing: true), isTrue);
      addTearDown(storage.close);
      await storage.saveNodeConfig('a device config');
      final before = encodeSovereignIdentity(_material());
      await writeSovereignMaterial(storage, before);
      final staged = Completer<void>();
      final resume = Completer<void>();
      final amendment = RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([4]),
        stagingBase: tmp.path,
        merge: (_, dir, incoming) async {
          staged.complete();
          await resume.future;
          await materialiseSovereignIdentity(dir, {
            ..._material(),
            kIdentityDocumentFile: incoming,
          });
        },
      );
      await staged.future;
      var closed = false;
      final closing = storage.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      final closedWhileStaged = closed;
      resume.complete();

      expect(await amendment, SovereignDocumentAdoption.refused);
      await closing;
      expect(closedWhileStaged, isFalse);
      expect(await storage.open(password: 'fixture'), isTrue);
      expect(await readSovereignMaterial(storage), before);
    });

    // THE SAFETY PROPERTY. A delegation that fails — a document from another
    // identity, a truncated transfer — must leave this device exactly as it
    // was. A device left holding a document it cannot sign with is off the
    // network entirely.
    test('a refused document changes nothing', () async {
      final storage = await provisioned();
      final before = await readSovereignMaterial(storage);
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([9, 9]),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async =>
            throw StateError('delegate_device: master does not match'),
      );
      expect(ok, SovereignDocumentAdoption.refused);
      expect(await readSovereignMaterial(storage), before);
    });

    test('the staging copy never outlives the call', () async {
      final storage = await provisioned();
      final dirs = <String>[];
      await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([1]),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async => dirs.add(dir),
      );
      expect(await Directory(dirs.single).exists(), isFalse);
    });

    // A mined identity has no master behind it — but a document that already
    // NAMES this device carries the master's authority inside it, so the
    // named adopt is what runs, not the merge. This is the freshly linked
    // device's only way in: before this path existed the call declined
    // silently and the device stayed on documentBytes:0 forever.
    test('a device with no material adopts a document naming it', () async {
      final storage = _ConfigStorage()..config = 'a device config';
      var mergeCalled = false;
      final seen = <String>[];
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([1, 2]),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async => mergeCalled = true,
        adoptNamed: (toml, dir, doc) async {
          seen.add(dir);
          // What the native side does: write the full material set.
          await materialiseSovereignIdentity(dir, _material());
        },
      );
      expect(ok, SovereignDocumentAdoption.adopted);
      expect(mergeCalled, isFalse, reason: 'no master to merge under');
      expect(seen, hasLength(1));
      expect(await readSovereignMaterial(storage), isNotNull);
      expect(await Directory(seen.single).exists(), isFalse);
    });

    test('no material and no config still declines', () async {
      final storage = _ConfigStorage();
      var called = false;
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([1, 2]),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async => called = true,
        adoptNamed: (toml, dir, doc) async => called = true,
      );
      expect(ok, SovereignDocumentAdoption.refused);
      expect(called, isFalse);
    });

    // The named adopt's own safety property: a document that does not name
    // this device (or is not this family's at all) is refused natively, and a
    // refusal must store nothing — half a set reads on the next boot as
    // "already provisioned".
    test('a refused named adopt stores nothing', () async {
      final storage = _ConfigStorage()..config = 'a device config';
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([1, 2]),
        stagingBase: tmp.path,
        adoptNamed: (toml, dir, doc) async =>
            throw StateError('document does not name this device'),
      );
      expect(ok, SovereignDocumentAdoption.refused);
      expect(await readSovereignMaterial(storage), isNull);
    });

    test(
      'a named adopt that leaves incomplete material stores nothing',
      () async {
        final storage = _ConfigStorage()..config = 'a device config';
        final ok = await RealVeilStack.adoptSovereignDocument(
          storage,
          document: Uint8List.fromList([1, 2]),
          stagingBase: tmp.path,
          adoptNamed: (toml, dir, doc) async {
            final partial = _material()..remove(kInstanceIdFile);
            await materialiseSovereignIdentity(dir, partial);
          },
        );
        expect(ok, SovereignDocumentAdoption.refused);
        expect(await readSovereignMaterial(storage), isNull);
      },
    );

    test('no config means no authority, and nothing is attempted', () async {
      final storage = _ConfigStorage();
      await writeSovereignMaterial(storage, encodeSovereignIdentity(
        _material(),
      ));
      var called = false;
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([1, 2]),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async => called = true,
      );
      expect(ok, SovereignDocumentAdoption.refused);
      expect(called, isFalse);
    });

    // A delegation that returns without leaving usable material must not be
    // stored: half a set reads on the next boot as "already provisioned", and
    // the device would go on without a document it can sign with.
    test(
      'a merge that produced nothing usable keeps the old material',
      () async {
        final storage = await provisioned();
        final before = await readSovereignMaterial(storage);
        final ok = await RealVeilStack.adoptSovereignDocument(
          storage,
          document: Uint8List.fromList([1, 2, 3, 4]),
          stagingBase: tmp.path,
          merge: (toml, dir, doc) async {
            // Wipes the staging copy instead of rewriting the document.
            await Directory(dir).delete(recursive: true);
            await Directory(dir).create(recursive: true);
          },
        );
        expect(ok, SovereignDocumentAdoption.refused);
        expect(await readSovereignMaterial(storage), before);
      },
    );

    // Replayed documents leave storage untouched. The bridge separately
    // reconciles the running node and any pending announcement.
    test(
      'a merge that yields what we already hold reports no change',
      () async {
        final storage = await provisioned();
        final before = await readSovereignMaterial(storage);
        final ok = await RealVeilStack.adoptSovereignDocument(
          storage,
          document: Uint8List.fromList([1, 2, 3]),
          stagingBase: tmp.path,
          // What the native side does when the incoming document already names
          // this device and matches: writes back exactly what was there.
          merge: (toml, dir, doc) async =>
              materialiseSovereignIdentity(dir, _material()),
        );
        expect(
          ok,
          SovereignDocumentAdoption.alreadyHeld,
        );
        expect(await readSovereignMaterial(storage), before);
      },
    );

    test('an empty document is not a merge', () async {
      final storage = await provisioned();
      var called = false;
      final ok = await RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List(0),
        stagingBase: tmp.path,
        merge: (toml, dir, doc) async => called = true,
      );
      expect(ok, SovereignDocumentAdoption.nothingOffered);
      expect(called, isFalse);
    });
  });

  // ── the address this identity receives under ─────────────────────────────
  //
  // The node speaks on the wire under its config key; a sender seals mail to
  // the IDENTITY. Today those are the same 32 bytes for everyone, which is
  // exactly why the distinction has to exist before the change that parts them:
  // a device still receiving under its transport id would wait where nobody
  // sends, looking reachable from every angle.
  test('identity amendments never replace an unreadable current document',
      () async {
    // The legacy copy still exists, but is older than the current file.
    final storage = _ConfigStorage()..config = 'test config';
    final older = encodeSovereignIdentity(_material(keyByte: 2));
    storage.settings[kSovereignIdentitySetting] = older;
    final damaged = Uint8List.fromList([0xff]);
    storage.files[kSovereignIdentitySetting] = damaged;
    final device = Uint8List(32);
    final amendments = <Future<Object?> Function()>[
      () => RealVeilStack.delegateDeviceIntoDocument(
        storage,
        secret: 'fixture',
        devicePubkey: device,
        stagingBase: tmp.path,
      ),
      () => RealVeilStack.renewOwnDelegation(
        storage,
        secret: 'fixture',
        stagingBase: tmp.path,
      ),
      () => RealVeilStack.revokeDeviceFromDocument(
        storage,
        secret: 'fixture',
        deviceId: device,
        stagingBase: tmp.path,
      ),
      () => RealVeilStack.adoptSovereignDocument(
        storage,
        document: Uint8List.fromList([1]),
        stagingBase: tmp.path,
        merge: (_, _, _) async => fail('stale material must not be amended'),
        adoptNamed: (_, _, _) async => fail('present is not absent'),
      ),
    ];
    for (final amend in amendments) {
      await expectLater(amend(), throwsA(isA<IdentityMaterialUnavailable>()));
      expect(storage.files[kSovereignIdentitySetting], damaged);
      expect(storage.settings[kSovereignIdentitySetting], older);
      expect(await tmp.list().toList(), isEmpty);
    }
  });

  test('unreadable credential is not a classic master for amendments', () async {
    final storage = _ConfigStorage();
    await writeSovereignMaterial(storage, encodeSovereignIdentity(_material()));
    storage.files[kSovereignBundleSetting] = Uint8List(0);
    final device = Uint8List(32);
    await expectLater(
      RealVeilStack.delegateDeviceIntoDocument(
        storage,
        secret: 'fixture',
        devicePubkey: device,
        stagingBase: tmp.path,
      ),
      throwsA(isA<IdentityMaterialUnavailable>()),
    );
    await expectLater(
      RealVeilStack.revokeDeviceFromDocument(
        storage,
        secret: 'fixture',
        deviceId: device,
        stagingBase: tmp.path,
      ),
      throwsA(isA<IdentityMaterialUnavailable>()),
    );
    expect(await tmp.list().toList(), isEmpty);
  });

  group('sovereignReceiveAddress', () {
    test('is the address the document names', () async {
      final storage = FakeSettingStorage();
      await writeSovereignMaterial(storage, encodeSovereignIdentity(
        _material(),
      ));
      final addr = await RealVeilStack.sovereignReceiveAddress(
        storage,
        readNodeId: (doc) => Uint8List.fromList(List.filled(32, 5)),
      );
      expect(addr, everyElement(5));
      expect(addr, hasLength(32));
    });

    // A mined identity has no master: its node's degenerate document names only
    // itself and the config id is the whole story. Null says so, rather than
    // inventing an address.
    test('a device with no document has no separate address', () async {
      expect(
        await RealVeilStack.sovereignReceiveAddress(FakeSettingStorage()),
        isNull,
      );
    });

    test('a corrupt entry fails rather than guessing', () async {
      final storage = FakeSettingStorage();
      await writeSovereignMaterial(storage, 'not json at all');
      await expectLater(
        RealVeilStack.sovereignReceiveAddress(storage),
        throwsA(isA<IdentityMaterialUnavailable>()),
      );
    });

    test('a document that cannot be read reports the cause', () async {
      final storage = FakeSettingStorage();
      await writeSovereignMaterial(storage, encodeSovereignIdentity(
        _material(),
      ));
      await expectLater(
        RealVeilStack.sovereignReceiveAddress(
          storage,
          readNodeId: (doc) => throw StateError('decode failed'),
        ),
        throwsA(isA<IdentityMaterialUnavailable>()),
      );
    });
  });

  // A HYBRID identity's material is past what one setting record holds, and
  // that is the ordinary case now, not an edge: the master public key alone is
  // 929 bytes (Ed25519 + Falcon-512) and every delegation carries a hybrid
  // certificate. Stored as a setting it throws `PayloadTooLarge` at
  // provisioning time, the node falls back to a degenerate document, and the
  // identity quietly becomes the classic one — which is exactly what happened
  // on a live daemon on 2026-09-12, with the whole suite green.
  //
  // The fake enforces the real per-setting cap, so a regression that routes
  // this back through `putSetting` fails HERE rather than on somebody's phone.
  test('material the size of a hybrid identity survives a round trip', () async {
    final storage = FakeSettingStorage();
    final big = {
      kIdentityDocumentFile: Uint8List.fromList(List.filled(6000, 3)),
      kDeviceIdentitySkFile: Uint8List.fromList(List.filled(32, 7)),
      kInstanceIdFile: Uint8List.fromList([9, 9]),
    };
    final encoded = encodeSovereignIdentity(big);
    expect(
      encoded.length,
      greaterThan(kFakeSettingCap),
      reason: 'the fixture has to be past the cap or this test proves nothing',
    );

    await writeSovereignMaterial(storage, encoded);

    expect(await readSovereignMaterial(storage), encoded);
    expect(
      storage.files[kSovereignIdentitySetting],
      isNotNull,
      reason: 'the file store is the carrier — a setting cannot hold this',
    );
  });

  group('an identity that has a certificate is not a legacy identity', () {
    test('an unreadable credential cannot fall back to a transport identity',
        () async {
      final storage = FakeSettingStorage();
      await storage.putSetting(kSovereignBundleSetting, '%%%not base64');
      for (final secret in [null, 'a master phrase']) {
        await expectLater(
          RealVeilStack.ensureSovereignIdentity(
            storage,
            stagingBase: tmp.path,
            identityPhrase: secret,
          ),
          throwsA(isA<IdentityMaterialUnavailable>()),
        );
      }
      expect(await readSovereignMaterial(storage), isNull);
      expect(await storage.getSetting(kSovereignBundleSetting), '%%%not base64');
    });

    test('a credential without its device config cannot provision a classic identity',
        () async {
      final storage = FakeSettingStorage();
      final credential = Uint8List.fromList([0x58, 0x56, 0x53, 0x42, 1]);
      await storage.storeFile(kSovereignBundleSetting, credential,
          name: 'sovereign-credential');
      await expectLater(
        RealVeilStack.ensureSovereignIdentity(
          storage,
          stagingBase: tmp.path,
          identityPhrase: 'a master phrase',
        ),
        throwsA(isA<IdentityMaterialUnavailable>()),
      );
      expect(await storage.loadFile(kSovereignBundleSetting), credential);
      expect(await readSovereignMaterial(storage), isNull);
    });
    test('no material and no secret REFUSES rather than taking another address',
        () async {
      // The restore refused, the one-shot secret was already spent, and the
      // next boot had a container holding a recovery certificate and no
      // material to go with it. Reading that as "an identity without a
      // sovereign document" brought the node up on its TRANSPORT key — a
      // different address, wearing the same profile, with nothing said
      // (report27 X19).
      final storage = FakeSettingStorage();
      await storage.storeFile(
        kSovereignBundleSetting,
        Uint8List.fromList(List.filled(96, 0x5A)),
        name: 'sovereign-credential',
      );
      final rec = recorder();

      await expectLater(
        RealVeilStack.ensureSovereignIdentity(
          storage,
          stagingBase: tmp.path,
          identityPhrase: null,
          provision: rec.fn,
        ),
        throwsA(isA<SovereignRestoreRefused>()),
      );
      expect(rec.dirs, isEmpty, reason: 'nothing may be minted here');
    });

    test('an identity that never had one still boots as it always did',
        () async {
      // The other half of the same rule: no certificate, no material, no
      // secret is a classic identity, and it must keep starting.
      final storage = FakeSettingStorage();
      final out = await RealVeilStack.ensureSovereignIdentity(
        storage,
        stagingBase: tmp.path,
        identityPhrase: null,
        provision: recorder().fn,
      );
      expect(out, isNull);
    });
  });
}
