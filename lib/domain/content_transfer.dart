import 'dart:typed_data';

import 'content_manifest.dart';

/// Receiver-side reassembly of a content transfer (the BitTorrent-style core).
/// Buffers the wire CHUNKS of each PIECE; when a piece is complete it is verified
/// against the manifest hash and kept, or — if the hash fails — dropped so it can
/// be re-requested. The MANIFEST is the authority for how many chunks each piece
/// has ([ContentManifest.chunkCount]), so the receiver knows exactly which chunks
/// are missing even before it has seen any chunk of a piece — enabling a precise,
/// CHUNK-granular re-request (only the gaps, not whole pieces) which is what lets
/// a transfer converge over a high-loss onion path. Order- and duplicate-tolerant.
/// Finished pieces are handed off to the caller for storage.
class ContentTransfer {
  /// [verifiedPrefix] counts consecutive pieces already verified and saved
  /// by the same download before it switched transports.
  /// [verifiedPieces] covers saved pieces verified against this manifest,
  /// including pieces past a gap in the file.
  ContentTransfer(
    this.manifest, {
    int verifiedPrefix = 0,
    Iterable<int> verifiedPieces = const [],
  }) {
    RangeError.checkValueInInterval(
      verifiedPrefix,
      0,
      manifest.pieceCount,
      'verifiedPrefix',
    );
    for (var index = 0; index < verifiedPrefix; index++) {
      _verified.add(index);
    }
    for (final index in verifiedPieces) {
      RangeError.checkValidIndex(index, manifest.pieceHashes, 'verifiedPieces');
      _verified.add(index);
    }
  }

  final ContentManifest manifest;

  /// pieceIndex → {chunkIndex: chunkBytes} for not-yet-verified pieces. The only
  /// bytes held in RAM are the chunks of the pieces CURRENTLY in flight; a
  /// verified piece is handed to the caller (to persist to disk) and dropped, so
  /// a transfer's peak memory is bounded by the re-request window, not file size.
  final Map<int, Map<int, Uint8List>> _chunks = {};

  /// Indices of pieces verified (and handed off to the caller). No bytes held.
  final Set<int> _verified = {};

  int get pieceCount => manifest.pieceCount;
  int get verifiedCount => _verified.length;
  bool get isComplete => _verified.length == manifest.pieceCount;
  bool isVerified(int pieceIndex) => _verified.contains(pieceIndex);

  /// Carry verified pieces to another sender's chunk layout for the same file.
  /// The content ID binds the piece hashes and lengths. Buffered chunk
  /// coordinates only apply to the layout that produced them.
  ContentTransfer withChunkLayout(ContentManifest next) {
    if (next.contentId != manifest.contentId) {
      throw ArgumentError('Expected a chunk layout for the same file');
    }
    if (next.chunkBytes == manifest.chunkBytes) return this;
    return ContentTransfer(next).._verified.addAll(_verified);
  }

  /// Forget a verified piece so it is re-requested — e.g. its disk write failed,
  /// so it must not count toward completion until durably persisted.
  void unverify(int pieceIndex) => _verified.remove(pieceIndex);

  /// Ingest one received chunk. Returns the VERIFIED piece bytes iff this chunk
  /// just COMPLETED and verified its piece — the caller persists them to disk
  /// (storeFilePiece) and they are NOT retained here, so the whole file never sits
  /// in RAM. Returns null otherwise. Coordinates are validated against the
  /// MANIFEST (the chunk-count authority): a garbled / hostile count, an
  /// out-of-range index, or a chunk for an already-verified piece is ignored.
  /// [onNewChunk] runs when a chunk fills an empty slot in the piece buffer.
  /// [onHashMismatch] runs when an assembled piece fails verification.
  Uint8List? addChunk(
    int pieceIndex,
    int chunkIndex,
    int chunkCount,
    Uint8List data, {
    void Function()? onNewChunk,
    void Function()? onHashMismatch,
  }) {
    if (pieceIndex < 0 || pieceIndex >= manifest.pieceCount) return null;
    final expected = manifest.chunkCount(pieceIndex);
    if (chunkCount != expected) return null; // disagrees with the manifest
    if (chunkIndex < 0 || chunkIndex >= expected) return null;
    if (_verified.contains(pieceIndex)) return null; // already done
    if (data.length != manifest.chunkLength(pieceIndex, chunkIndex)) {
      return null;
    }

    final buf = _chunks.putIfAbsent(pieceIndex, () => {});
    final isNew = !buf.containsKey(chunkIndex);
    buf[chunkIndex] = data;
    if (isNew) onNewChunk?.call();
    if (buf.length != expected) return null; // piece still incomplete

    final piece = _assemblePiece(expected, buf);
    _chunks.remove(pieceIndex); // free the per-chunk buffers either way
    if (manifest.verifyPiece(pieceIndex, piece)) {
      _verified.add(pieceIndex);
      return piece; // hand off to the caller to persist; not held here
    }
    // Hash mismatch (corruption / a lying chunk) → drop; the chunks re-request.
    onHashMismatch?.call();
    return null;
  }

  /// Piece indices not yet verified — the coarse re-request set.
  List<int> missingPieces() => [
        for (var i = 0; i < manifest.pieceCount; i++)
          if (!_verified.contains(i)) i,
      ];

  /// Up to [max] not-yet-verified piece indices (lowest-first) — the re-request
  /// WINDOW. Focusing each round on a few pieces (rather than all of them at
  /// once) keeps the re-request small enough to itself survive the lossy path,
  /// and drives pieces to completion sooner (sequential-ish, BitTorrent-style).
  List<int> nextUnverifiedPieces(int max) {
    final out = <int>[];
    for (var i = 0; i < manifest.pieceCount && out.length < max; i++) {
      if (!_verified.contains(i)) out.add(i);
    }
    return out;
  }

  /// Chunk indices still missing for [pieceIndex] (fine-grained). A verified
  /// piece returns an empty list; an untouched piece returns ALL its chunk
  /// indices (the manifest tells us the count, so "nothing received" is still a
  /// precise gap list — no null sentinel needed).
  List<int> missingChunks(int pieceIndex) {
    if (_verified.contains(pieceIndex)) return const [];
    final cc = manifest.chunkCount(pieceIndex);
    final have = _chunks[pieceIndex];
    return [
      for (var c = 0; c < cc; c++)
        if (have == null || !have.containsKey(c)) c,
    ];
  }

  /// Bitmap of MISSING chunks for [pieceIndex]: bit `c` set ⇒ chunk `c` not yet
  /// received. Length = ceil(chunkCount/8). A verified piece → all-zero. The
  /// sender decodes this and serves exactly the set bits, so a re-request
  /// conveys an entire piece's gaps in a handful of bytes (vs. an index list).
  Uint8List missingChunkBitmap(int pieceIndex) {
    final cc = manifest.chunkCount(pieceIndex);
    final bm = Uint8List((cc + 7) >> 3);
    if (_verified.contains(pieceIndex)) return bm; // nothing missing
    final have = _chunks[pieceIndex];
    for (var c = 0; c < cc; c++) {
      if (have == null || !have.containsKey(c)) {
        bm[c >> 3] |= 1 << (c & 7);
      }
    }
    return bm;
  }

  /// The byte offset of piece [pieceIndex] in the whole file (for storeFilePiece).
  int pieceOffset(int pieceIndex) => pieceIndex * manifest.pieceSize;

  Uint8List _assemblePiece(int chunkCount, Map<int, Uint8List> chunks) {
    final out = BytesBuilder(copy: false);
    for (var i = 0; i < chunkCount; i++) {
      out.add(chunks[i]!);
    }
    return out.toBytes();
  }
}
