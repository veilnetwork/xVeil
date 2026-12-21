part of 'messaging_core.dart';

typedef _ActiveContentFetch = ({
  ContentManifest manifest,
  ContentTransfer xfer,
  NodeId peer,
  bool singleSource,
  _FetchSink? sink,
  String? requestId,
});

class _ContentDatagramProbe {
  _ContentDatagramProbe(this.peer, this.transfer, this.isCurrent);

  final NodeId peer;
  final ContentTransfer transfer;
  final bool Function() isCurrent;
  final verified = Completer<void>();

  int get pieceIndex => transfer.pieceCount - 1;

  bool accept(NodeId source, PieceChunkFrame chunk) {
    if (source != peer ||
        chunk.pieceIndex != pieceIndex ||
        verified.isCompleted ||
        !isCurrent()) {
      return false;
    }
    final manifest = transfer.manifest;
    if (chunk.chunkIndex < 0 ||
        chunk.chunkIndex >= manifest.chunkCount(pieceIndex)) {
      return false;
    }
    if (chunk.data.length != manifest.chunkLength(pieceIndex, chunk.chunkIndex)) {
      return false;
    }
    if (transfer.addChunk(
          pieceIndex,
          chunk.chunkIndex,
          chunk.chunkCount,
          chunk.data,
        ) !=
        null) {
      verified.complete();
    }
    return true;
  }
}

/// Owns receive-side datagram reassembly and plaintext sink handles.
///
/// Stream/range pulls remain in [MessagingService]. This registry centralizes
/// stale eviction, chunk re-request cadence and teardown for the conservative
/// piece fallback so a sink never disappears through a bare map removal.
class _MessagingContentFetching {
  _MessagingContentFetching(this._owner);

  final MessagingService _owner;

  static const _staleTimeout = Duration(minutes: 5);
  static const _maxConsecutiveHashFailures = 3;

  final Map<String, _ActiveContentFetch> _entries = {};
  final Map<String, Set<NodeId>> _chunkLayoutReoffers = {};
  final Map<String, _ContentDatagramProbe> _probes = {};
  final Map<String, DateTime> _activity = {};
  final Map<String, int> _hashFailures = {};
  final Set<String> _writingRequests = {};
  final Set<Future<void>> _pendingCloses = {};
  Timer? _timer;

  /// How long after the LAST arriving chunk we treat a burst as finished.
  ///
  /// A serve that ends short leaves the receiver already knowing which chunks
  /// are missing, yet the periodic tick made it sit on that knowledge for up to
  /// [MessagingService._contentReRequestInterval]. Asking as soon as the flow
  /// goes quiet turns that wait into this delay.
  ///
  /// Each arriving chunk postpones this one-shot trigger. Stream fallbacks
  /// also arm it once before receiving any chunks, since the first request can
  /// overlap the holder's previous serve.
  static const _quiescentDelay = Duration(seconds: 2);

  final Map<String, Timer> _quiescent = {};
  final Map<String, ({Duration duration, Timer timer})> _idleDeadlines = {};

  int get count => _entries.length;

  bool contains(String contentId) => _entries.containsKey(contentId);

  _ActiveContentFetch? active(String contentId) => _entries[contentId];

  bool acceptProbeChunk(NodeId peer, PieceChunkFrame chunk) =>
      _probes[chunk.contentId]?.accept(peer, chunk) ?? false;

  bool requestUpdatedChunkLayout(NodeId peer, PieceChunkFrame chunk) {
    final cid = chunk.contentId;
    final fetch = _entries[cid];
    if (fetch == null || fetch.peer != peer) return false;
    final index = chunk.pieceIndex;
    final manifest = fetch.manifest;
    if (index < 0 ||
        index >= manifest.pieceCount ||
        fetch.xfer.isVerified(index) ||
        chunk.chunkIndex < 0 ||
        chunk.chunkIndex >= chunk.chunkCount ||
        chunk.data.isEmpty) {
      return false;
    }
    final expectedCount = manifest.chunkCount(index);
    if (chunk.chunkCount == expectedCount &&
        chunk.data.length == manifest.chunkLength(index, chunk.chunkIndex)) {
      return false;
    }
    final requestId = fetch.requestId;
    if (requestId == null ||
        !ownsRequest(peer.hex, requestId) ||
        !_chunkLayoutReoffers.putIfAbsent(cid, () => {}).add(peer)) {
      return false;
    }
    // The content ID authenticates piece hashes, not the sender's chunk size.
    // Keep the normal requests running until we get a new authenticated offer.
    unawaited(
      _owner._contentAvailability
          .requestContentReoffer(
            peer,
            cid,
            isWanted: () => ownsRequest(peer.hex, requestId),
          )
          .then<void>(
            (_) {},
            onError: _owner._contentAvailability._reportReofferFailure,
          ),
    );
    return true;
  }

  // Committed pieces are never buffered again. Bound the outstanding
  // payload, including when a large stream has only a small tail left.
  bool fitsDatagrams(ContentManifest manifest, int verifiedPrefix) =>
      verifiedPrefix == 0
      ? manifest.size <= kMaxIncomingFileBytes
      : verifiedPrefix > 0 &&
            verifiedPrefix < manifest.pieceCount &&
            manifest.size - verifiedPrefix * manifest.pieceSize <=
                kMaxIncomingFileBytes;

  /// Returns null if the datagram route returned a verified piece first.
  Future<T?> raceStreamStart<T extends Object>(
    NodeId peer,
    ContentManifest manifest,
    bool Function() isCurrent,
    Future<T> streamStart, {
    required void Function() onProbeSent,
    required int probeBudget,
    int verifiedPrefix = 0,
    bool groupRetry = false,
  }) async {
    final cid = manifest.contentId;
    if (manifest.size <= 0 ||
        !fitsDatagrams(manifest, verifiedPrefix) ||
        _probes.containsKey(cid) ||
        contains(cid)) {
      return streamStart;
    }
    late final _ContentDatagramProbe probe;
    bool canProbe() =>
        identical(_probes[cid], probe) &&
        !contains(cid) &&
        (!groupRetry || _owner._groupPullSourceAllowed(peer, cid)) &&
        isCurrent() &&
        !_owner._contentAvailability.isGoneSource(cid, peer.hex);
    probe = _ContentDatagramProbe(peer, ContentTransfer(manifest), canProbe);
    _probes[cid] = probe;

    late Timer timer;
    var remaining = probeBudget;
    Future<void> request() async {
      if (!canProbe() ||
          (groupRetry &&
              (await _owner._storage.getContact(peer))?.status !=
                  ContactStatus.accepted) ||
          !await _owner._eligiblePullSource(peer, cid) ||
          !canProbe()) {
        return;
      }
      onProbeSent();
      remaining--;
      try {
        await _owner._send(
          peer,
          pieceRequestEnvelope(
            contentId: cid,
            indices: [probe.pieceIndex],
          ).encode(),
          admitTransport: canProbe,
          warmDirectRoute: false,
        );
      } finally {
        // A relay may accept our request before the holder reconnects.
        // Never overlap sends. Recheck membership and consent on each try.
        if (remaining > 0 && canProbe() && !probe.verified.isCompleted) {
          timer = Timer(
            Duration(seconds: remaining > 1 ? 3 : 6),
            () => request().ignore(),
          );
        }
      }
    }

    // Let a healthy stream answer first. On a stalled handshake, the last
    // piece is the smallest positive proof we can request from this holder.
    timer = Timer(const Duration(seconds: 2), () => request().ignore());
    try {
      return await Future.any<T?>([
        streamStart,
        probe.verified.future.then<T?>((_) => null),
      ]);
    } finally {
      timer.cancel();
      if (identical(_probes[cid], probe)) _probes.remove(cid);
    }
  }

  bool refreshManifest(NodeId peer, ContentManifest manifest) {
    final cid = manifest.contentId;
    final current = _entries[cid];
    if (current == null) return false;
    final oldRequest = current.requestId;
    // A timed fallback can retry alternate offers if the current holder stalls.
    // Keep that request with its chosen holder until it expires or goes away.
    if (peer != current.peer &&
        oldRequest != null &&
        _idleDeadlines.containsKey(cid)) {
      return true;
    }
    final transfer = current.xfer.withChunkLayout(manifest);
    final keepRequest =
        oldRequest != null &&
        peer == current.peer &&
        identical(transfer, current.xfer);
    final refreshed = (
      manifest: manifest,
      xfer: transfer,
      peer: peer,
      singleSource: current.singleSource && peer == current.peer,
      sink: current.sink,
      requestId: keepRequest ? oldRequest : _newRequestId(cid),
    );
    _entries[cid] = refreshed;
    if (peer != current.peer) _hashFailures.remove(cid);
    if (!keepRequest) {
      if (oldRequest != null) {
        _owner._retireOutboxFrame(current.peer.hex, oldRequest);
      }
      unawaited(_reRequestOne(refreshed));
    }
    return true;
  }

  void waitForHolderManifest(String contentId, NodeId peer) {
    final current = _entries[contentId];
    if (current == null || current.peer != peer) return;
    final requestId = current.requestId;
    if (requestId == null) return;
    _entries[contentId] = (
      manifest: current.manifest,
      xfer: current.xfer,
      peer: current.peer,
      singleSource: current.singleSource && peer == current.peer,
      sink: current.sink,
      requestId: null,
    );
    _owner._retireOutboxFrame(peer.hex, requestId);
  }

  String add(
    String contentId, {
    required ContentManifest manifest,
    required ContentTransfer xfer,
    required NodeId peer,
    required _FetchSink? sink,
    Duration? idleTimeout,
  }) {
    final requestId = _newRequestId(contentId);
    if (!_entries.containsKey(contentId)) _owner._fileActivity.enter();
    _entries[contentId] = (
      manifest: manifest,
      xfer: xfer,
      peer: peer,
      singleSource: xfer.verifiedCount == 0,
      sink: sink,
      requestId: requestId,
    );
    _activity[contentId] = _owner._retryNow();
    if (idleTimeout != null) {
      _armIdleDeadline(contentId, idleTimeout);
      _armQuiescent(contentId);
    }
    return requestId;
  }

  void touch(String contentId) {
    _activity[contentId] = _owner._retryNow();
    final idle = _idleDeadlines[contentId];
    if (idle != null) _armIdleDeadline(contentId, idle.duration);
    _armQuiescent(contentId);
  }

  void noteSavedPiece(String contentId) => _hashFailures.remove(contentId);

  void noteHashMismatch(String contentId) {
    final failures = (_hashFailures[contentId] ?? 0) + 1;
    if (failures < _maxConsecutiveHashFailures) {
      _hashFailures[contentId] = failures;
      return;
    }
    // Fragments reset the idle deadline. Repeated verification failures need
    // their own bound so a holder cannot keep an unusable fetch active.
    devLog(
      () => 'xVeil[content]: stopped datagram fetch after $failures '
          'consecutive invalid pieces',
    );
    unawaited(_expire(contentId));
  }

  void _armIdleDeadline(String contentId, Duration duration) {
    _idleDeadlines.remove(contentId)?.timer.cancel();
    _idleDeadlines[contentId] = (
      duration: duration,
      timer: Timer(duration, () => unawaited(_expire(contentId))),
    );
  }

  /// Re-arm the "burst went quiet" one-shot for this content.
  void _armQuiescent(String contentId) {
    _quiescent.remove(contentId)?.cancel();
    _quiescent[contentId] = Timer(_quiescentDelay, () {
      _quiescent.remove(contentId);
      final fetch = _entries[contentId];
      if (fetch == null) return; // completed or discarded while we waited
      unawaited(_reRequestOne(fetch));
    });
  }

  void _cancelQuiescent(String contentId) =>
      _quiescent.remove(contentId)?.cancel();

  static const requestPrefix = 'creq:';

  // Keep one outbox row per fetch and holder, including across timer ticks.
  // A later fetch or holder gets its own ACK identity.
  String _newRequestId(String contentId) =>
      '$requestPrefix$contentId:${_uuid.v4()}';

  bool ownsRequest(String peerHex, String frameId) {
    final separator = frameId.indexOf(':', requestPrefix.length);
    if (_owner._disposed || separator < 0) return false;
    final cid = frameId.substring(requestPrefix.length, separator);
    final fetch = _entries[cid];
    if (fetch == null ||
        fetch.requestId != frameId ||
        fetch.peer.hex != peerHex ||
        _owner._contentAvailability.isGoneSource(cid, peerHex) ||
        _owner._cancelledDownloads.contains(cid)) {
      return false;
    }
    final sink = fetch.sink;
    return sink == null || _owner._ownsFetchSavePath(cid, sink);
  }

  _ActiveContentFetch? take(String contentId) {
    _chunkLayoutReoffers.remove(contentId);
    _activity.remove(contentId);
    _hashFailures.remove(contentId);
    _idleDeadlines.remove(contentId)?.timer.cancel();
    _cancelQuiescent(contentId);
    final fetch = _entries.remove(contentId);
    if (fetch != null) _owner._fileActivity.leave();
    final requestId = fetch?.requestId;
    if (fetch != null && requestId != null) {
      // Done, discarded or stale — either way stop asking. This is the single
      // removal point for a fetch, which is why the retire belongs here rather
      // than at each of its callers.
      _owner._retireOutboxFrame(fetch.peer.hex, requestId);
    }
    return fetch;
  }

  Future<_ActiveContentFetch?> discard(String contentId) async {
    final fetch = take(contentId);
    if (fetch?.sink != null) await _close(fetch!.sink!);
    return fetch;
  }

  Future<void> evictStale({String? restarting}) async {
    final cutoff = _owner._retryNow();
    final closing = <Future<void>>[];
    for (final contentId in _entries.keys.toList(growable: false)) {
      final last = _activity[contentId];
      if (last == null || cutoff.difference(last) <= _staleTimeout) continue;
      final expiry = _expire(contentId, restarting: contentId == restarting);
      // A retry of this exact content must join its retired destination.
      // Other files have independent destinations and may proceed. The
      // outstanding close is still tracked by _pendingCloses for teardown.
      if (contentId == restarting) {
        closing.add(expiry);
      } else {
        unawaited(expiry);
      }
    }
    await Future.wait(closing);
  }

  Future<void> failWrite(_ActiveContentFetch fetch, Object error) async {
    final cid = fetch.manifest.contentId;
    if (_entries[cid] != fetch) return;
    await _expire(cid, writeError: error);
  }

  Future<void> _expire(
    String contentId, {
    bool restarting = false,
    Object? writeError,
  }) async {
    final fetch = take(contentId);
    if (fetch == null) return;
    final sink =
        fetch.sink ?? _owner._contentAvailability.takeParkedFileSave(contentId);
    final ownsDestination =
        sink == null || _owner._ownsFetchSavePath(contentId, sink);
    final path = _owner._fetchSavePath[contentId]?.path;
    if (sink != null) {
      _owner._forgetFetchSavePath(contentId, owner: sink.saveOwner);
    }
    // The persisted request and partial bytes are available for the retry.
    if (!restarting &&
        ownsDestination &&
        !_owner._disposed &&
        !_owner._cancelledDownloads.contains(contentId)) {
      if (writeError == null) {
        _owner._downloadResume.noteDatagramFailure(contentId, fetch.peer);
      } else if (fetch.sink != null && writeError is FileSystemException) {
        _owner._downloadResume.reportDestinationWriteDenied(
          contentId,
          writeError,
          path: path,
        );
      }
      _owner._reportContentDownloadFailure(
        contentId,
        sourceFailure: writeError == null,
      );
    }
    if (sink != null) {
      _owner._pullStarted(contentId);
      try {
        await _close(sink);
      } finally {
        _owner._pullEnded(contentId);
      }
    }
  }

  void ensureTimer() {
    _timer ??= Timer.periodic(
      _owner._contentReRequestInterval,
      (_) => unawaited(_reRequest()),
    );
  }

  Future<void> _reRequest() async {
    await evictStale();
    if (_entries.isEmpty) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    for (final fetch in _entries.values.toList(growable: false)) {
      unawaited(_reRequestOne(fetch));
    }
  }

  /// Ask [fetch]'s holder for the chunks this side is still missing.
  ///
  /// Driven by two things: the periodic tick, and a burst going quiet. Both land
  /// on the same durable frame id, so however often they fire the outbox keeps
  /// ONE row per content rather than a queue of stale bitmaps.
  Future<void> _reRequestOne(_ActiveContentFetch fetch) async {
    final requestId = fetch.requestId;
    if (requestId == null || !ownsRequest(fetch.peer.hex, requestId)) return;
    // Window the re-request to a few unverified pieces and ask for only their
    // missing chunks. This keeps both the request and sender burst bounded.
    final pieces = fetch.xfer.nextUnverifiedPieces(
      MessagingService._reRequestPieceWindow,
    );
    if (pieces.isEmpty) return;
    if (!_writingRequests.add(requestId)) return;
    final bitmaps = {
      for (final piece in pieces) piece: fetch.xfer.missingChunkBitmap(piece),
    };
    final remaining = fetch.xfer.pieceCount - fetch.xfer.verifiedCount;
    devLog(
      () =>
          'xVeil[content]: re-request '
          '${fetch.manifest.contentId.substring(0, 12)} — chunk-granular over '
          'pieces $pieces ($remaining/${fetch.manifest.pieceCount} unverified) '
          '-> ${fetch.peer.short}',
    );
    // DURABLE, not a bare live send.
    //
    // This was `_send` — live only, no offline path at all — while every
    // other control frame toward the same peer was being deposited at their
    // mailbox. So a transfer whose holder was not directly reachable stalled
    // forever: the receiver asked every 20 s, the request never left the
    // machine in any form that could arrive, and the sender sat waiting to be
    // asked. Reproduced on the stand: a 120 KB file, 8 re-requests over 140 s,
    // not one of them seen by the holder, while `p2p:ep:` and `ack:` frames to
    // that same peer deposited fine.
    try {
      await _owner.sendDurable(
        fetch.peer,
        requestId,
        pieceRequestEnvelope(
          contentId: fetch.manifest.contentId,
          bitmaps: bitmaps,
        ),
        awaitLive: false,
      );
    } catch (error) {
      devLog(
        () => 'xVeil[content]: chunk request deferred (${error.runtimeType})',
      );
    } finally {
      _writingRequests.remove(requestId);
    }
  }

  Future<void> clear() async {
    _timer?.cancel();
    _timer = null;
    for (final timer in _quiescent.values) {
      timer.cancel();
    }
    _quiescent.clear();
    for (final deadline in _idleDeadlines.values) {
      deadline.timer.cancel();
    }
    _idleDeadlines.clear();
    _probes.clear();
    _chunkLayoutReoffers.clear();
    final sinks = Set<_FetchSink>.identity();
    for (final fetch in _entries.values) {
      if (fetch.sink != null) sinks.add(fetch.sink!);
    }
    for (var i = 0; i < _entries.length; i++) {
      _owner._fileActivity.leave();
    }
    _entries.clear();
    _activity.clear();
    _hashFailures.clear();
    await Future.wait([
      ..._pendingCloses,
      for (final sink in sinks) _close(sink),
    ]);
  }

  Future<void> _close(_FetchSink sink) {
    final pending = _closeQuietly(sink);
    _pendingCloses.add(pending);
    unawaited(pending.whenComplete(() => _pendingCloses.remove(pending)));
    return pending;
  }

  Future<void> _closeQuietly(_FetchSink sink) async {
    try {
      await sink.close();
    } catch (_) {}
  }
}
