part of 'messaging_core.dart';

// Re-arm a productive route after two full maximum credit windows have been
// verified and saved. A route repeatedly resetting after only a small amount
// of data does not get unbounded same-route retries instead of its fallback.
const _productiveDirectRetryRearmBytes =
    2 * ContentStreamCredit.maxFlowControlledWindowBytes;

/// Receive-side reliable content transfer.
///
/// Source selection, manifest probing, resumable range/swarm reads, verified
/// fallback and completion live together here. Persistent registries and
/// configuration remain owned by [MessagingService]; this extension only
/// isolates the pull state machine without changing its wire or storage API.
extension _MessagingContentPull on MessagingService {
  int? get _pullNetworkRevision => switch (_transport) {
    NetworkPathRevision path => path.networkChangeGeneration,
    _ => null,
  };

  // After a handover an idle stream describes the old path. Allow the
  // same bounded retry as an abrupt reset, only after verified progress.
  // The new opener still checks consent and can fall back if unavailable.
  bool _retryProductiveStream(Object error, int? revision) =>
      error is! _DirectPullDenied &&
      (error is! TimeoutException ||
          (revision != null && revision != _pullNetworkRevision));

  Future<void> _writeContentStreamRequest(
    ReliableStream stream,
    Uint8List request,
    String contentId, {
    bool Function()? canRequest,
  }) async {
    await Future<void>.delayed(_streamOpenWriteGrace);
    if (canRequest?.call() == false) {
      throw StateError('content stream request cancelled');
    }
    final setup = Stopwatch()..start();
    final writing = stream is _TrackedPullStream
        ? stream.write(request, canRequest: canRequest)
        : stream.write(request);
    await writing.timeout(_streamRequestTimeout);
    await _waitForContentStreamConnection(
      stream,
      contentId,
      _streamRequestTimeout - setup.elapsed,
      canWait: canRequest,
    );
  }

  Future<void> _waitForContentStreamConnection(
    ReliableStream stream,
    String contentId,
    Duration remaining, {
    bool Function()? canWait,
  }) async {
    if (stream is! ConnectionAwareReliableStream) return;
    // The write may only queue bytes behind a pending SYN. Keep transport
    // setup separate from the server's first-byte deadline, within the original
    // request budget and at most the existing 25-second manifest setup cap.
    final budget = remaining < MessagingService._streamManifestTimeout
        ? remaining
        : MessagingService._streamManifestTimeout;
    final connection = Stopwatch()..start();
    while (!stream.isConnected) {
      if (_disposed ||
          _cancelledDownloads.contains(contentId) ||
          canWait?.call() == false) {
        throw StateError('content stream cancelled during connection');
      }
      final left = budget - connection.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException('content stream connection timeout', budget);
      }
      const poll = Duration(milliseconds: 50);
      await Future<void>.delayed(left < poll ? left : poll);
    }
  }

  Future<Uint8List> _readContentManifestPrefix(
    ReliableStream stream,
    Duration timeout,
  ) async {
    final bytes = await MessagingService._readExactly(stream, 4).timeout(
      timeout,
      onTimeout: () =>
          throw TimeoutException('manifest first-byte timeout', timeout),
    );
    if (bytes == null) throw StateError('stream EOF before manifest');
    return bytes;
  }

  List<NodeId> _uniquePeers(Iterable<NodeId> peers) {
    final out = <String, NodeId>{};
    for (final peer in peers) {
      out[peer.hex] = peer;
    }
    return out.values.toList(growable: false);
  }

  List<NodeId> _orderedPullPeers(NodeId first, Iterable<NodeId> peers) {
    return _uniquePeers([first, ...peers]);
  }

  Future<(NodeId, ContentManifest)?> _raceManifestHeaders(
    Iterable<NodeId> peers,
    String cid, {
    Completer<void>? stop,
  }) {
    final candidates = _uniquePeers(peers);
    // Use the same bounded hedged selection as payload opens. Manifest
    // probes also consume native stream slots.
    return _selectContentSource<ContentManifest>(
      candidates,
      (peer, finished) => _readManifestHeader(
        peer,
        cid,
        selectionFinished: finished,
        stop: stop,
      ),
      hedgeAfter: const Duration(milliseconds: 250),
    );
  }

  Future<bool> _eligiblePullSource(NodeId peer, String contentId) async {
    if (_contentAvailability.isGoneSource(contentId, peer.hex)) return false;
    // Never ourselves. A node has no stream to itself worth opening: if we
    // held the bytes we would not be fetching them, so the probe can only
    // fail. It used to, once per retry, forever — a native stream opened and
    // aborted every ~18s against our own id, with the failure buried among
    // real ones in the log.
    if (peer.hex == await _selfHex()) return false;
    // My other device holds what I sent from it; it is not a contact and
    // never will be (see [_withSiblingsForOwnIdentity]).
    if (await _isSiblingDevice(peer)) return true;
    final contact = await _storage.getContact(peer);
    return (contact != null && contact.status == ContactStatus.accepted) ||
        _groupPullSourceAllowed(peer, contentId);
  }

  /// [peers] with my own IDENTITY replaced by my other devices, first.
  ///
  /// A file I sent from another device reaches this one as a mirrored
  /// message whose source is my identity, and every device of mine answers
  /// to that address — this one included. It is not a contact, so it was
  /// never an eligible source, and the only one left was the counterpart,
  /// who need not have downloaded it: `no live offer` on the stand for every
  /// file the sibling sent. The bytes are on a sibling; ask each by device.
  Future<List<NodeId>> _withSiblingsForOwnIdentity(List<NodeId> peers) async {
    final self = await selfIdentityHex?.call();
    if (self == null || !peers.any((p) => p.hex == self)) return peers;
    final me = await _selfHex();
    final siblings = [
      for (final device in await myOtherDevices?.call() ?? const <NodeId>[])
        if (device.hex != me && device.hex != self) device,
    ];
    return _uniquePeers([
      ...siblings,
      for (final peer in peers)
        if (peer.hex != self) peer,
    ]);
  }

  /// The subset of [peers] worth asking for [contentId].
  ///
  /// The manifest race is an optimisation over the serial loop that follows
  /// it, so it must not consider a source that loop would reject — otherwise
  /// the "cheap" parallel probe is the only place an ineligible peer, us
  /// included, still gets contacted.
  Future<List<NodeId>> _eligiblePullSources(
    Iterable<NodeId> peers,
    String contentId,
  ) async {
    final candidates = _uniquePeers(peers);
    if (candidates.isEmpty) return const [];
    final accepted = <NodeId>{};
    final ready = Completer<void>();
    var next = 0;
    var settled = 0;
    Object? lookupFailure;
    final parallel = candidates.length.clamp(1, 4);
    var workers = parallel;
    Timer? grace;
    final deadline = Timer(const Duration(seconds: 3), () {
      if (!ready.isCompleted) ready.complete();
    });
    Future<void> worker() async {
      try {
        while (!ready.isCompleted && next < candidates.length) {
          final peer = candidates[next++];
          try {
            if (await _eligiblePullSource(
                  peer,
                  contentId,
                ).timeout(const Duration(seconds: 3)) &&
                !ready.isCompleted) {
              accepted.add(peer);
              // Allow other responsive holders to join the swarm, without
              // letting an unrelated slow read gate an already eligible one.
              grace ??= Timer(const Duration(milliseconds: 150), () {
                if (!ready.isCompleted) ready.complete();
              });
            }
          } catch (error) {
            // A failed authorization read is not permission to contact it,
            // nor proof that no source remains.
            lookupFailure ??= error;
          } finally {
            settled++;
          }
        }
      } finally {
        if (--workers == 0 && !ready.isCompleted) ready.complete();
      }
    }

    for (var i = 0; i < parallel; i++) {
      unawaited(worker());
    }
    await ready.future;
    deadline.cancel();
    grace?.cancel();
    if (accepted.isEmpty) {
      if (lookupFailure != null) throw lookupFailure!;
      if (settled < candidates.length) {
        throw TimeoutException('content source authorization');
      }
    }
    return candidates.where(accepted.contains).toList(growable: false);
  }

  List<NodeId> _offerPeers({
    required NodeId preferred,
    required String contentId,
  }) {
    final out = <String, NodeId>{preferred.hex: preferred};
    final offered = _offered[contentId];
    if (offered != null) {
      for (final peer in offered.keys) {
        out[peer.hex] = peer;
      }
    }
    final offeredRef = _offeredRefs[contentId];
    if (offeredRef != null) {
      for (final peer in offeredRef.peers.values) {
        out[peer.hex] = peer;
      }
    }
    return out.values.toList(growable: false);
  }

  Future<List<NodeId>> _contentSourcePeers({
    required NodeId preferred,
    required String contentId,
    bool quickInventory = false,
  }) async {
    final out = <String, NodeId>{
      for (final peer in _offerPeers(
        preferred: preferred,
        contentId: contentId,
      ))
        peer.hex: peer,
    };
    for (final peer in await _storedContentSourcePeers(
      contentId,
      deadline: quickInventory ? _sourceInventoryDeadline(contentId) : null,
    )) {
      out[peer.hex] = peer;
    }
    return _filterGoneSources(contentId, out.values);
  }

  Duration _sourceInventoryDeadline(String contentId) =>
      (_offered[contentId]?.isNotEmpty == true ||
          _offeredRefs[contentId]?.peers.isNotEmpty == true)
      ? const Duration(milliseconds: 150)
      : const Duration(seconds: 3);

  Future<List<NodeId>> _storedContentSourcePeers(
    String contentId, {
    Duration? deadline,
  }) async {
    final budget = deadline ?? const Duration(seconds: 3);
    final storage = _storage;
    final out = <String, NodeId>{};
    try {
      if (storage is IncomingContentSourceLookup) {
        return await _storedSourceReads.read(
          contentId,
          () => (storage as IncomingContentSourceLookup)
              .incomingContentSourcePeers(contentId),
          budget,
          onClosed: () => <NodeId>[],
        );
      }
      final watch = Stopwatch()..start();
      for (final conv in await _storedSourceReads.read(
        'legacy-inventory',
        storage.loadConversations,
        budget,
        onClosed: () => <Conversation>[],
      )) {
        final remaining = budget - watch.elapsed;
        if (remaining <= Duration.zero) break;
        if (!conv.peer.canMessage) continue;
        final hasOffer =
            (await _storedSourceReads.read(
              ('legacy-history', conv.id),
              () => storage.loadMessages(conv.id),
              remaining,
              onClosed: () => <Message>[],
            )).any(
              (m) =>
                  m.direction == MessageDirection.incoming &&
                  (m.fileContentId == contentId || m.fileId == contentId),
            );
        if (hasOffer) out[conv.peer.nodeId.hex] = conv.peer.nodeId;
      }
      return out.values.toList(growable: false);
    } catch (e) {
      devLog(
        () =>
            'xVeil[content]: stored source scan failed ${contentId.substring(0, 12)}: $e',
      );
      return out.values.toList(growable: false);
    }
  }

  /// A verified response does not depend on a later FIN or final credit.
  /// Abort stalled cleanup only after the consumer has finished reading it.
  Future<void> _closeCompletedPull(ReliableStream? stream) async {
    if (stream == null) return;
    try {
      await stream.close().timeout(const Duration(seconds: 2));
    } catch (_) {
      await _MessagingContentStreamLifecycle._abort(stream);
    }
  }

  Future<List<NodeId>> _downloadSourceCandidates(
    String contentId,
    Iterable<NodeId> peers, {
    bool includeStored = true,
    bool quickInventory = false,
  }) async {
    final stored = includeStored
        ? await _storedContentSourcePeers(
            contentId,
            deadline: quickInventory
                ? _sourceInventoryDeadline(contentId)
                : null,
          )
        : const <NodeId>[];
    return _filterGoneSources(
      contentId,
      await _withSiblingsForOwnIdentity(
        _uniquePeers([
          ...peers,
          ...?_offered[contentId]?.keys,
          ...?_offeredRefs[contentId]?.peers.values,
          ...stored,
        ]),
      ),
    );
  }

  Future<List<NodeId>> _eligibleCurrentDownloadSources(
    String contentId,
    Iterable<NodeId> candidates,
  ) async {
    // Saving the request can wait for disk I/O. Include offers that arrived
    // before the durable request existed to receive their wake-up.
    final current = await _downloadSourceCandidates(
      contentId,
      candidates,
      includeStored: false,
    );
    return _eligiblePullSources(current, contentId);
  }

  Future<bool> _hasLocalDownloadCopy(String contentId) async {
    try {
      return await _storage.hasFile(contentId);
    } catch (error) {
      devLog(() => 'xVeil[content]: local download copy lookup failed: $error');
      return false;
    }
  }

  Future<bool> _pullStream(
    NodeId peer,
    String cid,
    _FetchSink? sink, {
    String? savedPath,
    Iterable<NodeId> retryPeers = const [],
  }) async {
    final opened = await _contentStreams.withPullOperation<bool>(cid, (
      retired,
    ) async {
      if (_transport is! StreamTransport) return false;
      final peers = _orderedPullPeers(peer, retryPeers);
      final sources = peers.length > 1
          ? await _eligibleStreamSources(peers, contentId: cid)
          : peers;
      if (retired.isCompleted) return false;
      final initial = await _selectContentSource<ReliableStream>(
        sources,
        (peer, finished) => _openInitialPullStream(
          peer,
          cid,
          selectionFinished: finished,
          stop: retired,
        ),
        discard: _MessagingContentStreamLifecycle._abort,
      );
      if (initial == null) return false;
      final (source, stream) = initial;
      if (retired.isCompleted) {
        await _MessagingContentStreamLifecycle._abort(stream);
        return false;
      }
      _contentStreams.runPull(() async {
        await _contentStreams.withPullOperation<bool>(
          cid,
          (retired) => _runPull(
            source,
            cid,
            sink,
            stream,
            savedPath,
            retired: retired,
            retryPeers: sources,
            probeDatagrams: sources.length == 1,
          ),
        );
      });
      return true;
    });
    return opened ?? false;
  }

  Future<(NodeId, T)?> _selectContentSource<T>(
    List<NodeId> sources,
    Future<T?> Function(NodeId, Completer<void>?) probe, {
    Future<void> Function(T)? discard,
    Duration? hedgeAfter,
  }) async {
    if (sources.isEmpty) return null;
    if (sources.length == 1) {
      final peer = sources.single;
      final result = await probe(peer, null);
      return result == null ? null : (peer, result);
    }

    // Give the preferred holder a head start, then keep at most two probes
    // in progress. Unresponsive holders must not delay every other candidate.
    final candidates = sources.iterator;
    final selected = Completer<(NodeId, T)?>();
    final finished = Completer<void>();
    Future<void> openNext() async {
      while (!finished.isCompleted && candidates.moveNext()) {
        final peer = candidates.current;
        try {
          final result = await probe(peer, finished);
          if (result == null) continue;
          if (finished.isCompleted) {
            await discard?.call(result);
            return;
          }
          finished.complete();
          selected.complete((peer, result));
        } catch (error) {
          _bulkStreamLog(() => 'xVeil[content]: source probe failed: $error');
        }
      }
    }

    final backupReady = Completer<void>();
    void startBackup() {
      if (!backupReady.isCompleted) backupReady.complete();
    }

    final hedge = Timer(hedgeAfter ?? _streamRangeHedgeAfter, startBackup);
    unawaited(
      Future.wait<void>([
        openNext().whenComplete(startBackup),
        backupReady.future.then((_) => openNext()),
      ]).then((_) {
        if (finished.isCompleted) return;
        finished.complete();
        selected.complete(null);
      }),
    );
    try {
      return await selected.future;
    } finally {
      hedge.cancel();
    }
  }

  Future<bool?> _pullStreamToCompletion(
    NodeId peer,
    String cid, {
    Iterable<NodeId> groupAlternatives = const [],
    _FetchSink? sink,
    String? savedPath,
    bool closeSinkOnFailure = true,
  }) => _contentStreams.withPullOperation<bool>(cid, (retired) async {
    final stream = await _openInitialPullStream(peer, cid, stop: retired);
    if (stream == null) return null;
    if (retired.isCompleted) {
      await _MessagingContentStreamLifecycle._abort(stream);
      return null;
    }
    return _runPull(
      peer,
      cid,
      sink,
      stream,
      savedPath,
      retired: retired,
      groupAlternatives: groupAlternatives,
      emitFailure: false,
      closeSinkOnFailure: closeSinkOnFailure,
    );
  });

  Future<bool> _pullSwarmStream(
    NodeId preferred,
    String cid,
    ContentManifest manifest,
    Iterable<NodeId> peers,
  ) async =>
      await _contentStreams.withPullOperation<bool>(cid, (retired) async {
        if (_transport is! StreamTransport) {
          return false;
        }
        if (!_streamRangeEnabled || manifest.pieceCount < 2) {
          devLog(
            () =>
                'xVeil[content]: swarm-range disabled '
                '${cid.substring(0, 12)}, using sequential stream',
          );
          return _pullStream(preferred, cid, null, retryPeers: peers);
        }
        final sources = await _eligibleStreamSources(
          _orderedPullPeers(preferred, peers),
          contentId: cid,
        );
        if (retired.isCompleted || sources.isEmpty) return false;
        if (sources.length < 2 &&
            !_explicitRangeFanout &&
            !await _hasStoredPiece(manifest)) {
          if (retired.isCompleted) return false;
          // ONE source and a FRESH download: a single whole-file stream beats the
          // range swarm — ranges pay per-stream opens + manifest rounds + a fresh
          // congestion ramp each (measured 64 MiB device A/B: sequential
          // 11.2-13.7s vs ranged p4 14-21s / p1 23-100s), and the sequential pull
          // already resumes at piece granularity on retry. The range swarm still
          // wins when it can fan out over DIFFERENT holders, and still handles a
          // PARTIALLY stored blob (it skips locally verified pieces; the
          // sequential stream would re-fetch them). An explicit
          // XVEIL_STREAM_RANGE_PARALLELISM keeps forcing the swarm path.
          devLog(
            () =>
                'xVeil[content]: swarm-range single-source '
                '${cid.substring(0, 12)}, using sequential stream',
          );
          if (await _pullStream(preferred, cid, null, retryPeers: peers)) {
            return true;
          }
          // No stream could be opened RIGHT NOW (route flap at tap time). The
          // range swarm keeps retrying opens with backoff, so fall through to it
          // instead of degrading to the datagram path.
        }
        if (retired.isCompleted) return false;
        _contentStreams.runPull(
          () => _runSwarmPullThenFallback(preferred, cid, manifest, sources),
        );
        return true;
      }) ??
      false;

  /// True if ANY piece of [manifest] is already in the blob store (a partial
  /// earlier download). Cheap for a fresh download: every lookup misses and
  /// the first stored piece short-circuits.
  Future<bool> _hasStoredPiece(ContentManifest manifest) async {
    final cid = manifest.contentId;
    for (var i = 0; i < manifest.pieceCount; i++) {
      final len = manifest.pieceLength(i);
      final existing = await _storage.readFileRange(
        cid,
        i * manifest.pieceSize,
        len,
      );
      if (existing != null && existing.length == len) return true;
    }
    return false;
  }

  /// Null means the local file is incomplete and can still use the network.
  Future<ContentDownloadResult?> _tryCompletePlainFileFromDisk(
    ContentManifest manifest,
    _FetchSink sink, {
    required bool Function() isCurrent,
  }) async {
    final read = sink.read;
    if (read == null) return null;
    for (var index = 0; index < manifest.pieceCount; index++) {
      if (!isCurrent()) break;
      final bytes = await read(
        index * manifest.pieceSize,
        manifest.pieceLength(index),
      );
      if (!isCurrent()) break;
      if (bytes == null || !manifest.verifyPiece(index, bytes)) return null;
    }
    return await _finishPlainFile(
          manifest,
          sink,
          reseed: true,
          verifiedOnDisk: true,
          stillCurrent: isCurrent,
        )
        ? ContentDownloadResult.started
        : ContentDownloadResult.noOffer;
  }

  Future<ContentDownloadResult?> _verifyPendingFileOnDisk(
    String contentId,
    _PendingFileVerification verification,
    _FetchSink sink, {
    required bool Function() isCurrent,
  }) async {
    final manifest = verification.manifest;
    if (manifest != null) {
      return _tryCompletePlainFileFromDisk(
        manifest,
        sink,
        isCurrent: isCurrent,
      );
    }

    final read = sink.read;
    if (read == null || !isCurrent()) return null;
    final tail = await read(verification.size, 1);
    if (!isCurrent() || tail == null || tail.isNotEmpty) return null;
    final ContentManifest rebuilt;
    try {
      rebuilt = await ContentManifest.fromReader(
        name: verification.name,
        size: verification.size,
        pieceSize: ContentManifest.adaptivePieceSize(verification.size),
        readRange: (offset, length) async {
          if (!isCurrent()) throw const _DownloadPreparationRetired();
          return await read(offset, length) ?? Uint8List(0);
        },
      );
    } on StateError {
      return null; // An incomplete file cannot supply all requested bytes.
    }
    if (!isCurrent() || rebuilt.contentId != contentId) return null;
    return await _finishPlainFile(
          rebuilt,
          sink,
          reseed: true,
          verifiedOnDisk: true,
          stillCurrent: isCurrent,
        )
        ? ContentDownloadResult.started
        : ContentDownloadResult.noOffer;
  }

  Future<ContentDownloadResult?> _pullSwarmStreamToFile(
    NodeId preferred,
    String cid,
    ContentManifest manifest,
    Iterable<NodeId> peers,
    _FetchSink sink,
    String savedPath,
  ) => _contentStreams.withPullOperation<ContentDownloadResult>(cid, (
    retired,
  ) async {
    bool isCurrent() => !retired.isCompleted && _ownsFetchSavePath(cid, sink);
    if (_transport is! StreamTransport ||
        !_streamRangeEnabled ||
        manifest.pieceCount < 2) {
      final local = await _tryCompletePlainFileFromDisk(
        manifest,
        sink,
        isCurrent: isCurrent,
      );
      if (local != null) return local;
      if (!isCurrent()) return ContentDownloadResult.noOffer;
      if (_transport is! StreamTransport) return null;
      devLog(
        () =>
            'xVeil[content]: swarm-range-to-file disabled '
            '${cid.substring(0, 12)}, using sequential stream',
      );
      return await _pullStream(
            preferred,
            cid,
            sink,
            savedPath: savedPath,
            retryPeers: peers,
          )
          ? ContentDownloadResult.started
          : null;
    }
    final sources = await _eligibleStreamSources(
      _orderedPullPeers(preferred, peers),
      contentId: cid,
    );
    if (!isCurrent()) return ContentDownloadResult.noOffer;
    if (sources.isEmpty) {
      return _tryCompletePlainFileFromDisk(
        manifest,
        sink,
        isCurrent: isCurrent,
      );
    }
    // A RESUME (sink.read != null) MUST take the range path even for one
    // source: only the range swarm hash-verifies pieces off disk and skips the
    // ones already written. The sequential stream would re-fetch from byte 0,
    // defeating the resume.
    final isResume = sink.read != null;
    if (sources.length < 2 && !_explicitRangeFanout && !isResume) {
      // See _pullSwarmStream: one source → sequential whole-file stream (a FRESH
      // sink download has no partially stored pieces to skip). Falls through to
      // the range swarm when no stream opens right now.
      devLog(
        () =>
            'xVeil[content]: swarm-range-to-file single-source '
            '${cid.substring(0, 12)}, using sequential stream',
      );
      if (await _pullStream(
        preferred,
        cid,
        sink,
        savedPath: savedPath,
        retryPeers: peers,
      )) {
        return ContentDownloadResult.started;
      }
    }
    if (!isCurrent()) return ContentDownloadResult.noOffer;
    _contentStreams.runPull(
      () => _runSwarmFileThenFallback(
        preferred,
        cid,
        manifest,
        sources,
        sink,
        savedPath,
      ),
    );
    return ContentDownloadResult.started;
  });

  Future<List<NodeId>> _eligibleStreamSources(
    Iterable<NodeId> peers, {
    required String contentId,
  }) async {
    return _eligiblePullSources(peers, contentId);
  }

  NodeId _offerRefPeer(
    ({_ContentManifestRef ref, Map<String, NodeId> peers}) offered, {
    required NodeId preferred,
  }) =>
      offered.peers[preferred.hex] ??
      (offered.peers.isNotEmpty ? offered.peers.values.first : preferred);

  Future<(NodeId, ContentManifest)?> _fetchManifestFromRef(
    NodeId preferred,
    String cid,
    _ContentManifestRef ref,
    Iterable<NodeId> peers, {
    Completer<void>? stop,
  }) async {
    final sources = await _eligibleStreamSources(
      _orderedPullPeers(preferred, peers),
      contentId: cid,
    );
    if (stop?.isCompleted == true) return null;
    final discovered = await _selectContentSource<ContentManifest>(
      sources,
      (peer, finished) => _readManifestHeader(
        peer,
        cid,
        ref: ref,
        selectionFinished: finished,
        stop: stop,
      ),
    );
    if (stop?.isCompleted == true) return null;
    if (discovered != null) {
      _rememberOfferedManifest(discovered.$1, discovered.$2);
    }
    return discovered;
  }

  Future<(NodeId, ContentManifest)?> _fetchManifestFromStream(
    NodeId preferred,
    String cid,
    Iterable<NodeId> peers,
  ) async {
    final sources = await _eligibleStreamSources(
      _orderedPullPeers(preferred, peers),
      contentId: cid,
    );
    // Race the first few, then fall back to one at a time.
    //
    // Asking each holder in turn and waiting it out costs the full first-byte
    // bound per dead one — up to 8 s, measured at 2.6 s on a live transfer
    // where the announcing device could not serve and the next one could. That
    // wait is pure latency: the answer was one hop away the whole time.
    //
    // Bounded on purpose. Racing EVERY candidate is what the sibling path does,
    // but a probe opens a stream, and the comment on `_readManifestHeader` is
    // explicit that one can perturb the shared onion driver — so the fan-out
    // stays small and the long tail stays sequential.
    final fanned = sources.take(_manifestProbeFanout);
    final raced = await _raceManifestHeaders(fanned, cid);
    if (raced != null) {
      _rememberOfferedManifest(raced.$1, raced.$2);
      return raced;
    }
    for (final peer in sources.skip(_manifestProbeFanout)) {
      final m = await _readManifestHeader(peer, cid);
      if (m == null) continue;
      _rememberOfferedManifest(peer, m);
      return (peer, m);
    }
    return null;
  }

  /// How many holders a manifest probe asks at once before going one by one.
  ///
  /// Small: each one opens a stream, and the win is already taken by the second
  /// candidate — a dead first holder is the case this exists for, not a swarm.
  static const _manifestProbeFanout = 3;

  Future<ContentManifest?> _readManifestHeader(
    NodeId peer,
    String cid, {
    _ContentManifestRef? ref,
    Completer<void>? selectionFinished,
    Completer<void>? stop,
    bool legacy = false,
    bool anonymousOnly = false,
    bool allowRouteRetry = true,
  }) async {
    final opened = await _openInitialPullStream(
      peer,
      cid,
      selectionFinished: selectionFinished,
      stop: stop,
      anonymousOnly: anonymousOnly,
    );
    if (opened == null) return null;
    ReliableStream stream = opened;
    var reading = true;
    if (selectionFinished != null || stop != null) {
      unawaited(
        Future.any<void>([
          if (selectionFinished != null) selectionFinished.future,
          if (stop != null) stop.future,
        ]).then((_) async {
          if (reading) await _MessagingContentStreamLifecycle._abort(opened);
        }),
      );
    }
    var gracefulClose = false;
    var retryLegacy = false;
    var retryAnonymously = false;
    var retryDirect = false;
    try {
      // A ref gives us the EOF offset, so its probe only needs a manifest.
      // When the size is unknown, request one byte to avoid a whole-file serve.
      final req = ref == null
          ? _streamRequest(cid, peer: peer, length: 1, legacy: legacy)
          : _streamRequest(cid, peer: peer, offset: ref.size, legacy: legacy);
      // A reference can arrive over Nostr before the direct session.
      // Only retire a pending handshake, never an established stream.
      // The next open checks P2P consent again and may still fall back.
      final watchRoute =
          allowRouteRetry &&
          ref != null &&
          !opened.direct &&
          !anonymousOnly &&
          !_anonymous &&
          _p2pStreamsEnabled &&
          _transport is P2PStreamTransport;
      final route = Completer<void>();
      final finished = Completer<void>();
      var permitted = false;
      if (watchRoute) {
        (_pendingManifestRoutes[peer] ??= {}).add(route);
        unawaited(
          route.future.then((_) async {
            if (finished.isCompleted) return;
            try {
              permitted = await _directPullAllowed(
                peer,
                finished.future,
                _streamRequestTimeout,
              );
            } catch (_) {
              // Keep the existing path if the policy cannot be read.
            }
          }),
        );
      }
      try {
        await _writeContentStreamRequest(
          stream,
          req,
          cid,
          canRequest: () {
            if (selectionFinished?.isCompleted == true ||
                stop?.isCompleted == true) {
              return false;
            }
            if (permitted && !opened.isConnected) {
              retryDirect = true;
              return false;
            }
            return true;
          },
        );
      } finally {
        finished.complete();
        final pending = _pendingManifestRoutes[peer];
        if (pending != null && pending.remove(route) && pending.isEmpty) {
          _pendingManifestRoutes.remove(peer);
        }
      }
      // Bound a connected source's silence independently of route/handshake
      // setup. A timeout does not establish that the source refused service.
      final firstByteTimeout =
          (ref == null || opened.direct) &&
              streamManifestFirstByteTimeout <
                  MessagingService._streamManifestTimeout
          ? streamManifestFirstByteTimeout
          : MessagingService._streamManifestTimeout;
      final lenB = await _readContentManifestPrefix(stream, firstByteTimeout);
      final header = _contentStreamHeader(peer, stream, req, lenB);
      stream = header.stream;
      final mfLen = header.length;
      if (mfLen <= 0 || mfLen > (1 << 20)) {
        throw StateError('bad stream manifest len');
      }
      final mfBytes = await MessagingService._readExactly(
        stream,
        mfLen,
      ).timeout(MessagingService._streamManifestTimeout);
      if (mfBytes == null) throw StateError('stream manifest truncated');
      final m = ContentManifest.fromJson(
        jsonDecode(utf8.decode(mfBytes)) as Map<String, dynamic>,
      );
      if (m == null || m.contentId != cid) {
        throw StateError('stream manifest does not bind requested content');
      }
      if (ref != null && (m.name != ref.name || m.size != ref.size)) {
        throw StateError('stream manifest does not bind advertised ref');
      }
      if (ref == null && m.size > 0) {
        final probe = await MessagingService._readExactly(stream, 1).timeout(
          MessagingService._streamManifestTimeout,
          onTimeout: () => null,
        );
        if (probe == null) {
          // The probe timed out, so that read is still outstanding down in the
          // native stream — `onTimeout` answers this function, it does not
          // stop the read. Returning through the graceful close below left it
          // running with nothing to end it (report27 X38). The manifest is
          // still worth returning; what changes is that this stream is torn
          // down rather than parted with politely.
          devLog(
            () =>
                'xVeil[content]: manifest stream-probe timed out after the '
                'manifest ${cid.substring(0, 12)} <- ${peer.short}',
          );
          return m;
        }
      }
      devLog(
        () =>
            'xVeil[content]: manifest stream-${ref == null ? 'probed' : 'resolved'} '
            '${cid.substring(0, 12)} pieces=${m.pieceCount} '
            'piece_size=${m.pieceSize} <- ${peer.short}',
      );
      gracefulClose = true;
      return m;
    } catch (e) {
      retryLegacy = e is _LegacyContentStream && !legacy;
      retryAnonymously =
          opened.direct && (e is TimeoutException || e is _DirectPullDenied);
      if (!retryLegacy &&
          !retryDirect &&
          selectionFinished?.isCompleted != true) {
        devLog(
          () =>
              'xVeil[content]: manifest stream-probe failed '
              '${cid.substring(0, 12)} <- ${peer.short}: $e',
        );
      }
    } finally {
      reading = false;
      try {
        if (gracefulClose) {
          await _closeCompletedPull(stream);
        } else {
          await stream.abort();
        }
      } catch (_) {}
    }
    if ((!retryLegacy && !retryAnonymously && !retryDirect) ||
        stop?.isCompleted == true ||
        selectionFinished?.isCompleted == true) {
      return null;
    }
    return _readManifestHeader(
      peer,
      cid,
      ref: ref,
      selectionFinished: selectionFinished,
      stop: stop,
      legacy: legacy || retryLegacy,
      anonymousOnly: anonymousOnly || retryAnonymously,
      allowRouteRetry: allowRouteRetry && !retryDirect,
    );
  }

  void _rememberOfferedManifest(NodeId peer, ContentManifest manifest) {
    _contentAvailability.rememberManifest(peer, manifest);
  }

  Future<ContentDownloadResult> _beginDownloadWithManifest(
    NodeId peer,
    String cid,
    ContentManifest manifest,
    _FetchSink? sink,
    String? savedPath, {
    Iterable<NodeId>? retryPeers,
    bool Function()? stillCurrent,
  }) async {
    retryPeers ??= await _contentSourcePeers(preferred: peer, contentId: cid);
    if (stillCurrent?.call() == false) return ContentDownloadResult.noOffer;
    if (sink != null) {
      if (_plainFileStream) {
        final result = await _pullSwarmStreamToFile(
          peer,
          cid,
          manifest,
          retryPeers,
          sink,
          savedPath ?? cid,
        );
        if (result != null) return result;
      }
    } else {
      if (await _pullSwarmStream(peer, cid, manifest, retryPeers) ||
          (stillCurrent?.call() != false &&
              await _pullStream(peer, cid, null, retryPeers: retryPeers))) {
        return ContentDownloadResult.started;
      }
    }
    final current =
        stillCurrent?.call() != false &&
        (sink == null || _ownsFetchSavePath(cid, sink));
    await _beginFetch(peer, manifest, sink: sink, stillCurrent: stillCurrent);
    return current
        ? ContentDownloadResult.started
        : ContentDownloadResult.noOffer;
  }

  Future<ContentDownloadResult?> _beginFetchFromManifestRef(
    NodeId peer,
    String cid,
    _ContentManifestRef ref,
    _FetchSink? sink,
    String? savedPath, {
    bool Function()? stillCurrent,
    Completer<void>? stop,
  }) async {
    final offeredRef = _offeredRefs[cid];
    final sources = _uniquePeers([
      peer,
      if (offeredRef != null) ...offeredRef.peers.values,
      ...await _storedContentSourcePeers(cid),
    ]);
    if (stillCurrent?.call() == false) return null;
    if (await _pipelinedPullToFile(peer, cid, sink, savedPath, sources)) {
      return ContentDownloadResult.started;
    }
    final discovered = await _fetchManifestFromRef(
      peer,
      cid,
      ref,
      sources,
      stop: stop,
    );
    if (discovered == null || stillCurrent?.call() == false) return null;
    final (holder, manifest) = discovered;
    return _beginDownloadWithManifest(
      holder,
      cid,
      manifest,
      sink,
      savedPath,
      stillCurrent: stillCurrent,
    );
  }

  Future<ContentDownloadResult?> _beginFetchFromStreamManifest(
    NodeId peer,
    String cid,
    _FetchSink? sink, {
    String? savedPath,
    Iterable<NodeId> peers = const [],
  }) async {
    if (await _pipelinedPullToFile(peer, cid, sink, savedPath, peers)) {
      return ContentDownloadResult.started;
    }
    final discovered = await _fetchManifestFromStream(peer, cid, peers);
    if (discovered == null) return null;
    final (holder, manifest) = discovered;
    return _beginDownloadWithManifest(holder, cid, manifest, sink, savedPath);
  }

  /// PIPELINE: a plain-file download that would use ONE sequential stream
  /// anyway skips the standalone manifest probe (open + request + manifest +
  /// close ≈ two serialized onion RTTs before any payload) and goes straight
  /// to the pull stream — the serve path sends the manifest as the stream
  /// header, and that manifest self-authenticates against the requested
  /// contentId ([ContentManifest.isSelfConsistent] re-derives the id), so the
  /// probe adds no verification the pull itself lacks. Applies only when the
  /// swarm cannot be used anyway (range disabled) or would not be chosen
  /// (a fresh save from one accepted holder, without explicit fanout).
  /// A readable destination can contain already verified pieces. Probe its
  /// manifest first when range pulls can skip those pieces.
  Future<bool> _pipelinedPullToFile(
    NodeId peer,
    String cid,
    _FetchSink? sink,
    String? savedPath,
    Iterable<NodeId> peers,
  ) async {
    if (sink == null ||
        !_plainFileStream ||
        (_streamRangeEnabled && sink.read != null) ||
        _explicitRangeFanout ||
        _transport is! StreamTransport) {
      return false;
    }
    final streamSources = await _eligibleStreamSources(
      _orderedPullPeers(peer, peers),
      contentId: cid,
    );
    if (streamSources.isEmpty) return false;
    if (_streamRangeEnabled && streamSources.length > 1) return false;
    if (!await _pullStream(
      streamSources.first,
      cid,
      sink,
      savedPath: savedPath,
      retryPeers: streamSources,
    )) {
      return false; // no stream right now → probing path retries with backoff
    }
    devLog(
      () =>
          'xVeil[content]: manifest+data pipelined '
          '${cid.substring(0, 12)} -> ${streamSources.first.short} '
          '(sequential pull, probe round skipped)',
    );
    return true;
  }

  Future<void> _resumePendingFromManifestRef(
    NodeId peer,
    String cid,
    _ContentManifestRef ref,
  ) async {
    final pending = _contentAvailability.pendingDownload(cid);
    if (pending == null || !await _eligiblePullSource(peer, cid)) return;
    final manifest = await _readManifestHeader(
      peer,
      cid,
      ref: ref,
      selectionFinished: pending.retired,
    );
    if (manifest == null || pending.retired.isCompleted || _disposed) return;
    _rememberOfferedManifest(peer, manifest);
    final sink = _contentAvailability.takePending(cid);
    devLog(
      () =>
          'xVeil[content]: manifest ref resolved for '
          '${cid.substring(0, 12)} — resuming the parked download',
    );
    await _beginDownloadWithManifest(
      peer,
      cid,
      manifest,
      sink,
      _fetchSavePath[cid]?.path,
    );
  }

  Future<bool> _tryDatagramFallback(
    NodeId preferred,
    List<NodeId> peers,
    ContentManifest manifest,
    bool Function() isCurrent, {
    _FetchSink? sink,
    int verifiedPrefix = 0,
  }) async {
    // All-piece requests put work on both clients. Keep this recovery path
    // within the regular inbound attachment size bound.
    if (!_contentFetching.fitsDatagrams(manifest, verifiedPrefix) ||
        !isCurrent()) {
      return false;
    }
    final cid = manifest.contentId;
    for (final peer in _downloadResume.orderDatagramSources(cid, peers)) {
      final offers = _offered[cid];
      final offer =
          offers?[peer] ??
          ((offers?.isNotEmpty != true && peer == preferred) ? manifest : null);
      if (offer == null) continue;
      // A linked browser has no native stream or direct contact record.
      final contact = await _storage.getContact(peer);
      if (!isCurrent()) return false;
      if (contact?.status != ContactStatus.accepted &&
          !(_datagramOnlyHolders[offer] == peer &&
              _groupPullSourceAllowed(peer, cid) &&
              await _isSiblingDevice(peer))) {
        continue;
      }
      final allowed = await _eligiblePullSource(peer, cid);
      if (!isCurrent()) return false;
      if (!allowed) continue;
      await _beginFetch(
        peer,
        offer,
        sink: sink,
        idleTimeout: _streamPayloadIdleTimeout,
        verifiedPrefix: verifiedPrefix,
        stillCurrent: isCurrent,
      );
      return true;
    }
    return false;
  }

  Future<void> _writeDownloadedPiece(
    ContentManifest manifest,
    int index,
    Uint8List piece,
    _FetchSink? sink,
  ) async {
    final timer = _fileActivity.startWork();
    try {
      if (sink == null) {
        await _storage.storeVerifiedFilePiece(manifest, index, piece);
      } else {
        await sink.write(index * manifest.pieceSize, piece);
      }
    } catch (error, stack) {
      Error.throwWithStackTrace(_DownloadPieceWriteFailure(error), stack);
    } finally {
      _fileActivity.finishWork(FileTransferWork.destinationWrite, timer);
    }
  }

  void _reportPiecePullFailure(
    String contentId,
    _DownloadPieceWriteFailure? writeFailure, {
    _FetchSink? sink,
  }) {
    if (writeFailure?.cause case FileSystemException error when sink != null) {
      _downloadResume.reportDestinationWriteDenied(
        contentId,
        error,
        path: _fetchSavePath[contentId]?.path,
      );
    }
    _reportContentDownloadFailure(
      contentId,
      sourceFailure: writeFailure == null,
    );
  }

  Future<void> _runSwarmPullThenFallback(
    NodeId preferred,
    String cid,
    ContentManifest manifest,
    List<NodeId> peers,
  ) async {
    await _contentStreams.withPullOperation<void>(cid, (retired) async {
      bool current() =>
          !retired.isCompleted &&
          !_disposed &&
          !_cancelledDownloads.contains(cid);
      try {
        if (await _pullSwarmPiecesToCompletion(peers, manifest) || !current()) {
          return;
        }
        if (await _storage.hasFile(cid) || !current()) return;
        devLog(
          () =>
              'xVeil[content]: swarm-range failed ${cid.substring(0, 12)}, '
              'falling back to sequential stream',
        );
        final fallbackPeers = _orderedPullPeers(preferred, [
          ...peers,
          ...await _contentSourcePeers(preferred: preferred, contentId: cid),
        ]);
        if (!current()) return;
        for (final peer in fallbackPeers) {
          final contact = await _storage.getContact(peer);
          if (!current()) return;
          if (contact == null || contact.status != ContactStatus.accepted) {
            continue;
          }
          final ok = await _pullStreamToCompletion(peer, cid);
          if (ok == true || !current()) return;
          if (await _storage.hasFile(cid) || !current()) return;
        }
        final ok = await _pullStreamToCompletion(preferred, cid);
        if (ok == true || !current()) return;
        if (await _storage.hasFile(cid) || !current()) return;
        if (await _tryDatagramFallback(
              preferred,
              fallbackPeers,
              manifest,
              current,
            ) ||
            !current()) {
          return;
        }
        _reportContentDownloadFailure(cid);
      } on _DownloadPieceWriteFailure catch (failure) {
        if (current()) _reportPiecePullFailure(cid, failure);
      }
    });
  }

  Future<void> _runSwarmFileThenFallback(
    NodeId preferred,
    String cid,
    ContentManifest manifest,
    List<NodeId> peers,
    _FetchSink sink,
    String savedPath,
  ) async {
    await _contentStreams.withPullOperation<void>(cid, (retired) async {
      bool current() => !retired.isCompleted && _ownsFetchSavePath(cid, sink);
      var ok = false;
      _DownloadPieceWriteFailure? writeFailure;
      _pullStarted(cid);
      try {
        ok = await _pullSwarmPiecesToCompletion(peers, manifest, sink: sink);
        if (ok || !current()) return;
        devLog(
          () =>
              'xVeil[content]: swarm-range-to-file failed '
              '${cid.substring(0, 12)}, falling back to sequential stream',
        );
        final fallbackPeers = _orderedPullPeers(preferred, [
          ...peers,
          ...await _contentSourcePeers(preferred: preferred, contentId: cid),
        ]);
        if (!current()) return;
        for (final peer in fallbackPeers) {
          final contact = await _storage.getContact(peer);
          if (!current()) return;
          if (contact == null || contact.status != ContactStatus.accepted) {
            continue;
          }
          ok =
              await _pullStreamToCompletion(
                peer,
                cid,
                sink: sink,
                savedPath: savedPath,
                closeSinkOnFailure: false,
              ) ==
              true;
          if (ok || !current()) return;
        }
        // A registered datagram fetch now owns the sink and will finalize it.
        ok = await _tryDatagramFallback(
          preferred,
          fallbackPeers,
          manifest,
          current,
          sink: sink,
        );
      } on _DownloadPieceWriteFailure catch (failure) {
        writeFailure = failure;
      } finally {
        if (!ok) {
          try {
            await sink.close();
          } catch (_) {}
          if (current()) {
            _reportPiecePullFailure(cid, writeFailure, sink: sink);
          }
          _forgetFetchSavePath(cid, owner: sink.saveOwner);
        }
        _pullEnded(cid);
      }
    });
  }

  Future<bool> _pullSwarmPiecesToCompletion(
    Iterable<NodeId> peers,
    ContentManifest manifest, {
    _FetchSink? sink,
  }) async =>
      await _contentStreams.withPullOperation<bool>(manifest.contentId, (
        retired,
      ) async {
        _pullStarted(manifest.contentId);
        try {
          return await _pullSwarmPiecesToCompletionInner(
            peers,
            manifest,
            retired: retired,
            sink: sink,
          );
        } finally {
          _pullEnded(manifest.contentId);
        }
      }) ??
      false;

  Future<bool> _pullSwarmPiecesToCompletionInner(
    Iterable<NodeId> peers,
    ContentManifest manifest, {
    required Completer<void> retired,
    _FetchSink? sink,
  }) async {
    final cid = manifest.contentId;
    bool isCurrent() =>
        !_disposed &&
        !retired.isCompleted &&
        !_cancelledDownloads.contains(cid) &&
        (sink == null || _ownsFetchSavePath(cid, sink));
    if (!isCurrent()) return false;
    unawaited(_persistManifestIfPending(manifest));
    if (_transport is! StreamTransport ||
        !_streamRangeEnabled ||
        manifest.pieceCount < 2) {
      return false;
    }
    final initialPeers = peers.toList(growable: false);
    final sourceMap = <String, NodeId>{};

    Future<int> refreshSources() async {
      final before = sourceMap.length;
      final offered = _offered[cid];
      final accepted = await _eligibleStreamSources([
        ...initialPeers,
        if (offered != null) ...offered.keys,
        ...await _storedContentSourcePeers(cid),
      ], contentId: cid);
      for (final peer in accepted) {
        sourceMap[peer.hex] = peer;
      }
      final added = sourceMap.length - before;
      if (added > 0 && before > 0) {
        devLog(
          () =>
              'xVeil[content]: swarm-range sources refreshed '
              '${cid.substring(0, 12)} +$added -> ${sourceMap.length}',
        );
      }
      return added;
    }

    await refreshSources();
    if (!isCurrent() || sourceMap.isEmpty) return false;
    List<NodeId> sourceList() => sourceMap.values.toList(growable: false);

    final pending = <int>[];
    final completed = <int>{};
    var completedBytes = 0;
    // A RESUME reopen of a plain file provides a reader; read each piece back
    // off disk and hash-verify it (mirror of the encrypted-tier skip below), so
    // a restart re-pulls only the MISSING pieces instead of the whole file. A
    // fresh download / encrypted tier: sink.read is null → nothing to skip.
    final sinkRead = sink?.read;
    for (var i = 0; i < manifest.pieceCount; i++) {
      final len = manifest.pieceLength(i);
      final Uint8List? existing;
      if (sink == null) {
        existing = await _storage.readFileRange(
          cid,
          i * manifest.pieceSize,
          len,
        );
      } else if (sinkRead != null) {
        existing = await sinkRead(i * manifest.pieceSize, len);
      } else {
        existing = null;
      }
      if (!isCurrent()) return false;
      if (existing != null &&
          existing.length == len &&
          manifest.verifyPiece(i, existing)) {
        completed.add(i);
        completedBytes += len;
      } else {
        pending.add(i);
      }
    }

    if (pending.isEmpty) {
      if (sink != null) {
        return _finishPlainFile(
          manifest,
          sink,
          reseed: true,
          verifiedOnDisk: true,
          stillCurrent: isCurrent,
        );
      }
      if (!await _storage.hasFile(cid) || !isCurrent()) return false;
      if (!await _finishReceived(
        sourceList().first,
        manifest,
        null,
        verifiedSources: const <NodeId>[],
        stillCurrent: isCurrent,
      )) {
        return false;
      }
      return true;
    }

    final workerCount = pending.length < _streamRangeParallelism
        ? pending.length
        : _streamRangeParallelism;
    final attempts = List<int>.filled(manifest.pieceCount, 0);
    int maxAttemptsPerPiece() {
      final sourceCount = sourceMap.length;
      final minAttemptsPerPiece = sourceCount < 3 ? 3 : sourceCount;
      return _streamPullMaxAttempts < minAttemptsPerPiece
          ? minAttemptsPerPiece
          : _streamPullMaxAttempts;
    }

    var failed = false;
    _DownloadPieceWriteFailure? writeFailure;
    NodeId? completionPeer;
    ContentManifest? completionManifest;
    final resumed = completed.isNotEmpty;
    final verifiedSources = <String, NodeId>{};
    final activeTasks = <_ActiveRangeTask>{};
    Future<void> sinkWriteTail = Future<void>.value();

    Future<void> commitPiece(int index, Uint8List piece) async {
      if (!isCurrent() || writeFailure != null) {
        throw const _DownloadPreparationRetired();
      }
      try {
        await _writeDownloadedPiece(manifest, index, piece, sink);
      } on _DownloadPieceWriteFailure catch (failure) {
        if (isCurrent() && writeFailure == null) {
          writeFailure = failure;
          failed = true;
          // Other ranges share the same destination.
          for (final task in activeTasks) {
            task.finish();
          }
        }
        rethrow;
      }
    }

    Future<void> writePiece(int index, Uint8List piece) {
      if (sink == null) return commitPiece(index, piece);
      final next = sinkWriteTail.then((_) => commitPiece(index, piece));
      // The UI/soak callers use one RandomAccessFile with setPosition+write.
      // Serialize those writes here so parallel network pulls do not race the
      // file cursor.
      sinkWriteTail = next.catchError((_) {});
      return next;
    }

    var adaptiveRangeTargetBytes = _streamRangeTargetBytes;
    var successfulBytesSinceRangeGrow = 0;
    const rangeGrowAfterBytes = 8 * 1024 * 1024;
    // Keep the production default conservative (p8), but make explicit
    // speed-test overrides literal. Otherwise a requested
    // `XVEIL_STREAM_RANGE_PARALLELISM=12` silently starts at p8 and never
    // exceeds p10, which hides whether the native route/circuit fixes can
    // actually sustain higher fanout.
    final explicitRangeFanout = _streamRangeParallelismDartDefine > 0;
    final maxAdaptiveWorkerLimit = explicitRangeFanout
        ? workerCount
        : (workerCount < MessagingService._defaultStreamRangeParallelism + 2
              ? workerCount
              : MessagingService._defaultStreamRangeParallelism + 2);
    var adaptiveWorkerLimit = explicitRangeFanout
        ? workerCount
        : (workerCount < MessagingService._defaultStreamRangeParallelism
              ? workerCount
              : MessagingService._defaultStreamRangeParallelism);
    var activeRangeWorkers = 0;
    var successfulBytesSinceFanoutGrow = 0;
    var consecutiveRangeFailures = 0;
    const fanoutGrowAfterBytes = 16 * 1024 * 1024;
    Future<void> rangeOpenTail = Future<void>.value();

    Future<void> paceRangeStreamOpen() {
      final previous = rangeOpenTail;
      final gate = Completer<void>();
      rangeOpenTail = gate.future;
      return previous.catchError((_) {}).then((_) async {
        if (MessagingService._streamRangeOpenPace > Duration.zero) {
          await Future<void>.delayed(MessagingService._streamRangeOpenPace);
        }
        gate.complete();
      });
    }

    final beforeStreamOpen =
        MessagingService._streamRangeOpenPace > Duration.zero
        ? paceRangeStreamOpen
        : null;

    void noteRangeFailure(List<int> pieces) {
      successfulBytesSinceRangeGrow = 0;
      successfulBytesSinceFanoutGrow = 0;
      consecutiveRangeFailures++;
      if (adaptiveWorkerLimit > 1 &&
          (adaptiveWorkerLimit >
                  MessagingService._defaultStreamRangeParallelism ||
              consecutiveRangeFailures >= 3)) {
        final previousLimit = adaptiveWorkerLimit;
        adaptiveWorkerLimit--;
        consecutiveRangeFailures = 0;
        devLog(
          () =>
              'xVeil[content]: swarm-range adapt fanout '
              '${cid.substring(0, 12)} workers=$previousLimit'
              '->$adaptiveWorkerLimit after failure '
              'failed_pieces=${pieces.length}',
        );
      }
      final minTarget = manifest.pieceSize < _streamRangeTargetBytes
          ? manifest.pieceSize
          : _streamRangeTargetBytes;
      if (adaptiveRangeTargetBytes <= minTarget) return;
      final previous = adaptiveRangeTargetBytes;
      var next = adaptiveRangeTargetBytes ~/ 2;
      if (next < minTarget) next = minTarget;
      adaptiveRangeTargetBytes = next;
      devLog(
        () =>
            'xVeil[content]: swarm-range adapt shrink '
            '${cid.substring(0, 12)} target_bytes=$previous'
            '->$adaptiveRangeTargetBytes failed_pieces=${pieces.length}',
      );
    }

    void noteRangeSuccess(int bytes) {
      consecutiveRangeFailures = 0;
      if (adaptiveWorkerLimit < maxAdaptiveWorkerLimit) {
        successfulBytesSinceFanoutGrow += bytes;
        if (successfulBytesSinceFanoutGrow >= fanoutGrowAfterBytes) {
          final previousLimit = adaptiveWorkerLimit;
          adaptiveWorkerLimit++;
          successfulBytesSinceFanoutGrow = 0;
          devLog(
            () =>
                'xVeil[content]: swarm-range adapt fanout '
                '${cid.substring(0, 12)} workers=$previousLimit'
                '->$adaptiveWorkerLimit after ${fanoutGrowAfterBytes}B ok',
          );
        }
      }
      if (adaptiveRangeTargetBytes >= _streamRangeTargetBytes) return;
      successfulBytesSinceRangeGrow += bytes;
      if (successfulBytesSinceRangeGrow < rangeGrowAfterBytes) return;
      final previous = adaptiveRangeTargetBytes;
      var next = adaptiveRangeTargetBytes * 2;
      if (next > _streamRangeTargetBytes) next = _streamRangeTargetBytes;
      adaptiveRangeTargetBytes = next;
      successfulBytesSinceRangeGrow = 0;
      devLog(
        () =>
            'xVeil[content]: swarm-range adapt grow '
            '${cid.substring(0, 12)} target_bytes=$previous'
            '->$adaptiveRangeTargetBytes',
      );
    }

    ({List<int> pieces, NodeId peer, int bytes})? takeRange() {
      if (!isCurrent() || failed || pending.isEmpty) {
        return null;
      }
      final sources = sourceList();
      if (sources.isEmpty) {
        failed = true;
        return null;
      }
      final first = pending.removeAt(0);
      final firstAttempt = attempts[first];
      if (firstAttempt >= maxAttemptsPerPiece()) {
        failed = true;
        return null;
      }
      final pieces = <int>[first];
      var rangeBytes = manifest.pieceLength(first);
      var nextPiece = first + 1;
      while (nextPiece < manifest.pieceCount) {
        final pendingIndex = pending.indexOf(nextPiece);
        if (pendingIndex < 0) break;
        final nextLen = manifest.pieceLength(nextPiece);
        if (pieces.isNotEmpty &&
            rangeBytes + nextLen > adaptiveRangeTargetBytes) {
          break;
        }
        if (attempts[nextPiece] >= maxAttemptsPerPiece()) {
          failed = true;
          return null;
        }
        pending.removeAt(pendingIndex);
        pieces.add(nextPiece);
        rangeBytes += nextLen;
        nextPiece++;
      }
      for (final piece in pieces) {
        attempts[piece]++;
      }
      return (
        pieces: List<int>.unmodifiable(pieces),
        peer: sources[(first + firstAttempt) % sources.length],
        bytes: rangeBytes,
      );
    }

    Future<void> requeueAll(List<int> pieces) async {
      await refreshSources();
      for (final piece in pieces) {
        if (attempts[piece] >= maxAttemptsPerPiece()) {
          failed = true;
          return;
        }
      }
      for (final piece in pieces) {
        if (!completed.contains(piece)) {
          pending.add(piece);
        }
      }
    }

    // Progress on a different range can justify early abandonment. The
    // original and hedge of one range share a task: until one verifies its
    // bytes, progress on either copy must not reset the other.
    var swarmPayloadTick = 0;
    int otherRangeTick(_ActiveRangeTask task) =>
        swarmPayloadTick - task.payloadTicks;

    unawaited(retired.future.then((_) {
      for (final task in activeTasks) {
        task.finish();
      }
    }));
    var activeHedges = 0;

    final sinceProgress = Stopwatch();
    var lastDisplayedBytes = 0;
    void emitProgress() {
      if (!isCurrent() || _contentProgress.isClosed || manifest.size <= 0) {
        return;
      }
      var receivedBytes = completedBytes;
      for (final task in activeTasks) {
        if (!task.isFinished && task.receivedBytes > task.savedBytes) {
          receivedBytes += task.receivedBytes - task.savedBytes;
        }
      }
      // Only successful finalization can report full completion.
      final displayBytes = receivedBytes.clamp(0, manifest.size - 1);
      if (displayBytes <= lastDisplayedBytes) return;
      if (lastDisplayedBytes > 0 &&
          displayBytes - lastDisplayedBytes < 1024 * 1024 &&
          sinceProgress.elapsed < const Duration(seconds: 1)) {
        return;
      }
      _contentProgress.add((
        contentId: cid,
        done: displayBytes,
        total: manifest.size,
      ));
      lastDisplayedBytes = displayBytes;
      sinceProgress
        ..reset()
        ..start();
    }

    _fileActivity.begin();
    emitProgress();

    void notePayloadChunk(_ActiveRangeTask task, int received) {
      if (task.isFinished) return;
      swarmPayloadTick++;
      task.payloadTicks++;
      // The hedge and original receive overlapping prefixes of the same range.
      if (received <= task.receivedBytes) return;
      _fileActivity.received(received - task.receivedBytes);
      task.receivedBytes = received;
      emitProgress();
    }

    final pieceWrites = <int, Future<void>>{};
    Future<void> publishRangePiece(
      _ActiveRangeTask task,
      NodeId peer,
      ContentManifest servedManifest,
      int index,
      Uint8List piece,
    ) {
      if (!isCurrent() || task.isFinished) {
        throw const _DownloadPreparationRetired();
      }
      if (completed.contains(index)) return Future.value();
      // The hedge and original may verify the same piece. Join the write
      // already in progress, and publish its accounting only after it commits.
      return pieceWrites.putIfAbsent(
        index,
        () => Future<void>.sync(() => writePiece(index, piece))
            .then((_) {
              if (!isCurrent()) return;
              completed.add(index);
              completedBytes += piece.length;
              task.savedBytes += piece.length;
              task.lastChunk.reset();
              completionPeer = peer;
              completionManifest = servedManifest;
              verifiedSources[peer.hex] = peer;
              _downloadResume.noteSavedProgress(cid);
              emitProgress();
            })
            .whenComplete(() {
              pieceWrites.remove(index);
            }),
      );
    }

    _ActiveRangeTask? takeHedge() {
      if (activeHedges >= MessagingService._maxStreamRangeHedges) return null;
      _ActiveRangeTask? best;
      for (final task in activeTasks) {
        if (task.hedge != null || task.isFinished) continue;
        if (task.lastChunk.elapsed < _streamRangeHedgeAfter) continue;
        // An in-flight disk write pauses reads on this stream.
        if (task.pieces.any(pieceWrites.containsKey)) continue;
        if (best == null || task.lastChunk.elapsed > best.lastChunk.elapsed) {
          best = task;
        }
      }
      return best;
    }

    Future<void> runHedge(_ActiveRangeTask hedge) async {
      final pieces = hedge.pieces
          .where((piece) => !completed.contains(piece))
          .toList(growable: false);
      if (pieces.isEmpty) return;
      final skippedBytes =
          (pieces.first - hedge.pieces.first) * manifest.pieceSize;
      activeHedges++;
      activeRangeWorkers++;
      var hedgeBytes = 0;
      for (final piece in pieces) {
        hedgeBytes += manifest.pieceLength(piece);
      }
      devLog(
        () =>
            'xVeil[content]: swarm-range hedge ${cid.substring(0, 12)} '
            'p${pieces.first}..${pieces.last} '
            'silent=${hedge.lastChunk.elapsed.inMilliseconds}ms',
      );
      try {
        var peer = hedge.peer;
        for (final source in sourceList()) {
          if (source != hedge.peer && await _eligiblePullSource(source, cid)) {
            peer = source;
            break;
          }
        }
        if (!isCurrent() || hedge.isFinished) return;
        final pulled = await _pullPieceRangeToStorage(
          peer,
          manifest,
          pieces,
          task: hedge,
          onVerifiedPiece: (receivedManifest, index, piece) =>
              publishRangePiece(hedge, peer, receivedManifest, index, piece),
          beforeStreamOpen: beforeStreamOpen,
          otherRangeTick: () => otherRangeTick(hedge),
          onPayloadChunk: (received) =>
              notePayloadChunk(hedge, skippedBytes + received),
        );
        // A failed hedge is not a transfer failure: the original worker still
        // owns the range's retry/requeue budget, so do not shrink the adaptive
        // fanout for it either.
        if (!pulled || hedge.isFinished) return;
        hedge.finish();
        noteRangeSuccess(hedgeBytes);
      } catch (error) {
        _bulkStreamLog(() => 'xVeil[content]: range hedge failed: $error');
      } finally {
        activeRangeWorkers--;
        activeHedges--;
      }
    }

    Future<void> worker(int index) async {
      while (isCurrent() && !failed) {
        while (isCurrent() &&
            !failed &&
            activeRangeWorkers >= adaptiveWorkerLimit) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final task = takeRange();
        if (task == null) {
          if (!isCurrent() || failed) return;
          if (completed.length >= manifest.pieceCount) return;
          if (pending.isNotEmpty) continue; // requeue raced takeRange
          // Tail: every remaining piece is in flight on another worker. Hedge
          // the quietest range on a fresh stream instead of exiting, so one
          // stalled route cannot pin the transfer until its idle timeout.
          final hedge = takeHedge();
          if (hedge != null) {
            final running = runHedge(hedge);
            hedge.hedge = running;
            await running;
            continue;
          }
          if (activeTasks.isEmpty) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        final tracked = _ActiveRangeTask(task.pieces, task.peer, retired);
        activeTasks.add(tracked);
        activeRangeWorkers++;
        final bool pulled;
        try {
          pulled = await _pullPieceRangeToStorage(
            task.peer,
            manifest,
            task.pieces,
            task: tracked,
            onVerifiedPiece: (receivedManifest, index, piece) =>
                publishRangePiece(
                  tracked,
                  task.peer,
                  receivedManifest,
                  index,
                  piece,
                ),
            beforeStreamOpen: beforeStreamOpen,
            otherRangeTick: () => otherRangeTick(tracked),
            onPayloadChunk: (received) {
              notePayloadChunk(tracked, received);
              tracked.lastChunk
                ..reset()
                ..start();
            },
          );
        } finally {
          activeRangeWorkers--;
        }
        try {
          // A hedge still owns this range until it succeeds or fails. Keep
          // the task registered while that stream can still be active.
          if (!pulled) await tracked.hedge;
        } finally {
          tracked.finish();
          activeTasks.remove(tracked);
        }
        if (!pulled) {
          if (!isCurrent() || writeFailure != null) return;
          final missing = [
            for (final index in task.pieces)
              if (!completed.contains(index)) index,
          ];
          if (missing.isEmpty) {
            // A hedge finished this range while the original attempt was
            // failing — nothing to requeue and no failure to adapt on.
            continue;
          }
          noteRangeFailure(missing);
          await requeueAll(missing);
          final nextDelayAttempt = missing.fold<int>(
            0,
            (maxAttempt, piece) =>
                attempts[piece] > maxAttempt ? attempts[piece] : maxAttempt,
          );
          await Future<void>.delayed(
            MessagingService._streamPullRetryDelay(nextDelayAttempt),
          );
          continue;
        }
        noteRangeSuccess(task.bytes);
      }
    }

    devLog(
      () =>
          'xVeil[content]: swarm-range start ${cid.substring(0, 12)} '
          'pieces=${manifest.pieceCount} workers=$workerCount '
          'active_limit=$adaptiveWorkerLimit '
          'target_bytes=$_streamRangeTargetBytes '
          'open_pace_ms=${MessagingService._streamRangeOpenPace.inMilliseconds} '
          'sources=${sourceMap.length} resume=${completed.length} '
          'attempts_per_piece=${maxAttemptsPerPiece()}',
    );
    await Future.wait<void>([for (var i = 0; i < workerCount; i++) worker(i)]);
    if (writeFailure case final failure? when isCurrent()) throw failure;
    if (!isCurrent() ||
        failed ||
        completed.length < manifest.pieceCount ||
        (sink == null && !await _storage.hasFile(cid))) {
      devLog(
        () =>
            'xVeil[content]: swarm-range incomplete '
            '${cid.substring(0, 12)} completed=${completed.length}/'
            '${manifest.pieceCount} failed=$failed',
      );
      return false;
    }
    if (!isCurrent()) return false;
    if (!await _finishReceived(
      completionPeer ?? sourceList().first,
      completionManifest ?? manifest,
      sink,
      verifiedSources: verifiedSources.values,
      completeSource: !resumed && verifiedSources.length == 1,
      stillCurrent: isCurrent,
    )) {
      return false;
    }
    return true;
  }

  Future<bool> _pullPieceRangeToStorage(
    NodeId peer,
    ContentManifest expected,
    List<int> pieceIndices, {
    required _ActiveRangeTask task,
    required Future<void> Function(
      ContentManifest manifest,
      int pieceIndex,
      Uint8List piece,
    )
    onVerifiedPiece,
    Future<void> Function()? beforeStreamOpen,
    required int Function() otherRangeTick,
    required void Function(int received) onPayloadChunk,
  }) async {
    final cid = expected.contentId;
    if (pieceIndices.isEmpty) return false;
    final firstPiece = pieceIndices.first;
    final lastPiece = pieceIndices.last;
    final offset = firstPiece * expected.pieceSize;
    var rangeLen = 0;
    for (final piece in pieceIndices) {
      rangeLen += expected.pieceLength(piece);
    }
    ReliableStream? current;
    var failed = false;
    try {
      if (beforeStreamOpen != null) await beforeStreamOpen();
      if (task.isFinished) return false;
      final stream = await _openInitialPullStream(
        peer,
        cid,
        stop: task.finished,
      );
      if (stream == null || !task.track(stream)) return false;
      current = stream;
      await _readRangePayloadResumable(
        peer,
        expected,
        current,
        task: task,
        offset: offset,
        rangeLen: rangeLen,
        firstPiece: firstPiece,
        lastPiece: lastPiece,
        beforeStreamOpen: beforeStreamOpen,
        otherRangeTick: otherRangeTick,
        onPayloadChunk: onPayloadChunk,
        onVerifiedPiece: onVerifiedPiece,
      );
      current = null; // consumed/closed by _readRangePayloadResumable
      return !task.isFinished;
    } catch (e) {
      failed = true;
      if (task.isFinished) return false;
      devLog(
        () =>
            'xVeil[content]: swarm-range piece failed '
            '${cid.substring(0, 12)} p$firstPiece..$lastPiece '
            '<- ${peer.short}: $e',
      );
      return false;
    } finally {
      try {
        if (failed) {
          await current?.abort();
        } else {
          await _closeCompletedPull(current);
        }
      } catch (_) {}
    }
  }

  /// Save each complete piece and keep only the unfinished piece in memory
  /// while resuming a range on a fresh stream after a stall or reset.
  Future<void> _readRangePayloadResumable(
    NodeId peer,
    ContentManifest expected,
    ReliableStream initialStream, {
    required _ActiveRangeTask task,
    required int offset,
    required int rangeLen,
    required int firstPiece,
    required int lastPiece,
    Future<void> Function()? beforeStreamOpen,
    required int Function() otherRangeTick,
    required void Function(int received) onPayloadChunk,
    required Future<void> Function(
      ContentManifest manifest,
      int pieceIndex,
      Uint8List piece,
    )
    onVerifiedPiece,
  }) async {
    final cid = expected.contentId;
    final idle =
        _streamPayloadIdleTimeout <
            MessagingService._streamRangePayloadIdleTimeout
        ? _streamPayloadIdleTimeout
        : MessagingService._streamRangePayloadIdleTimeout;
    final pieceBytes = BytesBuilder(copy: false);
    var pieceIndex = firstPiece;
    ReliableStream? current = initialStream;
    var got = 0;
    Object? lastError;
    var legacy = false;
    var retryAnonymously = false;
    var retrySameDirect = false;
    var retriedProductiveDirect = false;
    for (
      var attempt = 1;
      got < rangeLen &&
          attempt <= _streamPullMaxAttempts &&
          !task.isFinished &&
          !_disposed &&
          !_cancelledDownloads.contains(cid);
      attempt++
    ) {
      final startGot = got;
      final startPieceIndex = pieceIndex;
      final revision = _pullNetworkRevision;
      final alternate = retryAnonymously;
      final sameRoute = retrySameDirect;
      var reopeningPrefix = false;
      retryAnonymously = false;
      retrySameDirect = false;
      var openedDirect = false;
      var manifestValidated = false;
      var processingPiece = false;
      var readingPayload = false;
      try {
        if (current == null && beforeStreamOpen != null) {
          await beforeStreamOpen();
        }
        if (task.isFinished) break;
        if (current == null) {
          final reopened = alternate || sameRoute
              ? await _openInitialPullStream(
                  peer,
                  cid,
                  anonymousOnly: alternate,
                  stop: task.finished,
                  timeout: MessagingService._streamRangeRetryOpenTimeout,
                )
              : await _openRetryStream(
                  peer,
                  cid,
                  attempt,
                  timeout: MessagingService._streamRangeRetryOpenTimeout,
                  stop: task.finished,
                );
          if (reopened == null || !task.track(reopened)) {
            throw StateError('range retry-open unavailable');
          }
          current = reopened;
        }
        final opened = current;
        openedDirect = opened is _TrackedPullStream && opened.direct;
        final remaining = rangeLen - got;
        final resumeOffset = offset + got;
        final req = _streamRequest(
          cid,
          peer: peer,
          legacy: legacy,
          offset: resumeOffset,
          length: remaining,
        );
        reopeningPrefix = sameRoute;
        await _writeContentStreamRequest(current, req, cid);
        final lenB = await _readContentManifestPrefix(
          current,
          openedDirect &&
                  streamManifestFirstByteTimeout <
                      MessagingService._streamManifestTimeout
              ? streamManifestFirstByteTimeout
              : MessagingService._streamManifestTimeout,
        );
        reopeningPrefix = false;
        final header = _contentStreamHeader(peer, current, req, lenB);
        current = header.stream;
        final mfLen = header.length;
        if (mfLen <= 0 || mfLen > (1 << 20)) {
          throw StateError('bad manifest len');
        }
        final mfBytes = await MessagingService._readExactly(
          current,
          mfLen,
        ).timeout(MessagingService._streamManifestTimeout);
        if (mfBytes == null) throw StateError('manifest truncated');
        final m = ContentManifest.fromJson(
          jsonDecode(utf8.decode(mfBytes)) as Map<String, dynamic>,
        );
        if (m == null ||
            m.contentId != cid ||
            m.size != expected.size ||
            m.pieceSize != expected.pieceSize ||
            m.pieceCount != expected.pieceCount) {
          throw StateError('manifest does not bind requested piece range');
        }
        manifestValidated = true;
        _bulkStreamLog(
          () =>
              'xVeil[content]: swarm-range payload '
              '${cid.substring(0, 12)} p$firstPiece..$lastPiece '
              '<- ${peer.short} (${got > 0 ? 'resume=$got/' : ''}$rangeLen)',
        );
        final silence = Stopwatch()..start();
        var tickAtLastChunk = otherRangeTick();
        while (got < rangeLen) {
          final pieceLength = expected.pieceLength(pieceIndex);
          final remainingInPiece = pieceLength - pieceBytes.length;
          final maxBytes = remainingInPiece < MessagingService._streamReadChunk
              ? remainingInPiece
              : MessagingService._streamReadChunk;
          readingPayload = true;
          final chunk = await MessagingService._awaitPayloadChunk(
            current.read(maxBytes: maxBytes),
            idle: idle,
            stallAfter: _streamRangeStallAbandon,
            silence: silence,
            tickAtLastChunk: tickAtLastChunk,
            otherRangeTick: otherRangeTick,
            timeoutLabel: (reason) =>
                'pieces $firstPiece..$lastPiece $reason after $got/$rangeLen',
          );
          if (chunk.isEmpty) {
            throw StateError(
              'pieces $firstPiece..$lastPiece EOF after $got/$rangeLen',
            );
          }
          readingPayload = false;
          if (chunk.length > maxBytes) {
            throw StateError('range stream exceeded requested read');
          }
          pieceBytes.add(chunk);
          got += chunk.length;
          onPayloadChunk(got);
          if (pieceBytes.length == pieceLength) {
            processingPiece = true;
            final piece = pieceBytes.takeBytes();
            if (!expected.verifyPiece(pieceIndex, piece)) {
              throw StateError('piece $pieceIndex failed verify');
            }
            await onVerifiedPiece(m, pieceIndex, piece);
            processingPiece = false;
            pieceIndex++;
          }
          silence
            ..reset()
            ..start();
          tickAtLastChunk = otherRangeTick();
        }
      } catch (e) {
        if (task.isFinished) break;
        if (e is _LegacyContentStream &&
            !legacy &&
            !_disposed &&
            !_cancelledDownloads.contains(cid)) {
          legacy = true;
          try {
            await current?.abort();
          } catch (_) {}
          current = null;
          retryAnonymously = alternate;
          attempt--;
          continue;
        }
        lastError = e;
        if (got > startGot || got > 0) {
          devLog(
            () =>
                'xVeil[content]: swarm-range resume '
                '${cid.substring(0, 12)} p$firstPiece..$lastPiece '
                '<- ${peer.short} got=$got/$rangeLen after: $e',
          );
        }
        try {
          await current?.abort();
        } catch (_) {}
        current = null;
        // A bad or unwritten piece must be retried from its beginning by
        // the range scheduler. The byte cursor below is only for read errors.
        if (processingPiece) rethrow;
        if (openedDirect &&
            (manifestValidated ||
                reopeningPrefix ||
                e is TimeoutException ||
                e is _DirectPullDenied)) {
          // An abrupt reset of a productive direct stream can leave its
          // authenticated peer session usable. Try one fresh stream before
          // spending a manifest/connection deadline on the alternate route.
          // Silence on an unchanged path and short repeated resets switch routes.
          // A sustained new verified flight earns another recovery attempt.
          // The opener rechecks direct consent.
          final verifiedBytes =
              (pieceIndex - startPieceIndex) * expected.pieceSize;
          if (readingPayload &&
              _retryProductiveStream(e, revision) &&
              verifiedBytes > 0 &&
              (!retriedProductiveDirect ||
                  verifiedBytes >= _productiveDirectRetryRearmBytes)) {
            retriedProductiveDirect = true;
            retrySameDirect = true;
            _bulkStreamLog(
              () => 'xVeil[content]: range retry productive direct',
            );
          } else {
            retryAnonymously = true;
          }
          diagnosticJournal.recordFilePullRouteRecovery(
            retryDirect: retrySameDirect,
            timedOut: e is TimeoutException,
            verifiedBytes: verifiedBytes,
          );
          attempt--;
          continue;
        }
        // A zero-byte attempt normally means "sender not serving this range" —
        // fail the range so the swarm can requeue it elsewhere. A stall
        // abandon is different: the swarm was demonstrably progressing while
        // this stream sat on a bad route, so retry in place on a fresh stream
        // even before the first payload byte.
        if ((got <= 0 && e is! _RangeStallTimeout) ||
            attempt >= _streamPullMaxAttempts ||
            _disposed ||
            _cancelledDownloads.contains(cid)) {
          break;
        }
        if (_disposed || _cancelledDownloads.contains(cid)) break;
        await Future<void>.delayed(
          MessagingService._streamPullRetryDelay(attempt),
        );
      }
    }
    try {
      await _closeCompletedPull(current);
    } catch (_) {}
    if (got < rangeLen) {
      throw lastError ??
          StateError(
            'pieces $firstPiece..$lastPiece incomplete $got/$rangeLen',
          );
    }
  }

  Future<_TrackedPullStream?> _openInitialPullStream(
    NodeId peer,
    String cid, {
    Completer<void>? selectionFinished,
    Completer<void>? stop,
    bool anonymousOnly = false,
    Duration? timeout,
  }) => _contentStreams.withPullOperation<_TrackedPullStream>(cid, (
    opening,
  ) async {
    final retire = Future.any<void>([
      opening.future,
      if (stop != null) stop.future,
      if (selectionFinished != null) selectionFinished.future,
    ]);
    final budget = timeout ?? _streamRequestTimeout;
    bool canOpen() =>
        !_disposed &&
        !_contentStreams.closing &&
        !_cancelledDownloads.contains(cid) &&
        !_contentAvailability.isGoneSource(cid, peer.hex) &&
        !opening.isCompleted &&
        stop?.isCompleted != true &&
        selectionFinished?.isCompleted != true;
    if (!canOpen()) return null;
    final t = _transport;
    if (t is! StreamTransport) return null;
    final sw = Stopwatch()..start();
    // MY OWN DEVICE gets the direct session stream unconditionally. The anon
    // stream resolves the destination through its rendezvous ad, and my own
    // identity's ad names EVERY device including me — a sibling pulling from
    // the master watched attempt after attempt open a stream nobody accepted.
    // There is nobody to be anonymous FROM between two devices of one person,
    // and the session it rides is the same authenticated session their sync
    // already uses.
    final useP2P =
        !anonymousOnly &&
        t is P2PStreamTransport &&
        await _directPullAllowed(peer, retire, budget);
    if (!canOpen()) return null;
    // A p2p open needs a SESSION, and nothing on the pull path used to ask
    // for one: prepareDirectRoute fires in _send, which a pull never calls.
    // Two leaf devices behind relays therefore retried openP2PStream into
    // NO_SESSION forever. The warm is throttled and idempotent — calling it
    // per open is safe, and the open below races it by design (this attempt
    // may still fall to the anon lane; a later retry finds the session up).
    if (useP2P) prepareDirectRoute?.call(peer);
    _bulkStreamLog(
      () =>
          'xVeil[content]: stream-open ${cid.substring(0, 12)} '
          '-> ${peer.short} (${useP2P ? 'p2p' : 'anon'})',
    );
    final slowLog = Timer(const Duration(seconds: 5), () {
      devLog(
        () =>
            'xVeil[content]: stream-open still pending '
            '${cid.substring(0, 12)} -> ${peer.short} '
            '(${sw.elapsedMilliseconds}ms)',
      );
    });
    ReliableStream? stream;
    var openedDirect = false;
    try {
      if (useP2P) {
        stream = await _contentStreams.awaitOpen(
          () => (t as P2PStreamTransport).openP2PStream(peer),
          timeout: budget,
          stop: retire,
        );
        openedDirect = stream != null;
      }
      if (stream == null && canOpen()) {
        stream = await _contentStreams.awaitOpen(
          () => (t as StreamTransport).openStream(
            _contentAvailability.streamTargetFor(peer, cid),
          ),
          timeout: budget,
          stop: retire,
        );
      }
    } finally {
      slowLog.cancel();
    }
    if (stream == null) {
      devLog(
        () =>
            'xVeil[content]: stream-open unavailable '
            '${cid.substring(0, 12)} -> ${peer.short} '
            '(${sw.elapsedMilliseconds}ms), using datagram fallback',
      );
      return null;
    }
    if (!canOpen()) {
      await _MessagingContentStreamLifecycle._abort(stream);
      return null;
    }
    final tracked = _contentStreams.trackPull(
      cid,
      stream,
      directAllowed: openedDirect
          ? (retired) =>
                _directPullAllowed(peer, retired, _streamRequestTimeout)
          : null,
      activity: _fileActivity,
    );
    if (selectionFinished != null) {
      // The native onion opener may return a handle while still connecting.
      // Only a connected stream wins; the file request goes to the winner.
      try {
        await _waitForContentStreamConnection(
          tracked,
          cid,
          budget - sw.elapsed,
          canWait: canOpen,
        );
        if (!canOpen()) {
          await _MessagingContentStreamLifecycle._abort(tracked);
          return null;
        }
      } catch (error) {
        _bulkStreamLog(
          () => 'xVeil[content]: initial handshake failed: $error',
        );
        await _MessagingContentStreamLifecycle._abort(tracked);
        return null;
      }
    }
    devLog(
      () =>
          'xVeil[content]: stream-open ok ${cid.substring(0, 12)} '
          '-> ${peer.short} (${sw.elapsedMilliseconds}ms, '
          '${openedDirect ? 'direct-session' : 'anonymous'})',
    );
    return tracked;
  });

  Future<bool> _runPull(
    NodeId peer,
    String cid,
    _FetchSink? sink,
    ReliableStream initialStream,
    String? savedPath, {
    required Completer<void> retired,
    bool emitFailure = true,
    Iterable<NodeId> groupAlternatives = const [],
    Iterable<NodeId> retryPeers = const [],
    bool closeSinkOnFailure = true,
    bool probeDatagrams = false,
  }) async {
    bool isCurrent() =>
        !_disposed &&
        !retired.isCompleted &&
        !_cancelledDownloads.contains(cid) &&
        (sink == null || _ownsFetchSavePath(cid, sink));
    if (!isCurrent()) {
      await _MessagingContentStreamLifecycle._abort(initialStream);
      if (sink != null && closeSinkOnFailure) {
        try {
          await sink.close();
        } catch (_) {}
      }
      return false;
    }
    var ok = false;
    var handedOff = false;
    var storedExportFailed = false;
    _DownloadPieceWriteFailure? writeFailure;
    var datagramProbeAtPiece = -1;
    var probesSent = 0;
    Object? lastError;
    ReliableStream? stream = initialStream;
    final peers = _orderedPullPeers(peer, retryPeers);
    // Bound attempts between verified resume points. Give every known holder
    // a chance even when there are more holders than the configured budget.
    final maxAttemptsWithoutProgress = _streamPullMaxAttempts < peers.length
        ? peers.length
        : _streamPullMaxAttempts;
    var attemptsWithoutProgress = 0;
    final legacyPeers = <NodeId>{};
    NodeId? anonymousRetry;
    NodeId? immediateDirectRetry;
    final retriedProductiveDirectPeers = <NodeId>{};
    final triedHolders = <NodeId>{peer};
    final contributors = <NodeId>{};
    NodeId? nextHolder;
    ContentManifest? resumeManifest;
    var resumePiece = 0;
    _pullStarted(cid);
    try {
      for (
        var attempt = 1;
        attemptsWithoutProgress < maxAttemptsWithoutProgress && isCurrent();
        attempt++
      ) {
        // Another receive path may have completed the verified local blob
        // while this stream was waiting for its manifest. Save that copy
        // before reopening a route that may still be unavailable.
        if (sink != null && savedPath != null && !storedExportFailed) {
          final hasLocalCopy = await _hasLocalDownloadCopy(cid);
          if (!isCurrent()) break;
          if (hasLocalCopy) {
            final exported = await _exportStoredContentToSink(
              cid,
              sink,
              savedPath,
            );
            if (exported != _StoredDownloadExport.sourceUnavailable) {
              ok = exported == _StoredDownloadExport.saved;
              break;
            }
            if (!isCurrent()) break;
            storedExportFailed = true;
          }
        }
        final revision = _pullNetworkRevision;
        var payloadStarted = false;
        var readBytes = 0;
        var committedPieces = 0;
        Timer? manifestWait;
        final attemptStream = stream;
        stream = null;
        ReliableStream? current;
        final alternate = anonymousRetry;
        final sameRoute = immediateDirectRetry;
        var reopeningPrefix = false;
        final replacement = nextHolder;
        nextHolder = null;
        anonymousRetry = null;
        immediateDirectRetry = null;
        final attemptPeer =
            replacement ??
            alternate ??
            sameRoute ??
            (attemptStream != null
                ? peer
                : peers[(attempt - 1) % peers.length]);
        var attemptFailed = false;
        var canSwitchRoute = false;
        var openedDirect = false;
        try {
          if (groupAlternatives.isNotEmpty &&
              attemptPeer != peer &&
              !_groupPullSourceAllowed(attemptPeer, cid)) {
            attemptsWithoutProgress++;
            continue;
          }
          if (_contentAvailability.isGoneSource(cid, attemptPeer.hex)) {
            current = attemptStream;
            attemptFailed = true;
            attemptsWithoutProgress++;
            continue;
          }
          final resumeFrom = resumeManifest;
          final resumeOffset = resumeFrom == null
              ? 0
              : (resumePiece * resumeFrom.pieceSize).clamp(0, resumeFrom.size);
          final advertised = _offered[cid]?[attemptPeer] ?? resumeFrom;
          // A single group holder can remain reachable via a relay that
          // delivers messages but cannot establish a reliable stream.
          // Preserve the multi-holder handoff and require a verified prefix.
          final groupRetry =
              resumePiece > 0 &&
              groupAlternatives.length == 1 &&
              _groupPullSourceAllowed(attemptPeer, cid);
          if (datagramProbeAtPiece != resumePiece) {
            datagramProbeAtPiece = resumePiece;
            probesSent = 0;
          }
          // Bound probes across stream retries at the same verified offset.
          final probeBudget = groupRetry ? 3 : 1;
          final offer =
              (probeDatagrams || groupRetry) &&
                  (attemptStream != null || resumePiece > 0) &&
                  probesSent < probeBudget &&
                  advertised != null &&
                  resumePiece < advertised.pieceCount
              ? advertised
              : null;
          final stopNegotiating = offer == null ? retired : Completer<void>();
          if (offer != null) {
            unawaited(
              retired.future.then((_) {
                if (!stopNegotiating.isCompleted) stopNegotiating.complete();
              }),
            );
          }
          // A manual download can race an automatic datagram fetch. Once
          // the verified encrypted blob is committed we no longer need the
          // handshake. A plaintext export still needs its own destination.
          final stored = Completer<void>();
          final completion = sink == null
              ? contentReceived.listen((event) {
                  if (event.contentId == cid &&
                      event.savedToPath == null &&
                      !stored.isCompleted) {
                    stored.complete();
                  }
                })
              : null;
          bool canNegotiate() =>
              !stored.isCompleted &&
              !stopNegotiating.isCompleted &&
              isCurrent();

          Future<({ReliableStream stream, Uint8List request, Uint8List prefix})>
          readPrefix() async {
            final opened =
                attemptStream ??
                (replacement != null || alternate != null || sameRoute != null
                    ? await _openInitialPullStream(
                        attemptPeer,
                        cid,
                        anonymousOnly: alternate != null,
                        stop: stopNegotiating,
                      )
                    : await _openRetryStream(
                        attemptPeer,
                        cid,
                        attempt,
                        stop: stopNegotiating,
                      ));
            if (!canNegotiate()) {
              if (opened != null) {
                await _MessagingContentStreamLifecycle._abort(opened);
              }
              throw const _DownloadPreparationRetired();
            }
            if (opened == null) {
              throw StateError('stream retry-open unavailable');
            }
            current = opened;
            openedDirect = opened is _TrackedPullStream && opened.direct;
            canSwitchRoute = true;
            devLog(
              () =>
                  'xVeil[content]: stream-pull request '
                  '${cid.substring(0, 12)} -> ${attemptPeer.short} '
                  '(attempt $attempt)',
            );
            // Keep the request in one onion-stream cell to avoid a burst
            // before payload pacing starts.
            final req = _streamRequest(
              cid,
              peer: attemptPeer,
              offset: resumeOffset,
              legacy: legacyPeers.contains(attemptPeer),
            );
            reopeningPrefix = sameRoute != null;
            await _writeContentStreamRequest(
              opened,
              req,
              cid,
              canRequest: canNegotiate,
            );
            if (!canNegotiate()) throw const _DownloadPreparationRetired();
            devLog(
              () =>
                  'xVeil[content]: stream-pull request sent '
                  '${cid.substring(0, 12)} -> ${attemptPeer.short} '
                  '(${req.length}B'
                  '${resumeOffset > 0 ? ', resume=$resumeOffset' : ''}, '
                  'attempt $attempt)',
            );
            manifestWait = Timer(const Duration(seconds: 5), () {
              devLog(
                () =>
                    'xVeil[content]: stream-pull waiting manifest '
                    '${cid.substring(0, 12)} <- ${attemptPeer.short} '
                    '(attempt $attempt)',
              );
            });
            final firstByteTimeout =
                streamManifestFirstByteTimeout <
                    MessagingService._streamManifestTimeout
                ? streamManifestFirstByteTimeout
                : MessagingService._streamManifestTimeout;
            final prefix = await _readContentManifestPrefix(
              opened,
              firstByteTimeout,
            );
            reopeningPrefix = false;
            return (stream: opened, request: req, prefix: prefix);
          }

          final ({ReliableStream stream, Uint8List request, Uint8List prefix})?
          start;
          try {
            final opening = offer == null
                ? readPrefix()
                : _contentFetching.raceStreamStart(
                    attemptPeer,
                    offer,
                    canNegotiate,
                    readPrefix(),
                    onProbeSent: () => probesSent++,
                    probeBudget: probeBudget - probesSent,
                    verifiedPrefix: resumePiece,
                    groupRetry: groupRetry,
                  );
            start = completion == null
                ? await opening
                : await Future.any([opening, stored.future.then((_) => null)]);
            if (stored.isCompleted) {
              attemptFailed = true;
              ok = true;
              break;
            }
          } finally {
            await completion?.cancel();
            if (offer != null && !stopNegotiating.isCompleted) {
              stopNegotiating.complete();
            }
            manifestWait?.cancel();
            manifestWait = null;
          }
          if (!isCurrent()) throw const _DownloadPreparationRetired();
          if (start == null) {
            final abandoned = current;
            current = null;
            if (abandoned != null) {
              await _MessagingContentStreamLifecycle._abort(abandoned);
            }
            handedOff = await _tryDatagramFallback(
              attemptPeer,
              [attemptPeer],
              offer!,
              isCurrent,
              sink: sink,
              verifiedPrefix: resumePiece,
            );
            if (!handedOff) throw StateError('datagram holder unavailable');
            devLog(
              () =>
                  'xVeil[content]: switched stalled stream to datagrams '
                  '${cid.substring(0, 12)} <- ${attemptPeer.short} '
                  '(resuming after $resumePiece verified pieces)',
            );
            break;
          }
          final header = _contentStreamHeader(
            attemptPeer,
            start.stream,
            start.request,
            start.prefix,
          );
          final body = header.stream;
          current = body;
          final mfLen = header.length;
          if (mfLen <= 0 || mfLen > (1 << 20)) {
            throw StateError('bad manifest len');
          }
          final mfBytes = await MessagingService._readExactly(
            body,
            mfLen,
          ).timeout(MessagingService._streamManifestTimeout);
          if (mfBytes == null) throw StateError('manifest truncated');
          final m = ContentManifest.fromJson(
            jsonDecode(utf8.decode(mfBytes)) as Map<String, dynamic>,
          );
          if (m == null || m.contentId != cid) {
            throw StateError('manifest does not bind the requested cid');
          }
          final previous = resumeManifest;
          if (previous != null &&
              (previous.size != m.size ||
                  previous.pieceSize != m.pieceSize ||
                  previous.pieceCount != m.pieceCount ||
                  previous.contentId != m.contentId)) {
            throw StateError('manifest changed across resume');
          }
          resumeManifest ??= m;
          unawaited(_persistManifestIfPending(m));
          final startPiece = resumeOffset > 0
              ? (resumeOffset ~/ m.pieceSize).clamp(0, m.pieceCount)
              : 0;
          readBytes = (startPiece * m.pieceSize).clamp(0, m.size).toInt();
          payloadStarted = true;
          devLog(
            () =>
                'xVeil[content]: stream-pull ${cid.substring(0, 12)} '
                '(${m.size}B, ${m.pieceCount} pieces) <- ${attemptPeer.short} '
                '(attempt $attempt'
                '${readBytes > 0 ? ', resume=$readBytes' : ''})',
          );
          if (m.size > 0 && isCurrent() && !_contentProgress.isClosed) {
            _contentProgress.add((
              contentId: cid,
              done: readBytes.clamp(0, m.size - 1),
              total: m.size,
            ));
          }
          _fileActivity.begin();
          var lastProgressBytes = readBytes;
          var lastProgressMs = 0;
          final progressSw = Stopwatch()..start();
          const minProgressBytes = 1024 * 1024; // avoid UI backpressure
          const minProgressMs = 1000;
          void emitReadProgress() {
            if (_contentProgress.isClosed || m.size <= 0) return;
            final elapsedMs = progressSw.elapsedMilliseconds;
            if (readBytes < m.size &&
                readBytes - lastProgressBytes < minProgressBytes &&
                elapsedMs - lastProgressMs < minProgressMs) {
              return;
            }
            final visibleDone = readBytes < m.size ? readBytes : m.size - 1;
            _contentProgress.add((
              contentId: cid,
              done: visibleDone,
              total: m.size,
            ));
            lastProgressBytes = readBytes;
            lastProgressMs = elapsedMs;
          }

          final buf = BytesBuilder(copy: false);
          var bufLen = 0;
          for (var pi = startPiece; pi < m.pieceCount; pi++) {
            if (!isCurrent()) throw const _DownloadPreparationRetired();
            final pieceLen = m.pieceLength(pi);
            while (bufLen < pieceLen) {
              canSwitchRoute = true;
              final chunk = await body
                  .read(maxBytes: MessagingService._streamReadChunk)
                  .timeout(
                    _streamPayloadIdleTimeout,
                    onTimeout: () => throw TimeoutException(
                      'payload idle after $readBytes/${m.size}B',
                      _streamPayloadIdleTimeout,
                    ),
                  );
              if (!isCurrent()) throw const _DownloadPreparationRetired();
              if (chunk.isEmpty) throw StateError('stream EOF mid-piece $pi');
              buf.add(chunk);
              bufLen += chunk.length;
              _fileActivity.received(chunk.length);
              readBytes = (readBytes + chunk.length).clamp(0, m.size).toInt();
              emitReadProgress();
            }
            canSwitchRoute = false;
            final acc = buf.takeBytes(); // clears buf
            final piece = acc.length == pieceLen
                ? acc
                : Uint8List.sublistView(acc, 0, pieceLen);
            if (!m.verifyPiece(pi, piece)) {
              throw StateError('piece $pi failed verify');
            }
            await _writeDownloadedPiece(m, pi, piece, sink);
            contributors.add(attemptPeer);
            committedPieces++;
            if (isCurrent() && piece.isNotEmpty) {
              _downloadResume.noteSavedProgress(cid);
            }
            if (acc.length > pieceLen) {
              buf.add(Uint8List.sublistView(acc, pieceLen));
              bufLen = acc.length - pieceLen;
            } else {
              bufLen = 0;
            }
          }
          if (!isCurrent() ||
              !await _finishReceived(
                attemptPeer,
                m,
                sink,
                verifiedSources: contributors,
                completeSource: committedPieces == m.pieceCount,
                stillCurrent: isCurrent,
              )) {
            lastError = StateError('download finalization failed');
            break;
          }
          ok = true;
          break;
        } catch (e) {
          attemptFailed = true;
          if (!isCurrent()) break;
          if (e is _DownloadPieceWriteFailure) {
            writeFailure = e;
            lastError = e.cause;
            break;
          }
          if (e is _LegacyContentStream && legacyPeers.add(attemptPeer)) {
            anonymousRetry = alternate;
            nextHolder = replacement;
            attempt--;
            continue;
          }
          lastError = e;
          final previousResumePiece = resumePiece;
          if (payloadStarted && committedPieces > 0) {
            final completed = (resumePiece + committedPieces)
                .clamp(
                  0,
                  resumeManifest?.pieceCount ?? resumePiece + committedPieces,
                )
                .toInt();
            if (completed > resumePiece) {
              resumePiece = completed;
              attemptsWithoutProgress = 0;
              final m = resumeManifest;
              final resumeBytes = m == null
                  ? 0
                  : (resumePiece * m.pieceSize).clamp(0, m.size).toInt();
              devLog(
                () =>
                    'xVeil[content]: stream-pull resume point '
                    '${cid.substring(0, 12)} piece=$resumePiece '
                    'offset=$resumeBytes after attempt $attempt',
              );
            }
          }
          devLog(
            () =>
                'xVeil[content]: stream-pull attempt $attempt failed '
                '${cid.substring(0, 12)}: $e',
          );
          // Keep the verified prefix and manifest across a holder change.
          // A scoped replica may answer after the initial header race.
          // Prefer an actual announcement over blind probes. The caller
          // already filtered these peers. Recheck the CID grant and keep
          // failed opens within the ordinary no-progress budget.
          if (resumePiece > 0 &&
              groupAlternatives.isNotEmpty &&
              _groupPullSourceAllowed(peer, cid)) {
            for (final candidate in groupAlternatives) {
              if (triedHolders.contains(candidate) ||
                  !_groupPullSourceAllowed(candidate, cid) ||
                  _contentAvailability.isGoneSource(cid, candidate.hex)) {
                continue;
              }
              nextHolder ??= candidate;
              if (_offered[cid]?.containsKey(candidate) == true) {
                nextHolder = candidate;
                break;
              }
            }
            if (nextHolder != null) {
              triedHolders.add(nextHolder);
              if (resumePiece == previousResumePiece) attemptsWithoutProgress++;
              continue;
            }
          }
          if (openedDirect &&
              canSwitchRoute &&
              (payloadStarted ||
                  reopeningPrefix ||
                  e is TimeoutException ||
                  e is _DirectPullDenied)) {
            // Initial EOF can be a refusal. After verified progress, the
            // sender may have withdrawn only direct consent. If the single
            // direct reopen fails before its prefix, try the independently
            // authorized anonymous route at the same verified offset.
            // A productive stream which was abruptly closed is different:
            // its authenticated direct session may still be usable. Allow
            // one immediate reopen per holder before the alternate route.
            // Re-arm only after sustained verified progress on a fresh stream,
            // not repeated tiny advances. The opener still checks current
            // direct-connection policy.
            final newVerifiedBytes =
                (resumePiece - previousResumePiece) *
                (resumeManifest?.pieceSize ?? 0);
            if (newVerifiedBytes > 0 &&
                _retryProductiveStream(e, revision) &&
                (retriedProductiveDirectPeers.add(attemptPeer) ||
                    newVerifiedBytes >= _productiveDirectRetryRearmBytes)) {
              immediateDirectRetry = attemptPeer;
              devLog(
                () =>
                    'xVeil[content]: stream-pull retry productive direct '
                    '${cid.substring(0, 12)} -> ${attemptPeer.short}',
              );
            } else {
              anonymousRetry = attemptPeer;
            }
            diagnosticJournal.recordFilePullRouteRecovery(
              retryDirect: immediateDirectRetry != null,
              timedOut: e is TimeoutException,
              verifiedBytes: newVerifiedBytes,
            );
            attempt--;
            continue;
          }
          if (resumePiece == previousResumePiece) attemptsWithoutProgress++;
          if (attemptsWithoutProgress >= maxAttemptsWithoutProgress) {
            break;
          }
        } finally {
          manifestWait?.cancel();
          try {
            if (attemptFailed) {
              await current?.abort();
            } else {
              await _closeCompletedPull(current);
            }
          } catch (_) {}
        }

        if (!_contentAvailability.isGoneSource(cid, attemptPeer.hex)) {
          await Future<void>.delayed(
            MessagingService._streamPullRetryDelay(
              attemptsWithoutProgress.clamp(1, maxAttemptsWithoutProgress),
            ),
          );
        }
      }
    } finally {
      final unusedStream = stream;
      if (unusedStream != null) {
        await _MessagingContentStreamLifecycle._abort(unusedStream);
      }
      if (!ok && !handedOff && lastError != null) {
        devLog(
          () =>
              'xVeil[content]: stream-pull failed '
              '${cid.substring(0, 12)}: $lastError',
        );
      }
      if (!ok && !handedOff && sink != null && closeSinkOnFailure) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (!ok && !handedOff && isCurrent() && emitFailure) {
        _reportPiecePullFailure(cid, writeFailure, sink: sink);
      }
      if (!ok && !handedOff && sink != null && closeSinkOnFailure) {
        _forgetFetchSavePath(cid, owner: sink.saveOwner);
      }
      _pullEnded(cid);
    }
    if (writeFailure case final failure? when !emitFailure) throw failure;
    return ok || handedOff;
  }

  Future<bool> _directPullAllowed(
    NodeId peer,
    Future<void> retired,
    Duration budget,
  ) {
    var pending = true;
    Future<bool> checkPolicy() async {
      final ownDevice = await isOwnDevice?.call(peer) ?? false;
      return pending &&
          (ownDevice ||
              (_p2pStreamsEnabled &&
                  !_anonymous &&
                  await _p2pStreamAllowed(peer)));
    }

    const policyBudget = Duration(seconds: 2);
    return Future.any<bool>([checkPolicy(), retired.then((_) => false)])
        .catchError((Object _) => false)
        .timeout(
          budget < policyBudget ? budget : policyBudget,
          onTimeout: () => false,
        )
        .whenComplete(() {
          pending = false;
        });
  }

  Future<_TrackedPullStream?> _openRetryStream(
    NodeId peer,
    String cid,
    int attempt, {
    Duration? timeout,
    Completer<void>? stop,
  }) => _contentStreams.withPullOperation<_TrackedPullStream>(cid, (
    opening,
  ) async {
    final retire = stop == null
        ? opening.future
        : Future.any<void>([opening.future, stop.future]);
    bool canOpen() =>
        !_disposed &&
        !_contentStreams.closing &&
        !_cancelledDownloads.contains(cid) &&
        !opening.isCompleted &&
        stop?.isCompleted != true &&
        !_contentAvailability.isGoneSource(cid, peer.hex);
    if (!canOpen()) return null;
    final t = _transport;
    if (t is! StreamTransport) return null;
    final streamTransport = t as StreamTransport;
    if (attempt > 1) {
      // A restarted source retains the accepted identity, but forgets which
      // physical device proved it belongs to that identity. Anonymous stream
      // opens cannot restore that proof. Reuse the authenticated reoffer
      // request before retrying; the source learns ownership through its
      // ordinary verified-message path, without trusting the stream claim.
      try {
        await _contentAvailability.requestContentReoffer(
          peer,
          cid,
          confirmationTimeout: timeout ?? _streamRequestTimeout,
          isWanted: canOpen,
          stop: retire,
        );
      } catch (error) {
        devLog(
          () =>
              'xVeil[content]: retry reoffer unavailable '
              '${cid.substring(0, 12)} -> ${peer.short}: $error',
        );
      }
      if (!canOpen()) return null;
    }
    final useP2P =
        t is P2PStreamTransport &&
        await _directPullAllowed(peer, retire, timeout ?? _streamRequestTimeout);
    if (!canOpen()) return null;
    // See _openInitialPullStream: retries are exactly where the warmed-up
    // ladder pays off, so keep asking (the warm self-throttles).
    if (useP2P) prepareDirectRoute?.call(peer);
    devLog(
      () =>
          'xVeil[content]: stream-pull retry-open '
          '${cid.substring(0, 12)} -> ${peer.short} '
          '(attempt $attempt, ${useP2P ? 'p2p' : 'anon'})',
    );
    try {
      ReliableStream? stream;
      var openedDirect = false;
      if (useP2P) {
        stream = await _contentStreams.awaitOpen(
          () => (t as P2PStreamTransport).openP2PStream(peer),
          timeout: timeout ?? _streamRequestTimeout,
          stop: retire,
        );
        openedDirect = stream != null;
      }
      if (stream == null && canOpen()) {
        stream = await _contentStreams.awaitOpen(
          () => streamTransport.openStream(
            _contentAvailability.streamTargetFor(peer, cid),
          ),
          timeout: timeout ?? _streamRequestTimeout,
          stop: retire,
        );
      }
      if (stream == null) return null;
      if (!canOpen()) {
        await stream.abort();
        return null;
      }
      devLog(
        () =>
            'xVeil[content]: stream-pull retry-open ok '
            '${cid.substring(0, 12)} -> ${peer.short} '
            '(attempt $attempt, ${openedDirect ? 'direct-session' : 'anonymous'})',
      );
      return _contentStreams.trackPull(
        cid,
        stream,
        directAllowed: openedDirect
            ? (retired) =>
                  _directPullAllowed(peer, retired, _streamRequestTimeout)
            : null,
        activity: _fileActivity,
      );
    } catch (e) {
      devLog(
        () =>
            'xVeil[content]: stream-pull retry-open failed '
            '${cid.substring(0, 12)} -> ${peer.short}: $e',
      );
      return null;
    }
  });

  // The bytes and destination are already committed. A receipt can update
  // the sender's message status, but it cannot decide the local outcome.
  void _queueContentReceipt(NodeId peer, String ackId) {
    if (_disposed) return;
    final epoch = _realtimeControl._consentEpoch(peer);
    bool current() => _realtimeControl._consentCurrent(peer, epoch);
    unawaited(
      _contentReceiptQueue.submit(
        key: (peer.hex, ackId, epoch),
        lane: peer.hex,
        bytes: 256 + 6 * ackId.length,
        send: () async {
          if (!current()) return;
          final contact = await _storage.getContact(peer);
          if (contact?.status != ContactStatus.accepted &&
              !await _isSiblingDevice(peer)) {
            return;
          }
          if (!current()) return;
          devLog(
            () =>
                'xVeil[timeline]: content-ack id=$ackId '
                'via=direct t=${DateTime.now().millisecondsSinceEpoch}',
          );
          await _send(
            peer,
            WireEnvelope.ack(ackId).encode(),
            admitTransport: current,
          );
        },
      ),
    );
  }

  Future<bool> _finishPlainFile(
    ContentManifest manifest,
    _FetchSink sink, {
    required bool reseed,
    NodeId? receiptPeer,
    int? progressTotal,
    bool verifiedOnDisk = false,
    bool Function()? stillCurrent,
  }) async {
    final cid = manifest.contentId;
    final savedPath = _fetchSavePath[cid]?.path;
    bool isCurrent() =>
        stillCurrent?.call() != false && _ownsFetchSavePath(cid, sink);

    bool fail(Object error, {bool destinationOperation = false}) {
      if (isCurrent()) {
        devLog(
          () =>
              'xVeil[content]: plaintext finalization failed '
              '${cid.substring(0, 12)} -> $savedPath: $error',
        );
        if (error is FileSystemException &&
            (destinationOperation || error.path == savedPath)) {
          _downloadResume.reportDestinationWriteDenied(
            cid,
            error,
            path: savedPath,
          );
        }
        _forgetFetchSavePath(cid, owner: sink.saveOwner);
        _reportContentDownloadFailure(cid, sourceFailure: false);
      }
      return false;
    }

    try {
      if (isCurrent() && (sink.read != null || verifiedOnDisk)) {
        if (!await _contentStreams.waitForDestination(
          _verifyPlainFileEndAt(
            sink,
            manifest.size,
            requireVerifiedEnd: verifiedOnDisk,
          ),
        )) {
          await sink.close();
          return false;
        }
      }
      if (isCurrent()) {
        if (sink.flush case final flush?) {
          await _contentStreams.waitForDestination(flush());
        }
      }
      await sink.close();
    } catch (error) {
      try {
        await sink.close();
      } catch (_) {}
      return fail(error, destinationOperation: true);
    }
    if (!isCurrent() || savedPath == null) return false;
    try {
      await _recordSavedContentPath(cid, savedPath, sink);
    } catch (error) {
      // Keep the durable request so the verified bytes can recover their link
      // in the chat after a refused settings write.
      return fail(error);
    }
    if (reseed && isCurrent()) {
      try {
        // Stream downloads can serve the verified file from disk after restart.
        await _persistServeManifest(manifest);
        if (!isCurrent()) return false;
        await _storage.putSetting(
          'served:$cid',
          jsonEncode({
            'path': savedPath,
            'size': manifest.size,
            'pieceSize': manifest.pieceSize,
            'name': manifest.name,
          }),
        );
      } catch (_) {
        // The saved path is durable. Serving it is optional.
      }
    }
    if (!isCurrent()) return false;
    // Saving metadata can yield after the destination handle has closed.
    // Recheck the name before acknowledging the file or retiring its intent.
    try {
      await _requirePlainDownloadDestination(
        savedPath,
        sink.destinationIdentity,
      );
    } on FileSystemException catch (error) {
      return fail(error, destinationOperation: true);
    }
    if (!isCurrent()) return false;
    if (receiptPeer != null) {
      _queueContentReceipt(receiptPeer, manifest.msgId ?? cid);
    }
    _forgetFetchSavePath(cid, owner: sink.saveOwner);
    _publishContentReceived(
      cid,
      manifest.name,
      progressTotal: progressTotal ?? manifest.size,
      savedToPath: savedPath,
    );
    if (reseed) _clearGroupPullSources(cid);
    devLog(
      () =>
          'xVeil[content]: COMPLETE ${cid.substring(0, 12)} '
          '(${manifest.size}B) saved to $savedPath',
    );
    return true;
  }

  Future<bool> _finishReceived(
    NodeId peer,
    ContentManifest m,
    _FetchSink? sink, {
    required bool Function() stillCurrent,
    Iterable<NodeId>? verifiedSources,
    bool completeSource = false,
    bool datagrams = false,
    bool verifiedOnDisk = false,
  }) async {
    if (!stillCurrent()) return false;
    // Stream headers usually describe only the blob. Keep the event ID
    // from this holder's offer when confirming it, if one is available.
    final ackId = m.msgId ?? _offered[m.contentId]?[peer]?.msgId ?? m.contentId;
    final actualSources = verifiedSources ?? <NodeId>[peer];
    final groupScoped = actualSources.any(
      (source) => _groupPullSourceAllowed(source, m.contentId),
    );
    // Never use a manifest, resumed suffix or partial contribution as
    // evidence of an independent private transfer.
    Future<void> recordSource({required bool stored}) async {
      if (groupScoped || !completeSource || m.pieceCount == 0) return;
      try {
        await _groupContent.recordPrivateSource(
          peer,
          m.contentId,
          stored: stored,
        );
      } catch (error) {
        devLog(
          () =>
              'xVeil[content]: reverse offer unavailable (${error.runtimeType})',
        );
      }
    }

    final progressTotal = datagrams ? m.pieceCount : m.size;
    if (sink != null) {
      final saved = await _finishPlainFile(
        m,
        sink,
        reseed: !datagrams,
        verifiedOnDisk: verifiedOnDisk,
        receiptPeer: groupScoped ? null : peer,
        progressTotal: progressTotal,
        stillCurrent: stillCurrent,
      );
      if (saved && !datagrams) await recordSource(stored: false);
      return saved;
    }
    final consentEpoch = _realtimeControl._consentEpoch(peer);
    bool sameConsent() => _realtimeControl._consentCurrent(peer, consentEpoch);
    await _downloadResume.finalizeStored(m.contentId, (isCurrent) async {
      // A file from another of our devices belongs in its original
      // conversation. Surface the offer only for a direct, incoming file.
      final surfaceOffer =
          !groupScoped && sameConsent() && !await _isSiblingDevice(peer);
      if (!isCurrent()) return;
      await _persistReceivedContent(
        peer,
        m,
        surfaceOffer: surfaceOffer && sameConsent(),
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return;
      if (!groupScoped && sameConsent()) {
        if (surfaceOffer) await recordSource(stored: true);
        if (!isCurrent()) return;
        if (sameConsent()) _queueContentReceipt(peer, ackId);
      }
      unawaited(_groupContent.reportVerifiedSources(m.contentId, actualSources));
      _clearGroupPullSources(m.contentId);
      if (await _consumeParkedPlainFileSave(m.contentId) || !isCurrent()) return;
      _publishContentReceived(m.contentId, m.name, progressTotal: progressTotal);
      devLog(
        () =>
            'xVeil[content]: COMPLETE ${m.contentId.substring(0, 12)} '
            '(${m.size}B) stored',
      );
    });
    // The local finalizer owns the committed bytes, including any retry after
    // a storage error. Only it can publish success or send the receipt.
    return true;
  }

  /// Read EXACTLY [n] bytes (looping); null on EOF before [n] arrives.

  Future<void> _onPieceChunk(NodeId peer, PieceChunkFrame f) async {
    final fetch = _contentFetching.active(f.contentId);
    if (fetch == null) {
      // The manifest never arrived (or this content was already completed/
      // deleted): we hold no reassembler, so the chunk is dropped. A burst of
      // these means a LOST MANIFEST — the receiver can't reassemble or
      // re-request without it.
      devLog(
        () =>
            'xVeil[content]: pieceChunk DROPPED — no manifest/fetch for '
            '${f.contentId.substring(0, 12)} (p${f.pieceIndex} c${f.chunkIndex})',
      );
      return; // not fetching this content
    }
    if (fetch.peer != peer) return;
    final sink = fetch.sink;
    if (sink != null && !_ownsFetchSavePath(f.contentId, sink)) return;
    final piece = fetch.xfer.addChunk(
      f.pieceIndex,
      f.chunkIndex,
      f.chunkCount,
      f.data,
      onNewChunk: () => _contentFetching.touch(f.contentId),
      onHashMismatch: () => _contentFetching.noteHashMismatch(f.contentId),
    );
    if (piece != null) {
      // Stream the verified piece STRAIGHT to its destination; the reassembler
      // keeps no piece bytes, so the whole file never sits in RAM (any size).
      final m = fetch.manifest;
      try {
        if (sink != null) {
          // UNENCRYPTED download → write the piece to the user's plaintext file
          // at its byte offset; nothing is kept in the app.
          await sink.write(f.pieceIndex * m.pieceSize, piece);
        } else {
          // Store via the Storage port (encrypted on-disk tier / in-volume).
          await _storage.storeVerifiedFilePiece(m, f.pieceIndex, piece);
        }
      } catch (e) {
        devLog(
          () =>
              'xVeil[content]: piece ${f.pieceIndex} store/write failed '
              'for ${m.contentId.substring(0, 12)}: $e',
        );
        await _contentFetching.failWrite(fetch, e);
        return;
      }
      if (!identical(_contentFetching.active(f.contentId)?.xfer, fetch.xfer) ||
          (sink != null && !_ownsFetchSavePath(f.contentId, sink))) {
        return;
      }
      _contentFetching.noteSavedPiece(f.contentId);
      if (piece.isNotEmpty) {
        _fileActivity.received(piece.length);
        _downloadResume.noteSavedProgress(f.contentId);
      }
      devLog(
        () =>
            'xVeil[content]: piece ${f.pieceIndex} VERIFIED+'
            '${fetch.sink != null ? 'WRITTEN' : 'STORED'} for '
            '${m.contentId.substring(0, 12)} '
            '(${fetch.xfer.verifiedCount}/${fetch.xfer.pieceCount})',
      );
      if (!fetch.xfer.isComplete && !_contentProgress.isClosed) {
        _contentProgress.add((
          contentId: f.contentId,
          done: fetch.xfer.verifiedCount,
          total: fetch.xfer.pieceCount,
        ));
      }
    }
    if (!fetch.xfer.isComplete) return;
    final cid = f.contentId;
    _contentFetching.take(cid);
    bool stillCurrent() => !_disposed && !_cancelledDownloads.contains(cid);
    try {
      await _finishReceived(
        fetch.peer,
        fetch.manifest,
        sink,
        stillCurrent: stillCurrent,
        datagrams: true,
        completeSource: fetch.singleSource,
      );
    } catch (_) {
      if (stillCurrent()) _reportContentDownloadFailure(cid);
      rethrow; // Inbound dispatch records the storage failure.
    }
  }

  /// Finalize a content transfer after all verified pieces are stored.
  /// Ordinary 1:1 transfers ensure the OFFER exists; group-scoped pulls retain
  /// the same manifest/serving state without creating a direct-chat row.
  Future<void> _persistReceivedContent(
    NodeId peer,
    ContentManifest m, {
    bool surfaceOffer = true,
    required bool Function() isCurrent,
  }) async {
    if (surfaceOffer) {
      await _surfaceFileOffer(peer, m, route: 'persisted');
    } else {
      devLog(
        () =>
            'xVeil[content]: group download kept out of 1:1 chat '
            '${m.contentId.substring(0, 12)} <- ${peer.short}',
      );
    }
    // Keep the offer and the pending download until the manifest is durable.
    // Its piece hashes are needed to verify the local copy after a restart.
    if (!isCurrent()) return;
    await _writeServeManifest(m);
    if (!isCurrent()) return;
    _contentAvailability.forgetOffer(m.contentId);
    _serving[m.contentId] = (
      manifest: m,
      source: null,
      sourceRecord: null,
      servedAt: _retryNow(),
    );
    _evictServing();
    _ensureContentTimer();
    _signal();
  }

  /// Surface a received file as an incoming filePost — an OFFER carrying the
  /// descriptor (name/size + the contentId to download on demand), NOT the blob.
  /// Idempotent on the sender's per-send msgId. A re-send of previously-DELETED
  /// content surfaces as a NEW message (A); a re-delivery of the SAME (deleted)
  /// event stays gone. The "downloaded" state is derived from hasFile(contentId),
  /// so no message rewrite is needed when the blob later lands.
  Future<_FileOfferAdmission> _surfaceFileOffer(
    NodeId peer,
    ContentManifest m, {
    required String route,
  }) async {
    return _surfaceFileOfferFields(
      peer,
      route: route,
      contentId: m.contentId,
      name: m.name,
      size: m.size,
      msgId: m.msgId,
      seq: m.seq,
      ts: m.ts,
      thumb: m.thumbB64,
    );
  }

  /// Does this conversation already show [contentId], under any id?
  ///
  /// Asked only when an arrival brought no per-send id of its own, so the row
  /// it would create is keyed by the content hash and would sit beside the one
  /// the sender's id already made.
  Future<bool?> _existingFileOfferAdmission(NodeId peer, String contentId) async {
    final rows = await _storage.loadMessages(peer.hex);
    final setting = await disappearingOf(peer);
    final now = _now();
    var any = false;
    for (final row in rows) {
      if (row.fileContentId != contentId && row.fileId != contentId) continue;
      any = true;
      if (!setting.hasExpired(row.timestamp, now)) return true;
    }
    // No matching row means this may be a genuine legacy offer. A matching
    // but expired row gives no permission to revive its download anonymously.
    return any ? false : null;
  }

  Future<_FileOfferAdmission> _surfaceFileOfferFields(
    NodeId peer, {

    /// Which arrival produced this row. Four different ones can, and the id a
    /// row gets is `msgId ?? contentId` — so two arrivals that disagree about
    /// carrying a msgId make TWO rows for one file, which is what a user saw
    /// as a video note "sent twice", with the list reshuffling around them.
    required String route,
    required String contentId,
    required String name,
    required int size,
    String? msgId,
    int? seq,
    int? ts,
    String? thumb,
  }) async {
    // The manifest's seq is a peer's number like any other — the single funnel
    // for both the full manifest and the compact ref, so neither route can
    // land an out-of-range slot.
    if (!isAcceptableWireSeq(seq)) return _FileOfferAdmission.rejected;
    final msgIdOrContent = msgId ?? contentId; // legacy sender → hash id
    if (await _inboundExpiry.post(
      peer,
      msgIdOrContent,
      _wireSentAtMs(ts),
      seq,
    )) {
      return _FileOfferAdmission.rejected;
    }
    // A rejected/deleted event must not become permission to auto-download.
    // Keep this decision per message, never as a global content-ID ban.
    if (await _mutations.discardDeletedFilePost(peer, msgIdOrContent, seq)) {
      return _FileOfferAdmission.rejected;
    }
    // No msgId means this row would be keyed by the CONTENT HASH, and four
    // different arrivals can surface a file. When one of them carries the
    // sender's per-send id and another does not, the two keys disagree and the
    // same file becomes TWO rows — measured on the stand:
    //
    //   offered 2d01fce1523e as msg 238610a8 seq=126  via=manifest
    //   offered 2d01fce1523e as msg 2d01fce1 seq=null via=persisted
    //
    // A user saw that as one video note arriving twice, and the list
    // reshuffling around it: the second row carries no seq, so storage
    // allocates a local one and the two land in different (author, seq)
    // streams, which is the display order's key.
    //
    // Only the ANONYMOUS arrival defers. A genuine re-send of the same bytes
    // carries a fresh per-send id and still surfaces as a new message — that
    // is deliberate (a cleared file re-sent must reappear) and has its own
    // test; this branch cannot reach it.
    final existing = msgId == null
        ? await _existingFileOfferAdmission(peer, contentId)
        : null;
    if (existing != null) {
      devLog(
        () =>
            'xVeil[content]: offer skip ${contentId.substring(0, 12)} '
            'via=$route — already surfaced under the sender\'s own id, and '
            'this arrival carries none <- ${peer.short}',
      );
      return existing
          ? _FileOfferAdmission.existing
          : _FileOfferAdmission.rejected;
    }
    if (await _mirrorStoredMessageIfPresent(peer, msgIdOrContent)) {
      devLog(
        () =>
            'xVeil[content]: offer skip ${contentId.substring(0, 12)} '
            'msg ${msgIdOrContent.substring(0, 8)} already stored <- ${peer.short}',
      );
      return _FileOfferAdmission.existing;
    }
    if (await _storage.isMessageDeleted(peer.hex, msgIdOrContent)) {
      devLog(
        () =>
            'xVeil[content]: offer skip ${contentId.substring(0, 12)} '
            'msg ${msgIdOrContent.substring(0, 8)} deleted <- ${peer.short}',
      );
      return _FileOfferAdmission.rejected;
    }
    final stored = await _store(
      peer,
      MessageDirection.incoming,
      '📎 $name',
      MessageStatus.delivered,
      fileContentId: contentId,
      fileSize: size,
      fileName: name,
      thumb: thumb,
      id: msgIdOrContent,
      seq: seq,
      // The manifest's `mts` is UNBOUND — deliberately absent from the contentId
      // (see ContentManifest), so a manifest that hashes correctly still carries
      // a completely unauthenticated send-time. Through the same receive-time
      // bound as every other wire stamp, not a bare fromMillisecondsSinceEpoch.
      timestamp: _wireSentAtMs(ts) ?? _now(),
      claimedSentAtMs: ts,
    );
    if (stored == null) return _FileOfferAdmission.rejected;
    _emitIncoming(
      peer,
      '📎 $name',
      isFile: true,
      fileName: name,
      sidecar: thumb,
    );
    _signal();
    devLog(
      () =>
          'xVeil[content]: offered ${contentId.substring(0, 12)} as msg '
          '${msgIdOrContent.substring(0, 8)} seq=$seq via=$route '
          '${msgId == null ? "(msgId ABSENT — the row is keyed by the content "
                    "hash, so an arrival that HAS one becomes a SECOND row)" : ""}'
          '(${size}B) <- ${peer.short}',
    );
    return _FileOfferAdmission.inserted;
  }
}

enum _FileOfferAdmission { rejected, existing, inserted }

/// A verified piece reached local storage, where the write failed. The
/// persisted request can retry without switching the transfer protocol.
final class _DownloadPieceWriteFailure implements Exception {
  const _DownloadPieceWriteFailure(this.cause);

  final Object cause;
}

/// The peer answered the marked request with a legacy manifest-only response.
class _LegacyContentStream implements Exception {
  const _LegacyContentStream();
}
