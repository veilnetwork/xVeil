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
  Future<bool> _rehydratePieces(String cid) async {
    try {
      var manifest = await _contentStreams.sourceIo(
        () => _loadPersistedManifest(cid),
      );
      final stored = await _contentStreams.sourceIo(
        () => _readServeRecord(cid, manifest),
      );
      final record = stored.record;
      if (manifest == null &&
          record != null &&
          await _contentStreams.sourceIo(
            () => _servedSourceStillAuthorized(cid, record),
          )) {
        manifest = await _rebuildManifestFromServedRecord(cid, record);
      }
      if (_disposed ||
          manifest == null ||
          (record == null &&
              !stored.useStoredBlob &&
              !await _contentStreams.sourceIo(() => _storage.hasFile(cid)))) {
        return false;
      }
      if (_disposed) return false;
      // A concurrent file offer may have already restored a newer source.
      _serving.putIfAbsent(
        cid,
        () => (
          manifest: manifest!,
          source: null,
          sourceRecord: record,
          servedAt: _retryNow(),
        ),
      );
      return true;
    } catch (error) {
      devLog(() => 'xVeil[content]: restore datagram source deferred: $error');
      return false;
    }
  }

  void _onPieceRequest(NodeId peer, PieceRequestFrame req) {
    if (_disposed) return;
    final cid = req.contentId;
    if (_pieceServeOwner[cid] == peer) {
      // Repeat requests refresh only that recipient's existing serve.
      _pieceServeInterest[cid] = _retryNow();
      return;
    }
    final waiting = _pieceServeWaiters.putIfAbsent(cid, () => {});
    if (!waiting.containsKey(peer) && waiting.length >= 32) return;
    // One bounded request per waiting recipient; the newest bitmap supersedes
    // an older one. Single cursor ownership is retained for each content.
    waiting[peer] = req;
    if (!_servingNow.add(cid)) return;
    unawaited(_servePieceQueue(cid));
  }

  Future<void> _servePieceQueue(String cid) async {
    _fileActivity.enter();
    try {
      if (_serving[cid] == null && !await _rehydratePieces(cid)) return;
      while (!_disposed) {
        final waiting = _pieceServeWaiters[cid];
        if (waiting == null || waiting.isEmpty) break;
        final peer = waiting.keys.first;
        final req = waiting.remove(peer)!;
        _pieceServeOwner[cid] = peer;
        _pieceServeInterest[cid] = _retryNow();
        try {
          final consent = _realtimeControl;
          final read = await consent
              ._readContactConsent(peer)
              .timeout(const Duration(seconds: 3));
          if (read == null || read.contact?.status == ContactStatus.blocked) {
            continue;
          }
          // Linked devices do not need a contact row. A signed device-group
          // request authorizes only this recipient and this content ID.
          final sibling = read.contact?.status != ContactStatus.accepted;
          if (sibling &&
              (!_groupServeGranted(peer, cid) ||
                  !(await isOwnDevice?.call(peer) ?? false))) {
            continue;
          }
          final scoped = sibling || await _groupContent.requiresGrant(peer, cid);
          bool authorized() =>
              consent._consentCurrent(peer, read.epoch) &&
              (!scoped || _groupServeGranted(peer, cid));
          if (!authorized() || _disposed) continue;
          final served = _serving[cid];
          if (served == null) break;
          final m = served.manifest;
          final bm = req.bitmaps;
          final Map<int, List<int>?> gaps;
          if (bm != null && bm.isNotEmpty) {
            gaps = {
              for (final e in bm.entries)
                if (e.key >= 0 && e.key < m.pieceCount)
                  e.key: _chunksFromBitmap(m, e.key, e.value),
            };
          } else {
            gaps = {
              for (final p
                  in req.indices ?? [for (var i = 0; i < m.pieceCount; i++) i])
                p: null,
            };
          }
          _serving[cid] = (
            manifest: m,
            source: served.source,
            sourceRecord: served.sourceRecord,
            servedAt: _retryNow(),
          );
          await _serveAuthorizedPieces(
            peer,
            m,
            served,
            gaps,
            authorized,
          );
        } catch (error) {
          devLog(
            () =>
                'xVeil[content]: datagram serve deferred for ${peer.short}: $error',
          );
        } finally {
          _pieceServeOwner.remove(cid);
          _pieceServeInterest.remove(cid);
        }
      }
    } finally {
      _pieceServeWaiters.remove(cid);
      _servingNow.remove(cid);
      _fileActivity.leave();
    }
  }

  Future<void> _serveAuthorizedPieces(
    NodeId peer,
    ContentManifest manifest,
    _ServedContent live,
    Map<int, List<int>?> gaps,
    bool Function() isCurrent,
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
      if (!isCurrent()) return;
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
          servedAt: _retryNow(),
        );
      }
      await _serveChunks(peer, manifest, selected.source, gaps, isCurrent);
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

  // A single relay can be a volunteer with a 125 KiB/s forwarding limit.
  // The handshake reports its role but not its bandwidth. Allow room for
  // framing (about 2.2 wire bytes per payload byte on the relay stand),
  // acknowledgements and chat traffic. Re-evaluate on every piece request.
  Future<bool> _singleRelayGroupServe(NodeId peer, String cid) async {
    if (!_groupServeGranted(peer, cid)) return false;
    try {
      final peers = await _transport.peers().timeout(const Duration(seconds: 1));
      final live = peers.where((p) => p.isActive);
      return live.length == 1 &&
          live.single.nodeId != peer &&
          live.single.relayCapable == true;
    } catch (_) {
      return false;
    }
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
    bool Function() isCurrent,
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
    final paceRelay = coords.length > 1 &&
        await _singleRelayGroupServe(peer, m.contentId);
    final sw = Stopwatch()..start();
    var readMicros = 0, sendMicros = 0;
    for (var i = 0; i < coords.length; i += _contentServeBatch) {
      // Stop a long serve the receiver has ABANDONED: if it stopped re-requesting
      // (its fetch completed / went stale), our [_serving] freshness goes stale
      // (refreshed on every pieceRequest). Otherwise the sender grinds out a
      // whole big file nobody is fetching (the receiver logs "pieceChunk DROPPED"
      // for every late chunk) — wasted bandwidth + log spam.
      final cur = _serving[m.contentId];
      if (!isCurrent() ||
          cur == null ||
          _retryNow().difference(
                _pieceServeInterest[m.contentId] ?? cur.servedAt,
              ) >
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
        if (!isCurrent()) return;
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
            isCurrent,
            payloadBytes: ch.data.length,
          ),
      ]);
      sendMicros += sw.elapsedMicroseconds - sendAt;
      var delay = _contentPacing;
      if (paceRelay) {
        const payloadPerSecond = 44 * 1024;
        final bytes = batch.fold<int>(0, (n, chunk) => n + chunk.data.length);
        final spacing = Duration(
          microseconds: bytes * Duration.microsecondsPerSecond ~/ payloadPerSecond,
        );
        if (spacing > delay) delay = spacing;
      }
      await Future<void>.delayed(delay);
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
  Future<void> _sendChunkBounded(
    NodeId peer,
    Uint8List wire,
    bool Function() isCurrent, {
    required int payloadBytes,
  }) async {
      await _send(
        peer,
        wire,
        deferRatchetWrite: true,
        background: true,
        admitTransport: isCurrent,
      ).timeout(
        _serveStepTimeout,
        onTimeout: () =>
            throw TimeoutException('serve SEND stuck', _serveStepTimeout),
      );
      if (isCurrent()) _fileActivity.sent(payloadBytes);
  }

  bool _beginStreamServe(String cid, {int? limit}) {
    final maxActive = (limit ?? _streamRangeParallelism).clamp(
      1,
      MessagingService._maxStreamRangeParallelism,
    );
    final started = _contentServing.beginStream(cid, maxActive);
    if (started) _fileActivity.enter();
    return started;
  }

  void _endStreamServe(String cid) {
    _contentServing.endStream(cid);
    _fileActivity.leave();
  }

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
      (shutdown) =>
          _serveStream(peer, stream, shutdown, FileStreamKind.anonymous),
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
      if (await _directServeAllowed(peer)) {
        _bulkStreamLog(
          () =>
              'xVeil[content]: stream-accept p2p <- ${peer.short} '
              '(${provenance.name})',
        );
        await _serveStream(peer, stream, shutdown, FileStreamKind.session);
        return;
      }
      devLog(() => 'xVeil[content]: stream-accept p2p DENIED <- ${peer.short}');
      try {
        await shutdown.close();
      } catch (_) {}
    });
  }

  Future<bool> _directServeAllowed(
    NodeId peer, {
    bool requireOwnDevice = false,
  }) async {
    Future<bool> check() async {
      if (await isOwnDevice?.call(peer) ?? false) return true;
      return !requireOwnDevice && !_disposed && await _p2pStreamAllowed(peer);
    }

    try {
      return await check().timeout(const Duration(seconds: 2)) && !_disposed;
    } catch (_) {
      return false;
    }
  }

  /// Serve one inbound bulk stream: read the 32-byte contentId, then write the
  /// manifest + the file bytes from our source (live serve-from-source, or a
  /// durable re-open). Closes the stream (EOF) when done / on any failure.
  Future<void> _serveStream(
    NodeId peer,
    ReliableStream stream,
    _ContentStreamShutdown shutdown,
    FileStreamKind streamKind,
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
      // A contact can also be a former member. Only an independent
      // private offer or a linked device can dispense with the group grant.
      final ownDevice = await isOwnDevice?.call(peer) ?? false;
      final scoped = !ownDevice &&
          (contact?.status != ContactStatus.accepted ||
              await _groupContent.requiresGrant(contact!.nodeId, cid));
      bool permitted() => !scoped || _groupServeGranted(peer, cid);
      if (!permitted()) {
        devLog(
          () =>
              'xVeil[content]: stream-serve DENIED '
              '${cid.substring(0, 12)} <- ${peer.short} '
              '(no current permission)',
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
      _fileActivity.begin();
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
          servedAt: _retryNow(),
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
      // Direct consent and permission to read this file are independent.
      // Either can change during source I/O or a receiver credit wait.
      Future<void> authorizeWrite() async {
        if (streamKind == FileStreamKind.session &&
            !await _directServeAllowed(peer, requireOwnDevice: ownDevice)) {
          throw StateError('direct file route no longer permitted');
        }
        if (_disposed) throw StateError('messaging service disposed');
        recheckDeviceProof();
        if (!permitted()) throw StateError('content grant no longer active');
      }

      Future<void> writeChecked(Uint8List data, String label) async {
        if (!creditRequested) await authorizeWrite();
        await writeStreamWithIdleTimeout(
          stream,
          data,
          idle: MessagingService._streamPayloadWriteTimeout,
          timeoutLabel: label,
        );
      }

      if (creditRequested) {
        stream = ContentStreamCreditSender(
          stream,
          beforeWrite: authorizeWrite,
          ackTimeout: MessagingService._streamPayloadWriteTimeout,
          onCreditWaitCompleted: diagnosticJournal.enabled
              ? _fileActivity.recordCreditWait
              : null,
        );
      }
      await writeChecked(
        MessagingService._u32be(
          mf.length | (creditRequested ? ContentStreamCredit.manifestFlag : 0),
        ),
        'manifest length write idle',
      );
      await writeChecked(mf, 'manifest write idle');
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
        final readTimer = _fileActivity.startWork();
        final Uint8List? data;
        try {
          data = src == null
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
        } finally {
          _fileActivity.finishWork(FileTransferWork.sourceRead, readTimer);
        }
        if (data == null || data.isEmpty) {
          throw StateError('source truncated at $off/$size');
        }
        stallStage = FileServeStallStage.payload;
        final writeTimer = _fileActivity.startWork();
        try {
          await writeChecked(data, 'payload write idle at $off/$size');
        } finally {
          _fileActivity.finishWork(FileTransferWork.transportWrite, writeTimer);
        }
        _fileActivity.sent(data.length, streamKind: streamKind);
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
          await shutdown.close(stream);
        }
      } catch (e) {
        if (!failed) {
          _recordStreamServeTimeout(e, FileServeStallStage.close);
        }
      }
    }
  }

  void _recordStreamServeTimeout(Object error, FileServeStallStage stage) {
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
