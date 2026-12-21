part of 'messaging_core.dart';

/// Admission and fetch bootstrap for authenticated content advertisements.
///
/// Manifest validation, offer surfacing and auto-download policy stay
/// serialized with the owning [MessagingService] state.
extension _MessagingContentReceive on MessagingService {
  Future<void> _onContentManifest(
    NodeId peer,
    String body, {
    NodeId? device,
  }) async {
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final ref = _parseContentManifestRef(decoded);
    if (ref != null) {
      await _onContentManifestRef(peer, ref, device: device);
      return;
    }
    final m = ContentManifest.fromJson(decoded);
    if (m == null) {
      devLog(
        () => 'xVeil[content]: manifest DROPPED (malformed) <- ${peer.short}',
      );
      return; // malformed / not self-consistent → untrusted, drop
    }
    devLog(
      () =>
          'xVeil[content]: manifest parsed ${m.contentId.substring(0, 12)} '
          'pieces=${m.pieceCount} msg=${m.msgId?.substring(0, 8)} '
          '<- ${peer.short}',
    );
    // Surface the file as an OFFER first — metadata only (name/size + the
    // contentId to fetch), NO blob yet — idempotent on the sender's per-send
    // msgId. The receiver decides whether to download (anti-spam + disk control).
    final admission = await _surfaceFileOffer(peer, m, route: 'manifest');
    if (admission == _FileOfferAdmission.rejected) {
      await _ackFileOffer(peer, m.msgId ?? m.contentId, device: device);
      return;
    }
    final fresh =
        admission == _FileOfferAdmission.inserted ||
        _contentAvailability.isNewOfferSource(peer, m.contentId, device);
    _contentAvailability.noteHolderDevice(m.contentId, peer, device);
    final repairingStored = _downloadResume.acceptStoredRepairOffer(peer, m);
    await _ackFileOffer(peer, m.msgId ?? m.contentId, device: device);
    if (repairingStored) return;

    // We ALREADY hold these exact bytes (a re-offer / dedup) → the offer renders
    // as downloaded; ack so the sender flips sent->delivered.
    if (await _storage.hasFile(m.contentId)) {
      devLog(
        () =>
            'xVeil[content]: ${m.contentId.substring(0, 12)} ALREADY HELD '
            '<- ${peer.short} (no re-download)',
      );
      // No signal here: nothing on this side changed. The offer either just
      // surfaced (and that path signals when it stores a row) or was already
      // there. A holder re-advertises the same content repeatedly, so signalling
      // per re-offer poked the chat list into a rebuild for a no-op — which is
      // what a redraw with no visible cause looks like.
      await _send(peer, WireEnvelope.ack(m.msgId ?? m.contentId).encode());
      return;
    }
    // Record the offer for retry and let the fetch decide whether it can
    // update its active request.
    //
    // This was the one branch here that returned in SILENCE, and it is the one
    // that decides a re-advertised offer will not start a download. On the
    // stand a file sat undelivered while its offer was re-sent 94 times, and
    // the log could not say whether the handler skipped it here, held it
    // already, or fell through to the policy. Say it.
    if (await _storage.isMessageDeleted(peer.hex, m.msgId ?? m.contentId)) {
      return;
    }
    _contentAvailability.rememberManifest(peer, m);
    final automatic = _filePolicy.allowsAuto(m.size, m.name)
        ? _downloadResume.noteAutomaticOffer(
            m.contentId,
            newPost: admission == _FileOfferAdmission.inserted,
          )
        : null;
    unawaited(_contentAvailability.clearContentGone(m.contentId, peer: peer));
    if (_contentFetching.refreshManifest(peer, m)) {
      unawaited(_persistManifestIfPending(m));
      devLog(
        () =>
            'xVeil[content]: ${m.contentId.substring(0, 12)} re-advertised '
            'while a fetch is ALREADY ACTIVE <- ${peer.short}',
      );
      return;
    }
    unawaited(_downloadResume.onOffer(m.contentId, fresh: fresh, manifest: m));
    if (_downloadResume.isPausedForLocalReason(m.contentId) ||
        (!fresh && _downloadResume.isPaused(m.contentId))) {
      return;
    }

    // A user download was PARKED waiting for this manifest (re-advertise after a
    // restart) → start it now with its destination (sink for unencrypted-to-file,
    // null for the encrypted tier), regardless of the auto-download policy.
    if (_contentAvailability.hasPending(m.contentId)) {
      final sink = _contentAvailability.takePending(m.contentId);
      devLog(
        () =>
            'xVeil[content]: re-advertised manifest arrived for '
            '${m.contentId.substring(0, 12)} — resuming the parked download',
      );
      final retryPeers = await _contentSourcePeers(
        preferred: peer,
        contentId: m.contentId,
      );
      if (sink != null) {
        // Explicit "save plaintext to this path" intent — stream it (default;
        // see _plainFileStreamDartDefine). The piece/chunk fetch below stays
        // as the automatic fallback when no stream can be opened at all.
        await _beginDownloadWithManifest(
          peer,
          m.contentId,
          m,
          sink,
          _fetchSavePath[m.contentId]?.path,
          retryPeers: retryPeers,
        );
        return;
      } else {
        if (await _pullSwarmStream(peer, m.contentId, m, retryPeers)) {
          return;
        }
        if (await _pullStream(
          peer,
          m.contentId,
          null,
          retryPeers: retryPeers,
        )) {
          return;
        }
      }
      await _beginFetch(peer, m, sink: sink);
      return;
    }

    // A plaintext save/download has already been explicitly requested for this
    // content id (for example by the desktop save dialog or the soak hook).
    // Do not let the automatic encrypted-tier fetch race it: if auto-download
    // wins, the UI may mark the offer as downloaded while the user's chosen
    // destination file remains empty and waits forever for a savedPath
    // completion event.
    if (_fetchSavePath.containsKey(m.contentId)) {
      devLog(
        () =>
            'xVeil[content]: ${m.contentId.substring(0, 12)} '
            'plain-file download pending — suppressing auto-download',
      );
      return;
    }

    if (_filePolicy.allowsAuto(m.size, m.name)) {
      devLog(
        () =>
            'xVeil[content]: ${m.contentId.substring(0, 12)} '
            '(${m.size}B "${m.name}") <- ${peer.short} — auto-downloading (<= cap)',
      );
      await _beginFetch(
        peer,
        m,
        stillCurrent: () =>
            _downloadResume.ownsAutomaticOffer(m.contentId, automatic),
      );
    } else {
      devLog(
        () =>
            'xVeil[content]: ${m.contentId.substring(0, 12)} '
            '(${m.size}B "${m.name}") <- ${peer.short} — OFFERED (awaiting user)',
      );
    }
  }

  /// Acknowledge a file OFFER as received — the message has arrived, whether
  /// or not anyone downloads the bytes.
  ///
  /// The ack used to wait for the download, so an offer the user had not
  /// opened stayed `sent` at its sender and was re-offered for as long as it
  /// stayed that way, every alive-now nudge rewinding the backoff: measured
  /// on the stand as 174 manifests in two minutes for three untouched files,
  /// burying everything else the recipient had to process. Nothing is lost by
  /// acking early: serving is kept by its own TTL, not by the ack, and an offer
  /// this side forgets across a restart is asked for again by `contentReoffer`.
  ///
  /// Through [_ackTo], so a contact's DEVICE that offered is the one answered:
  /// addressed to the identity, the ack lands wherever routing points and a
  /// sibling that sent the offer keeps re-sending it.
  Future<void> _ackFileOffer(
    NodeId peer,
    String ackId, {
    NodeId? device,
  }) async {
    try {
      await _ackTo(
        InboundMessage(src: peer, payload: Uint8List(0), srcDevice: device),
        ackId,
        direct: true,
      );
    } catch (_) {
      // Best-effort: the next re-offer asks again.
    }
  }

  /// Parse and retain a holder advertisement that arrived through the
  /// membership-scoped group reply path. Unlike a normal 1:1 offer this must
  /// not materialise a direct-chat row, auto-download, or emit an ACK/read
  /// oracle. The already-running group fetch consumes the hint and still
  /// verifies the full content-addressed manifest and every piece.
  Future<void> _onGroupContentManifest(NodeId peer, String body) async {
    Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final ref = _parseContentManifestRef(decoded);
    if (ref != null) {
      final cid = ref.contentId;
      if (!_groupPullSourceAllowed(peer, cid)) return;
      final fresh = _contentAvailability.isNewOfferSource(peer, cid, null);
      _contentAvailability.rememberRef(peer, ref);
      onGroupContentOffer?.call(peer, cid);
      _warmStreamPeer(peer, contentId: cid);
      devLog(
        () =>
            'xVeil[content]: group holder ref '
            '${cid.substring(0, 12)} <- ${peer.short}',
      );
      unawaited(_contentAvailability.clearContentGone(cid, peer: peer));
      unawaited(_downloadResume.onOffer(cid, fresh: fresh));
      return;
    }
    final manifest = ContentManifest.fromJson(decoded);
    if (manifest == null ||
        !_groupPullSourceAllowed(peer, manifest.contentId)) {
      return;
    }
    final fresh = _contentAvailability.isNewOfferSource(
      peer,
      manifest.contentId,
      null,
    );
    if (decoded['datagramsOnly'] == true && await _isSiblingDevice(peer)) {
      _datagramOnlyHolders[manifest] = peer;
    } else {
      _warmStreamPeer(peer, contentId: manifest.contentId);
    }
    _rememberOfferedManifest(peer, manifest);
    onGroupContentOffer?.call(peer, manifest.contentId);
    if (_datagramOnlyHolders[manifest] == peer) {
      _waitingForHolder[manifest.contentId]?.call(peer);
    }
    devLog(
      () =>
          'xVeil[content]: group holder manifest '
          '${manifest.contentId.substring(0, 12)} <- ${peer.short}',
    );
    unawaited(
      _contentAvailability.clearContentGone(manifest.contentId, peer: peer),
    );
    unawaited(
      _downloadResume.onOffer(
        manifest.contentId,
        fresh: fresh,
        manifest: manifest,
      ),
    );
  }

  String? _groupScopedManifestContentId(String body) {
    try {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final ref = _parseContentManifestRef(decoded);
      // Compatibility with a holder from the immediately preceding build,
      // which used the ordinary contentManifest kind for this live hint.
      // Real direct-chat file sends carry a per-send event id; only an
      // eventless base manifest/ref may be reclassified while the exact group
      // pull scope is active.
      if (ref != null) return ref.msgId == null ? ref.contentId : null;
      final manifest = ContentManifest.fromJson(decoded);
      return manifest?.msgId == null ? manifest?.contentId : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _onContentManifestRef(
    NodeId peer,
    _ContentManifestRef ref, {
    NodeId? device,
  }) async {
    final cid = ref.contentId;
    devLog(
      () =>
          'xVeil[content]: manifest ref parsed ${cid.substring(0, 12)} '
          'size=${ref.size} msg=${ref.msgId?.substring(0, 8)} '
          '<- ${peer.short}',
    );
    final admission = await _surfaceFileOfferFields(
      peer,
      route: 'ref',
      contentId: cid,
      name: ref.name,
      size: ref.size,
      msgId: ref.msgId,
      seq: ref.seq,
      ts: ref.ts,
      thumb: ref.thumb,
    );
    await _ackFileOffer(peer, ref.msgId ?? cid, device: device);
    if (admission == _FileOfferAdmission.rejected) return;
    final fresh =
        admission == _FileOfferAdmission.inserted ||
        _contentAvailability.isNewOfferSource(peer, cid, device);
    _contentAvailability.noteHolderDevice(cid, peer, device);

    if (await _storage.hasFile(cid)) {
      devLog(
        () =>
            'xVeil[content]: ${cid.substring(0, 12)} ALREADY HELD '
            '<- ${peer.short} (manifest ref only)',
      );
      await _send(peer, WireEnvelope.ack(ref.msgId ?? cid).encode());
      _signal();
      return;
    }
    if (await _storage.isMessageDeleted(peer.hex, ref.msgId ?? cid)) return;
    _contentAvailability.rememberRef(peer, ref);
    final automatic = _filePolicy.allowsAuto(ref.size, ref.name)
        ? _downloadResume.noteAutomaticOffer(
            cid,
            newPost: admission == _FileOfferAdmission.inserted,
          )
        : null;
    unawaited(_contentAvailability.clearContentGone(cid, peer: peer));
    unawaited(_downloadResume.onOffer(cid, fresh: fresh));
    if (_downloadResume.isPausedForLocalReason(cid) ||
        (!fresh && _downloadResume.isPaused(cid))) {
      return;
    }
    if (_contentAvailability.hasPending(cid)) {
      unawaited(_resumePendingFromManifestRef(peer, cid, ref));
      return;
    }
    if (_fetchSavePath.containsKey(cid)) {
      devLog(
        () =>
            'xVeil[content]: ${cid.substring(0, 12)} '
            'plain-file download pending — waiting stream manifest',
      );
      return;
    }
    if (_filePolicy.allowsAuto(ref.size, ref.name)) {
      _contentStreams.runPull(
        () => _contentStreams.withPullOperation<void>(cid, (retired) async {
          bool current() =>
              !retired.isCompleted &&
              _downloadResume.ownsAutomaticOffer(cid, automatic);
          if (!current()) return;
          await _beginFetchFromManifestRef(
            peer,
            cid,
            ref,
            null,
            null,
            stillCurrent: current,
            stop: retired,
          );
        }),
      );
    } else {
      devLog(
        () =>
            'xVeil[content]: ${cid.substring(0, 12)} '
            '(${ref.size}B "${ref.name}") <- ${peer.short} — '
            'OFFERED via manifest-ref',
      );
    }
  }

  /// Register a fetch for [m] + request all its pieces. Evicts any abandoned
  /// reassembler first (RAM bound). [sink] (non-null) diverts each verified piece
  /// to a plaintext file the user picked, instead of the Storage port. Shared by
  /// auto-download and [downloadContent]/[downloadContentToFile].
  Future<void> _beginFetch(
    NodeId peer,
    ContentManifest m, {
    _FetchSink? sink,
    Duration? idleTimeout,
    int verifiedPrefix = 0,
    bool Function()? stillCurrent,
  }) async {
    final cid = m.contentId;
    bool canStart() =>
        !_disposed &&
        !_cancelledDownloads.contains(cid) &&
        (sink == null || _ownsFetchSavePath(cid, sink));
    bool canSetUp() => canStart() && stillCurrent?.call() != false;

    // Expire before checking this same content id so a retry cannot park
    // behind an abandoned reassembler.
    if (canSetUp()) await _contentFetching.evictStale(restarting: cid);
    if (!canSetUp()) {
      try {
        await sink?.close();
      } catch (_) {}
      return;
    }
    final savedPieces = <int>[];
    final readDestination = sink?.read;
    if (m.size <= kMaxIncomingFileBytes &&
        !_contentFetching.contains(cid) &&
        (readDestination != null ||
            (sink == null && await _storage.fileSize(cid) == m.size))) {
      for (var index = verifiedPrefix; index < m.pieceCount; index++) {
        if (!canSetUp()) return;
        final offset = index * m.pieceSize;
        final length = m.pieceLength(index);
        final bytes = readDestination == null
            ? await _storage.readFileRange(cid, offset, length)
            : await readDestination(offset, length);
        if (!canSetUp()) return;
        if (bytes != null && m.verifyPiece(index, bytes)) {
          savedPieces.add(index);
        }
      }
    }
    if (!canSetUp()) return;
    final existing = _contentFetching.active(cid);
    final previousSink = existing?.sink;
    if (previousSink != null && !_ownsFetchSavePath(cid, previousSink)) {
      unawaited(_contentFetching.discard(cid));
    } else if (existing != null) {
      if (sink != null) {
        if (existing.sink == null) {
          _contentAvailability.holdPending(cid, sink);
          devLog(
            () =>
                'xVeil[content]: plain-file save parked for '
                '${m.contentId.substring(0, 12)} — export after active fetch',
          );
        } else {
          await sink.close(); // already fetching to a plaintext sink
        }
      }
      return;
    }
    var transfer = ContentTransfer(
      m,
      verifiedPrefix: verifiedPrefix,
      verifiedPieces: savedPieces,
    );
    if (savedPieces.isNotEmpty && transfer.isComplete) {
      if (sink != null) {
        await _finishReceived(
          peer,
          m,
          sink,
          stillCurrent: canSetUp,
          datagrams: true,
          verifiedOnDisk: true,
        );
        return;
      }
      final present = await _storage.hasFile(cid);
      if (!canSetUp() || _contentFetching.contains(cid)) return;
      if (present) {
        await _finishReceived(
          peer,
          m,
          null,
          stillCurrent: canSetUp,
          datagrams: true,
        );
        return;
      }
      // The store reports an incomplete publication. Request pieces so the
      // normal writer can rebuild it, even if the previous reads succeeded.
      transfer = ContentTransfer(m);
    }
    final requestId = _contentFetching.add(
      cid,
      manifest: m,
      xfer: transfer,
      peer: peer,
      sink: sink,
      idleTimeout: idleTimeout,
    );
    _ensureContentTimer();
    // Transport settlement can wait on routing. The registered fetch and its
    // retry timer already own this request, so receive dispatch can continue.
    final indices = transfer.verifiedCount == 0
        ? null
        : transfer.nextUnverifiedPieces(MessagingService._reRequestPieceWindow);
    _send(
      peer,
      pieceRequestEnvelope(contentId: cid, indices: indices).encode(),
      admitTransport: () =>
          canStart() && _contentFetching.ownsRequest(peer.hex, requestId),
    ).ignore();
  }
}
