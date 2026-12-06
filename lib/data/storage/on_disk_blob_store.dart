import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../core/filesystem_errors.dart';
import '../../core/log.dart';
import '../../domain/content_manifest.dart';
import '../serve_source.dart' show plainDownloadDestinationIdentity;
import 'native_blob_piece_cipher.dart';

/// Encrypted blob store on the NORMAL filesystem — the LARGE-FILE tier (Phase B).
///
/// A file too big for the hidden-volume index (its per-namespace B+ tree caps at
/// a few thousand small records, so multi-hundred-MB media can't live there) is
/// stored here instead. Each blob is a directory of PER-PIECE sealed files
/// (`<blob>/p<idx>`), one independent authenticated box per piece:
///
///  * pieces arrive in ANY order over the lossy path → each is its own file, so
///    there is no random-offset seeking and a half-written piece (temp+rename) is
///    never seen as complete;
///  * piece presence is the filesystem directory itself, so adaptive manifests
///    may grow to thousands of pieces without a volume-row/index ceiling;
///  * every write generates a fresh XChaCha20-Poly1305 nonce and authenticates
///    the piece index. Ranged reads decrypt only the covering pieces.
///
/// The per-blob key + the opaque blob name live in the hidden VOLUME (deniable);
/// sealed pieces are on disk. So an adversary imaging the disk sees encrypted
/// blobs of some size (existence revealable — the §16.5 deniability trade-off)
/// but cannot read them, and a delete that scrubs the key in the volume makes the
/// ciphertext unrecoverable (forward secrecy on delete) even if the file lingers.
/// Where the large-file tier lives for the container at [containerPath].
///
/// Beside the container, not inside it: the blobs are far larger than the
/// hidden-volume index is meant to carry. Derived in ONE place because two
/// call sites already needed it — the boot that opens it and the wipe that
/// removes it — and a wipe computing a slightly different path is a wipe that
/// silently leaves the data behind (audit XV-11).
Directory blobRootFor(String containerPath) =>
    Directory('${File(containerPath).parent.path}/blobs');

class OnDiskBlobStore {
  OnDiskBlobStore(this._root, {bool useNativeCrypto = true})
    : _allowNativeCrypto = useNativeCrypto;

  final bool _allowNativeCrypto;
  // Resolve on the first file operation, after the host has had a chance to
  // load the SDK. Offline storage can still use the interoperable Dart codec.
  late final NativeBlobPieceCipher? _nativeCrypto = _loadNativeCrypto();
  NativeBlobPieceCipher? _loadNativeCrypto() {
    if (!_allowNativeCrypto) return null;
    final native = NativeBlobPieceCipher.tryLoad();
    devLog(
      () =>
          'xVeil[blob-store]: ${native == null ? 'Dart' : 'native'} piece crypto',
    );
    return native;
  }

  bool get usesNativeCrypto => _nativeCrypto != null;

  /// Root directory holding every blob's sub-directory (created on first write).
  final Directory _root;

  static final Xchacha20 _aead = Xchacha20.poly1305Aead();
  static final Chacha20 _legacyAead = Chacha20.poly1305Aead();
  static const int _macLen = 16; // Poly1305 tag length
  static const int _nonceLen = 24;
  static const int _sealedOverhead = _nonceLen + _macLen;

  Directory _blobDir(String name) => Directory('${_root.path}/$name');
  File _pieceFile(String name, int i) => File('${_root.path}/$name/p$i');

  /// New boxes authenticate the address as associated data. Legacy boxes
  /// used this same 12-byte little-endian address as their nonce.
  Uint8List _pieceAddress(int pieceIndex) {
    final address = ByteData(12)..setUint64(0, pieceIndex, Endian.little);
    return address.buffer.asUint8List();
  }

  /// Seal [bytes] (the plaintext of piece [pieceIndex]) under [key] and write it
  /// to its own file (temp + atomic rename, so an interrupted write never looks
  /// complete). Publish the nonce, ciphertext and tag together.
  Future<void> storePiece(
    String name,
    Uint8List key,
    int pieceIndex,
    Uint8List bytes,
  ) async {
    final native = _nativeCrypto;
    final Uint8List sealed;
    if (native != null) {
      final nonce = Uint8List.fromList(_aead.newNonce());
      final cipher = await native.seal(key, nonce, pieceIndex, bytes);
      sealed = Uint8List(_nonceLen + cipher.length)
        ..setAll(0, nonce)
        ..setAll(_nonceLen, cipher);
    } else {
      final box = await _aead.encrypt(
        bytes,
        secretKey: SecretKey(key),
        aad: _pieceAddress(pieceIndex),
      );
      final macOffset = _nonceLen + box.cipherText.length;
      sealed = Uint8List(macOffset + _macLen)
        ..setAll(0, box.nonce)
        ..setAll(_nonceLen, box.cipherText)
        ..setAll(macOffset, box.mac.bytes);
    }
    final f = _pieceFile(name, pieceIndex);
    await f.parent.create(recursive: true);
    final staging = await f.parent.createTemp('.piece-');
    final staged = File('${staging.path}/data');
    var published = false;
    try {
      await staged.writeAsBytes(sealed, flush: true);
      await staged.rename(f.path);
      published = true;
    } finally {
      try {
        if (!published && await staged.exists()) await staged.delete();
        await staging.delete();
      } on FileSystemException {
        // Preserve the original result if best-effort cleanup fails.
      }
    }
  }

  /// True if piece [pieceIndex] is durably stored.
  Future<bool> hasPiece(String name, int pieceIndex) =>
      _pieceFile(name, pieceIndex).exists();

  /// Unpublish a piece only if it is still damaged and names the same file.
  /// Returns true for a missing piece, which already needs to be downloaded.
  Future<bool> removeDamagedPiece(
    String name,
    Uint8List key,
    ContentManifest manifest,
    int pieceIndex,
  ) async {
    final piece = _pieceFile(name, pieceIndex);
    String? identity() {
      for (final directory in [_root, piece.parent]) {
        final type = FileSystemEntity.typeSync(
          directory.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.notFound) {
          try {
            directory.resolveSymbolicLinksSync();
          } on FileSystemException catch (error) {
            if (fileSystemPathMissing(error)) return null;
            rethrow;
          }
        }
        if (type != FileSystemEntityType.directory) {
          throw FileSystemException('Invalid blob directory', directory.path);
        }
      }
      final type = FileSystemEntity.typeSync(piece.path, followLinks: false);
      if (type != FileSystemEntityType.file &&
          type != FileSystemEntityType.notFound) {
        throw FileSystemException('Invalid blob piece', piece.path);
      }
      final value = plainDownloadDestinationIdentity(
        piece.path,
        reportFailure: true,
      );
      if (value == null && type == FileSystemEntityType.file) {
        throw FileSystemException('Could not verify blob piece', piece.path);
      }
      return value;
    }

    final before = identity();
    if (before == null) return true;
    final bytes = await readPiece(
      name,
      key,
      pieceIndex,
      expectedPlaintextBytes: manifest.pieceLength(pieceIndex),
    );
    if (bytes != null && manifest.verifyPiece(pieceIndex, bytes)) return false;
    if (identity() != before) {
      throw FileSystemException('Blob piece changed during repair', piece.path);
    }
    try {
      piece.deleteSync();
    } on FileSystemException catch (error) {
      if (!fileSystemPathMissing(error)) rethrow;
    }
    return true;
  }

  /// Decrypt + return the whole plaintext of piece [pieceIndex], or null if it is
  /// not stored / fails authentication (tampered ciphertext, wrong key).
  /// Other filesystem failures are reported to the caller.
  ///
  /// [maxPlaintextBytes] bounds what this will pull into memory. The size check
  /// happens BEFORE the read, not after: a piece file is attacker-influenced
  /// (anyone who can write into the blob directory, or a sparse file crafted to
  /// look enormous), and `readAsBytes` on a file that claims gigabytes commits
  /// the allocation before any MAC has been checked. The ceiling defaults to
  /// the largest piece this project will ever produce, and callers that know
  /// the exact length pass [expectedPlaintextBytes].
  Future<Uint8List?> readPiece(
    String name,
    Uint8List key,
    int pieceIndex, {
    int maxPlaintextBytes = ContentManifest.maxPieceBytes,
    int? expectedPlaintextBytes,
  }) async {
    final limit = expectedPlaintextBytes ?? maxPlaintextBytes;
    if (limit < 0 || limit > maxPlaintextBytes) return null;
    final f = _pieceFile(name, pieceIndex);
    final RandomAccessFile input;
    try {
      input = await f.open();
    } on FileSystemException catch (error) {
      if (fileSystemPathMissing(error)) return null;
      rethrow;
    }
    final chunks = BytesBuilder(copy: false);
    final bool canReadCurrent;
    final bool canReadLegacy;
    try {
      final sealedLen = await input.length();
      final minimum = expectedPlaintextBytes ?? 0;
      final currentLength = sealedLen - _sealedOverhead;
      final legacyLength = sealedLen - _macLen;
      canReadCurrent = currentLength >= minimum && currentLength <= limit;
      canReadLegacy = legacyLength >= minimum && legacyLength <= limit;
      if (!canReadCurrent && !canReadLegacy) return null;
      // The opened file can still grow. Read one extra byte to detect this.
      while (chunks.length <= sealedLen) {
        final chunk = await input.read(sealedLen + 1 - chunks.length);
        if (chunk.isEmpty) break;
        chunks.add(chunk);
      }
      if (chunks.length != sealedLen) return null;
    } finally {
      await input.close();
    }
    final sealed = chunks.takeBytes();
    final secretKey = SecretKey(key);
    final address = _pieceAddress(pieceIndex);
    if (canReadCurrent) {
      final nonce = Uint8List.sublistView(sealed, 0, _nonceLen);
      final native = _nativeCrypto;
      final clear = native != null
          ? await native.open(
              key,
              nonce,
              pieceIndex,
              Uint8List.sublistView(sealed, _nonceLen),
            )
          : await _decryptPiece(
              _aead,
              sealed,
              _nonceLen,
              nonce,
              secretKey,
              aad: address,
            );
      if (clear != null) return clear;
    }
    if (!canReadLegacy) return null;
    return _decryptPiece(_legacyAead, sealed, 0, address, secretKey);
  }

  Future<Uint8List?> _decryptPiece(
    Cipher cipher,
    Uint8List sealed,
    int cipherTextStart,
    Uint8List nonce,
    SecretKey key, {
    List<int> aad = const [],
  }) async {
    final cut = sealed.length - _macLen;
    final box = SecretBox(
      Uint8List.sublistView(sealed, cipherTextStart, cut),
      nonce: nonce,
      mac: Mac(Uint8List.sublistView(sealed, cut)),
    );
    try {
      final clear = await cipher.decrypt(box, secretKey: key, aad: aad);
      return clear is Uint8List ? clear : Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      return null; // integrity failure → treat as missing (re-request / refuse)
    }
  }

  /// Read [length] plaintext bytes at [offset], decrypting ONLY the pieces the
  /// range covers. [pieceSize]/[totalSize] describe the plaintext layout. Returns
  /// null if a covering piece is missing (the caller re-requests / retries).
  Future<Uint8List?> readRange(
    String name,
    Uint8List key,
    int offset,
    int length,
    int pieceSize,
    int totalSize,
  ) async {
    if (length <= 0) return Uint8List(0);
    final out = BytesBuilder(copy: false);
    var pos = offset;
    var remaining = length;
    while (remaining > 0 && pos < totalSize) {
      final pieceIndex = pos ~/ pieceSize;
      final pieceStart = pieceIndex * pieceSize;
      final bytesToEnd = totalSize - pieceStart;
      final piece = await readPiece(
        name,
        key,
        pieceIndex,
        maxPlaintextBytes: pieceSize,
        expectedPlaintextBytes: bytesToEnd < pieceSize ? bytesToEnd : pieceSize,
      );
      if (piece == null) return null;
      final within = pos - pieceStart;
      final avail = piece.length - within;
      final take = avail < remaining ? avail : remaining;
      out.add(Uint8List.sublistView(piece, within, within + take));
      pos += take;
      remaining -= take;
    }
    return out.toBytes();
  }

  /// True if the blob's directory exists (some pieces stored). Completeness is
  /// tracked by the caller (the volume metadata counts stored pieces).
  Future<bool> exists(String name) => _blobDir(name).exists();

  /// Number of durably stored pieces of the blob's own layout (atomic-renamed
  /// `p<idx>` files; uncommitted staging files never count). The FILESYSTEM is the
  /// piece-presence source of truth — tracking indices in a volume row meant one
  /// padded commit per piece AND an ever-growing value that hit the ~4 KB chunk
  /// cap around ~700 pieces (the real ceiling behind "TB needs chunked
  /// manifest").
  ///
  /// Counts only DISTINCT indices inside `[0, expectedPieces)`. Counting every
  /// `p<digits>` file made the count a measure of how many files are in the
  /// directory rather than of how much of this blob arrived: one extra `p999`
  /// dropped in beside a 10-piece blob pushed the count to the expected total
  /// while a real piece was still missing, and the caller compares with `>=`,
  /// so the file read as complete.
  Future<int> piecesPresent(String name, int expectedPieces) async {
    if (expectedPieces <= 0) return 0;
    final d = _blobDir(name);
    final seen = <int>{};
    final re = RegExp(r'^p(\d+)$');
    try {
      await for (final e in d.list(followLinks: false)) {
        if (e is! File) continue;
        final m = re.firstMatch(e.uri.pathSegments.last);
        if (m == null) continue;
        final idx = int.tryParse(m.group(1)!);
        if (idx == null || idx < 0 || idx >= expectedPieces) continue;
        seen.add(idx);
      }
    } on FileSystemException catch (error) {
      if (fileSystemPathMissing(error)) return 0;
      rethrow;
    }
    return seen.length;
  }

  /// Remove every piece of the blob. Confidentiality rests on the in-volume key
  /// scrub (the ciphertext is useless without it); this reclaims the space.
  Future<void> delete(String name) async {
    final d = _blobDir(name);
    if (await d.exists()) await d.delete(recursive: true);
  }

  /// Remove EVERY blob (identity erase): the keys are already gone with the
  /// volume, so this only reclaims space + removes the size-shaped traces.
  Future<void> deleteAll() async {
    if (await _root.exists()) await _root.delete(recursive: true);
  }
}
