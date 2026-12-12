part of 'messaging_core.dart';

/// Bounded legacy transfer for small file-message payloads.
///
/// Large files use the content-addressed reliable-stream layer. This subsystem
/// owns the small-file fileMeta/fileChunk reassembly state, resumable gap-fill
/// probes and fileNack anti-amplification controls.
class _MessagingFileTransfer {
  _MessagingFileTransfer(this._owner);

  final MessagingService _owner;
  final Map<String, _IncomingFile> _inFlight = {};
  final Map<String, DateTime> _lastNackAt = {};

  static const _nackInterval = Duration(seconds: 3);
  static const _nackChunkCap = 256;

  void resetSession() => _lastNackAt.clear();

  /// Check expiry and early unsends before accepting metadata or further data.
  /// A failed commit leaves the bounded assembly available for the next retry.
  Future<bool> _discard(
    InboundMessage message,
    String id,
    DateTime timestamp,
    int? seq,
  ) async {
    if (await _owner._inboundExpiry.post(message.src, id, timestamp, seq) ||
        await _owner._mutations.discardDeletedFilePost(message.src, id, seq)) {
      _inFlight.remove(id);
      await _owner._ackTo(message, id, direct: true, repeat: true);
      return true;
    }
    return false;
  }

  Future<void> send(
    NodeId peer,
    Uint8List bytes,
    String name, {
    String? sourcePath,
  }) async {
    if (bytes.length > MessagingService._contentThreshold) {
      await _owner._sendAsContent(peer, bytes, name, sourcePath: sourcePath);
      return;
    }
    final epoch = await _owner._realtimeControl._acceptedContactEpoch(peer);
    if (epoch == null ||
        !_owner._realtimeControl._consentCurrent(peer, epoch)) {
      return;
    }
    _owner._warmStreamPeer(peer);
    if (bytes.length > kMaxStoredFileBytes) {
      devLog(() => 'xVeil[sendFile]: ${bytes.length}B over cap — dropped');
      return;
    }

    final fileId = await _owner._newPostId(peer);
    await _owner._storage.storeFile(fileId, bytes, name: name);
    // The transfer and message share an id so completion ACK updates the sender.
    final stored = await _owner._store(
      peer,
      MessageDirection.outgoing,
      '📎 $name',
      MessageStatus.sent,
      fileId: fileId,
      fileName: name,
      fileSize: bytes.length,
      id: fileId,
      timestamp: _owner._now(),
    );
    if (stored == null) return;
    _owner._signal();

    final chunks = chunkBytes(
      bytes,
      transferId: fileId,
      maxChunk: _wireChunkBytes,
    );
    final eligibility = _StoredPostEligibility(_owner, peer, stored);
    final sent = await eligibility.send(
      fileMetaEnvelope(
        transferId: fileId,
        name: name,
        size: bytes.length,
        count: chunks.length,
        seq: stored.seq,
        sentAtMs: stored.timestamp.millisecondsSinceEpoch,
      ).encode(),
      epoch,
    );
    if (!sent) return;
    for (final chunk in chunks) {
      if (!await eligibility.send(
        _encodeChunk(chunk),
        epoch,
        background: true,
      )) {
        return;
      }
      // Native send completes when fragmented cells are queued, not drained.
      await Future<void>.delayed(_owner._contentPacing);
    }
  }

  Future<void> handleMeta(InboundMessage message, FileMetaFrame meta) async {
    if (meta.size != null && meta.size! > kMaxIncomingFileBytes) return;
    // A file message rides the same event stream as a text one, so its seq
    // arrives from the peer and takes the same bound as any other.
    if (!isAcceptableWireSeq(meta.seq)) return;
    final existing = _inFlight[meta.transferId];
    if (existing != null && existing.src != message.src) return;
    final timestamp =
        existing?.timestamp ??
        _owner._wireSentAtMs(meta.sentAtMs) ??
        _owner._now();
    if (await _discard(
      message,
      meta.transferId,
      timestamp,
      existing?.seq ?? meta.seq,
    )) {
      return;
    }
    if (existing != null) return;
    if (!_makeRoom()) return;
    _inFlight[meta.transferId] = _IncomingFile(
      src: message.src,
      name: meta.name,
      reassembler: FileReassembler(),
      lastActivity: _owner._retryNow(),
      seq: meta.seq,
      timestamp: timestamp,
      claimedSentAtMs: meta.sentAtMs,
    );
    devLog(
      () =>
          'xVeil[recv]: fileMeta ${meta.transferId} "${meta.name}" '
          'count=${meta.count} size=${meta.size} <- ${message.src.short} — tracking',
    );
  }

  Future<void> handleChunk(InboundMessage message, FileChunkFrame frame) async {
    final incoming = _inFlight[frame.transferId];
    if (incoming == null || incoming.src != message.src) {
      devLog(
        () =>
            'xVeil[recv]: fileChunk DROPPED — no meta for transfer '
            '${frame.transferId} (idx ${frame.index}/${frame.total}) <- '
            '${message.src.short}'
            '${incoming != null ? " (src mismatch)" : " (META LOST or not yet arrived)"}',
      );
      return;
    }
    if (await _discard(
      message,
      frame.transferId,
      incoming.timestamp,
      incoming.seq,
    )) {
      return;
    }
    incoming.lastActivity = _owner._retryNow();
    incoming.reassembler.add(
      FileChunk(
        transferId: frame.transferId,
        index: frame.index,
        total: frame.total,
        data: frame.data,
      ),
    );
    if (incoming.reassembler.bufferedBytes > kMaxIncomingFileBytes) {
      _inFlight.remove(frame.transferId);
      return;
    }
    if (!incoming.reassembler.isComplete) return;

    final transferId = frame.transferId;
    devLog(
      () =>
          'xVeil[recv]: file $transferId "${incoming.name}" '
          'COMPLETE — assembling + storing',
    );
    _inFlight.remove(transferId);
    // Re-ack completed/deleted messages so a lost ACK cannot pin sender state.
    if (await _owner._mirrorStoredMessageIfPresent(message.src, transferId) ||
        await _owner._storage.isMessageDeleted(message.src.hex, transferId)) {
      await _owner._ackTo(message, transferId, direct: true, repeat: true);
      return;
    }

    // Blob ids are local: an attacker-chosen transfer id must never overwrite a
    // different conversation's globally-keyed stored file.
    final localFileId = _uuid.v4();
    final assembled = incoming.reassembler.assemble();
    try {
      await _owner._storage.storeFile(
        localFileId,
        assembled,
        name: incoming.name,
      );
    } catch (error) {
      devLog(
        () => 'xVeil[recv]: storeFile failed for $transferId — dropped: $error',
      );
      return;
    }
    final stored = await _owner._store(
      message.src,
      MessageDirection.incoming,
      '📎 ${incoming.name ?? 'file'}',
      MessageStatus.delivered,
      fileId: localFileId,
      fileName: incoming.name,
      fileSize: assembled.length,
      id: transferId,
      seq: incoming.seq,
      timestamp: incoming.timestamp,
      claimedSentAtMs: incoming.claimedSentAtMs,
    );
    if (stored == null) {
      await _owner._ackTo(message, transferId, direct: true, repeat: true);
      return;
    }
    _owner._emitIncoming(
      message.src,
      '📎 ${incoming.name ?? 'file'}',
      isFile: true,
      fileName: incoming.name,
    );
    await _owner._ackTo(message, transferId);
    _owner._signal();
  }

  /// Answer a gap-fill probe with only the missing chunk indices.
  Future<void> handleQuery(InboundMessage message, FileMetaFrame meta) async {
    if (!isAcceptableWireSeq(meta.seq)) return;
    final transferId = meta.transferId;
    final prior = _inFlight[transferId];
    if (prior != null && prior.src != message.src) return;
    if (!message.provenance.isAuthenticated) {
      // Queries may arrive on a claimed return path. They may read an existing
      // assembly, but cannot supply its name/clock/sequence or a tombstone.
      final total = prior?.reassembler.total;
      await _owner._send(
        message.src,
        fileNackEnvelope(
          transferId: transferId,
          missing: total == null
              ? null
              : prior!.reassembler.missingIndices(total),
        ).encode(),
      );
      return;
    }
    final timestamp =
        prior?.timestamp ??
        _owner._wireSentAtMs(meta.sentAtMs) ??
        _owner._now();
    if (await _discard(
      message,
      transferId,
      timestamp,
      prior?.seq ?? meta.seq,
    )) {
      return;
    }
    if (await _owner._mirrorStoredMessageIfPresent(message.src, transferId) ||
        await _owner._storage.isMessageDeleted(message.src.hex, transferId)) {
      await _owner._ackTo(message, transferId, direct: true, repeat: true);
      return;
    }
    var incoming = _inFlight[transferId];
    if (incoming == null) {
      if (!_makeRoom()) return;
      incoming = _IncomingFile(
        src: message.src,
        name: meta.name,
        reassembler: FileReassembler(),
        lastActivity: _owner._retryNow(),
        seq: meta.seq,
        timestamp: timestamp,
        claimedSentAtMs: meta.sentAtMs,
      );
      _inFlight[transferId] = incoming;
    } else if (incoming.src != message.src) {
      return;
    }
    final total = incoming.reassembler.total;
    final missing = total == null
        ? null
        : incoming.reassembler.missingIndices(total);
    await _owner._send(
      message.src,
      fileNackEnvelope(transferId: transferId, missing: missing).encode(),
    );
  }

  /// Re-send requested chunks after proving the transfer belongs to this peer's
  /// conversation. The throttle is populated only after that authorization.
  Future<void> handleNack(
    NodeId peer,
    String transferId,
    List<int>? missing,
  ) async {
    final consent = _owner._realtimeControl;
    final epoch = await consent._acceptedContactEpoch(peer);
    if (epoch == null) return;
    final fileMessage = await _owner._storage.loadMessageById(
      peer.hex,
      transferId,
    );
    final fileId = fileMessage?.fileId;
    if (fileMessage == null ||
        fileMessage.direction != MessageDirection.outgoing ||
        fileId == null ||
        !consent._consentCurrent(peer, epoch)) {
      return;
    }

    final eligibility = _StoredPostEligibility(_owner, peer, fileMessage);
    await eligibility.prepare();
    if (!eligibility.canSend || !consent._consentCurrent(peer, epoch)) return;

    final now = _owner._retryNow();
    _lastNackAt.removeWhere((_, at) => now.difference(at) > _nackInterval);
    final key = '${peer.hex}:$transferId';
    final last = _lastNackAt[key];
    if (last != null && now.difference(last) < _nackInterval) return;
    _lastNackAt[key] = now;

    final bytes = await _owner._storage.loadFile(fileId);
    if (bytes == null) return;
    final wanted = missing?.toSet();
    final chunks = chunkBytes(
      bytes,
      transferId: transferId,
      maxChunk: _wireChunkBytes,
    );
    var sent = 0;
    for (final chunk in chunks) {
      if (wanted != null && !wanted.contains(chunk.index)) continue;
      // A restored peer can need bytes even after it acknowledged the post.
      if (!await eligibility.send(
        _encodeChunk(chunk),
        epoch,
        background: true,
        stopOnReceipt: false,
      )) {
        return;
      }
      await Future<void>.delayed(_owner._contentPacing);
      if (++sent >= _nackChunkCap) break;
    }
  }

  bool _makeRoom() {
    if (_inFlight.length < kMaxConcurrentIncomingFiles) return true;
    final cutoff = _owner._retryNow();
    _inFlight.removeWhere(
      (_, incoming) =>
          cutoff.difference(incoming.lastActivity) > kStaleIncomingFileTimeout,
    );
    return _inFlight.length < kMaxConcurrentIncomingFiles;
  }

  Uint8List _encodeChunk(FileChunk chunk) => fileChunkEnvelope(
    transferId: chunk.transferId,
    index: chunk.index,
    total: chunk.total,
    data: chunk.data,
  ).encode();
}

/// In-flight inbound file reassembly state.
class _IncomingFile {
  _IncomingFile({
    required this.src,
    required this.name,
    required this.reassembler,
    required this.lastActivity,
    this.seq,
    required this.timestamp,
    this.claimedSentAtMs,
  });

  final NodeId src;
  final String? name;
  final FileReassembler reassembler;
  final int? seq;
  final DateTime timestamp;
  final int? claimedSentAtMs;
  DateTime lastActivity;
}
