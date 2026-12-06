import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/native_libs.dart';
import 'package:xveil/data/storage/native_blob_piece_cipher.dart';
import 'package:xveil/data/storage/on_disk_blob_store.dart';
import 'package:xveil/domain/content_manifest.dart';

void main() {
  final path = envLibPath('VEIL_FFI_DYLIB');
  final skip = path == null ? 'set VEIL_FFI_DYLIB to the verified SDK' : false;
  final key = Uint8List.fromList(List.generate(32, (i) => i));
  final nonce = Uint8List.fromList(List.generate(24, (i) => 24 - i));
  final reference = Xchacha20.poly1305Aead();
  const index = 0x0102030405060708;
  final address = (ByteData(
    12,
  )..setUint64(0, index, Endian.little)).buffer.asUint8List();

  test('native output is byte identical to the Dart on-disk format', () async {
    final native = NativeBlobPieceCipher.fromLibrary(
      DynamicLibrary.open(path!),
    );
    for (final size in [
      0,
      1,
      ContentManifest.defaultPieceSize,
      2 * 1024 * 1024 + 3,
    ]) {
      final clear = Uint8List.fromList(List.generate(size, (i) => i % 251));
      final box = await reference.encrypt(
        clear,
        secretKey: SecretKey(key),
        nonce: nonce,
        aad: address,
      );
      final expected = Uint8List.fromList([
        ...box.cipherText,
        ...box.mac.bytes,
      ]);
      final sealed = await native.seal(key, nonce, index, clear);
      expect(sealed, expected);
      expect(await native.open(key, nonce, index, sealed), clear);
      expect(await native.open(key, nonce, index + 1, sealed), isNull);
      final changed = Uint8List.fromList(sealed)..[0] ^= 1;
      expect(await native.open(key, nonce, index, changed), isNull);
    }
  }, skip: skip);

  test(
    'native and fallback stores read each other without migrating pieces',
    () async {
      final lib = DynamicLibrary.open(path!);
      rememberNativeLib('veilclient_ffi', lib);
      final root = await Directory.systemTemp.createTemp('xveil-native-blob-');
      addTearDown(() => root.delete(recursive: true));
      final dartStore = OnDiskBlobStore(root, useNativeCrypto: false);
      final nativeStore = OnDiskBlobStore(root);
      expect(nativeStore.usesNativeCrypto, isTrue);
      expect(dartStore.usesNativeCrypto, isFalse);
      final clear = Uint8List.fromList(
        List.generate(512 * 1024, (i) => i % 251),
      );
      await dartStore.storePiece('interop', key, 5, clear);
      expect(await nativeStore.readPiece('interop', key, 5), clear);
      await nativeStore.storePiece('interop', key, 6, clear);
      expect(await dartStore.readPiece('interop', key, 6), clear);
      final legacy = await Chacha20.poly1305Aead().encrypt(
        clear,
        secretKey: SecretKey(key),
        nonce: (ByteData(
          12,
        )..setUint64(0, 7, Endian.little)).buffer.asUint8List(),
      );
      await File(
        '${root.path}/interop/p7',
      ).writeAsBytes([...legacy.cipherText, ...legacy.mac.bytes]);
      expect(await nativeStore.readPiece('interop', key, 7), clear);
    },
    skip: skip,
  );

  test('maximum adaptive piece can be processed on a worker', () async {
    final native = NativeBlobPieceCipher.fromLibrary(
      DynamicLibrary.open(path!),
    );
    final clear = Uint8List(ContentManifest.maxPieceBytes)
      ..[ContentManifest.maxPieceBytes - 1] = 42;
    final sealed = await native.seal(key, nonce, index, clear);
    expect(sealed.length, clear.length + 16);
    final opened = (await native.open(key, nonce, index, sealed))!;
    expect(opened.length, clear.length);
    expect(opened.last, 42);
    expect(opened, clear);
    await expectLater(
      native.open(key, nonce, index, Uint8List(15)),
      throwsArgumentError,
    );
  }, skip: skip);
}
