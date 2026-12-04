part of 'messaging_core.dart';

/// Server-side content delivery kept separate from the receiver/pull engine.
///
/// This extension owns request validation, bounded datagram piece serving and
/// inbound reliable-stream responses. Configuration and live registries remain
/// fields of [MessagingService], so extraction does not alter lifecycle, wire
/// format or the public API.
extension _MessagingContentServer on MessagingService {
  Future<({_ServedRecord? record, bool useStoredBlob})> _readServeRecord(
    String cid,
    ContentManifest? manifest, {
    _ServedRecord? liveRecord,
  }) async {
    if (liveRecord != null) return (record: liveRecord, useStoredBlob: false);
    try {
      final raw = await _storage.getSetting('served:$cid');
      return (record: _parseServedRecord(raw), useStoredBlob: false);
    } catch (error, stack) {
      // The encrypted copy can serve independently of the original path.
      // An unreadable record gives no authorization to read an external file.
      if (!_disposed && manifest != null && await _storage.hasFile(cid)) {
        return (record: null, useStoredBlob: true);
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Put [contentId] back into [_serving] from what survived on disk, then
  /// answer the request that found it missing.
  ///
  /// Silent when nothing survived — an UNSERVED answer is still the truth for
  /// content this device really does not hold, and the log line says which of
  /// the two it was.
  Future<void> _rehydrateAndServePieces(
    NodeId peer,
    PieceRequestFrame req,
  ) async {
    final cid = req.contentId;
    try {
      var manifest = await _loadPersistedManifest(cid);
      final stored = await _readServeRecord(cid, manifest);
      final record = stored.record;
      if (manifest == null &&
          record != null &&
          await _servedSourceStillAuthorized(cid, record)) {
        manifest = await _rebuildManifestFromServedRecord(cid, record);
      }
      if (manifest == null ||
          (record == null &&
              !stored.useStoredBlob &&
              !await _storage.hasFile(cid))) {
        return;
      }
      // Restore metadata; the detached serve selects and owns its own handle.
      // No verified descriptor is leaked or reopened solely for rehydration.
      _serving[cid] = (
        manifest: manifest,
        source: null,
        sourceRecord: record,
        servedAt: _now(),
      );
      _onPieceRequest(peer, req);
    } catch (error) {
      devLog(
        () =>
            'xVeil[content]: could not re-open '
            '${cid.substring(0, 12)} for ${peer.short}: $error',
      );
    }
  }

  void _onPieceRequest(NodeId peer, PieceRequestFrame req) {
    final served = _serving[req.contentId];
    if (served == null) {
      // NOT SERVING IT *RIGHT NOW* IS NOT THE SAME AS NOT HAVING IT.
      //
      // [_serving] is in RAM, so a restart empties it — while the manifest
      // (`mf:$cid`), the durable source record (`served:$cid`) and often the
      // stored blob itself all survive on disk. The STREAM serve already walks
      // that ladder; this path answered UNSERVED and the peer, which can only
      // keep asking, kept asking forever.
      //
      // Measured on the stand (2026-09-21): after the sender was restarted it
      // still reported `hasBlob:true` for the content and still refused every
      // request for it with `pieceRequest for UNSERVED … (ignored)`.
      //
      // Rehydrating widens nothing: the reopen goes through
      // [_openVerifiedServedSource], which re-checks the grant that authorized
      // the folder and that the file still IS this content on EVERY open —
      // never cached — and only accepted contacts reach this method at all.
      unawaited(_rehydrateAndServePieces(peer, req));
      return;
    }
    // Refresh freshness on EVERY request (even one we skip) — it isn't evicted
    // mid-flight, and the live serve loop reads this to know the receiver is
    // still interested (it STOPS when the requests stop — see [_serveChunks]).
    _serving[req.contentId] = (
      manifest: served.manifest,
      source: served.source,
      sourceRecord: served.sourceRecord,
      servedAt: _now(),
    );
    if (_servingNow.contains(req.contentId)) {
      devLog(
        () =>
            'xVeil[content]: pieceRequest ${req.contentId.substring(0, 12)} '
            '— a serve is already in flight, skipping <- ${peer.short}',
      );
      return; // one serve loop per content (single-cursor source)
    }
    final m = served.manifest;
    // gaps: pieceIndex → chunk indices to serve (null ⇒ every chunk of the piece).
    final Map<int, List<int>?> gaps;
    final bm = req.bitmaps;
    if (bm != null && bm.isNotEmpty) {
      gaps = {
        for (final e in bm.entries)
          if (e.key >= 0 && e.key < m.pieceCount)
            e.key: _chunksFromBitmap(m, e.key, e.value),
      };
      final total = gaps.values.fold<int>(0, (a, b) => a + (b?.length ?? 0));
      devLog(
        () =>
            'xVeil[content]: pieceRequest ${req.contentId.substring(0, 12)} '
            'CHUNK-granular ($total chunks over ${gaps.length} pieces) '
            '<- ${peer.short} -> serving',
      );
    } else {
      final indices = req.indices ?? [for (var i = 0; i < m.pieceCount; i++) i];
      gaps = {for (final p in indices) p: null};
      devLog(
        () =>
            'xVeil[content]: pieceRequest ${req.contentId.substring(0, 12)} '
            '(${indices.length}/${m.pieceCount} whole pieces) <- ${peer.short} '
            '-> serving',
      );
    }
    _servingNow.add(req.contentId);
    // The serve runs detached, so its failure has nowhere to be returned TO —
    // and with no line logged on a successful chunk either, a serve that threw
    // on its first read looked exactly like one that delivered every byte:
    // "-> serving" and then silence, whichever happened. Say which.
    final total = gaps.values.fold<int>(
      0,
      (a, b) => a + (b?.length ?? m.chunkCount(0)),
    );
    unawaited(
      _serveAuthorizedPieces(peer, m, served, gaps)
          .then(
            (_) => devLog(
              () =>
                  'xVeil[content]: serve DONE ${req.contentId.substring(0, 12)} '
                  '— $total chunks -> ${peer.short}',
            ),
          )
          .catchError((Object e, StackTrace s) {
            devLog(
              () =>
                  'xVeil[content]: serve FAILED '
                  '${req.contentId.substring(0, 12)} -> ${peer.short} '
                  'after $total chunks queued: $e',
            );
          })
          .whenComplete(() => _servingNow.remove(req.contentId)),
    );
  }

  Future<void> _serveAuthorizedPieces(
    NodeId peer,
    ContentManifest manifest,
    _ServedContent live,
    Map<int, List<int>?> gaps,
  ) async {
    // Bound discovery/verification, not the lifetime of a progressing serve.
    // Future.timeout does not cancel its input: a late result must release an
    // owned descriptor and must never enter the payload loop after its slot
    // was handed to a retry.
    var preparationExpired = false;
    Future<({ServeSource? source, bool owned, bool available})>
    prepare() async {
      final stored = await _readServeRecord(
        manifest.contentId,
        manifest,
        liveRecord: live.sourceRecord,
      );
      if (stored.useStoredBlob) {
        return (source: null, owned: false, available: true);
      }
      final selected = await _selectServedSource(
        manifest.contentId,
        manifest,
        live,
        stored.record,
      );
      return (
        source: selected.source,
        owned: selected.owned,
        available:
            selected.source != null ||
            await _storage.hasFile(manifest.contentId),
      );
    }

    final selected = await prepare()
        .then((selected) async {
          if (preparationExpired && selected.owned) {
            try {
              await selected.source!.close().timeout(_serveStepTimeout);
            } catch (_) {}
          }
          return selected;
        })
        .timeout(
          MessagingService._serveAbandonTimeout,
          onTimeout: () {
            preparationExpired = true;
            throw TimeoutException(
              'serve source preparation stuck',
              MessagingService._serveAbandonTimeout,
            );
          },
        );
    try {
      if (_disposed) return;
      if (!selected.available) {
        await _contentAvailability
            .replyContentGone(peer, manifest.contentId)
            .timeout(_serveStepTimeout);
        return;
      }
      if (selected.source == null) {
        final previous = _serving[manifest.contentId]?.source;
        if (previous != null) {
          _retireServeSourceForContent(manifest.contentId, previous);
        }
        _serving[manifest.contentId] = (
          manifest: manifest,
          source: null,
          sourceRecord: null,
          servedAt: _now(),
        );
      }
      await _serveChunks(peer, manifest, selected.source, gaps);
    } finally {
      if (selected.owned) {
        try {
          await selected.source!.close().timeout(_serveStepTimeout);
        } catch (_) {}
      }
    }
  }

  /// Drop served manifests idle past their TTL, then — if still over the
  /// registry cap — evict the OLDEST until under it. A serve-from-source
  /// entry's [ServeSource.close] is called as it leaves (release the file
  /// handle); a later re-request to an evicted entry simply finds nothing served
  /// and the receiver gives up (a re-send re-opens the source).
  void _evictServing() => _contentServing.evict();

  /// Decode a missing-chunk bitmap into the chunk indices it marks for piece [p].
  List<int> _chunksFromBitmap(ContentManifest m, int p, Uint8List bm) {
    final cc = m.chunkCount(p);
    return [
      for (var c = 0; c < cc; c++)
        if ((c >> 3) < bm.length && (bm[c >> 3] & (1 << (c & 7))) != 0) c,
    ];
  }

  /// Serve [gaps] (pieceIndex → chunk indices, null ⇒ all chunks of the piece)
  /// of content [m] to [peer]. Each chunk's bytes are read either from [source]
  /// (the sender's original file, for a large serve-from-source send) or — when
  /// [source] is null — from the on-disk blob ([readFileRange]) at the derived
  /// offset; the file is never held in RAM. Chunk coordinates come from the
  /// manifest's [ContentManifest.chunkBytes] so they match the receiver.
  Future<void> _serveChunks(
    NodeId peer,
    ContentManifest m,
    ServeSource? source,
    Map<int, List<int>?> gaps,
  ) async {
    // Flatten the requested (piece, chunk) coordinates into one list so we can
    // emit them in bounded batches across pieces, not strictly piece-by-piece.
    final coords = <({int p, int c})>[];
    for (final entry in gaps.entries) {
      final p = entry.key;
      if (p < 0 || p >= m.pieceCount) continue;
      final n = m.chunkCount(p);
      final chunks = entry.value ?? [for (var c = 0; c < n; c++) c];
      for (final c in chunks) {
        if (c >= 0 && c < n) coords.add((p: p, c: c));
      }
    }
    // A serve that is merely SLOW looks exactly like a healthy one in the log:
    // "-> serving" and, a long time later, "DONE". Splitting its cost between
    // reading the bytes and putting them on the wire is what says whether a
    // slow transfer is this machine's disk or the network — the difference
    // between tuning the batch and chasing the node.
    final sw = Stopwatch()..start();
    var readMicros = 0, sendMicros = 0;
    for (var i = 0; i < coords.length; i += _contentServeBatch) {
      // Stop a long serve the receiver has ABANDONED: if it stopped re-requesting
      // (its fetch completed / went stale), our [_serving] freshness goes stale
      // (refreshed on every pieceRequest). Otherwise the sender grinds out a
      // whole big file nobody is fetching (the receiver logs "pieceChunk DROPPED"
      // for every late chunk) — wasted bandwidth + log spam.
      final cur = _serving[m.contentId];
      if (_disposed ||
          cur == null ||
          _now().difference(cur.servedAt) >
              MessagingService._serveAbandonTimeout) {
        devLog(
          () =>
              'xVeil[content]: serve STOPPED ${m.contentId.substring(0, 12)} '
              'at chunk $i/${coords.length} — receiver no longer requesting',
        );
        return;
      }
      final end = (i + _contentServeBatch < coords.length)
          ? i + _contentServeBatch
          : coords.length;
      // READ the batch sequentially (a serve-from-source RandomAccessFile is a
      // single cursor — concurrent reads would race it; on-disk readFileRange is
      // fine either way), then SEND the batch CONCURRENTLY for throughput — the
      // re-request loop refills anything the TX queue sheds under load.
      final batch = <({int p, int c, Uint8List data})>[];
      for (var j = i; j < end; j++) {
        final p = coords[j].p, c = coords[j].c;
        final cb = m.chunkBytes;
        final plen = m.pieceLength(p);
        final cstart = p * m.pieceSize + c * cb;
        final clen = (c * cb + cb <= plen) ? cb : plen - c * cb;
        Uint8List? data;
        final readAt = sw.elapsedMicroseconds;
        try {
          // Bounded so a read that never returns names ITSELF. The serve was
          // seen to stop dead inside a batch — no chunk out, no DONE, no
          // FAILED — and with both the read and the send unbounded there was
          // no way to say which of them was holding it.
          data =
              await (source != null
                      ? source.read(cstart, clen)
                      : _storage.readFileRange(m.contentId, cstart, clen))
                  .timeout(
                    _serveStepTimeout,
                    onTimeout: () => throw TimeoutException(
                      'serve READ stuck p$p c$c',
                      _serveStepTimeout,
                    ),
                  );
        } catch (e) {
          if (e is _SourceAccessRevoked) {
            await _contentAvailability
                .replyContentGone(peer, m.contentId)
                .timeout(_serveStepTimeout);
            return;
          }
          devLog(
            () =>
                'xVeil[content]: serve read failed '
                '${m.contentId.substring(0, 12)} p$p c$c: $e',
          );
        }
        if (_disposed) return;
        readMicros += sw.elapsedMicroseconds - readAt;
        if (data != null) batch.add((p: p, c: c, data: data));
      }
      final sendAt = sw.elapsedMicroseconds;
      await Future.wait([
        for (final ch in batch)
          _sendChunkBounded(
            peer,
            pieceChunkEnvelope(
              contentId: m.contentId,
              pieceIndex: ch.p,
              chunkIndex: ch.c,
              chunkCount: m.chunkCount(ch.p),
              data: ch.data,
            ).encode(),
          ),
      ]);
      sendMicros += sw.elapsedMicroseconds - sendAt;
      await Future<void>.delayed(
        _contentPacing,
      ); // anti-burst pace between batches
    }
    // The chunks deferred their ratchet writes; discharge them once, here,
    // before this serve counts as finished.
    await _persistRatchet('serve').timeout(_serveStepTimeout);
    devLog(
      () =>
          'xVeil[content]: serve TIMING ${m.contentId.substring(0, 12)} — '
          '${coords.length} chunks in ${sw.elapsedMilliseconds}ms '
          '(read ${readMicros ~/ 1000}ms, send ${sendMicros ~/ 1000}ms, '
          'batch $_contentServeBatch)',
    );
  }

  /// Bound on ONE step of a serve — a single chunk read, or a single chunk
  /// send.
  ///
  /// Payload reads and sends have their own bound. The preparation timeout
  /// above ends before this loop starts, so slow-but-progressing files can keep
  /// their exclusive slot while the receiver continues re-requesting them.
  static const _serveStepTimeout = Duration(seconds: 15);

  /// One chunk on the wire, bounded, so a send that never returns is reported
  /// as a stuck SEND rather than as a serve that silently stopped.
  Future<void> _sendChunkBounded(NodeId peer, Uint8List wire) =>
      _send(peer, wire, deferRatchetWrite: true, background: true).timeout(
        _serveStepTimeout,
        onTimeout: () =>
            throw TimeoutException('serve SEND stuck', _serveStepTimeout),
      );

  bool _beginStreamServe(String cid, {int? limit}) {
    final maxActive = (limit ?? _streamRangeParallelism).clamp(
      1,
      MessagingService._maxStreamRangeParallelism,
    );
    return _contentServing.beginStream(cid, maxActive);
  }

  void _endStreamServe(String cid) => _contentServing.endStream(cid);

  /// The ANONYMOUS serve lane. Deliberately not gated on [provenance], and the
  /// reasoning belongs where the next reader will look for it.
  ///
  /// This lane's initiator is derived from an onion cell, so it is
  /// [SenderProvenance.claimed] by construction — not by oversight. Demanding
  /// authentication here would not secure the lane, it would delete it: an
  /// anonymous pull is how a file reaches a peer that is not directly
  /// reachable, which for two NAT'd phones is every time. Provenance has no
  /// answer to give here, so the serve keeps resting on the checks that do
  /// apply — accepted-contact status or a live group grant, plus knowing the
  /// content id at all — and this call states its level rather than leaving the
  /// next reader to assume one was checked.
  void _acceptAnonymousContentStream(
    NodeId peer,
    SenderProvenance provenance,
    ReliableStream stream,
  ) {
    _bulkStreamLog(
      () =>
          'xVeil[content]: stream-accept anon <- ${peer.short} '
          '(${provenance.name})',
    );
    _contentStreams.runServe(
      stream,
      (shutdown) => _serveStream(peer, stream, shutdown),
    );
  }

  /// The DIRECT serve lane, where the opposite is true: veil reads the
  /// initiator off the authenticated session the `APP_OPEN` arrived on, so an
  /// answer exists and refusing to consult it is the mistake X/V-01 is about.
  ///
  /// Unlike a datagram piece serve — whose bytes go to the NAMED node, so a
  /// spoofer spends our bandwidth but receives nothing — the peer that opened
  /// this stream is holding the other end of it. Whoever we serve here is
  /// whoever gets the file. Both of veil's open paths authenticate today, so
  /// this costs nothing honest; it stops the day one of them stops.
  void _acceptP2PContentStream(
    NodeId peer,
    SenderProvenance provenance,
    ReliableStream stream,
  ) {
    _contentStreams.runServe(stream, (shutdown) async {
      if (!provenance.isAuthenticated) {
        devLog(
          () =>
              'xVeil[content]: stream-accept p2p DENIED <- ${peer.short} — '
              'the open is unauthenticated (${provenance.name}), so the name '
              'is a claim, not a contact',
        );
        try {
          await shutdown.close();
        } catch (_) {}
        return;
      }
      // The mirror of the pull side: a sibling's authenticated session stream
      // is always served — the p2p opt-in governs CONTACTS, and my own device
      // is not one.
      if ((await isOwnDevice?.call(peer) ?? false) ||
          await _p2pStreamAllowed(peer)) {
        _bulkStreamLog(
          () =>
              'xVeil[content]: stream-accept p2p <- ${peer.short} '
              '(${provenance.name})',
        );
        await _serveStream(peer, stream, shutdown);
        return;
      }
      devLog(() => 'xVeil[content]: stream-accept p2p DENIED <- ${peer.short}');
      try {
        await shutdown.close();
      } catch (_) {}
    });
  }

  /// Serve one inbound bulk stream: read the 32-byte contentId, then write the
  /// manifest + the file bytes from our source (live serve-from-source, or a
  /// durable re-open). Closes the stream (EOF) when done / on any failure.
  Future<void> _serveStream(
    NodeId peer,
    ReliableStream stream,
    _ContentStreamShutdown shutdown,
  ) async {
    ServeSource? durable; // opened just for this serve (closed in finally)
    String? activeCid;
    var failed = false;
    var stallStage = FileServeStallStage.manifest;
    try {
      _bulkStreamLog(
        () => 'xVeil[content]: stream-serve accepted <- ${peer.short}',
      );
      final reqBytes = await MessagingService._readExactly(
        stream,
        MessagingService._streamRequestBytes,
      ).timeout(_streamRequestTimeout, onTimeout: () => null);
      if (reqBytes == null) {
        devLog(
          () =>
              'xVeil[content]: stream-serve EOF/timeout before request '
              '<- ${peer.short}',
        );
        // ABORTED, not closed. A timeout here means the read below is still
        // outstanding in the native stream: `onTimeout` gives this function an
        // answer, it does not stop the read. A graceful close leaves that read
        // and the shared serve gate with nothing to end them, and how long
        // that lasts is not this side's to decide (report27 X38). An EOF
        // reaches the same line and aborting one is harmless — the peer has
        // already gone.
        failed = true;
        return; // peer hung up before requesting
      }
      final cidBytes = Uint8List.sublistView(reqBytes, 0, 32);
      final cid = MessagingService._hexEncode(cidBytes);
      final rawOffset = reqBytes.length >= 40
          ? MessagingService._readU64be(Uint8List.sublistView(reqBytes, 32, 40))
          : 0;
      final creditRequested = ContentStreamCredit.requested(rawOffset);
      final requestedOffset = ContentStreamCredit.offset(rawOffset);
      final requestedLength = reqBytes.length >= 48
          ? MessagingService._readU64be(Uint8List.sublistView(reqBytes, 40, 48))
          : 0;
      _bulkStreamLog(
        () =>
            'xVeil[content]: stream-serve request '
            '${cid.substring(0, 12)}'
            '${requestedOffset > 0 ? ' @ $requestedOffset' : ''}'
            '${requestedLength > 0 ? ' +$requestedLength' : ''} '
            '<- ${peer.short}',
      );
      // An anonymous open names the DEVICE it came from — veil answers every
      // stream at the opener's device address — so a contact's device asks
      // under an id that is not the contact's. Its owner is the contact, when
      // one of its frames has proven the pair (see [identityOfDevice]).
      void recheckDeviceProof() {
        final knownOwner = identityOfDevice(peer);
        if (knownOwner != null && !deviceProofAllowed(knownOwner, peer)) {
          throw StateError('device delegation is no longer active');
        }
      }

      recheckDeviceProof();
      final contact = await policyContactFor(
        peer,
        getContact: _storage.getContact,
        identityOfDevice: identityOfDevice,
        deviceProofAllowed: deviceProofAllowed,
      );
      // Serve accepted 1:1 contacts as always; a NON-contact group member is
      // served iff it holds a live membership grant for THIS cid (groups
      // content path — the grant was minted by the authorized signed request).
      // MY OWN DEVICE is served without either: it is the same person, it
      // already receives every mirror row naming this cid, and its grant
      // request cannot land — the gcr re-drive is remembered as a replay
      // before the grant is ever minted. The document, not a contact row,
      // is what vouches for it.
      final ownDevice = await isOwnDevice?.call(peer) ?? false;
      if (!ownDevice &&
          (contact == null || contact.status != ContactStatus.accepted) &&
          !_groupServeGranted(peer, cid)) {
        devLog(
          () =>
              'xVeil[content]: stream-serve DENIED '
              '${cid.substring(0, 12)} <- ${peer.short} '
              '(not accepted, no group grant)',
        );
        return;
      }
      ServeSource? source;
      final live = _serving[cid];
      var manifest = live?.manifest ?? await _loadPersistedManifest(cid);
      final stored = await _readServeRecord(
        cid,
        manifest,
        liveRecord: live?.sourceRecord,
      );
      final record = stored.record;
      var canReadStoredBlob = stored.useStoredBlob;
      // Rebuild a missing or unusable manifest from the durable source record.
      if (manifest == null) {
        if (record != null && await _servedSourceStillAuthorized(cid, record)) {
          manifest = await _rebuildManifestFromServedRecord(cid, record);
        }
      }
      if (manifest != null && !canReadStoredBlob) {
        final selected = await _selectServedSource(cid, manifest, live, record);
        source = selected.source;
        if (selected.owned) durable = source;
      }
      if (source == null && manifest != null && !canReadStoredBlob) {
        canReadStoredBlob = await _storage.hasFile(cid);
      }
      if (manifest == null || (source == null && !canReadStoredBlob)) {
        devLog(
          () =>
              'xVeil[content]: stream-serve UNSERVED '
              '${cid.substring(0, 12)} <- ${peer.short} (close → re-send)',
        );
        return; // close → receiver sees EOF before the manifest
      }
      // A single long stream can wedge inside flow-controlled write() until its
      // write-idle timeout fires. If rangeParallelism is 1, treating that as the
      // per-content serve limit makes every receiver retry get EOF-before-
      // manifest while the old stream is still timing out. When we have an
      // independent per-stream source (durable reopen or stored blob), allow one
      // extra serve so the retry can resume instead of waiting behind the dead
      // writer. Shared live sources keep the configured cap to avoid cursor
      // thrash.
      final independentSource =
          durable != null || (source == null && canReadStoredBlob);
      final serveLimit = independentSource
          ? (_streamRangeParallelism + 4).clamp(
              2,
              MessagingService._maxStreamRangeParallelism,
            )
          : _streamRangeParallelism;
      if (!_beginStreamServe(cid, limit: serveLimit)) {
        devLog(
          () =>
              'xVeil[content]: stream-serve too many active '
              '${cid.substring(0, 12)} <- ${peer.short} '
              '(limit=$serveLimit, closing retry)',
        );
        return;
      }
      activeCid = cid;
      final m = manifest; // promoted non-null (closures need a final)
      final src = source;
      if (src == null) {
        final previous = _serving[cid]?.source;
        if (previous != null) _retireServeSourceForContent(cid, previous);
        // Warm the manifest for repeated swarm pulls. A null source means the
        // bytes are served from this identity's verified stored blob.
        _serving[cid] = (
          manifest: m,
          source: null,
          sourceRecord: null,
          servedAt: _now(),
        );
        _evictServing();
      }
      _bulkStreamLog(
        () =>
            'xVeil[content]: stream-serve ${cid.substring(0, 12)} '
            '(${m.size}B) -> ${peer.short}',
      );
      if (_disposed) throw StateError('messaging service disposed');
      final mf = Uint8List.fromList(utf8.encode(jsonEncode(m.toJson())));
      // Source reopening/hashing and contact storage can await. Do not let a
      // revocation learned during those awaits publish even a fresh manifest.
      recheckDeviceProof();
      if (creditRequested) {
        stream = ContentStreamCreditSender(
          stream,
          ackTimeout: MessagingService._streamPayloadWriteTimeout,
        );
      }
      await writeStreamWithIdleTimeout(
        stream,
        MessagingService._u32be(
          mf.length | (creditRequested ? ContentStreamCredit.manifestFlag : 0),
        ),
        idle: MessagingService._streamPayloadWriteTimeout,
        timeoutLabel: 'manifest length write idle',
      );
      await writeStreamWithIdleTimeout(
        stream,
        mf,
        idle: MessagingService._streamPayloadWriteTimeout,
        timeoutLabel: 'manifest write idle',
      );
      _bulkStreamLog(
        () =>
            'xVeil[content]: stream-serve manifest sent '
            '${cid.substring(0, 12)} (${mf.length}B) -> ${peer.short}',
      );
      final size = m.size;
      var off = requestedOffset.clamp(0, size).toInt();
      final end = requestedLength > 0
          ? (off + requestedLength).clamp(off, size).toInt()
          : size;
      if (off > 0 || requestedLength > 0) {
        _bulkStreamLog(
          () =>
              'xVeil[content]: stream-serve range '
              '${cid.substring(0, 12)} $off..$end/${size}B -> ${peer.short}',
        );
      }
      final serveSw = Stopwatch()..start();
      var lastServeLogBytes = off;
      var lastServeLogMs = 0;
      while (off < end) {
        if (_disposed) throw StateError('messaging service disposed');
        recheckDeviceProof();
        final n =
            ((end - off) < MessagingService._streamReadChunk
                    ? (end - off)
                    : MessagingService._streamReadChunk)
                .toInt();
        stallStage = FileServeStallStage.sourceRead;
        final data = src == null
            ? await _storage
                  .readFileRange(cid, off, n)
                  .timeout(
                    MessagingService._streamSourceReadTimeout,
                    onTimeout: () => throw TimeoutException(
                      'stored blob idle at $off/$size',
                      MessagingService._streamSourceReadTimeout,
                    ),
                  )
            : await src
                  .read(off, n)
                  .timeout(
                    MessagingService._streamSourceReadTimeout,
                    onTimeout: () => throw TimeoutException(
                      'source idle at $off/$size',
                      MessagingService._streamSourceReadTimeout,
                    ),
                  );
        if (data == null || data.isEmpty) {
          throw StateError('source truncated at $off/$size');
        }
        if (_disposed) throw StateError('messaging service disposed');
        recheckDeviceProof();
        stallStage = FileServeStallStage.payload;
        await writeStreamWithIdleTimeout(
          stream,
          data,
          idle: MessagingService._streamPayloadWriteTimeout,
          timeoutLabel: 'payload write idle at $off/$size',
        );
        off += data.length;
        final elapsedMs = serveSw.elapsedMilliseconds;
        if (off == data.length ||
            off >= size ||
            off - lastServeLogBytes >= 1024 * 1024 ||
            elapsedMs - lastServeLogMs >= 2000) {
          _bulkStreamLog(
            () =>
                'xVeil[content]: stream-serve queued '
                '${cid.substring(0, 12)} $off/${size}B -> ${peer.short}',
          );
          lastServeLogBytes = off;
          lastServeLogMs = elapsedMs;
        }
      }
      _bulkStreamLog(
        () =>
            'xVeil[content]: stream-serve complete '
            '${cid.substring(0, 12)} $off/${size}B -> ${peer.short}',
      );
    } catch (e) {
      failed = true;
      _recordStreamServeTimeout(e, stallStage);
      if (e is _SourceAccessRevoked && activeCid != null) {
        await _contentAvailability.replyContentGone(peer, activeCid);
      }
      devLog(() => 'xVeil[content]: stream-serve failed <- ${peer.short}: $e');
    } finally {
      final cid = activeCid;
      if (cid != null) _endStreamServe(cid);
      if (durable != null) {
        try {
          await durable.close();
        } catch (_) {}
      }
      try {
        if (failed) {
          await shutdown.abort();
        } else {
          await shutdown.close();
        }
      } catch (e) {
        if (!failed) {
          _recordStreamServeTimeout(e, FileServeStallStage.close);
        }
      }
    }
  }

  void _recordStreamServeTimeout(
    Object error,
    FileServeStallStage stage,
  ) {
    if (error is! TimeoutException) return;
    final cause = switch (error) {
      ContentStreamCreditTimeout() => FileServeStallCause.waitingForCredit,
      StreamWriteIdleTimeout(hadProgress: true) =>
        FileServeStallCause.partialWrite,
      StreamWriteIdleTimeout() => FileServeStallCause.noWriteProgress,
      _ => FileServeStallCause.other,
    };
    diagnosticJournal.recordFileServeStall(stage, cause);
    devLog(
      () =>
          'xVeil[content]: stream-serve idle stage=${stage.name} cause=${cause.name}',
    );
  }

  /// Try to download [cid] from [peer] over a RELIABLE stream. Returns true if it
  /// took ownership (runs async to completion / failure); false if streams aren't
  /// available so the caller falls back to the datagram path. The bytes land in
  /// [sink] (unencrypted-to-file) or the Storage port (encrypted tier / in-volume)
  /// with per-piece verification + progress. Works WITHOUT a live offer handle —
  /// the manifest arrives on the stream, so no reoffer dance.
}
