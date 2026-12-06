import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
// The limit and status values are generated from the verified SDK header.
// ignore: implementation_imports
import 'package:veil_flutter/src/abi_contract.dart'
    show veilErr, veilMaxBlobPieceBytes, veilOk;

import '../node/veil_library.dart';

typedef _PieceNative =
    Int32 Function(
      Pointer<Uint8>,
      Pointer<Uint8>,
      Uint64,
      Pointer<Uint8>,
      UintPtr,
      Pointer<Pointer<Uint8>>,
      Pointer<UintPtr>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PieceCall =
    int Function(
      Pointer<Uint8>,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<UintPtr>,
      Pointer<Pointer<Utf8>>,
    );
typedef _FreeBufferNative = Void Function(Pointer<Uint8>, UintPtr);
typedef _FreeStringNative = Void Function(Pointer<Utf8>);

typedef _Symbols = ({int seal, int open, int freeBuffer, int freeString});

/// Native acceleration of the existing on-disk XChaCha20-Poly1305 format.
/// The 12-byte associated data binds the little-endian piece index. Never
/// call a library whose ABI contract has not been verified.
class NativeBlobPieceCipher {
  NativeBlobPieceCipher._(DynamicLibrary library)
    : _symbols = (
        seal: library
            .lookup<NativeFunction<_PieceNative>>('veil_blob_piece_seal')
            .address,
        open: library
            .lookup<NativeFunction<_PieceNative>>('veil_blob_piece_open')
            .address,
        freeBuffer: library
            .lookup<NativeFunction<_FreeBufferNative>>('veil_free_buf')
            .address,
        freeString: library
            .lookup<NativeFunction<_FreeStringNative>>('veil_free_string')
            .address,
      );

  factory NativeBlobPieceCipher.fromLibrary(DynamicLibrary library) =>
      NativeBlobPieceCipher._(verifiedVeilLibrary(lib: library));

  /// Offline/test stores may not have the native SDK. Use the identical Dart
  /// algorithm there, rather than making old storage inaccessible.
  static NativeBlobPieceCipher? tryLoad() {
    try {
      return NativeBlobPieceCipher._(verifiedVeilLibrary());
    } catch (_) {
      return null;
    }
  }

  final _Symbols _symbols;
  static const _tagBytes = 16;
  static const _workerThreshold = 2 * 1024 * 1024;

  Future<Uint8List> seal(
    Uint8List key,
    Uint8List nonce,
    int index,
    Uint8List bytes,
  ) async => (await _run(true, key, nonce, index, bytes))!;

  /// Null is only an authentication failure. Other native errors must remain
  /// distinct from damaged/missing ciphertext.
  Future<Uint8List?> open(
    Uint8List key,
    Uint8List nonce,
    int index,
    Uint8List bytes,
  ) => _run(false, key, nonce, index, bytes);

  Future<Uint8List?> _run(
    bool seal,
    Uint8List key,
    Uint8List nonce,
    int index,
    Uint8List bytes,
  ) async {
    if (key.length != 32 || nonce.length != 24 || index < 0) {
      throw ArgumentError('invalid blob piece key, nonce or index');
    }
    final expected = seal ? bytes.length + _tagBytes : bytes.length - _tagBytes;
    if ((seal ? bytes.length : expected) > veilMaxBlobPieceBytes ||
        expected < 0) {
      throw ArgumentError('invalid blob piece length');
    }
    final symbols = _symbols;
    // The verified symbols belong to a loaded process-lifetime library;
    // worker isolates use those exact addresses, not a new library lookup.
    // Typical 256 KiB pieces are cheap native calls. Large adaptive pieces
    // are offloaded so one 32 MiB box cannot monopolize the UI isolate.
    if (bytes.length > _workerThreshold) {
      return Isolate.run(() => _call(symbols, seal, key, nonce, index, bytes));
    }
    return _call(symbols, seal, key, nonce, index, bytes);
  }

  static Uint8List? _call(
    _Symbols symbols,
    bool seal,
    Uint8List key,
    Uint8List nonce,
    int index,
    Uint8List bytes,
  ) {
    final call = Pointer<NativeFunction<_PieceNative>>.fromAddress(
      seal ? symbols.seal : symbols.open,
    ).asFunction<_PieceCall>();
    final freeBuffer = Pointer<NativeFunction<_FreeBufferNative>>.fromAddress(
      symbols.freeBuffer,
    ).asFunction<void Function(Pointer<Uint8>, int)>();
    final freeString = Pointer<NativeFunction<_FreeStringNative>>.fromAddress(
      symbols.freeString,
    ).asFunction<void Function(Pointer<Utf8>)>();
    return using((arena) {
      final keyP = arena<Uint8>(32);
      final nonceP = arena<Uint8>(24);
      final input = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
      final out = arena<Pointer<Uint8>>();
      final outLen = arena<UintPtr>();
      final error = arena<Pointer<Utf8>>();
      try {
        keyP.asTypedList(32).setAll(0, key);
        nonceP.asTypedList(24).setAll(0, nonce);
        if (bytes.isNotEmpty) input.asTypedList(bytes.length).setAll(0, bytes);
        final rc = call(
          keyP,
          nonceP,
          index,
          input,
          bytes.length,
          out,
          outLen,
          error,
        );
        if (!seal && rc == veilErr) return null;
        if (rc != veilOk) {
          throw StateError('native blob piece operation failed ($rc)');
        }
        final expected = seal
            ? bytes.length + _tagBytes
            : bytes.length - _tagBytes;
        if (outLen.value != expected ||
            (expected != 0 && out.value == nullptr)) {
          throw StateError('native blob piece returned an invalid length');
        }
        if (expected == 0) return Uint8List(0);
        return Uint8List.fromList(out.value.asTypedList(expected));
      } finally {
        keyP.asTypedList(32).fillRange(0, 32, 0);
        if (bytes.isNotEmpty) {
          input.asTypedList(bytes.length).fillRange(0, bytes.length, 0);
        }
        if (out.value != nullptr) {
          if (!seal &&
              outLen.value > 0 &&
              outLen.value <= veilMaxBlobPieceBytes) {
            out.value.asTypedList(outLen.value).fillRange(0, outLen.value, 0);
          }
          freeBuffer(out.value, outLen.value);
        }
        if (error.value != nullptr) freeString(error.value);
      }
    });
  }
}
