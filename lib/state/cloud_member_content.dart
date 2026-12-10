import 'dart:async';
import 'dart:typed_data';
import '../core/serve_admission.dart';
import '../core/continuous_elapsed_clock.dart';
import '../core/local_expiry_bound.dart';

import '../domain/cloud_capability.dart';
import '../domain/content_manifest.dart';
import 'cloud_folder_share.dart' show CloudFolderShareStorage;

/// Member-authorized content path for a shared (ACL) folder. Unlike a bearer
/// folder share, authority is the document's CURRENT epoch key: a request is
/// served only if its MAC verifies under a subkey derived from the current
/// epoch key. On revoke the owner rotates the epoch and calls [rekey]; a
/// removed member (who never receives the new epoch key) can no longer derive
/// a valid subkey, so its requests fall into the same silent denial as a bad
/// MAC — instant revocation of future byte pulls.
///
/// This layer is transport + crypto only: no persistence, no membership log.
/// The caller supplies the current epoch key and the set of servable manifests
/// (the files whose bytes this device physically holds).

class _MemberFileRequest {
  const _MemberFileRequest({
    required this.documentId,
    required this.contentId,
    required this.returnServicePublicKey,
    required this.returnAppId,
    required this.returnEndpointId,
    required this.pieceIndex,
    required this.chunkIndex,
    required this.nonce,
    required this.mac,
  });
  static const _tag = 'XMR1';
  static const _length = 4 + 32 + 32 + 32 + 32 + 2 + 4 + 4 + 16 + 32;
  final Uint8List documentId;
  final Uint8List contentId;
  final Uint8List returnServicePublicKey;
  final Uint8List returnAppId;
  final int returnEndpointId;
  final int pieceIndex;
  final int chunkIndex;
  final Uint8List nonce;
  final Uint8List mac;

  Uint8List encode() {
    final wire = Uint8List(_length)..setAll(0, _tag.codeUnits);
    wire.setAll(4, documentId);
    wire.setAll(36, contentId);
    wire.setAll(68, returnServicePublicKey);
    wire.setAll(100, returnAppId);
    final data = ByteData.sublistView(wire);
    data.setUint16(132, returnEndpointId, Endian.big);
    data.setUint32(134, pieceIndex, Endian.big);
    data.setUint32(138, chunkIndex, Endian.big);
    wire.setAll(142, nonce);
    wire.setAll(158, mac);
    return wire;
  }

  static _MemberFileRequest? parse(Uint8List wire) {
    if (wire.length != _length ||
        String.fromCharCodes(wire.sublist(0, 4)) != _tag) {
      return null;
    }
    final data = ByteData.sublistView(wire);
    return _MemberFileRequest(
      documentId: Uint8List.fromList(wire.sublist(4, 36)),
      contentId: Uint8List.fromList(wire.sublist(36, 68)),
      returnServicePublicKey: Uint8List.fromList(wire.sublist(68, 100)),
      returnAppId: Uint8List.fromList(wire.sublist(100, 132)),
      returnEndpointId: data.getUint16(132, Endian.big),
      pieceIndex: data.getUint32(134, Endian.big),
      chunkIndex: data.getUint32(138, Endian.big),
      nonce: Uint8List.fromList(wire.sublist(142, 158)),
      mac: Uint8List.fromList(wire.sublist(158, 190)),
    );
  }
}

Uint8List _memberChunkResponse({
  required Uint8List documentId,
  required Uint8List contentId,
  required int pieceIndex,
  required int chunkIndex,
  required Uint8List nonce,
  required Uint8List sealed,
}) {
  const tag = 'XMP1';
  final header = Uint8List(4 + 32 + 32 + 4 + 4 + 16 + 2)
    ..setAll(0, tag.codeUnits);
  header.setAll(4, documentId);
  header.setAll(36, contentId);
  final data = ByteData.sublistView(header);
  data.setUint32(68, pieceIndex, Endian.big);
  data.setUint32(72, chunkIndex, Endian.big);
  header.setAll(76, nonce);
  data.setUint16(92, sealed.length, Endian.big);
  return (BytesBuilder(copy: false)
        ..add(header)
        ..add(sealed))
      .toBytes();
}

class _MemberChunkResponse {
  const _MemberChunkResponse({
    required this.documentId,
    required this.contentId,
    required this.pieceIndex,
    required this.chunkIndex,
    required this.nonce,
    required this.sealed,
  });
  static const _tag = 'XMP1';
  static const _headerLength = 4 + 32 + 32 + 4 + 4 + 16 + 2;
  final Uint8List documentId;
  final Uint8List contentId;
  final int pieceIndex;
  final int chunkIndex;
  final Uint8List nonce;
  final Uint8List sealed;

  static _MemberChunkResponse? parse(Uint8List wire) {
    if (wire.length < _headerLength ||
        String.fromCharCodes(wire.sublist(0, 4)) != _tag) {
      return null;
    }
    final data = ByteData.sublistView(wire);
    final sealedLength = data.getUint16(92, Endian.big);
    if (sealedLength < 16 || _headerLength + sealedLength != wire.length) {
      return null;
    }
    return _MemberChunkResponse(
      documentId: Uint8List.fromList(wire.sublist(4, 36)),
      contentId: Uint8List.fromList(wire.sublist(36, 68)),
      pieceIndex: data.getUint32(68, Endian.big),
      chunkIndex: data.getUint32(72, Endian.big),
      nonce: Uint8List.fromList(wire.sublist(76, 92)),
      sealed: Uint8List.fromList(wire.sublist(_headerLength)),
    );
  }
}

Uint8List _contentIdBytes(String hex) {
  if (hex.length != 64) throw ArgumentError('contentId must be 64 hex chars');
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _contentIdHex(Uint8List bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

bool _equal(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Serves file chunks to authorized members of one shared folder document.
/// Only content ids present in [_servable] are served, and only under the
/// CURRENT epoch key — [rekey] atomically swaps both.
class CloudMemberContentHost {
  CloudMemberContentHost({
    required this.documentId,
    required this.servicePublicKey,
    required this.appId,
    required this.endpointId,
    required int expiresAtMs,
    required this.storage,
    required Uint8List epochKey,
    required Iterable<ContentManifest> servable,
    required Future<void> Function({
      required Uint8List servicePublicKey,
      required Uint8List targetAppId,
      required int targetEndpointId,
      required Uint8List data,
    })
    send,
    DateTime Function()? now,
    Duration Function()? elapsed,
    // A locally created service lease, never a bearer-link expiry. Its
    // authorization remains the freshly validated current member epoch.
    Duration? localLease,
    // ignore: prefer_initializing_formals
  }) : _send = send,
       _now = now ?? DateTime.now,
       _elapsed = elapsed ?? startContinuousElapsedClock(),
       _localLease = localLease,
       _expiresAtMs = expiresAtMs,
       _epochKey = Uint8List.fromList(epochKey) {
    final at = _elapsed();
    if (localLease != null && localLease <= Duration.zero) {
      throw ArgumentError('member service lease must be positive');
    }
    _deadline = localLease == null
        ? LocalExpiryBound.projectedDeadline(
            expiresAtMs,
            _now().millisecondsSinceEpoch,
            at,
          )
        : at + localLease;
    _setServable(servable);
  }

  final Uint8List documentId;
  final Uint8List servicePublicKey;
  final Uint8List appId;
  final int endpointId;
  int _expiresAtMs;
  int get expiresAtMs => _expiresAtMs;
  final CloudFolderShareStorage storage;
  final DateTime Function() _now;
  final Duration Function() _elapsed;
  final Duration? _localLease;
  late Duration _deadline;

  bool get _leaseActive =>
      _elapsed() < _deadline &&
      (_localLease != null || _now().millisecondsSinceEpoch < expiresAtMs);

  Duration? get remainingLocalLease {
    if (_localLease == null) return null;
    final remaining = _deadline - _elapsed();
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Called only after the owner of this endpoint has revalidated its exact
  /// document epoch, current membership and served set. Cannot reopen a
  /// retired host or extend an externally supplied calendar deadline.
  void renewLocalLease() {
    final lease = _localLease;
    if (_admission.isClosed || lease == null) return;
    _deadline = _elapsed() + lease;
    _expiresAtMs = _now().millisecondsSinceEpoch + lease.inMilliseconds;
  }

  final Future<void> Function({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  })
  _send;

  Uint8List _epochKey;
  final Map<String, ContentManifest> _servable = {};

  /// Content ids currently served — diagnostics only.
  List<String> get servableContentIds => _servable.keys.toList()..sort();

  int _requestsSeen = 0;
  int _requestsAnswered = 0;

  /// Requests this host was handed, and how many it answered — diagnostics
  /// only. Every denial in [serve] is deliberately silent, so without these a
  /// host that receives a request for content it does not hold is
  /// indistinguishable from one that never heard the request at all. That
  /// difference is exactly what tells "the network never reached us" from "we
  /// answered our own request with nothing".
  int get requestsSeen => _requestsSeen;
  int get requestsAnswered => _requestsAnswered;

  void _setServable(Iterable<ContentManifest> manifests) {
    _servable
      ..clear()
      ..addEntries(manifests.map((m) => MapEntry(m.contentId, m)));
  }

  /// Rotate to a new epoch key and served set in one step. After this, any
  /// request MAC'd under the old epoch key fails silently. The previous key
  /// buffer is zeroized before being dropped.
  void rekey(Uint8List epochKey, Iterable<ContentManifest> servable) {
    if (_admission.isClosed) return;
    if (!_equal(_epochKey, epochKey)) {
      final old = _epochKey;
      _epochKey = Uint8List.fromList(epochKey);
      old.fillRange(0, old.length, 0);
    }
    _setServable(servable);
  }

  /// Stop serving, erase the held epoch key, and join accepted answers before
  /// the owner releases the endpoint.
  Future<void> close() {
    final closing = _admission.close();
    _epochKey.fillRange(0, _epochKey.length, 0);
    _servable.clear();
    return closing;
  }

  /// Bounds how many answers this host has in flight.
  ///
  /// Every accepted request makes the host build a return circuit, so the
  /// unbounded `unawaited(host.serve(...))` at the call site turned a stream of
  /// ~158-byte datagrams into as many onion round trips as a member cared to
  /// ask for. Taken AFTER the MAC check below, so an unauthorized flood cannot
  /// occupy the slots that authorized members need.
  final ServeAdmission _admission = ServeAdmission();

  CloudCapability _capabilityFor(ContentManifest manifest) =>
      CloudCapabilityCodec.memberFileCapability(
        documentId: documentId,
        epochKey: _epochKey,
        manifest: manifest,
        servicePublicKey: servicePublicKey,
        appId: appId,
        endpointId: endpointId,
        expiresAtMs: expiresAtMs,
      );

  Future<void> serve(Uint8List wire) async {
    _requestsSeen++;
    try {
      if (_admission.isClosed || !_leaseActive) {
        return;
      }
      final request = _MemberFileRequest.parse(wire);
      if (request == null || !_equal(request.documentId, documentId)) return;
      final contentId = _contentIdHex(request.contentId);
      final manifest = _servable[contentId];
      if (manifest == null) return;
      final epochKey = _epochKey;
      final capability = _capabilityFor(manifest);
      final expected = CloudCapabilityCodec.requestMac(
        capability: capability,
        returnServicePublicKey: request.returnServicePublicKey,
        returnAppId: request.returnAppId,
        returnEndpointId: request.returnEndpointId,
        pieceIndex: request.pieceIndex,
        chunkIndex: request.chunkIndex,
        requestNonce: request.nonce,
      );
      if (!_equal(expected, request.mac)) return;
      await _admission.run(
        () => _answer(request, capability, contentId, epochKey),
      );
    } catch (_) {}
  }

  bool _canAnswer(String contentId, Uint8List epochKey) =>
      !_admission.isClosed &&
      identical(_epochKey, epochKey) &&
      _servable.containsKey(contentId) &&
      _leaseActive;

  /// Read the asked-for chunk, seal it and send it back. Split out of [serve]
  /// so the bounded part is exactly the part that costs a circuit.
  Future<void> _answer(
    _MemberFileRequest request,
    CloudCapability capability,
    String contentId,
    Uint8List epochKey,
  ) async {
    if (!_canAnswer(contentId, epochKey)) return;
    final length = CloudCapabilityCodec.chunkLength(
      capability,
      request.pieceIndex,
      request.chunkIndex,
    );
    final offset =
        request.pieceIndex * capability.manifest.pieceSize +
        request.chunkIndex * CloudCapabilityCodec.publicChunkBytes;
    final clear = await storage.readFileRange(contentId, offset, length);
    if (!_canAnswer(contentId, epochKey) ||
        clear == null ||
        clear.length != length) {
      return;
    }
    final sealed = await CloudCapabilityCodec.sealChunk(
      capability: capability,
      pieceIndex: request.pieceIndex,
      chunkIndex: request.chunkIndex,
      clear: clear,
    );
    if (!_canAnswer(contentId, epochKey)) return;
    _requestsAnswered++;
    await _send(
      servicePublicKey: request.returnServicePublicKey,
      targetAppId: request.returnAppId,
      targetEndpointId: request.returnEndpointId,
      data: _memberChunkResponse(
        documentId: documentId,
        contentId: request.contentId,
        pieceIndex: request.pieceIndex,
        chunkIndex: request.chunkIndex,
        nonce: request.nonce,
        sealed: sealed,
      ),
    );
  }
}

/// Fetches one file's bytes from a member content host, proving membership
/// with the current epoch key and verifying every chunk + the manifest piece.
/// Chunk requests kept in flight at once while pulling one piece.
///
/// Every chunk is a full anonymous round trip (~11 s measured), so a serial
/// loop spent almost all of its time waiting. Four is where that stops paying:
/// on the two-device stand, pulling the same 8 KiB file with the host idle,
/// four kept every request intact while eight both lost some and finished
/// slower — the window stops buying overlap and starts buying retries.
///
///   serial  11.0 s/chunk
///   2        8.2 s/chunk
///   4        6.7 s/chunk   32 requests for 32 chunks — nothing lost
///   8        7.2 s/chunk   40 requests for 32 chunks — eight re-sent
///
/// A chunk fragments into onion cells that must ALL arrive, which is why the
/// loss climbs with the window and why the 256-byte chunk size is not the knob
/// to turn here.
const int _chunkWindow = 4;

/// Extra attempts per chunk before the whole fetch gives up. Two: the observed
/// silent drops cleared on the very next try, and a deeper budget would let a
/// genuinely unreachable host hold the caller for minutes per chunk instead of
/// failing while the answer is still useful.
const int _chunkRetries = 2;

class CloudMemberContentClient {
  CloudMemberContentClient({
    required this.documentId,
    required this.epochKey,
    required this.servicePublicKey,
    required this.appId,
    required this.endpointId,
    required this.expiresAtMs,
    required this.returnServicePublicKey,
    required this.returnAppId,
    required this.returnEndpointId,
    required this.incoming,
    required Future<void> Function(Uint8List data) send,
    // Budget for BOTH legs of the anonymous onion round-trip (request-send
    // builds a ~5 s rendezvous circuit before the host's reply); 8 s left a
    // slow-but-delivered reply no room and every fetch timed out live.
    Duration timeout = const Duration(seconds: 30),
    Duration sendTimeout = const Duration(seconds: 60),
    required Uint8List Function(int count) randomBytes,
    // ignore: prefer_initializing_formals
  }) : _send = send,
       // ignore: prefer_initializing_formals
       _timeout = timeout,
       // ignore: prefer_initializing_formals
       _sendTimeout = sendTimeout,
       // ignore: prefer_initializing_formals
       _randomBytes = randomBytes;

  final Uint8List documentId;
  final Uint8List epochKey;
  final Uint8List servicePublicKey;
  final Uint8List appId;
  final int endpointId;
  final int expiresAtMs;
  final Uint8List returnServicePublicKey;
  final Uint8List returnAppId;
  final int returnEndpointId;
  final Stream<Uint8List> incoming;
  final Future<void> Function(Uint8List data) _send;
  final Duration _timeout;
  final Duration _sendTimeout;
  final Uint8List Function(int count) _randomBytes;

  /// Fetches the whole file into memory.
  ///
  /// Only safe for content that is known to be small; a shared folder can hold
  /// a multi-GB file, and this holds all of it at once. Prefer
  /// [fetchFileStreaming], which never accumulates.
  Future<Uint8List> fetchFile(ContentManifest manifest) async {
    final assembled = BytesBuilder(copy: false);
    await fetchFileStreaming(
      manifest,
      (_, bytes) async => assembled.add(bytes),
    );
    return assembled.toBytes();
  }

  /// Streams the file, handing each piece to [onPiece] once its hash is
  /// verified, and returns the total byte count.
  ///
  /// Nothing is retained here: peak memory is one piece plus whatever the sink
  /// keeps, so a few-GB shared file is bounded by disk rather than by RAM. A
  /// piece is only ever passed on AFTER [ContentManifest.verifyPiece] accepts
  /// it, so a sink may persist it immediately — unverified bytes never escape.
  ///
  /// [onProgress] reports `(received, manifest.size)` as chunks land or local
  /// pieces are reused. Reporting by chunk matters: a piece is 256 KiB, so a file
  /// below that size is a single piece and piece-level reporting would jump
  /// from nothing to done with the entire wait in between. Chunks are 256 bytes
  /// and each costs a full anonymous round trip, so this ticks often enough for
  /// a caller to show real movement. Received counts plaintext bytes, so a
  /// short final chunk is accounted correctly.
  /// [hasVerifiedPiece] lets the caller reuse a piece it has checked against
  /// the manifest. Reused bytes count toward progress and bypass [onPiece].
  Future<int> fetchFileStreaming(
    ContentManifest manifest,
    Future<void> Function(int pieceIndex, Uint8List bytes) onPiece, {
    Future<bool> Function(int pieceIndex)? hasVerifiedPiece,
    void Function(int received, int total)? onProgress,
  }) async {
    final capability = CloudCapabilityCodec.memberFileCapability(
      documentId: documentId,
      epochKey: epochKey,
      manifest: manifest,
      servicePublicKey: servicePublicKey,
      appId: appId,
      endpointId: endpointId,
      expiresAtMs: expiresAtMs,
    );
    final contentIdBytes = _contentIdBytes(manifest.contentId);
    var total = 0;
    var received = 0;

    /// One attempt at one chunk: arm the matcher, send, decrypt. Safe to run
    /// concurrently — a reply is matched on (piece, chunk, nonce), unique per
    /// call, so replies may arrive in any order.
    Future<Uint8List> attemptChunk(int piece, int chunk) async {
      final nonce = _randomBytes(16);
      final mac = CloudCapabilityCodec.requestMac(
        capability: capability,
        returnServicePublicKey: returnServicePublicKey,
        returnAppId: returnAppId,
        returnEndpointId: returnEndpointId,
        pieceIndex: piece,
        chunkIndex: chunk,
        requestNonce: nonce,
      );
      final request = _MemberFileRequest(
        documentId: documentId,
        contentId: contentIdBytes,
        returnServicePublicKey: returnServicePublicKey,
        returnAppId: returnAppId,
        returnEndpointId: returnEndpointId,
        pieceIndex: piece,
        chunkIndex: chunk,
        nonce: nonce,
        mac: mac,
      );
      final matching = incoming
          .map(_MemberChunkResponse.parse)
          .where(
            (response) =>
                response != null &&
                _equal(response.documentId, documentId) &&
                _equal(response.contentId, contentIdBytes) &&
                response.pieceIndex == piece &&
                response.chunkIndex == chunk &&
                _equal(response.nonce, nonce),
          )
          .cast<_MemberChunkResponse>();
      final replies = StreamIterator(matching);
      // Arm the matcher first; the reply budget starts after the send so
      // queued sends still get a full timeout.
      final pending = replies.moveNext();
      pending.ignore();
      try {
        await Future<void>.sync(() => _send(request.encode())).timeout(
          _sendTimeout,
          onTimeout: () => throw StateError('member content send timed out'),
        );
        if (!await pending.timeout(_timeout)) {
          throw StateError('member content reply stream closed');
        }
        return await CloudCapabilityCodec.openChunk(
          capability: capability,
          pieceIndex: piece,
          chunkIndex: chunk,
          sealed: replies.current.sealed,
        );
      } finally {
        await replies.cancel();
      }
    }

    /// One chunk, retried — the retry the anonymous send path is built to
    /// expect. `send_anonymous_onion` is fire-and-forget on purpose: when the
    /// first hop has no live session, or its TX queue is full, the cell is
    /// dropped and the send still reports success, because a synchronous error
    /// would tell a sender-side observer whether that hop is reachable. Its own
    /// comment says such a send "may be lost until an app-layer retry" — this
    /// is that retry, and nothing below this layer will ever supply it.
    ///
    /// Seen twice while measuring, both with the host idle and its counters
    /// proving the requests never arrived; the full-queue case is why loss
    /// climbs with [_chunkWindow]. Without this a single dropped cell throws
    /// away every chunk already pulled — minutes of work on any real file.
    /// Each attempt carries a fresh nonce, so a retry is a new request rather
    /// than a duplicate the host might match against the abandoned one.
    Future<Uint8List> fetchChunk(int piece, int chunk) async {
      for (var attempt = 0; ; attempt++) {
        try {
          return await attemptChunk(piece, chunk);
        } on TimeoutException {
          if (attempt >= _chunkRetries) rethrow;
        }
      }
    }

    for (var piece = 0; piece < manifest.pieceCount; piece++) {
      if (hasVerifiedPiece != null && await hasVerifiedPiece(piece)) {
        final length = manifest.pieceLength(piece);
        total += length;
        received += length;
        onProgress?.call(received, manifest.size);
        continue;
      }
      final clearPiece = BytesBuilder(copy: false);
      final chunks = CloudCapabilityCodec.chunkCount(capability, piece);
      // Batched rather than one-at-a-time: each chunk costs a full anonymous
      // round trip, so a serial loop idled through nearly all of it.
      for (var start = 0; start < chunks; start += _chunkWindow) {
        final end = (start + _chunkWindow) < chunks
            ? start + _chunkWindow
            : chunks;
        final batch = await Future.wait([
          for (var c = start; c < end; c++) fetchChunk(piece, c),
        ]);
        var landed = 0;
        for (final clear in batch) {
          clearPiece.add(clear);
          landed += clear.length;
        }
        received += landed;
        // Reported per batch rather than per chunk: the chunks of one batch
        // land together, so a finer tick would only repeat the same number.
        onProgress?.call(received, manifest.size);
      }
      final bytes = clearPiece.toBytes();
      if (!manifest.verifyPiece(piece, bytes)) {
        throw StateError('member content piece hash mismatch');
      }
      total += bytes.length;
      await onPiece(piece, bytes);
    }
    // Checked after the fact rather than up front: the per-piece hashes already
    // pin the content, and this catches a host that returned the right pieces
    // for a manifest describing a different length.
    if (total != manifest.size) {
      throw StateError('member content size mismatch');
    }
    return total;
  }
}
