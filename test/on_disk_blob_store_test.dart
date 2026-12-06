import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/filesystem_errors.dart';
import 'package:xveil/data/native_libs.dart';
import 'package:xveil/data/storage/on_disk_blob_store.dart';
import 'package:xveil/domain/content_manifest.dart';

Uint8List _seq(int n) => Uint8List.fromList(List.generate(n, (i) => i % 251));

class _GrowingPiece implements File {
  _GrowingPiece(this.file);
  final File file;
  int requestedBytes = 0;
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _GrowingPieceHandle(this, await file.open(mode: mode));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GrowingPieceHandle implements RandomAccessFile {
  _GrowingPieceHandle(this.owner, this.input);

  final _GrowingPiece owner;
  final RandomAccessFile input;

  @override
  Future<int> length() async {
    final before = await input.length();
    await owner.file.writeAsBytes(Uint8List(4 * 1024 * 1024));
    return before;
  }

  @override
  Future<Uint8List> read(int count) {
    owner.requestedBytes += count;
    return input.read(count);
  }

  @override
  Future<void> close() => input.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  late OnDiskBlobStore store;
  final key = Uint8List.fromList(List.generate(32, (i) => (i * 7 + 1) & 0xff));
  final canTestAccessRefusal =
      (Platform.isMacOS || Platform.isLinux) &&
      Process.runSync('/usr/bin/id', ['-u']).stdout.toString().trim() != '0';

  final requireNative = Platform.environment['XVEIL_REQUIRE_BLOB_NATIVE'] == '1';
  setUpAll(() {
    if (requireNative) {
      final path = envLibPath('VEIL_FFI_DYLIB');
      expect(path, isNotNull);
      rememberNativeLib('veilclient_ffi', DynamicLibrary.open(path!));
    }
  });
  setUp(() async {
    root = await Directory.systemTemp.createTemp('xveil-blob-test');
    store = OnDiskBlobStore(root);
    if (requireNative) expect(store.usesNativeCrypto, isTrue);
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('an unreadable blob path reports the OS refusal', () async {
    await store.storePiece('blocked', key, 0, _seq(32));
    expect((await Process.run('/bin/chmod', ['000', root.path])).exitCode, 0);
    try {
      final denied = throwsA(
        isA<FileSystemException>().having(
          fileSystemAccessDenied,
          'access denied',
          isTrue,
        ),
      );
      await expectLater(store.readPiece('blocked', key, 0), denied);
      await expectLater(store.piecesPresent('blocked', 1), denied);
    } finally {
      expect((await Process.run('/bin/chmod', ['700', root.path])).exitCode, 0);
    }
    expect(await store.readPiece('blocked', key, 0), _seq(32));
  }, skip: !canTestAccessRefusal);

  test(
    'repair leaves files behind a redirected blob directory alone',
    () async {
      final clear = _seq(32);
      final manifest = ContentManifest.fromBytes('test.bin', clear);
      final outside = await Directory.systemTemp.createTemp('xveil-blob-other');
      addTearDown(() => outside.delete(recursive: true));
      final otherPiece = File('${outside.path}/p0');
      await otherPiece.writeAsString('keep me');
      final link = await Link('${root.path}/redirected').create(outside.path);

      await expectLater(
        store.removeDamagedPiece('redirected', key, manifest, 0),
        throwsA(isA<FileSystemException>()),
      );

      expect(await otherPiece.readAsString(), 'keep me');
      expect(await link.exists(), isTrue);
    },
    skip: Platform.isWindows,
  );

  test('growth after stat cannot enter the whole-file read path', () async {
    await store.storePiece('growing', key, 0, _seq(32));
    final piece = _GrowingPiece(File('${root.path}/growing/p0'));
    await IOOverrides.runZoned(() async {
      expect(
        await store.readPiece('growing', key, 0, maxPlaintextBytes: 64),
        isNull,
      );
    }, createFile: (_) => piece);
    expect(piece.requestedBytes, 32 + 24 + 16 + 1);
  });

  test('a stray high-index piece cannot stand in for a missing one', () async {
    // hasFile compares piecesPresent() with the recorded piece count using
    // `>=`, so any file that inflates the count reports the blob as complete.
    // Anyone able to write into the blob directory — or a peer that sent one
    // piece too many — could make a half-received file read as whole.
    const expected = 3;
    await store.storePiece('blobC', key, 0, _seq(10));
    await store.storePiece('blobC', key, 1, _seq(10));
    // p2 never arrives; p999 does.
    await store.storePiece('blobC', key, 999, _seq(10));

    expect(await store.piecesPresent('blobC', expected), 2,
        reason: 'p999 is not part of a 3-piece layout');
    expect(await store.piecesPresent('blobC', expected) >= expected, isFalse,
        reason: 'the blob is incomplete and must not report otherwise');

    await store.storePiece('blobC', key, 2, _seq(10));
    expect(await store.piecesPresent('blobC', expected), expected);
  });

  test('an oversized piece file is refused without being read', () async {
    // readPiece used to readAsBytes() first and sanity-check afterwards, so a
    // piece file claiming gigabytes committed the allocation before any MAC
    // was checked. The bound is the caller's declared layout.
    await store.storePiece('blobD', key, 0, _seq(4096));
    expect(await store.readPiece('blobD', key, 0, maxPlaintextBytes: 4096),
        isNotNull);
    expect(await store.readPiece('blobD', key, 0, maxPlaintextBytes: 16), isNull,
        reason: 'a piece larger than the layout allows must not be loaded');
  });

  test('rewriting the same plaintext uses a fresh nonce', () async {
    final clear = _seq(64);
    final piece = File('${root.path}/rewrite/p0');
    await store.storePiece('rewrite', key, 0, clear);
    final original = await piece.readAsBytes();

    await store.storePiece('rewrite', key, 0, clear);

    final replacement = await piece.readAsBytes();
    expect(replacement.take(24), isNot(equals(original.take(24))));
    expect(await store.readPiece('rewrite', key, 0), clear);
    await piece.copy('${piece.parent.path}/p1');
    expect(await store.readPiece('rewrite', key, 1), isNull);
  });

  test('publishing a piece leaves an existing staging sibling alone', () async {
    final leftover = File('${root.path}/staging/p0.tmp');
    await leftover.parent.create();
    await leftover.writeAsString('keep me');

    await store.storePiece('staging', key, 0, _seq(64));

    expect(await leftover.exists(), isTrue);
    expect(await leftover.readAsString(), 'keep me');
    expect(await leftover.parent.list().toList(), hasLength(2));
  });

  test('a failed publication cleans up the staged piece', () async {
    final target = Directory('${root.path}/blocked-target/p0');
    await target.create(recursive: true);
    final existing = File('${target.path}/existing');
    await existing.writeAsString('keep me');

    await expectLater(
      store.storePiece('blocked-target', key, 0, _seq(64)),
      throwsA(isA<FileSystemException>()),
    );

    expect(await existing.readAsString(), 'keep me');
    expect(await target.parent.list().map((entry) => entry.path).toList(), [
      target.path,
    ]);
  });

  test('legacy and newly sealed pieces can share one blob', () async {
    final whole = _seq(90);
    final first = Uint8List.sublistView(whole, 0, 64);
    final legacy = await Chacha20.poly1305Aead().encrypt(
      first,
      secretKey: SecretKey(key),
      nonce: Uint8List(12),
    );
    final path = File('${root.path}/mixed/p0');
    await path.parent.create();
    await path.writeAsBytes([...legacy.cipherText, ...legacy.mac.bytes]);
    await store.storePiece('mixed', key, 1, Uint8List.sublistView(whole, 64));

    expect(await store.readPiece('mixed', key, 0), first);
    expect(await store.readRange('mixed', key, 0, 90, 64, 90), whole);
    await store.storePiece('mixed', key, 0, first);
    expect(await store.readRange('mixed', key, 0, 90, 64, 90), whole);
  });

  test(
    'an authenticated piece with the wrong length cannot satisfy a range',
    () async {
      await store.storePiece('short', key, 1, _seq(25));

      expect(await store.readRange('short', key, 64, 26, 64, 90), isNull);
      expect(await store.readRange('short', key, 64, 10, 64, 90), isNull);
    },
  );

  test('pieces seal/store out of order; ranged + whole reads decrypt correctly',
      () async {
    const pieceSize = 1000;
    const total = 2500; // 3 pieces: 1000, 1000, 500
    final whole = _seq(total);
    Uint8List piece(int idx) {
      final start = idx * pieceSize;
      final end = (start + pieceSize) <= total ? start + pieceSize : total;
      return Uint8List.sublistView(whole, start, end);
    }

    expect(await store.exists('blobA'), isFalse);
    // Store OUT OF ORDER.
    await store.storePiece('blobA', key, 2, piece(2));
    await store.storePiece('blobA', key, 0, piece(0));
    await store.storePiece('blobA', key, 1, piece(1));
    expect(await store.exists('blobA'), isTrue);
    expect(await store.hasPiece('blobA', 1), isTrue);

    // Per-piece decrypt round-trips.
    expect(await store.readPiece('blobA', key, 0), piece(0));
    expect(await store.readPiece('blobA', key, 2), piece(2));

    // Ranged read spanning the piece-0|piece-1 boundary.
    expect(await store.readRange('blobA', key, 800, 400, pieceSize, total),
        Uint8List.sublistView(whole, 800, 1200));
    // A range inside the short last piece.
    expect(await store.readRange('blobA', key, 2200, 300, pieceSize, total),
        Uint8List.sublistView(whole, 2200, 2500));
    // Whole-file reassembly via a full-span range.
    expect(await store.readRange('blobA', key, 0, total, pieceSize, total), whole);
  });

  test('ciphertext is NOT the plaintext; wrong key + tamper fail closed',
      () async {
    final p = _seq(900);
    await store.storePiece('b', key, 0, p);
    // On-disk bytes are sealed, not the plaintext.
    final raw = await File('${root.path}/b/p0').readAsBytes();
    expect(raw, isNot(equals(p)), reason: 'stored ciphertext != plaintext');
    expect(raw.length, p.length + 24 + 16, reason: 'nonce, ciphertext and tag');

    // Wrong key → auth failure → null (not garbage).
    final wrong = Uint8List.fromList(List.filled(32, 9));
    expect(await store.readPiece('b', wrong, 0), isNull);

    // Flip a ciphertext byte → auth failure → null.
    raw[24] ^= 0xff;
    await File('${root.path}/b/p0').writeAsBytes(raw, flush: true);
    expect(await store.readPiece('b', key, 0), isNull);
  });

  test('delete removes the blob', () async {
    await store.storePiece('gone', key, 0, _seq(100));
    expect(await store.exists('gone'), isTrue);
    await store.delete('gone');
    expect(await store.exists('gone'), isFalse);
    expect(await store.readPiece('gone', key, 0), isNull);
  });

  test('a missing covering piece makes a ranged read return null', () async {
    const pieceSize = 1000;
    const total = 2000;
    await store.storePiece('part', key, 0, _seq(1000)); // piece 1 absent
    expect(await store.readRange('part', key, 0, 1000, pieceSize, total),
        isNotNull);
    expect(await store.readRange('part', key, 1500, 200, pieceSize, total),
        isNull, reason: 'piece 1 not stored');
  });
}
