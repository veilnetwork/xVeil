part of 'messaging_core.dart';

typedef _OutboxRedrive = ({
  NodeId peer,
  OutboxFrame frame,
  bool callSignal,
  bool contactIdentity,
  Object consentEpoch,
  String? restoreRequestId,
  NostrChatRoute? groupMailbox,
  bool returningGroup,
});

typedef _OutboxLiveLane = ({String peerHex, bool call});

/// A persisted/display date and its process-local scheduling projection.
typedef _SilenceMark = ({DateTime wall, DateTime elapsed});

class _ReplicationSliceAcks {
  _ReplicationSliceAcks(this.count)
    : _known = Uint8List((count + 7) >> 3),
      _acknowledged = Uint8List((count + 7) >> 3);
  final int count;
  final Uint8List _known;
  final Uint8List _acknowledged;
  int ackCount = 0;

  bool knows(int index) =>
      index >= 0 &&
      index < count &&
      (_known[index >> 3] & (1 << (index & 7))) != 0;
  void noteKnown(int index) => _known[index >> 3] |= 1 << (index & 7);
  void noteAck(int index) {
    final mask = 1 << (index & 7);
    if ((_acknowledged[index >> 3] & mask) == 0) {
      _acknowledged[index >> 3] |= mask;
      ackCount++;
    }
  }
}

/// A flush owns a snapshot, not a lease to send rows after their ACK. Track
/// changes even while that snapshot is being read. Nothing survives the pass.
class _OutboxFlushSnapshot {
  final _candidates = <String>{};
  Set<String>? _changedWhileReading = {};
  Set<String> _readInvalidations = const {};
  var _changedBytes = 0;
  var _cancelled = false;

  void invalidate(String key) {
    _candidates.remove(key);
    final changed = _changedWhileReading;
    if (_cancelled || changed == null || changed.contains(key)) return;
    // A slow read must not retain an unbounded stream of unrelated ACK IDs.
    // Overflow postpones this pass; the next pass reads authoritative rows.
    final bytes = 64 + 2 * key.length;
    if (changed.length >= 256 || _changedBytes + bytes > 64 * 1024) {
      cancel();
      return;
    }
    changed.add(key);
    _changedBytes += bytes;
  }

  bool capture(List<OutboxFrame> rows) {
    if (_cancelled) return false;
    final changed = _changedWhileReading!;
    _readInvalidations = changed;
    _changedWhileReading = null;
    for (final row in rows) {
      final key = _MessagingOutbox._key(row.peerHex, row.frameId);
      if (!changed.contains(key)) _candidates.add(key);
    }
    return true;
  }

  bool contains(String peer, String id) =>
      !_cancelled && _candidates.contains(_MessagingOutbox._key(peer, id));

  bool changedDuringRead(String key) => _readInvalidations.contains(key);

  void cancel() {
    _cancelled = true;
    _candidates.clear();
    _readInvalidations = const {};
    _changedWhileReading = null;
  }
}

class _LiveOutboxAttempt {
  _LiveOutboxAttempt(this.frameId);

  final String frameId;
  bool invalidated = false;
}

enum _OutboxRecovery { callsOnly, full }

/// Durable control-frame persistence, deduplication, acknowledgement and
/// bounded live re-drive.
///
/// Chat messages retain their event-log outbox. This subsystem owns the
/// parallel durable path used by control frames such as accepts, edits, call
/// transitions, group requests and replication records.
class _MessagingOutbox {
  _MessagingOutbox(this._owner);

  final MessagingService _owner;
  late final _editExpiry = _MessageEditExpiry(this);
  final _retirements = AsyncTasks();

  _OutboxFlushSnapshot? _flushSnapshot;
  _OutboxFlushSnapshot? _callRecoverySnapshot;
  bool _pendingFullRecovery = false;
  bool _pendingCallRecovery = false;
  final _acceptanceRoutesToRetry = <String, NodeId>{};
  bool _readingAcceptanceRoutes = false;

  // A wait deadline does not cancel the underlying transport future. Keep
  // the recipient occupied until that future actually settles, across flush
  // passes, so late operations cannot pile up behind repeated deadlines.
  final _activeLiveLanes = <_OutboxLiveLane, _LiveOutboxAttempt>{};

  static _OutboxLiveLane _laneFor(String peerHex, String frameId) => (
    peerHex: peerHex,
    call: _MessagingMailboxDelivery.isCallSignalId(frameId),
  );

  bool hasActiveLiveFrame(OutboxFrame frame) =>
      _activeLiveLanes[_laneFor(frame.peerHex, frame.frameId)]?.frameId ==
      frame.frameId;

  final _requestSends = <String, int>{};

  // The caller's live-leg deadline can expire while the transport is still
  // sending. Exclude overlapping accelerated attempts for that greeting,
  // but preserve the normal retry deadline if the first send never settles.
  Future<void> sendRequestLive(
    NodeId peer,
    String frameId,
    Uint8List wire,
    bool Function() isCurrent,
  ) {
    final key = _key(peer.hex, frameId);
    _requestSends[key] = (_requestSends[key] ?? 0) + 1;
    Future<void> send() async {
      try {
        await _owner._send(peer, wire, admitTransport: isCurrent);
      } finally {
        final count = _requestSends[key] ?? 0;
        if (count > 1) {
          _requestSends[key] = count - 1;
        } else {
          _requestSends.remove(key);
        }
      }
    }

    return boundedLiveLeg(send());
  }

  bool _sendingContactFrame(OutboxFrame frame) {
    if (frame.frameId.startsWith('accept:')) {
      return _owner._contactResponseQueue.isActive(frame.frameId);
    }
    if (!frame.frameId.startsWith('request:')) return false;
    final key = _key(frame.peerHex, frame.frameId);
    final backoff = _liveBackoff[key];
    return _requestSends.containsKey(key) &&
        backoff != null &&
        _owner._retryNow().isBefore(backoff.lastSentAt.add(_liveResend));
  }

  void _invalidateCandidate(String peerHex, String frameId) {
    final key = _key(peerHex, frameId);
    _flushSnapshot?.invalidate(key);
    _callRecoverySnapshot?.invalidate(key);
    final attempt = _activeLiveLanes[_laneFor(peerHex, frameId)];
    if (attempt != null && attempt.frameId == frameId) {
      attempt.invalidated = true;
    }
  }

  // Large replication slices share the endpoint's background source lane
  // with file bodies. Small group/control updates keep their normal path.
  // Derive this from durable wire kind so restart/re-drive keeps the lane;
  // it adds no persistent flag or relay-visible scheduling metadata.
  static bool _usesBackgroundLane(WireKind kind) =>
      kind == WireKind.groupEntryChunk || kind == WireKind.cloudDocumentChunk;

  static bool _backgroundWire(Uint8List wire) {
    try {
      return _usesBackgroundLane(WireEnvelope.decode(wire).kind);
    } catch (_) {
      return false;
    }
  }

  final Map<
    String,
    ({int count, DateTime nextAt, String peer, DateTime lastSentAt})
  >
  _liveBackoff = {};
  DateTime? _lastOverlayRecovery;

  // A silent peer can still have a reachable store-and-forward mailbox.
  // Mail attempts must neither spend its probe nor delay a later live dial.
  final _groupMailBackoff = <String, ({int count, DateTime nextAt})>{};

  final _groupSessionUntil = <String, DateTime>{};

  bool _returningGroup(OutboxFrame frame, DateTime now) {
    final until = _groupSessionUntil[frame.peerHex];
    if (until == null || !now.isBefore(until)) return false;
    final key = _key(frame.peerHex, frame.frameId);
    return _groupMailBackoff.containsKey(key) && !_liveBackoff.containsKey(key);
  }

  NostrChatRoute? _silentGroupMailbox(
    NodeId peer,
    OutboxFrame frame,
    DateTime now,
  ) {
    if (_owner._anonymous ||
        !(frame.frameId.startsWith('grp:') ||
            frame.frameId.startsWith('grpc:')) ||
        frame.wire.length > 16384) {
      return null;
    }
    final route = _owner.nostrRouteFor?.call(peer);
    if (route == null || route.peer != peer || !route.groups) return null;
    final backoff = _groupMailBackoff[_key(peer.hex, frame.frameId)];
    if (backoff != null && now.isBefore(backoff.nextAt)) return null;
    try {
      final envelope = WireEnvelope.decode(frame.wire);
      if (envelope.frameId != frame.frameId ||
          (envelope.kind != WireKind.groupEntry &&
              envelope.kind != WireKind.groupEntryChunk)) {
        return null;
      }
      return route;
    } catch (_) {
      return null;
    }
  }

  final Set<String> _seenFrames = {};

  /// Pending durable frames per peer, so a caller can ask how backed up a
  /// destination is without reading the whole outbox.
  ///
  /// Rebuilt from the authoritative list on every [flush] and adjusted in
  /// between, so it can lag by at most one flush interval — which is nothing
  /// next to the hundreds of frames the cap it feeds is measured in.
  final Map<String, int> _pendingByPeer = {};
  final Set<String> _pendingKeys = {};

  // Optional fast receipts are authorized by a locally authored call frame,
  // not by an incoming ACK's prefix. Bounded acceleration only: a miss keeps
  // the ordinary ACK path. Rebuilt from durable wire kinds after restart.
  final Set<String> _callReceiptKeys = {};
  // Group members need not be contacts. Keep their receipts separate from
  // the direct-call route recovery scheduler and its capacity.
  final Set<String> _groupCallReceiptKeys = {};

  void _rememberCallReceipt(String peerHex, String frameId, Uint8List wire) {
    final key = _key(peerHex, frameId);
    final group = frameId.startsWith('gcall:');
    if (!group && !frameId.startsWith('call:')) return;
    final keys = group ? _groupCallReceiptKeys : _callReceiptKeys;
    final kind = group ? WireKind.groupCallSignal : WireKind.callSignal;
    try {
      final envelope = WireEnvelope.decode(wire);
      if (envelope.kind != kind || envelope.frameId != frameId) {
        keys.remove(key);
        return;
      }
      if (keys.length >= 4096 && !keys.contains(key)) {
        keys.remove(keys.first);
      }
      keys.add(key);
    } catch (_) {
      keys.remove(key);
    }
  }

  bool hasRealtimeCallReceipt(String peerHex, String frameId) {
    final keys = frameId.startsWith('gcall:')
        ? _groupCallReceiptKeys
        : _callReceiptKeys;
    return keys.contains(_key(peerHex, frameId));
  }

  bool retireRealtimeCallReceipt(String peerHex, String frameId) {
    if (!hasRealtimeCallReceipt(peerHex, frameId)) return false;
    retire(peerHex, frameId);
    return true;
  }

  // Older receivers reply to an opted-in transfer with individual ACKs.
  // Keep ALL durable payloads until every slice is acknowledged: removing one
  // made a receiver restart leave an unreconstructable, retrying tail. Only
  // volatile progress is needed; losing it resends the complete durable copy.
  final _replicationSliceAcks = <String, _ReplicationSliceAcks>{};
  static const _maxReplicationSliceAckTransfers = 128;

  /// Whether [_pendingByPeer] has ever been filled from the store.
  ///
  /// It matters at start-up and nowhere else. The counter is refreshed by
  /// [flush], which first runs up to one interval after the service starts —
  /// and the replication burst that this counter exists to bound
  /// (`nudgeGroupSyncAll`) happens AT start-up, inside that window. Left
  /// unseeded the cap would read zero and wave through exactly the batch it is
  /// there to stop.
  bool _pendingSeeded = false;

  /// Fill the per-peer counts from the store if [flush] has not yet done it.
  Future<bool> ensurePendingCounted() async {
    if (_pendingSeeded) return true;
    try {
      final pending = await _owner._storage.pendingOutboxFrames();
      _pendingByPeer.clear();
      _pendingKeys.clear();
      for (final frame in pending) {
        _rememberReplicationDeadline(frame);
        _rememberCallReceipt(frame.peerHex, frame.frameId, frame.wire);
        _pendingKeys.add(_key(frame.peerHex, frame.frameId));
        _pendingByPeer[frame.peerHex] =
            (_pendingByPeer[frame.peerHex] ?? 0) + 1;
      }
      _pendingSeeded = true;
      return true;
    } catch (_) {
      // Unreadable store: leave it unseeded and try again next time rather
      // than admitting replication without knowing the backlog.
      return false;
    }
  }

  /// Pending durable frames held for [peerHex] as of the last [flush].
  int pendingFor(String peerHex) => _pendingByPeer[peerHex] ?? 0;

  /// How many undelivered replication frames one peer may hold before we stop
  /// queueing more for it.
  ///
  /// Replication fans a snapshot out to every member, so a member that never
  /// acks accumulates one batch per change, forever. Measured on the stand:
  /// 3473 frames and 9.56 MB queued to a device that had been wiped four days
  /// earlier, growing with every app start.
  ///
  /// NOTHING IS DROPPED and convergence is not weakened. A device that returns
  /// asks what it is missing — `nudgeGroupSyncAll` runs for every group at
  /// every app start — and the sender recomputes the answer against that
  /// device's own frontier. The queue was never the mechanism that brings two
  /// devices to the same state; it is only an optimisation for a peer that is
  /// briefly away, and this bounds it. Below the cap the behaviour is
  /// unchanged, so a device away for a day still finds everything waiting.
  static const _replicationBacklogCap = 256;

  // A "give up after N failed passes" rule lived here and was removed: it
  // counted a pass as failed only when the send THREW, and this send never
  // does — it returns as soon as the local node takes the frame, so an
  // unreachable peer is indistinguishable from a reachable one at that point.
  // The rule was inert against the very case it was written for (measured: 177
  // frames for a gone device, zero give-ups in nine minutes). Age is the only
  // honest signal, and it lives in `_retireStaleReplication`.

  /// Whether replication to [peerHex] should pause because its queue is not
  /// draining. See [_replicationBacklogCap].
  bool replicationBackedUpFor(String peerHex) =>
      pendingFor(peerHex) >= _replicationBacklogCap;

  /// Frames whose live leg has gone out but whose durable row is not written
  /// yet, and the subset of those the peer already acknowledged.
  ///
  /// `startLiveBeforeEnqueue` sends before persisting on purpose — call control
  /// must not queue behind a slow encrypted store. That opens a window: an ACK
  /// arriving inside it retires a frame whose row does not exist, the retire
  /// finds nothing to delete, and the enqueue right after creates a row for a
  /// frame that was already confirmed. Nothing ever retires it again, so it
  /// re-drives on every outbox cycle for the life of the session (audit
  /// XV-19).
  final Set<String> _sendingUnpersisted = {};
  final Set<String> _ackedWhileUnpersisted = {};
  final Map<String, Timer> _fastCallRetryTimers = {};

  static const _seenFramesCap = 4096;

  /// Frame state is per (peer, frameId) — never per frameId alone.
  ///
  /// A frameId is not unique by itself. A `gcr:` content request reuses one id
  /// across every holder it asks, and legacy handshake IDs are derived from
  /// the peer. Keyed by frameId alone,
  /// one peer's entry overwrote another's live backoff, and a contact who knew
  /// the id could ACK it first and retire somebody else's pending frame
  /// (audit XV-02).
  static String _key(String peerHex, String frameId) => '$peerHex|$frameId';
  static const _nudgeGrace = Duration(seconds: 10);

  /// How long after its last send a frame must wait before inbound from its
  /// peer may rewind it — growing with the attempts, as the ladder itself does.
  ///
  /// A flat grace let any peer that talks steadily turn the ladder off: every
  /// frame came due again ten seconds after each send, however many times it
  /// had already gone unanswered. Measured on the stand as 12 frames re-driven
  /// 76 times in one minute to a peer that was plainly reachable — it was the
  /// ACKS that were going astray (to a sibling device of the sender), and no
  /// amount of re-sending could fix that. The first rewinds stay quick, which
  /// is what the rewind is for: a peer just back gets what it missed at once.
  /// A frame that reachability has already failed to deliver several times
  /// stops being pulled forward faster than its own ladder.
  static Duration _nudgeGraceFor(int count) => Duration(
    milliseconds: (_nudgeGrace.inMilliseconds * (1 << (count - 1).clamp(0, 10)))
        .clamp(0, _liveResendCap.inMilliseconds),
  );
  static const _liveResend = Duration(seconds: 20);
  static const _callSignalLiveResend = Duration(milliseconds: 250);
  // A recovered route must not wait through the ordinary exponential tail
  // for an answer/end. These transitions expire after two minutes; keep their
  // retry spacing short beyond the initial fast burst as well. The existing
  // flush admission, peer lanes, ACK retirement and TTL still bound the work.
  static const _callSignalResendCap = Duration(seconds: 2);
  static const _fastCallRetryAttempts = 4;
  static const _liveResendCap = Duration(minutes: 10);

  /// Spread of the deterministic jitter subtracted from every live-resend
  /// delay, as a fraction of the delay itself.
  ///
  /// The backoff is per FRAME, and it saturates: after about six attempts every
  /// pending frame is waiting the same ten minutes. Frames queued together then
  /// come due together, and one flush pass emits the whole set back-to-back —
  /// exponential backoff bounds how OFTEN a frame retries and says nothing
  /// about how many retry at the same instant.
  ///
  /// Measured on the phone against three offline contacts: 55 bursts in 38
  /// minutes, of which the four large ones carried ~1100-1600 sends each in
  /// 6-7 s — about **175 sends per second** — while the quiet ticks in between
  /// were three sends per minute. The bursts were ~95% of all attempts, and
  /// each one is a DHT lookup for a peer that is not there.
  ///
  /// `veil_dht`'s `RepublishScheduler` already solves this shape for DHT keys:
  /// a hash of the key picks an offset inside the interval so the herd never
  /// forms. Same trick here, keyed on the frame id so a frame keeps its own
  /// offset across recomputes rather than walking around under a fresh random
  /// draw each pass.
  static const _liveResendJitter = 0.25;

  /// `delayMs` pulled EARLIER by a deterministic offset in
  /// `[0, delayMs * _liveResendJitter]`, derived from `frameId`.
  ///
  /// Two properties, both load-bearing.
  ///
  /// **Earlier, never later.** The ladder is a promise the rest of the system
  /// reads: a caller that waits `base * 2^n` expects the frame to have gone by
  /// then, and `durable_redrive_test` pins exactly that by advancing a fake
  /// clock 21 s and then 41 s. Jittering upward broke both of those, which is
  /// the test doing its job — a frame would have retried LATER than the ladder
  /// says, so delivery could only get slower. Subtracting cannot regress
  /// latency; the cost is that the mean delay drops by half the spread.
  ///
  /// **Deterministic, not random.** A fresh draw each pass would let a frame
  /// wander back into the herd it was just moved out of, and would make the
  /// ladder untestable. FNV-1a because `String.hashCode` is not stable across
  /// runs, and because it is the hash `veil_dht`'s `RepublishScheduler` uses to
  /// solve this same shape for DHT keys.
  static int _jittered(int delayMs, String frameId) {
    if (delayMs <= 0) return delayMs;
    final spread = (delayMs * _liveResendJitter).round();
    if (spread <= 0) return delayMs;
    var hash = 0xcbf29ce484222325;
    for (final unit in frameId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return delayMs - (hash % spread);
  }

  static const _callSignalTtl = Duration(minutes: 2);

  // Transient frames keep their original expiry within this process.
  // Wall time is only read when first projecting a durable timestamp.
  final _transientDeadlines = <String, ({int stamp, DateTime deadline})>{};
  final _agePublishing = <String, int>{};

  ({int stamp, Duration ttl})? _transientStamp(
    String frameId,
    WireEnvelope envelope,
  ) {
    if (frameId.startsWith('call:') && envelope.kind == WireKind.callSignal) {
      final stamp = CallSignal.tryDecode(envelope.body)?.sentAtMs ??
          envelope.sentAtMs;
      if (stamp != null) return (stamp: stamp, ttl: _callSignalTtl);
    } else if (frameId.startsWith('gcall:') &&
        envelope.kind == WireKind.groupCallSignal) {
      final stamp = envelope.sentAtMs;
      if (stamp != null) return (stamp: stamp, ttl: _callSignalTtl);
    } else if (frameId.startsWith('gcr:') &&
        envelope.kind == WireKind.groupContentRequest) {
      try {
        final request = GroupContentRequest.fromJson(jsonDecode(envelope.body));
        if (request != null) {
          return (stamp: request.tsMs, ttl: kGroupContentRequestWindow);
        }
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  DateTime _projectTransientDeadline(int stamp, Duration ttl) {
    final age = _owner._now().millisecondsSinceEpoch - stamp;
    // A restored future stamp has at most the original full TTL, not an
    // effectively unbounded lifetime while the receiver's clock catches up.
    final remaining = ttl.inMilliseconds - (age < 0 ? 0 : age);
    return _owner._retryNow().add(Duration(
      milliseconds: remaining < -1 ? -1 : remaining,
    ));
  }

  DateTime? _rememberTransientDeadline(
    String peerHex,
    String frameId,
    WireEnvelope envelope, {
    DateTime? projected,
  }) {
    final stamp = _transientStamp(frameId, envelope);
    if (stamp == null) return null;
    final key = _key(peerHex, frameId);
    final prior = _transientDeadlines[key];
    if (prior != null && prior.stamp == stamp.stamp && projected == null) {
      return prior.deadline;
    }
    final candidate = projected ??
        _projectTransientDeadline(stamp.stamp, stamp.ttl);
    // A retry or an idempotent enqueue can never renew an existing row.
    final deadline = prior != null && prior.deadline.isBefore(candidate)
        ? prior.deadline
        : candidate;
    _transientDeadlines[key] = (stamp: stamp.stamp, deadline: deadline);
    return deadline;
  }

  bool _isTransientFrame(String id) =>
      id.startsWith('call:') || id.startsWith('gcall:') || id.startsWith('gcr:');

  DateTime? _transientDeadlineForFrame(OutboxFrame frame) {
    if (!_isTransientFrame(frame.frameId)) return null;
    try {
      return _rememberTransientDeadline(
        frame.peerHex, frame.frameId, WireEnvelope.decode(frame.wire),
      );
    } catch (_) {
      return null;
    }
  }

  bool _transientExpired(OutboxFrame frame) {
    final deadline = _transientDeadlineForFrame(frame);
    return deadline != null && _owner._retryNow().isAfter(deadline);
  }

  /// Retain an anchor until an authoritative snapshot no longer contains the
  /// row, including while an enqueue or uncertain retirement is in flight.
  void _observeTransientSnapshot(
    List<OutboxFrame> pending,
    _OutboxFlushSnapshot snapshot,
  ) {
    final keys = <String>{};
    for (final frame in pending) {
      if (!_isTransientFrame(frame.frameId)) continue;
      keys.add(_key(frame.peerHex, frame.frameId));
      if (snapshot.contains(frame.peerHex, frame.frameId)) {
        _transientDeadlineForFrame(frame);
      }
    }
    _transientDeadlines.removeWhere((key, _) =>
        !keys.contains(key) &&
        !snapshot.changedDuringRead(key) &&
        !_agePublishing.containsKey(key));
  }

  void _beginAgePublish(String key) {
    _agePublishing[key] = (_agePublishing[key] ?? 0) + 1;
  }

  void _endAgePublish(String key) {
    final count = (_agePublishing[key] ?? 1) - 1;
    if (count == 0) {
      _agePublishing.remove(key);
    } else {
      _agePublishing[key] = count;
    }
  }

  // An offer can be awaiting consent or its first durable write when a
  // cancellation arrives. Keep the withdrawal after the cancel itself is ACKed.
  static const _withdrawnCallOfferCap = 4096;
  final _withdrawnCallOffers = <String>{};

  // A group setup frame belongs to a live local call attempt. A persisted
  // frame with the setup marker has no owner after process restart.
  static const _groupSetupMarker = 'setup:';
  final _groupSetupPublications = <String, bool Function()>{};

  bool _groupSetupCurrent(String peerHex, String frameId) =>
      !frameId.startsWith('gcall:') ||
      !frameId.endsWith(':$_groupSetupMarker$peerHex') ||
      (_groupSetupPublications[_key(peerHex, frameId)]?.call() ?? false);

  void _rememberCallOfferWithdrawal(String peerHex, String frameId) {
    final key = _key(peerHex, frameId);
    if (_withdrawnCallOffers.add(key) &&
        _withdrawnCallOffers.length > _withdrawnCallOfferCap) {
      _withdrawnCallOffers.remove(_withdrawnCallOffers.first);
    }
  }

  void _withdrawCallOffer(String peerHex, String frameId) {
    _rememberCallOfferWithdrawal(peerHex, frameId);
    retire(peerHex, frameId);
  }

  bool _isWithdrawnCallOffer(String peerHex, String frameId) =>
      _withdrawnCallOffers.isNotEmpty &&
      frameId.startsWith('call:') &&
      _withdrawnCallOffers.contains(_key(peerHex, frameId));

  void _restoreCallOfferWithdrawals(List<OutboxFrame> frames) {
    for (final frame in frames) {
      final offer = frame.withdrawnCallOfferFrameId;
      if (offer != null) _rememberCallOfferWithdrawal(frame.peerHex, offer);
    }
  }

  void recordQueued(
    String frameId,
    String peerHex, {
    Duration firstRetry = _liveResend,
  }) {
    _invalidateCandidate(peerHex, frameId);
    final now = _owner._retryNow();
    _liveBackoff[_key(peerHex, frameId)] = (
      count: 1,
      nextAt: now.add(firstRetry),
      peer: peerHex,
      lastSentAt: now,
    );
  }

  // A negative Nostr OK inside an existing reply window can leave less
  // than the ordinary 20s until it closes. Let the next periodic pass
  // recheck the exact durable snapshot after the usual 3s receipt grace.
  // Never start a new timer, reset the exponent or accelerate chunks.
  void _retryRefusedGroup(NodeId peer, String frameId) {
    if (!frameId.startsWith('grp:')) return;
    final key = _key(peer.hex, frameId);
    final backoff = _liveBackoff[key];
    if (backoff == null || backoff.count != 1 || !_pendingKeys.contains(key)) {
      return;
    }
    final due = backoff.lastSentAt.add(const Duration(seconds: 3));
    if (due.isBefore(backoff.nextAt)) {
      _liveBackoff[key] = (
        count: backoff.count,
        nextAt: due,
        peer: backoff.peer,
        lastSentAt: backoff.lastSentAt,
      );
    }
  }

  bool hasLiveEntry(String peerHex, String frameId) =>
      _liveBackoff.containsKey(_key(peerHex, frameId));

  bool hasSeen(String peerHex, String frameId) =>
      _seenFrames.contains(_key(peerHex, frameId));

  bool remember(String peerHex, String frameId) {
    if (!_seenFrames.add(_key(peerHex, frameId))) return false;
    if (_seenFrames.length > _seenFramesCap) {
      _seenFrames.remove(_seenFrames.first);
    }
    return true;
  }

  /// Bring pending control frames forward when authenticated inbound proves
  /// the peer reachable, preserving the growing grace for their ACKs.
  /// An early signal must still schedule that earlier retry: otherwise a
  /// short recovery burst ending before grace expires leaves the frame on
  /// its full backoff until another inbound arrives. The periodic flush owns
  /// future deadlines. Start or retain an immediate pass for newly due frames.
  /// Return whether the service should also wake its other retry work.
  bool nudge(String peerHex) =>
      _nudgeRetries((_, recipient) => recipient == peerHex);

  bool _nudgeRetries(
    bool Function(String key, String peerHex) matches, {
    bool afterOutage = false,
  }) {
    final now = _owner._retryNow();
    var nudged = false;
    for (final id in _liveBackoff.keys.toList()) {
      final backoff = _liveBackoff[id]!;
      if (!matches(id, backoff.peer)) continue;
      // During a room split a live member can keep sending heartbeats
      // while missing a post. Give single-frame group updates two earlier
      // chances on that peer's activity, then keep the original exponent.
      // Fragment trains (grpc:) and global route changes keep their pacing.
      final smallGroupUpdate = id.startsWith('grp:', backoff.peer.length + 1);
      final grace = afterOutage
          ? _nudgeGrace
          : smallGroupUpdate && backoff.count <= 2
          ? Duration(seconds: 3 * backoff.count)
          : _nudgeGraceFor(backoff.count);
      final afterGrace = backoff.lastSentAt.add(grace);
      final nextAt = afterGrace.isAfter(now) ? afterGrace : now;
      if (backoff.nextAt.isAfter(nextAt)) {
        _liveBackoff[id] = (
          count: backoff.count,
          nextAt: nextAt,
          peer: backoff.peer,
          lastSentAt: backoff.lastSentAt,
        );
        if (!nextAt.isAfter(now)) nudged = true;
      }
    }
    if (nudged) unawaited(_flushAfterRecovery(_OutboxRecovery.full));
    return nudged;
  }

  Future<void> ackFrame(
    InboundMessage message,
    String frameId, {
    bool direct = false,
    bool callControl = false,
    bool Function()? admitTransport,
  }) async {
    if (admitTransport?.call() == false) return;
    // A slow ordinary identity/device resolve must not hold back a receipt
    // for control that arrived on an already usable realtime lane.
    unawaited(_owner._realtimeControl.sendCallReceipt(message, frameId));
    try {
      await _owner._ackTo(
        message,
        frameId,
        direct: direct,
        callControl: callControl,
        repeat: _seenFrames.contains(_key(message.src.hex, frameId)),
        admitTransport: admitTransport,
      );
    } catch (error) {
      // Best-effort — a re-drive will prompt another ACK. But say so: a
      // failing ack is indistinguishable from one that was never owed, and
      // the sender answers by re-driving the same frame forever. Silence here
      // is what a stuck outbox looks like from the other side.
      devLog(
        () =>
            'xVeil[timeline]: ack FAILED id=$frameId '
            'to=${message.src.short}: $error',
      );
    }
  }

  /// Persist before a first contact attempt; no network work starts here.
  Future<void> enqueue(
    NodeId peer,
    String frameId,
    Uint8List wire, {
    DateTime? transientDeadline,
    Duration firstCallRetry = _callSignalLiveResend,
  }) async {
    final key = _key(peer.hex, frameId);
    final replication = MessagingService._isReplicationFrame(frameId);
    if (replication) _beginReplicationPublish(peer.hex, frameId);
    if (_isTransientFrame(frameId)) {
      _beginAgePublish(key);
      try {
        _rememberTransientDeadline(
          peer.hex, frameId, WireEnvelope.decode(wire),
          projected: transientDeadline,
        );
      } catch (_) {
        // Unknown/malformed transient metadata keeps its existing path.
      }
    }
    try {
      await _owner._storage.enqueueOutboxFrame(frameId, peer.hex, wire);
      _recordEnqueued(peer, frameId, wire, firstCallRetry: firstCallRetry);
    } finally {
      if (_isTransientFrame(frameId) || replication) _endAgePublish(key);
    }
  }

  Future<OutboxFrame?> enqueueAcceptance(
    NodeId peer,
    String frameId,
    Uint8List wire, {
    bool replyOnly = false,
  }) async {
    final admitted = await _owner._storage.acceptContactAndEnqueue(
      peer,
      frameId,
      wire,
      replyOnly: replyOnly,
    );
    if (admitted == null) return null;
    if (!_owner._disposed) {
      for (final id in admitted.retiredFrameIds) {
        _forgetRetiredFrame(peer.hex, id);
      }
      _recordEnqueued(peer, admitted.frame.frameId, admitted.frame.wire);
    }
    return admitted.frame;
  }

  Future<bool> admitRequest(
    NodeId peer,
    String frameId,
    Uint8List wire, {
    required String? requestId,
    required bool retry,
    OutboxFrame? expected,
    required bool Function() isCurrent,
  }) async {
    final staged = _owner._requestRoute;
    final route = _owner._routeForRequest(peer, requestId);
    final frame = OutboxFrame(frameId: frameId, peerHex: peer.hex, wire: wire);
    final admitted = retry
        ? await _owner._storage.admitContactRequestRetry(
            frame,
            expected: expected,
            route: route,
            isCurrent: isCurrent,
          )
        : await _owner._storage.admitInitialContactRequest(
            frame,
            route: route,
            isCurrent: isCurrent,
          );
    if (admitted && !_owner._disposed && isCurrent()) {
      // A refused commit can still use the hint on manual retry. A newer
      // import made while persisting this one belongs to a later submission.
      if (route != null && _owner._requestRoute == staged) {
        _owner._requestRoute = null;
      }
      _recordEnqueued(peer, frameId, wire);
    }
    return admitted;
  }

  Future<void> enqueueTransfer(NodeId peer, List<OutboxFrame> frames) async {
    final replication = [
      for (final frame in frames)
        if (MessagingService._isReplicationFrame(frame.frameId)) frame,
    ];
    for (final frame in replication) {
      _beginReplicationPublish(peer.hex, frame.frameId);
    }
    try {
      await _owner._storage.enqueueOutboxTransfer(frames);
      if (_owner._disposed) return;
      for (final frame in frames) {
        _recordEnqueued(peer, frame.frameId, frame.wire);
      }
    } finally {
      for (final frame in replication) {
        _endAgePublish(_key(peer.hex, frame.frameId));
      }
    }
  }

  void _recordEnqueued(
    NodeId peer,
    String frameId,
    Uint8List wire, {
    Duration firstCallRetry = _callSignalLiveResend,
  }) {
    _rememberCallReceipt(peer.hex, frameId, wire);
    final tid = _MessagingReplication._canonicalReplicationChunkTransfer(
      frameId,
    );
    final progress = tid == null
        ? null
        : _replicationSliceAcks[_key(peer.hex, tid)];
    if (progress != null) {
      final part = _optedReplicationSlice(frameId, wire);
      if (part != null && part.count == progress.count) {
        progress.noteKnown(part.index);
      }
    }
    // Manual retries replace the same durable row, rather than adding one.
    if (_pendingKeys.add(_key(peer.hex, frameId))) {
      _pendingByPeer[peer.hex] = (_pendingByPeer[peer.hex] ?? 0) + 1;
    }
    recordQueued(
      frameId,
      peer.hex,
      firstRetry: _MessagingMailboxDelivery.isCallSignalId(frameId)
          ? firstCallRetry
          : _liveResend,
    );
  }

  WireEnvelope? _decodeContactRequest(OutboxFrame frame) {
    if (!frame.frameId.startsWith('request:')) return null;
    try {
      final request = WireEnvelope.decode(frame.wire);
      return request.kind == WireKind.request ? request : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> retireRequests(
    NodeId peer, {
    required bool Function() isCurrent,
    bool retryGreetings = false,
    String? onlyFrameId,
  }) async {
    var matched = false;
    for (final frame in await _owner._storage.pendingOutboxFrames()) {
      if (!isCurrent()) break;
      if (frame.peerHex != peer.hex ||
          (onlyFrameId != null && frame.frameId != onlyFrameId)) {
        continue;
      }
      final request = _decodeContactRequest(frame);
      if (request == null) continue;
      matched = true;
      if (retryGreetings) {
        await _finishAcceptedRequest(frame, request, isCurrent: isCurrent);
      } else {
        await _retirePersisted(peer.hex, frame.frameId);
      }
    }
    return matched;
  }

  Future<void> _finishAcceptedRequest(
    OutboxFrame frame,
    WireEnvelope request, {
    required bool Function() isCurrent,
  }) async {
    final storage = _owner._storage;
    if (!isCurrent() || !await storage.containsOutboxFrame(frame)) return;
    final id = request.id;
    if (id != null && request.body.isNotEmpty) {
      final greeting = await storage.loadMessageById(frame.peerHex, id);
      if (!isCurrent()) return;
      if (greeting?.direction == MessageDirection.outgoing &&
          greeting?.status == MessageStatus.sending) {
        // Acceptance authorizes normal retries. Only the greeting's own
        // receipt proves delivery. Persist retry eligibility before removing
        // the request that names this row so an interrupted handoff can retry.
        final moved = await storage.markMessageStatus(
          frame.peerHex,
          id,
          MessageStatus.sent,
        );
        if (!moved &&
            (await storage.loadMessageById(frame.peerHex, id))?.status ==
                MessageStatus.sending) {
          throw StateError('Contact greeting retry status did not persist');
        }
        if (moved) _owner._signal();
      }
    }
    if (isCurrent()) await _retirePersisted(frame.peerHex, frame.frameId);
  }

  bool _pieceRequestCurrent(String peerHex, String frameId) =>
      !frameId.startsWith(_MessagingContentFetching.requestPrefix) ||
      _owner._contentFetching.ownsRequest(peerHex, frameId);

  Future<void> send(
    NodeId peer,
    String frameId,
    WireEnvelope envelope, {
    Future<void> Function(Uint8List wire)? liveSender,
    bool awaitLive = true,
    bool startLiveBeforeEnqueue = false,
    bool waitForFastRetry = true,
    Duration firstCallRetry = _callSignalLiveResend,
    bool Function()? canPublish,
    void Function()? onEnqueued,
    Future<void> Function(Future<void> Function())? ownEnqueue,
    DateTime? transientDeadline,
  }) async {
    // Capture before the live or encrypted-store await. The envelope's
    // original freshness semantics are unchanged.
    final stamp = _transientStamp(frameId, envelope);
    transientDeadline ??= stamp == null
        ? null
        : _projectTransientDeadline(stamp.stamp, stamp.ttl);
    bool current() =>
        canPublish?.call() != false && _pieceRequestCurrent(peer.hex, frameId);
    if (!current()) return;
    final wire = envelope.withFrameId(frameId).encode();
    if (envelope.kind == WireKind.edit &&
        !await _editExpiry.allow(peer.hex, frameId, wire, persisted: false)) {
      return;
    }
    final mailboxEligible = _MessagingMailboxDelivery.isHandshake(envelope.kind);
    final consentEpoch = mailboxEligible || envelope.kind == WireKind.callSignal
        ? _owner._realtimeControl._consentEpoch(peer)
        : null;
    final skipLive =
        !_MessagingMailboxDelivery.isCallSignalId(frameId) &&
        !startLiveBeforeEnqueue &&
        await _longSilent(peer.hex);
    if (!current()) return;
    Future<void> tryLive() async {
      final stopwatch = Stopwatch()..start();
      try {
        if (!current()) return;
        if (_owner._expiryLifecycle.defers(
          OutboxFrame(peerHex: peer.hex, frameId: frameId, wire: wire),
        )) {
          return;
        }
        if (envelope.kind == WireKind.edit &&
            (!await _editExpiry.allow(
                  peer.hex,
                  frameId,
                  wire,
                  persisted: true,
                ) ||
                _owner._disposed)) {
          return;
        }
        await (liveSender?.call(wire) ??
            _owner._send(
              peer,
              wire,
              background: _usesBackgroundLane(envelope.kind),
              admitTransport: current,
            ));
        devLog(
          () =>
              'xVeil[durable]: live leg ok fid=$frameId '
              'peer=${peer.short} in ${stopwatch.elapsedMilliseconds}ms',
        );
      } catch (error) {
        devLog(
          () =>
              'xVeil[durable]: live leg FAILED fid=$frameId '
              'peer=${peer.short} after ${stopwatch.elapsedMilliseconds}ms: '
              '$error',
        );
      }
    }

    // Call/P2P control must not wait behind a slow encrypted-store operation.
    // The live leg gets a bounded scheduling head start, while persistence is
    // still authoritative and always completes before this method returns.
    final unpersistedKey = _key(peer.hex, frameId);
    if (startLiveBeforeEnqueue) _rememberCallReceipt(peer.hex, frameId, wire);
    final earlyLive = startLiveBeforeEnqueue ? tryLive() : null;
    if (earlyLive != null) {
      // From here until the row exists, an ACK has nothing to delete. Mark the
      // window so `retire` can tell us, rather than losing the fact.
      _sendingUnpersisted.add(unpersistedKey);
      await Future.any<void>([
        earlyLive,
        Future<void>.delayed(const Duration(milliseconds: 100)),
      ]);
    }
    var acknowledgedEarly = false;
    try {
      if (!current()) return;
      Future<void> persist() async {
        await enqueue(
          peer, frameId, wire,
          transientDeadline: transientDeadline,
          // A full outbox flush must respect the same initial grace as
          // the dedicated fast timer.
          firstCallRetry: firstCallRetry,
        );
        onEnqueued?.call();
      }

      if (ownEnqueue == null) {
        await persist();
      } else {
        await ownEnqueue(persist);
      }
    } finally {
      if (earlyLive != null) {
        _sendingUnpersisted.remove(unpersistedKey);
        acknowledgedEarly = _ackedWhileUnpersisted.remove(unpersistedKey);
      }
    }
    if (acknowledgedEarly || _isWithdrawnCallOffer(peer.hex, frameId)) {
      // Delivery or withdrawal while writing must not leave the row queued.
      retire(peer.hex, frameId);
      return;
    }
    if (!_pieceRequestCurrent(peer.hex, frameId)) {
      await _retirePersisted(peer.hex, frameId);
      return;
    }
    if (canPublish?.call() == false) return;
    // Enqueue can wait behind encrypted-store I/O. Expiry cleanup is part of
    // this durable handoff, even when a silent peer gets no live leg (or its
    // live leg is detached). Do not rely on tryLive to retire the stored body.
    if (envelope.kind == WireKind.edit &&
        !await _editExpiry.allow(peer.hex, frameId, wire, persisted: true)) {
      return;
    }
    // Contact requests and acceptance use mailbox. Start
    // its deposit before waiting for a live send to an unavailable requester.
    if (mailboxEligible) {
      _owner._stashInBackground(
        peer,
        frameId,
        wire,
        isCurrent: () =>
            _owner._realtimeControl._consentCurrent(peer, consentEpoch),
      );
    }
    if (skipLive) {
      if (_liveSkipNoted.add(peer.hex)) {
        devLog(
          () =>
              'xVeil[durable]: ${peer.short} silent for over a day — new '
              'frames are queued without a live leg; the probe ladder and '
              'its first answer reach them',
        );
      }
    } else if (earlyLive != null) {
      if (awaitLive) await boundedLiveLeg(earlyLive);
    } else if (awaitLive) {
      await boundedLiveLeg(tryLive());
    } else {
      unawaited(tryLive());
    }
    if (_MessagingMailboxDelivery.isCallSignalId(frameId) &&
        liveSender != null) {
      _scheduleFastCallRedrive(
        peer,
        frameId,
        wire,
        liveSender,
        waitForSubmission: waitForFastRetry,
        firstDelay: firstCallRetry,
        consentEpoch: consentEpoch,
      );
    }
  }

  /// Wait for a live leg for at most [MessagingService.liveLegDeadline], and
  /// never let it throw.
  ///
  /// The deadline is the point; the swallow is what makes it usable at the
  /// call sites. `_owner._send` throws for a peer the transport rejects
  /// outright, and every caller below is a best-effort re-drive standing in
  /// front of other peers' work — one throw used to abandon the rest of the
  /// pass, which is the same pile-up the deadline exists to stop.
  ///
  /// It returns a future that is DONE at the deadline, not one that cancels
  /// the send: Dart cannot retract a `Future`, and the send must not be
  /// retracted anyway — see [MessagingService.liveLegDeadline].
  Future<void> boundedLiveLeg(Future<void> live) async {
    try {
      await live.timeout(_owner.liveLegDeadline);
    } on TimeoutException {
      devLog(
        () =>
            'xVeil[durable]: live leg ABANDONED after '
            '${_owner.liveLegDeadline.inSeconds}s — the durable copy remains '
            'queued, so the pass moves on',
      );
    } catch (_) {
      // Best-effort by contract; the durable copy remains queued until ACK.
    }
  }

  /// Call setup cannot inherit the ordinary three-second outbox cadence: a
  /// couple of silently dropped best-effort relay sends previously turned into
  /// the measured 13.5-second ring delay. Re-drive the same deduplicated frame
  /// at 250/500/1000/2000 ms, then hand it back to the normal bounded outbox
  /// ladder. ACK retirement cancels the next timer immediately.
  void _scheduleFastCallRedrive(
    NodeId peer,
    String frameId,
    Uint8List wire,
    Future<void> Function(Uint8List wire) liveSender, {
    required bool waitForSubmission,
    required Duration firstDelay,
    required Object? consentEpoch,
  }) {
    _fastCallRetryTimers.remove(frameId)?.cancel();

    Future<void> submit() async {
      try {
        await liveSender(wire);
      } catch (_) {
        // Every constituent path is best-effort; the next live retry remains.
      }
    }

    void schedule(Duration delay, int attemptsLeft) {
      _fastCallRetryTimers[frameId] = Timer(delay, () async {
        _fastCallRetryTimers.remove(frameId);
        final previous = _liveBackoff[_key(peer.hex, frameId)];
        if (_owner._disposed ||
            previous == null ||
            _transientExpired(OutboxFrame(
              frameId: frameId, peerHex: peer.hex, wire: wire,
            )) ||
            (consentEpoch != null &&
                !_owner._realtimeControl._consentCurrent(peer, consentEpoch))) {
          return;
        }

        // A superseded room update can no longer earn an ACK. Retire
        // its row on the retry turn instead of rescheduling a no-op until
        // the next full outbox scan. A failed check is not a cancellation.
        try {
          if (!_groupSetupCurrent(peer.hex, frameId)) {
            retire(peer.hex, frameId);
            return;
          }
        } catch (_) {
          return;
        }

        final now = _owner._retryNow();
        final count = previous.count + 1;
        final nextDelay = Duration(
          milliseconds: _jittered(
            (_callSignalLiveResend.inMilliseconds *
                    (1 << (count - 1).clamp(0, 10)))
                .clamp(0, _callSignalResendCap.inMilliseconds),
            frameId,
          ),
        );
        _liveBackoff[_key(peer.hex, frameId)] = (
          count: count,
          nextAt: now.add(nextDelay),
          peer: previous.peer,
          lastSentAt: now,
        );
        devLog(
          () =>
              'xVeil[durable]: fast call re-drive fid=$frameId '
              'dst=${peer.short} attempt=$count',
        );
        final submission = submit();
        if (waitForSubmission) {
          await submission;
        } else {
          // The call sender reuses pending attempts per path. A stalled path
          // must not stop the retry timer for paths that can recover sooner.
          unawaited(submission);
        }
        if (attemptsLeft > 1 &&
            _liveBackoff.containsKey(_key(peer.hex, frameId))) {
          schedule(nextDelay, attemptsLeft - 1);
        }
      });
    }

    schedule(firstDelay, _fastCallRetryAttempts);
  }

  /// Wake queued frames when the overlay regains a usable session.
  /// Fast call timers still own their initial retries.
  void onOverlayRestored({required bool afterOutage}) {
    _wakeWaitingCalls(requireGrace: !afterOutage);
    if (_owner._disposed || !_owner._storage.isOpen) return;
    if (afterOutage) _lastOverlayRecovery = _owner._retryNow();
    if (!afterOutage && !_owner._anonymous) {
      unawaited(_wakeMeshSnapshots());
    }
    // A replacement relay can carry an acceptance without a direct session.
    // After losing all sessions, earlier failures also say little about the
    // restored route for other frames. Keep one ACK grace and the retry count.
    _nudgeRetries(
      (key, peerHex) =>
          _pendingKeys.contains(key) &&
          (key.startsWith('accept:', peerHex.length + 1) ||
              (afterOutage && !_callReceiptKeys.contains(key))),
      afterOutage: afterOutage,
    );
  }

  bool _checkingMesh = false;
  bool _meshChanged = false;

  // Admission events carry no peer ID. A third participant can keep the
  // count positive throughout a restart. Shorten only the backoff for
  // snapshots addressed to an active mesh leg. The normal flush still
  // checks membership, expiry and lane ownership before it can send.
  Future<void> _wakeMeshSnapshots() async {
    if (_checkingMesh) {
      _meshChanged = true;
      return;
    }
    bool queued(String key, String peer) =>
        _pendingKeys.contains(key) &&
        (key.startsWith('grp:', peer.length + 1) ||
            key.startsWith('grpc:', peer.length + 1));

    _checkingMesh = true;
    try {
      do {
        _meshChanged = false;
        if (!_liveBackoff.entries.any((e) => queued(e.key, e.value.peer))) {
          return;
        }
        final peers = await _flushReads.read(
          'mesh-snapshot-peers',
          _owner._transport.peers,
          const Duration(seconds: 2),
          onClosed: () => const <PeerInfo>[],
        );
        if (_owner._disposed || !_owner._storage.isOpen) return;
        final active = {
          for (final p in peers)
            if (p.isActive && isYggdrasilTransport(p.transport)) p.nodeId.hex,
        };
        if (active.isEmpty) continue;
        final targets = <String, bool>{};
        _nudgeRetries(
          (key, peer) => queued(key, peer) && targets.putIfAbsent(peer, () {
            final device = _owner.routeFor?.call(NodeId.fromHex(peer));
            return active.contains(device?.hex ?? peer);
          }),
          afterOutage: true,
        );
      } while (_meshChanged);
    } catch (_) {
      // A missed local hint leaves the normal retry schedule in place.
    } finally {
      _checkingMesh = false;
    }
  }

  void onDirectSessionUp(NodeId peer) {
    _wakeWaitingCalls(directPeer: peer);
    _wakeWaitingRequestsAndAcceptances(peer);
    // A session can return before the first mailbox receipt. Give each
    // pending mail-only snapshot one live attempt, without treating the
    // session hint as a message or resetting the stored silence.
    if (_groupMailBackoff.keys.any(
      (key) =>
          key.startsWith('${peer.hex}|') &&
          _pendingKeys.contains(key) &&
          !_liveBackoff.containsKey(key),
    )) {
      _groupSessionUntil[peer.hex] = _owner._retryNow().add(
        const Duration(seconds: 10),
      );
      unawaited(_flushAfterRecovery(_OutboxRecovery.full));
    }
  }

  // Give the last copy time to be acknowledged and slow down repeated
  // hints on a flapping route. The ordinary retry ladder stays in place.
  static Duration _acceptanceRouteGrace(int count) =>
      Duration(seconds: 3 << (count - 1).clamp(0, 2));

  static Duration _requestRouteGrace(int count) => Duration(
    seconds: (1 << (count - 1).clamp(0, 10)).clamp(0, _liveResendCap.inSeconds),
  );

  bool _canRetryAcceptanceOnRoute(NodeId peer, String frameId, NodeId route) {
    final key = _key(peer.hex, frameId);
    final backoff = _liveBackoff[key];
    if (_owner._disposed || backoff == null || !_pendingKeys.contains(key)) {
      return false;
    }
    return _owner._retryNow().difference(backoff.lastSentAt) >=
            _acceptanceRouteGrace(backoff.count) &&
        (_owner.routeFor?.call(peer) ?? peer) == route;
  }

  void _wakeWaitingRequestsAndAcceptances(NodeId directPeer) {
    if (_owner._anonymous || _owner._disposed || !_owner._storage.isOpen) {
      return;
    }
    final now = _owner._retryNow();
    var requestDue = false;
    for (final entry in _liveBackoff.entries) {
      final backoff = entry.value;
      final peerHex = backoff.peer;
      final frameId = entry.key.substring(peerHex.length + 1);
      // A linked device can request a cloud file on startup just before
      // the session is admitted. Re-drive that exact signed request through
      // the ordinary outbox, including its original expiry and peer checks.
      final request =
          frameId.startsWith('request:') || frameId.startsWith('gcr:');
      if ((!request && !frameId.startsWith('accept:')) ||
          !_pendingKeys.contains(entry.key)) {
        continue;
      }
      final peer = NodeId.fromHex(peerHex);
      final route = _owner.routeFor?.call(peer) ?? peer;
      if (peer != directPeer && route != directPeer) continue;
      // Requests retain exponential pacing on a flapping link. A fresh
      // direct route should not wait for the full offline retry deadline.
      final graceEnds = backoff.lastSentAt.add(
        request
            ? _requestRouteGrace(backoff.count)
            : _acceptanceRouteGrace(backoff.count),
      );
      final inFlight =
          _owner._contactResponseQueue.isActive(frameId) ||
          _activeLiveLanes[_laneFor(peerHex, frameId)]?.frameId == frameId;
      // The periodic pass owns the fallback deadline even if the fast path
      // cannot read the queue or another attempt still owns this frame.
      final nextAt = graceEnds.isAfter(now) ? graceEnds : now;
      if (backoff.nextAt.isAfter(nextAt)) {
        _liveBackoff[entry.key] = (
          count: backoff.count,
          nextAt: nextAt,
          peer: peerHex,
          lastSentAt: backoff.lastSentAt,
        );
      }
      if (!graceEnds.isAfter(now) && !inFlight) {
        if (request) {
          requestDue |= backoff.nextAt.isAfter(nextAt);
        } else {
          _acceptanceRoutesToRetry[entry.key] = route;
        }
      }
    }
    // Requests must pass the normal consent, lifetime and peer lane checks.
    if (requestDue) unawaited(_flushAfterRecovery(_OutboxRecovery.full));
    if (!_readingAcceptanceRoutes && _acceptanceRoutesToRetry.isNotEmpty) {
      unawaited(_retryWaitingAcceptances());
    }
  }

  Future<void> _retryWaitingAcceptances() async {
    _readingAcceptanceRoutes = true;
    try {
      while (!_owner._disposed && _acceptanceRoutesToRetry.isNotEmpty) {
        // A later wake may belong to a frame committed after this read began.
        // Give it a new snapshot even when the current snapshot was refused.
        final routes = Map.of(_acceptanceRoutesToRetry);
        _acceptanceRoutesToRetry.clear();
        try {
          final pending = await _owner._storage.pendingOutboxFrames();
          if (_owner._disposed) return;
          for (final frame in pending) {
            final route = routes[_key(frame.peerHex, frame.frameId)];
            if (route == null) continue;
            try {
              final wire = WireEnvelope.decode(frame.wire);
              if (wire.kind != WireKind.accept ||
                  wire.frameId != frame.frameId) {
                continue;
              }
            } catch (_) {
              continue;
            }
            final peer = NodeId.fromHex(frame.peerHex);
            if (_canRetryAcceptanceOnRoute(peer, frame.frameId, route)) {
              unawaited(
                _owner._contacts._sendStoredAcceptance(
                  peer,
                  frame,
                  recoveredRoute: route,
                ),
              );
            }
          }
        } catch (_) {
          // The periodic pass still owns the shortened deadlines.
        }
      }
    } finally {
      _readingAcceptanceRoutes = false;
    }
  }

  void _wakeWaitingCalls({NodeId? directPeer, bool requireGrace = true}) {
    final now = _owner._retryNow();
    final directHex = directPeer?.hex;
    final routeFor = _owner._anonymous ? null : _owner.routeFor;
    var hasWaitingCall = false;
    for (final key in _callReceiptKeys) {
      final backoff = _liveBackoff[key];
      if (backoff == null || !_pendingKeys.contains(key)) continue;
      // Give the last copy time to be acknowledged during a route-up burst.
      if (requireGrace &&
          now.difference(backoff.lastSentAt) < _callSignalLiveResend) {
        continue;
      }
      if (directPeer != null &&
          backoff.peer != directHex &&
          (routeFor == null ||
              routeFor(NodeId.fromHex(backoff.peer)) != directPeer)) {
        continue;
      }
      final frameId = key.substring(backoff.peer.length + 1);
      if (_fastCallRetryTimers.containsKey(frameId)) continue;
      if (backoff.nextAt.isAfter(now)) {
        _liveBackoff[key] = (
          count: backoff.count,
          nextAt: now,
          peer: backoff.peer,
          lastSentAt: backoff.lastSentAt,
        );
      }
      hasWaitingCall = true;
    }
    if (hasWaitingCall) {
      unawaited(_flushAfterRecovery(_OutboxRecovery.callsOnly));
    }
  }

  Future<void> _flushAfterRecovery(_OutboxRecovery recovery) async {
    try {
      await _flushPass(recovery: recovery);
    } catch (_) {
      // The periodic flush will retry.
    }
  }

  Future<void> flush() => _flushPass();

  Future<void> _flushPass({_OutboxRecovery? recovery}) async {
    // The periodic timer outlives lock/unlock; a deliberately closed volume is
    // not an error and must not wake its worker every three seconds.
    if (!_owner._storage.isOpen || _owner._disposed) return;
    if (recovery == _OutboxRecovery.callsOnly) {
      await _flushRecoveredCalls();
      return;
    }
    if (_flushSnapshot != null) {
      if (recovery == _OutboxRecovery.full) _pendingFullRecovery = true;
      return;
    }
    final snapshot = _OutboxFlushSnapshot();
    _flushSnapshot = snapshot;
    try {
      await _flush(snapshot, callsOnly: false);
    } finally {
      _flushSnapshot = null;
      if (_pendingFullRecovery) {
        _pendingFullRecovery = false;
        unawaited(_flushAfterRecovery(_OutboxRecovery.full));
      }
    }
  }

  Future<void> _flushRecoveredCalls() async {
    // Call recovery can race the ordinary pass. A timed-out ordinary send
    // still owns its lane, so it cannot delay signaling on a restored route.
    if (_callRecoverySnapshot != null) {
      _pendingCallRecovery = true;
      return;
    }
    final snapshot = _OutboxFlushSnapshot();
    _callRecoverySnapshot = snapshot;
    try {
      await _flush(snapshot, callsOnly: true);
    } finally {
      _callRecoverySnapshot = null;
      if (_pendingCallRecovery) {
        _pendingCallRecovery = false;
        unawaited(_flushAfterRecovery(_OutboxRecovery.callsOnly));
      }
    }
  }

  Future<bool> _validateQueuedEdit(OutboxFrame frame) {
    try {
      if (WireEnvelope.decode(frame.wire).kind != WireKind.edit) {
        return Future.value(true);
      }
    } catch (_) {
      return Future.value(true); // Expiry does not own malformed wire.
    }
    return _flushReads.read(
      ('edit-validation', frame.peerHex, frame.frameId,
       crypto.sha256.convert(frame.wire).toString(), frame.enqueuedAtMs),
      () => _editExpiry.allow(frame.peerHex, frame.frameId, frame.wire,
        persisted: true, enqueuedAtMs: frame.enqueuedAtMs),
      const Duration(seconds: 2), onClosed: () => false,
    );
  }

  final _flushReads = AsyncReadScope();

  Future<void> _flush(
    _OutboxFlushSnapshot snapshot, {
    required bool callsOnly,
  }) async {
    final List<OutboxFrame> pending;
    try {
      pending = await _flushReads.read(
        'outbox-inventory',
        _owner._storage.pendingOutboxFrames,
        const Duration(seconds: 2),
        onClosed: () => <OutboxFrame>[],
      );
    } catch (_) {
      return;
    }
    if (_owner._disposed || !snapshot.capture(pending)) return;
    // Both rows can survive shutdown before asynchronous retirement settles.
    _restoreCallOfferWithdrawals(pending);
    _observeTransientSnapshot(pending, snapshot);
    _observeReplicationSnapshot(pending, snapshot);
    bool current(OutboxFrame frame) =>
        !_owner._disposed &&
        snapshot.contains(frame.peerHex, frame.frameId) &&
        _pieceRequestCurrent(frame.peerHex, frame.frameId) &&
        !_isWithdrawnCallOffer(frame.peerHex, frame.frameId) &&
        _groupSetupCurrent(frame.peerHex, frame.frameId) &&
        !_editExpiry.blocks(frame.peerHex, frame.frameId) &&
        !_owner._replication._expiry.blocks(frame.peerHex, frame.frameId);
    // The authoritative count, once per cycle. Everything between cycles only
    // adjusts it.
    if (!callsOnly) {
      _pendingByPeer.clear();
      _pendingKeys.clear();
      for (final frame in pending) {
        _rememberCallReceipt(frame.peerHex, frame.frameId, frame.wire);
        _pendingKeys.add(_key(frame.peerHex, frame.frameId));
        _pendingByPeer[frame.peerHex] =
            (_pendingByPeer[frame.peerHex] ?? 0) + 1;
      }
      _groupSessionUntil.removeWhere(
        (peer, _) => !_pendingByPeer.containsKey(peer),
      );
      _groupMailBackoff.removeWhere((key, _) => !_pendingKeys.contains(key));
      _checkedRequestRoutes.removeWhere(
        (peer, _) => !_pendingByPeer.containsKey(peer),
      );
      _pendingSeeded = true;
      final oldest = <String, int>{};
      for (final frame in pending) {
        final at = frame.enqueuedAtMs;
        if (at == null) continue;
        final seen = oldest[frame.peerHex];
        if (seen == null || at < seen) oldest[frame.peerHex] = at;
      }
      await _loadSilences(_pendingByPeer.keys, oldestQueued: oldest);
    }
    await _retireSupersededCallRoutes(this, pending, snapshot);
    // THE DEPOSITS ARE A PASS OF THEIR OWN, ahead of every dial.
    //
    // The queue is one flat list, so walking it as "admit, deposit, dial" put
    // frame i's dial in front of frame i+1's DEPOSIT — and the dial is the
    // slow half by orders of magnitude. Measured: 117 frames pending, 109 of
    // them group-sync to a device that no longer exists, while content
    // re-requests to a HEALTHY peer sat behind them and the transfer they
    // belonged to never moved. Whatever one dial to a gone peer costs, that
    // list multiplied it by 109 and charged it to everything behind it.
    //
    // Splitting the walk decouples the two: every frame in this pass is
    // offered to the deposit gate before any of them is dialled, so a
    // destination that cannot be reached costs the LIVE half of the pass and
    // nothing else. Attempts retain serial order within each recipient and their ladder.
    // A bounded number of recipient lanes prevents a single stalled dial
    // from holding every other peer behind it.
    final redrive = <_OutboxLiveLane, List<_OutboxRedrive>>{};
    final plannedSilentPeers = <String>{};
    NodeId? selfNode;
    String? selfIdentityHex;
    // A stalled device journal must not block unrelated recipients. Keep
    // unknown results for this pass only, including across chunk boundaries.
    final resolveAuthority = _owner.sovereignAuthority;
    Future<NodeId?>? authorityRead;
    Future<bool?> authority(NodeId peer) async {
      if (_owner.sovereignAuthority != resolveAuthority) return null;
      if (resolveAuthority == null) return false;
      try {
        authorityRead ??= _flushReads.read<NodeId?>(
          ('device-authority', resolveAuthority),
          resolveAuthority,
          const Duration(seconds: 2),
          onClosed: () => throw StateError('outbox closing'),
          rejectIfTimedOut: true,
        );
        final owner = await authorityRead;
        if (_owner.sovereignAuthority != resolveAuthority) return null;
        return owner == peer;
      } catch (_) {
        // Preserve the row until a fresh pass can decide its destination.
        return null;
      }
    }

    try {
      selfNode = await _flushReads.read(
        'node-id',
        _owner._transport.nodeId,
        const Duration(seconds: 2),
        onClosed: () => throw StateError('outbox closing'),
      );
    } catch (_) {
      // No self id (transport still booting) — skip the self check this pass.
    }
    try {
      selfIdentityHex = await _flushReads.read(
        'self-identity',
        () async => await _owner.selfIdentityHex?.call(),
        const Duration(seconds: 2),
        onClosed: () => null,
      );
    } catch (_) {
      // An unavailable identity cannot justify retiring its queued state.
    }
    for (final frame in pending) {
      if (callsOnly &&
          (!_callReceiptKeys.contains(_key(frame.peerHex, frame.frameId)) ||
              _fastCallRetryTimers.containsKey(frame.frameId))) {
        continue;
      }
      if (!_pieceRequestCurrent(frame.peerHex, frame.frameId) ||
          _isWithdrawnCallOffer(frame.peerHex, frame.frameId) ||
          !_groupSetupCurrent(frame.peerHex, frame.frameId)) {
        retire(frame.peerHex, frame.frameId);
        continue;
      }
      if (!current(frame)) continue;
      if (_owner._expiryLifecycle.defers(frame)) continue;
      try {
        if (!await _validateQueuedEdit(frame)) continue;
      } catch (_) {
        // Retain an unreadable edit for retry, but never re-drive its body.
        continue;
      }
      if (!current(frame)) continue;
      if (_retireExpiredTransient(frame)) continue;
      if (_retireStaleReplication(frame)) continue;
      if (selfNode != null && frame.peerHex == selfNode.hex) {
        // Addressed to THIS NODE: snapshotRecipients' device-group fallback
        // guesses the identity when the local device id is unresolved, and on
        // a restored sibling that guess keeps this device and drops the
        // master. The live path already refuses self-sends; the durable half
        // used to keep the frame forever (measured: 61 frames to self,
        // re-depositing into unresolved-peer backoff for hours). "A guess
        // that misroutes is recoverable" is a promise this retire keeps.
        devLog(
          () =>
              'xVeil[durable]: frame ${frame.frameId} is addressed to THIS '
              'node — moot, retiring',
        );
        retire(frame.peerHex, frame.frameId);
        continue;
      }
      // Media pauses unrelated maintenance, but never call lifecycle recovery.
      // The same predicate the deposit gate uses, so the two cannot disagree —
      // this loop used to carve call signals out of the pause and then hand
      // them to a deposit that re-checked the pause and dropped them.
      final isCallSignal = _MessagingMailboxDelivery.isCallSignalId(
        frame.frameId,
      );
      if (_owner.backgroundStashPaused && !isCallSignal) continue;
      final peer = NodeId.fromHex(frame.peerHex);
      if (frame.peerHex == selfIdentityHex &&
          (frame.frameId.startsWith('grp:') ||
              frame.frameId.startsWith('grpc:'))) {
        var groupReplication = false;
        try {
          final kind = WireEnvelope.decode(frame.wire).kind;
          groupReplication =
              kind == WireKind.groupEntry || kind == WireKind.groupEntryChunk;
        } catch (_) {}
        if (groupReplication) {
          final isAuthority = await authority(peer);
          if (isAuthority == null || !current(frame)) continue;
          if (isAuthority) {
            // An old sync answer addressed the shared authority rather than
            // the requesting device. Fragments can reach different endpoints
            // and never assemble. Current sync asks carry a physical reply
            // address and recover state from the source journal instead.
            devLog(
              () =>
                  'xVeil[durable]: retire group frame addressed to '
                  'the sovereign authority, not a device',
            );
            retire(frame.peerHex, frame.frameId);
            continue;
          }
        }
      }
      final Contact? contact;
      // Carry this decision through candidate selection and worker waits.
      // Frame ACKs invalidate the snapshot separately; neither grants a
      // lease to send after a newer local/mirrored contact decision.
      final consentEpoch = _owner._realtimeControl._consentEpoch(peer);
      bool consentCurrent() =>
          current(frame) &&
          _owner._realtimeControl._consentCurrent(peer, consentEpoch);
      try {
        contact = await _owner._storage.getContact(peer);
      } catch (_) {
        continue;
      }
      if (!consentCurrent()) continue;
      var groupMemberCarrier = false;
      final externalSpaceProposalCarrier =
          frame.frameId.startsWith('space-join-request:') ||
          frame.frameId.startsWith('space-join-decision:') ||
          frame.frameId.startsWith('space-moderation-appeal:') ||
          frame.frameId.startsWith('space-moderation-appeal-decision:') ||
          frame.frameId.startsWith('space-abuse-report:') ||
          frame.frameId.startsWith('space-abuse-report-decision:');
      if (contact == null || contact.status != ContactStatus.accepted) {
        final parts = frame.frameId.split(':');
        if (parts.length >= 3 &&
            (parts.first == 'gcall' || parts.first == 'gcr')) {
          groupMemberCarrier =
              await _owner.allowStrangerGroupSync?.call(peer, parts[1]) ??
              false;
        }
      }
      if (!consentCurrent()) continue;
      // A CONTENT REQUEST ADDRESSED TO A SIGNING KEY can never complete: the
      // sovereign owner of a device group is an authority, not a node, and a
      // gcr aimed at it re-drives forever — measured as a sibling's outbox
      // retrying attempt 15 against an address nobody has ever listened on.
      // The frames predate the fix that stopped creating them; retire the
      // survivors instead of carrying them to every flush until the till TTL.
      if (frame.frameId.startsWith('gcr:')) {
        final isAuthority = await authority(peer);
        if (!consentCurrent() || isAuthority == null) continue;
        if (isAuthority) {
          devLog(
            () =>
                'xVeil[durable]: retire gcr fid=${frame.frameId} — addressed to '
                'the sovereign authority, which is a key, not a node',
          );
          retire(frame.peerHex, frame.frameId);
          continue;
        }
      }
      // MY OWN DEVICE IS NOT A STRANGER, asked HERE because this is the line
      // that deletes. A sibling is never a contact — the identity does not
      // befriend itself — so the retire below threw away every device-sync
      // frame on the first flush. Measured on the stand: a chunked snapshot's
      // first chunk deposited, the rest DEFERRED "for the outbox flush to
      // reconsider", and the flush had already deleted the frames it would
      // have reconsidered — outbox 0, sibling waiting forever, sender
      // convinced it had delivered.
      final ownDevice =
          contact == null && (await _owner.isOwnDevice?.call(peer) ?? false);
      if (!consentCurrent()) continue;
      if (contact == null &&
          !ownDevice &&
          !groupMemberCarrier &&
          !externalSpaceProposalCarrier) {
        retire(frame.peerHex, frame.frameId);
        continue;
      }
      if (contact?.status == ContactStatus.blocked && !groupMemberCarrier) {
        continue;
      }
      // Contact handshake frames use these stable prefixes. Avoid parsing
      // each queued group snapshot on every three-second flush just to skip it.
      // The deposit gate still validates the actual wire kind.
      final isAcceptance = frame.frameId.startsWith('accept:');
      if (contact?.status == ContactStatus.accepted) {
        final request = _decodeContactRequest(frame);
        if (request != null) {
          // A crash or failed write may leave this request after acceptance.
          // Retry the local handoff without re-introducing an accepted contact.
          try {
            await _finishAcceptedRequest(
              frame,
              request,
              isCurrent: consentCurrent,
            );
          } catch (error) {
            devLog(
              () =>
                  'xVeil[contact]: greeting handoff failed (${error.runtimeType})',
            );
          }
          continue;
        }
      }
      // The durable response can outlive a deleted and re-added contact.
      // Its presence in the queue is never authority to grant consent again.
      if (isAcceptance && contact?.status != ContactStatus.accepted) continue;
      final mailboxEligible =
          isAcceptance || frame.frameId.startsWith('request:');
      // A local submission may never reach mailbox. Re-offer unacknowledged
      // handshakes once their mailbox backoff expires.
      // Stash admission owns mailbox backoff. The live route can recover while
      // mailbox resolution still backs off, so keep its retry cadence separate.
      if (mailboxEligible &&
          !_owner._mailboxDelivery.hasRecentSubmission(
            frame.peerHex,
            frame.frameId,
          )) {
        _owner._stashInBackground(
          peer,
          frame.frameId,
          frame.wire,
          isCurrent: () =>
              _owner._realtimeControl._consentCurrent(peer, consentEpoch),
        );
      }
      final now = _owner._retryNow();
      if (!snapshot.contains(frame.peerHex, frame.frameId)) continue;
      final lane = (peerHex: frame.peerHex, call: isCallSignal);
      if (_activeLiveLanes.containsKey(lane) ||
          _sendingContactFrame(frame)) {
        continue;
      }
      final backoff = _liveBackoff[_key(frame.peerHex, frame.frameId)];
      if (backoff != null && _owner._retryNow().isBefore(backoff.nextAt)) {
        continue;
      }
      // A CEILING ON THE LIVE HALF OF ONE PASS.
      //
      // The ladder that spaces re-drives lives in `_liveBackoff`, which is RAM
      // only. After a restart it is empty, so every frame in the queue is due
      // at the same instant and the pass below sends all of them back to back —
      // serial, but serial is not bounded. A backlog of a few hundred is an
      // ordinary state for a device that was away, and this is the shape the
      // outbox was already measured producing: bursts of about 175 sends a
      // second, each one a radio wake and a DHT lookup.
      //
      // Frames past the ceiling remain queued for the next pass. Nothing is
      // dropped and no attempt is counted against an unsent frame.
      if ((redrive[lane]?.length ?? 0) >= _maxLiveRedrivesPerPass) {
        continue;
      }
      // Reserve only this pass's slot here. The persisted probe cadence and
      // retry ladder advance when the actual attempt starts, not while it is
      // waiting behind another peer. A cancelled candidate spends neither.
      String? restoreRequestId;
      NostrChatRoute? groupMailbox;
      var returningGroup = false;
      if (!isCallSignal) {
        final silent = !_canTakeSilentProbe(frame.peerHex, now);
        if (silent && contact?.status == ContactStatus.accepted) {
          returningGroup = _returningGroup(frame, now);
          if (!returningGroup) {
            groupMailbox = _silentGroupMailbox(peer, frame, now);
          }
        }
        if (silent && !returningGroup && groupMailbox == null) {
          if (_owner._anonymous ||
              _owner.restorePendingRequest == null ||
              contact?.outgoingRequestId == null ||
              _checkedRequestRoutes[frame.peerHex] ==
                  contact!.outgoingRequestId) {
            continue;
          }
          restoreRequestId = _decodeContactRequest(frame)?.contactRequestId;
          if (restoreRequestId != contact.outgoingRequestId) continue;
        }
        final heard =
            _lastHeard[frame.peerHex]?.elapsed ??
            _quietSince[frame.peerHex]?.elapsed ??
            now;
        if (now.difference(heard) >= _silentAfter &&
            !plannedSilentPeers.add(frame.peerHex)) {
          continue;
        }
      }
      (redrive[lane] ??= []).add((
        peer: peer,
        frame: frame,
        callSignal: isCallSignal,
        contactIdentity: contact?.status == ContactStatus.accepted,
        consentEpoch: consentEpoch,
        restoreRequestId: restoreRequestId,
        groupMailbox: groupMailbox,
        returningGroup: returningGroup,
      ));
    }
    // Give each due recipient a slot before taking another from its backlog.
    // The global ceiling stays 16 attempts; a cold first peer must not consume
    // all of them while a healthy peer waits at the end of the stored list.
    final selected = <_OutboxLiveLane, List<_OutboxRedrive>>{};
    final priority = [
      for (final lane in redrive.entries)
        if (lane.key.call) lane,
      for (final lane in redrive.entries)
        if (!lane.key.call && lane.value.first.restoreRequestId == null) lane,
      // Give already due frames precedence. At most half the workers may
      // wait on optional route checks, even with many pending invitations.
      ...redrive.entries
          .where((lane) => lane.value.first.restoreRequestId != null)
          .take(2),
    ];
    var left = _maxLiveRedrivesPerPass;
    for (var index = 0; left > 0; index++) {
      var added = false;
      for (final lane in priority) {
        if (index >= lane.value.length) continue;
        (selected[lane.key] ??= []).add(lane.value[index]);
        added = true;
        if (--left == 0) break;
      }
      if (!added) break;
    }
    // Join at most four worker jobs, each waiting for one recipient's attempts
    // in order. Keep the existing live-leg deadline semantics: timing out stops
    // waiting, not an already-started transport operation. The pass still
    // admits at most 16 attempts; local/wire lanes and consent stay unchanged.
    final lanes = selected.values.toList();
    var next = 0;
    Future<void> worker() async {
      while (!_owner._disposed && next < lanes.length) {
        final lane = lanes[next++];
        for (final entry in lane) {
          if (!await _redriveCandidate(entry, snapshot)) break;
        }
      }
    }

    await Future.wait<void>([
      for (var i = 0; i < lanes.length && i < 4; i++) worker(),
    ]);
  }

  // False leaves this recipient's unsent tail for a later pass: its actual
  // operation is still running even though this worker stopped waiting.
  Future<bool> _redriveCandidate(
    _OutboxRedrive entry,
    _OutboxFlushSnapshot snapshot,
  ) async {
    bool consentCurrent() =>
        _owner._realtimeControl._consentCurrent(
          entry.peer,
          entry.consentEpoch,
        ) &&
        _pieceRequestCurrent(entry.frame.peerHex, entry.frame.frameId) &&
        !_isWithdrawnCallOffer(entry.frame.peerHex, entry.frame.frameId) &&
        _groupSetupCurrent(entry.frame.peerHex, entry.frame.frameId);
    bool inSnapshot() =>
        snapshot.contains(entry.frame.peerHex, entry.frame.frameId) &&
        consentCurrent();
    if (!inSnapshot()) return true;
    try {
      if (!await _editExpiry.allow(
        entry.peer.hex,
        entry.frame.frameId,
        entry.frame.wire,
        persisted: true,
        enqueuedAtMs: entry.frame.enqueuedAtMs,
      )) {
        return true;
      }
    } catch (_) {
      // Keep the durable row, but do not send an edit whose expiry could not
      // be checked. Other recipients retain their own attempts this pass.
      return true;
    }
    if (!inSnapshot()) return true;
    if (_retireExpiredTransient(entry.frame)) return true;
    // The initial response can have started while this candidate was waiting
    // for a worker or storage. Leave its retry budget intact until it settles.
    if (_sendingContactFrame(entry.frame)) return true;
    final lane = (peerHex: entry.frame.peerHex, call: entry.callSignal);
    if (_activeLiveLanes.containsKey(lane)) return false;
    final now = _owner._retryNow();
    final key = _key(entry.frame.peerHex, entry.frame.frameId);
    final backoff = _liveBackoff[key];
    if (backoff != null && now.isBefore(backoff.nextAt)) return true;
    final restoreId = entry.restoreRequestId;
    if (restoreId != null) {
      if (_checkedRequestRoutes[entry.peer.hex] == restoreId) return true;
      _checkedRequestRoutes[entry.peer.hex] = restoreId;
    } else if (entry.returningGroup) {
      if (!_returningGroup(entry.frame, now)) return true;
    } else if (!entry.callSignal &&
        entry.groupMailbox == null &&
        !_takeSilentProbe(entry.frame.peerHex, now)) {
      return true;
    }
    // A timed-out flush releases its snapshot while the transport can still
    // be preparing. Keep just this attempt's invalidation state until it ends.
    final attempt = _LiveOutboxAttempt(entry.frame.frameId);
    _activeLiveLanes[lane] = attempt;
    var completed = false;
    Future<void> send() async {
      try {
        final mailbox = entry.groupMailbox;
        if (mailbox != null) {
          final replication = _owner._replication;
          replication._refreshGroupHandlers();
          final epoch = replication._groupEpoch;
          if (!await mailbox.allowed() ||
              attempt.invalidated ||
              !inSnapshot() ||
              !replication._canSendGroupFrame(
                entry.peer,
                entry.frame.frameId,
                epoch,
              ) ||
              !identical(mailbox, _owner.nostrRouteFor?.call(entry.peer))) {
            return;
          }
          final count = (_groupMailBackoff[key]?.count ?? 0) + 1;
          _groupMailBackoff[key] = (
            count: count,
            nextAt: _owner._retryNow().add(
              _redriveDelay(entry.frame, count, false),
            ),
          );
          await _owner._depositNostr(entry.peer, entry.frame.wire);
          return;
        }
        if (restoreId != null) {
          final restore = _owner.restorePendingRequest;
          if (restore == null) return;
          var expired = false;
          bool current() =>
              !expired &&
              !attempt.invalidated &&
              consentCurrent() &&
              identical(restore, _owner.restorePendingRequest);
          final admitted = await restore(entry.peer, restoreId, current)
              .timeout(
                const Duration(seconds: 5),
                onTimeout: () {
                  expired = true;
                  return false;
                },
              );
          if (!admitted || !current()) return;
        }
        _recordLiveRedrive(
          entry.frame,
          restoreId == null ? now : _owner._retryNow(),
          callSignal: entry.callSignal,
        );
        await _redriveLive(
          entry.peer,
          entry.frame,
          contactIdentity: entry.contactIdentity,
          warmDirectRoute: restoreId == null,
          admitTransport: () =>
              !attempt.invalidated && consentCurrent() &&
              !_transientExpired(entry.frame),
        );
      } finally {
        completed = true;
        if (identical(_activeLiveLanes[lane], attempt)) {
          _activeLiveLanes.remove(lane);
        }
      }
    }

    await boundedLiveLeg(send());
    return completed;
  }

  Duration _redriveDelay(OutboxFrame frame, int count, bool callSignal) {
    final baseMs = callSignal
        ? _callSignalLiveResend.inMilliseconds
        : _liveResend.inMilliseconds;
    final delayMs = _jittered(
      (baseMs * (1 << (count - 1).clamp(0, 10))).clamp(
        0,
        (callSignal ? _callSignalResendCap : _liveResendCap).inMilliseconds,
      ),
      frame.frameId,
    );
    return Duration(milliseconds: delayMs);
  }

  static bool _singleGroupUpdate(OutboxFrame frame) {
    if (!frame.frameId.startsWith('grp:') || frame.wire.length > 16384) {
      return false;
    }
    try {
      final envelope = WireEnvelope.decode(frame.wire);
      return envelope.kind == WireKind.groupEntry &&
          envelope.frameId == frame.frameId;
    } catch (_) {
      return false;
    }
  }

  void _recordLiveRedrive(
    OutboxFrame frame,
    DateTime now, {
    bool callSignal = false,
  }) {
    final key = _key(frame.peerHex, frame.frameId);
    final previous = _liveBackoff[key];
    final count = (previous?.count ?? 0) + 1;
    // The local relay can return before the recipient. Its later admission
    // on that relay produces no local wake-up. Give a pre-outage single
    // snapshot one follow-up at the second rung (30–40 s with jitter).
    // The actual count keeps growing. Recording lastSentAt below consumes
    // the opportunity even if the attempt fails or the ACK never arrives.
    final recovered = _lastOverlayRecovery;
    final followUp =
        recovered != null &&
        previous != null &&
        previous.lastSentAt.isBefore(recovered) &&
        !now.isBefore(recovered) &&
        now.difference(recovered) <= _liveResend &&
        count > 2 &&
        _singleGroupUpdate(frame);
    _liveBackoff[key] = (
      count: count,
      nextAt: now.add(_redriveDelay(frame, followUp ? 2 : count, callSignal)),
      peer: frame.peerHex,
      lastSentAt: now,
    );
    devLog(
      () =>
          'xVeil[durable]: re-drive fid=${frame.frameId} '
          'dst=${frame.peerHex.substring(0, 8)} attempt=$count '
          'followUp=$followUp '
          't=${DateTime.now().millisecondsSinceEpoch}',
    );
  }

  /// Restore the original live lanes after restart and after the fast retry
  /// ladder ends. A queued answer must still race realtime when the ordinary
  /// stream is stalled. Classify the saved wire, never its frame-id prefix;
  /// the caller has already checked contact/device/group authorization.
  Future<void> _redriveLive(
    NodeId peer,
    OutboxFrame frame, {
    required bool contactIdentity,
    required bool warmDirectRoute,
    required bool Function() admitTransport,
  }) {
    final wire = frame.wire;
    WireEnvelope? decoded;
    try {
      decoded = WireEnvelope.decode(wire);
    } catch (_) {
      // Keep the existing ordinary path for an unreadable legacy frame.
    }
    final kind = decoded?.kind;
    switch (kind) {
      case WireKind.callSignal:
        return _owner._realtimeControl._sendCallLive(
          peer,
          wire,
          contactIdentity: contactIdentity,
          callFrameId: frame.frameId,
          admitTransport: admitTransport,
        );
      case WireKind.groupCallSignal:
        return _owner._realtimeControl._sendCallLive(
          peer,
          wire,
          contactIdentity: true,
          callFrameId: frame.frameId,
          admitTransport: admitTransport,
        );
      case WireKind.p2pEndpoints:
        return _owner._realtimeControl._sendP2PBootstrap(
          peer,
          wire,
          admitTransport: admitTransport,
        );
      default:
        var allowed = admitTransport;
        if (kind == WireKind.groupEntry || kind == WireKind.groupEntryChunk) {
          final replication = _owner._replication;
          replication._refreshGroupHandlers();
          final epoch = replication._groupEpoch;
          allowed = () {
            if (!admitTransport() ||
                !replication._canSendGroupFrame(peer, frame.frameId, epoch)) {
              return false;
            }
            if (kind == WireKind.groupEntry &&
                decoded?.frameId == frame.frameId) {
              _owner._realtimeControl._trackSnapshot(
                peer,
                frame.frameId,
                epoch,
              );
            }
            return true;
          };
        }
        return _owner._send(
          peer,
          wire,
          background: kind != null && _usesBackgroundLane(kind),
          warmDirectRoute: warmDirectRoute,
          admitTransport: allowed,
        );
    }
  }

  /// When traffic last came from each peer, by the name it came under — the
  /// identity and, for a direct session, the device. Seeded from the stored
  /// "last seen" the first time a pass has something for the peer, so a
  /// restart does not make a month of silence look like none.
  final Map<String, _SilenceMark> _lastHeard = {};

  /// When this process last probed each silent peer. Stored with
  /// [_quietSince], so the probe cadence survives a restart too.
  final Map<String, _SilenceMark> _lastContact = {};

  // One extra direct check per pending request between ordinary probes.
  // Never update last-seen or release unrelated frames on a TCP admission.
  final _checkedRequestRoutes = <String, String>{};

  /// For a peer with no stored "last seen" at all: when a pass first had
  /// something for it. Timing a silence from there, and remembering it, is
  /// what keeps a device never heard since it was linked from being treated
  /// as freshly quiet after every restart.
  final Map<String, _SilenceMark> _quietSince = {};

  /// Peers whose stored silence has been read this process.
  final Set<String> _silenceLoaded = {};
  final _silenceReads = <String, Future<void>>{};

  /// The probe interval each silent peer was last logged at.
  final Map<String, Duration> _silenceNoted = {};

  /// How long a peer may say nothing before its frames stop being re-driven
  /// one by one. The re-drive ladder's own ceiling: by then every frame for
  /// it is being tried at the slowest step anyway.
  static const _silentAfter = Duration(minutes: 10);

  static String _probeKey(String peerHex) => 'peer_probe:$peerHex';

  /// A peer silent this long gets no live leg for a NEW frame, only the queue.
  ///
  /// The ladder spaces re-drives, but every new frame still dialled at once:
  /// measured on the stand, a linked device dead for 29 hours drew 343 live
  /// sends and 850 KB in fifteen minutes from its sibling, every device-log
  /// delta dialled into nothing. The reason the first send was left alone —
  /// an idle but living sibling would wait out the probe interval — does not
  /// reach this far: a living device is heard from far more often than once
  /// a day, and the first thing heard from it rewinds its whole queue.
  static const _liveOnlyWhenHeardWithin = Duration(days: 1);

  /// Peers already told about in the log, once each.
  final Set<String> _liveSkipNoted = {};

  Future<bool> _longSilent(String peerHex) async {
    try {
      await _loadSilences([peerHex]);
    } catch (_) {
      return false;
    }
    final heard = _lastHeard[peerHex];
    if (heard == null) return false;
    final silent =
        _owner._retryNow().difference(heard.elapsed) >=
        _liveOnlyWhenHeardWithin;
    if (!silent) _liveSkipNoted.remove(peerHex);
    return silent;
  }

  /// How often ONE frame is re-driven to a peer that has been silent for
  /// [silence] — the time from when it was last heard to when it was last
  /// probed.
  ///
  /// The ladder spaces each FRAME, and a peer that has gone away collects
  /// frames: measured on a stand, an absent linked device of one node had 143
  /// queued and drew 81% of that node's live sends — about thirty a minute,
  /// each a route lookup for a device that was not there, for as long as the
  /// node ran. One frame answers the only question a re-drive can: is it back?
  /// And the longer it has been away, the less often that is worth asking: a
  /// device gone for a month is probed weekly, not every two minutes forever.
  /// Nothing is dropped and no attempt is counted against the frames that
  /// wait; the first thing heard from the peer rewinds all of them. The
  /// mailbox copy is offered on every pass regardless, so a slow probe delays
  /// only the live half.
  @visibleForTesting
  static Duration silentProbeInterval(Duration silence) {
    if (silence >= const Duration(days: 30)) return const Duration(days: 7);
    if (silence >= const Duration(days: 7)) return const Duration(days: 1);
    if (silence >= const Duration(days: 1)) return const Duration(hours: 2);
    if (silence >= const Duration(hours: 3)) return const Duration(minutes: 30);
    if (silence >= const Duration(hours: 1)) return const Duration(minutes: 15);
    return const Duration(minutes: 2);
  }

  /// Read, once per process, what is stored about each peer's silence.
  ///
  /// A peer with nothing stored at all is timed from its OLDEST frame still
  /// waiting, when the queue knows it ([oldestQueued], ms). A peer heard since
  /// then would have acknowledged that frame and it would be gone, so its age
  /// is a floor under the silence — and without it a device that has been
  /// away since before this record existed would start its silence over, and
  /// take a month to reach the cadence a month of silence has earned.
  Future<void> _loadSilences(
    Iterable<String> peers, {
    Map<String, int> oldestQueued = const {},
  }) async {
    final waiting = <Future<void>>[];
    for (final peerHex in peers) {
      if (_silenceLoaded.contains(peerHex)) continue;
      waiting.add(
        _silenceReads.putIfAbsent(
          peerHex,
          () => _loadSilence(peerHex, oldestQueued[peerHex]).whenComplete(() {
            _silenceReads.remove(peerHex);
          }),
        ),
      );
    }
    // A cold presence read is advisory. Once this local budget elapses,
    // start sending using what is known; late reads still warm the cache.
    await Future.wait(
      waiting,
    ).timeout(const Duration(milliseconds: 150), onTimeout: () => <void>[]);
  }

  Future<void> _loadSilence(String peerHex, int? queuedMs) async {
    DateTime? seen;
    try {
      seen = await _owner.lastSeen(NodeId.fromHex(peerHex));
    } catch (_) {}
    String? raw;
    try {
      raw = await _owner._storage.getSetting(_probeKey(peerHex));
    } catch (_) {}
    if (_owner._disposed) return;
    _silenceLoaded.add(peerHex);
    final parts = (raw ?? '').split(',');
    DateTime? at(int i) {
      final ms = parts.length > i ? int.tryParse(parts[i]) : null;
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    }

    // A late storage read must never replace an observation made by a live
    // frame/probe while that read was pending.
    if (_lastHeard.containsKey(peerHex)) return;
    final wallNow = _owner._now();
    final elapsedNow = _owner._retryNow();
    _SilenceMark project(DateTime wall) {
      final age = wallNow.difference(wall);
      // A future date is not evidence of elapsed time. Re-anchor it once,
      // rather than postponing the next probe until that date comes around.
      return (
        wall: wall,
        elapsed: age.isNegative ? elapsedNow : elapsedNow.subtract(age),
      );
    }

    var quiet = at(0);
    final contact = at(1);
    final deriveQuiet = seen == null && quiet == null && queuedMs != null;
    if (deriveQuiet) {
      quiet = DateTime.fromMillisecondsSinceEpoch(queuedMs);
    }
    if (quiet != null) {
      _quietSince[peerHex] = project(quiet);
    }
    final heard = seen ?? quiet;
    if (heard != null) {
      _lastHeard[peerHex] = project(heard);
    }
    if (contact != null && (heard == null || contact.isAfter(heard))) {
      _lastContact[peerHex] = project(contact);
    }
    if (deriveQuiet) _storeSilence(peerHex);
  }

  void _storeSilence(String peerHex) {
    final quiet = _quietSince[peerHex]?.wall.millisecondsSinceEpoch;
    final contact = _lastContact[peerHex]?.wall.millisecondsSinceEpoch;
    final value = quiet == null && contact == null
        ? ''
        : '${quiet ?? ''},${contact ?? ''}';
    unawaited(() async {
      try {
        await _owner._storage.putSetting(_probeKey(peerHex), value);
      } catch (_) {
        // Best-effort: a lost record costs one early probe after a restart.
      }
    }());
  }

  /// When [peer] was last heard from, or — never heard — since when a pass
  /// has had something for it. Null when neither is known.
  Future<DateTime?> silentSince(NodeId peer) async {
    await _loadSilences([peer.hex]);
    return _lastHeard[peer.hex]?.wall;
  }

  Future<Duration?> silentFor(NodeId peer) async {
    await _loadSilences([peer.hex]);
    final elapsed = _lastHeard[peer.hex]?.elapsed;
    return elapsed == null ? null : _owner._retryNow().difference(elapsed);
  }

  /// Traffic from [peerHex] arrived: it is not silent, and its queue goes
  /// back to the ordinary ladder at once.
  ///
  /// Returns whether this ENDED a silence, in which case every frame for the
  /// peer is due now — the recently probed ones too. [nudge] spares a frame
  /// sent moments ago so its ack can land, but a probe sent into a silence was
  /// lost: had it arrived, the answer would have ended the silence sooner.
  bool noteHeard(String peerHex) {
    final now = _owner._retryNow();
    final heard = _lastHeard[peerHex]?.elapsed;
    final wasSilent = heard != null && now.difference(heard) >= _silentAfter;
    _lastHeard[peerHex] = (wall: _owner._now(), elapsed: now);
    _silenceNoted.remove(peerHex);
    // The silence is over, so what was stored about it is too. Written only
    // when there was something, so an ordinary inbound frame costs no write.
    _checkedRequestRoutes.remove(peerHex);
    final hadContact = _lastContact.remove(peerHex) != null;
    final hadQuiet = _quietSince.remove(peerHex) != null;
    if (hadContact || hadQuiet) _storeSilence(peerHex);
    if (!wasSilent) return false;
    final retryNow = _owner._retryNow();
    for (final id in _liveBackoff.keys.toList()) {
      final backoff = _liveBackoff[id]!;
      if (backoff.peer != peerHex || !backoff.nextAt.isAfter(retryNow)) {
        continue;
      }
      _liveBackoff[id] = (
        count: backoff.count,
        nextAt: retryNow,
        peer: backoff.peer,
        lastSentAt: backoff.lastSentAt,
      );
    }
    devLog(
      () =>
          'xVeil[durable]: ${peerHex.substring(0, 8)} answered after '
          '${now.difference(heard).inMinutes}m of silence — its queue is due now',
    );
    unawaited(_flushAfterRecovery(_OutboxRecovery.full));
    return true;
  }

  /// Whether a frame for [peerHex] may be re-driven this pass, and if the peer
  /// is silent, spend its probe.
  ///
  /// A peer never heard from at all is timed from the first pass that had
  /// something for it, and that moment is stored, so neither a restart nor a
  /// fresh process makes a long-gone peer look freshly quiet.
  bool _canTakeSilentProbe(String peerHex, DateTime now) {
    final heard =
        _lastHeard[peerHex]?.elapsed ?? _quietSince[peerHex]?.elapsed ?? now;
    if (now.difference(heard) < _silentAfter) return true;
    final last = _lastContact[peerHex]?.elapsed;
    return last == null ||
        !last.isAfter(heard) ||
        !now.isBefore(last.add(silentProbeInterval(last.difference(heard))));
  }

  bool _takeSilentProbe(String peerHex, DateTime now) {
    var mark = _lastHeard[peerHex];
    if (mark == null) {
      mark = _quietSince.putIfAbsent(
        peerHex,
        () => (wall: _owner._now(), elapsed: now),
      );
      _lastHeard[peerHex] = mark;
      _storeSilence(peerHex);
    }
    final heard = mark.elapsed;
    if (now.difference(heard) < _silentAfter) return true;
    // THE INTERVAL IS CHOSEN BY THE SILENCE AT THE LAST PROBE — how long the
    // peer had said nothing when it was last asked. A probe from before the
    // peer was last heard belongs to an earlier silence and does not count.
    if (!_canTakeSilentProbe(peerHex, now)) return false;
    _checkedRequestRoutes.remove(peerHex);
    _lastContact[peerHex] = (wall: _owner._now(), elapsed: now);
    _storeSilence(peerHex);
    final every = silentProbeInterval(now.difference(heard));
    if (_silenceNoted[peerHex] != every) {
      _silenceNoted[peerHex] = every;
      devLog(
        () =>
            'xVeil[durable]: ${peerHex.substring(0, 8)} silent for '
            '${now.difference(heard).inMinutes}m — one frame re-driven per '
            '${every.inMinutes}m until it answers',
      );
    }
    return true;
  }

  /// Frames dialled in one flush pass.
  ///
  /// The pass repeats on the flush cadence, so this is a rate rather than a
  /// limit on the queue: a backlog drains over several passes instead of in
  /// one burst. See the ceiling's use for why a restart is when it matters.
  static const _maxLiveRedrivesPerPass = 16;

  /// How long a queued REPLICATION frame is worth keeping.
  ///
  /// State only, and only state: a group snapshot this old has been overtaken
  /// by the sender's own newer state anyway, and a device that comes back is
  /// re-synced from its own frontier by `nudgeGroupSyncAll` at every app
  /// start. Event frames are user data and are never dropped by age — a peer
  /// away for a day must still find them waiting, which is the entire contract
  /// of a durable queue.
  static const _replicationMaxAge = Duration(hours: 6);

  // Replication age is an outbox housekeeping policy, not the validity of
  // the signed state itself. Remember the original local elapsed deadline
  // while this process owns the queue. The wall stamp stays in storage for
  // the next process, which has no continuity with this elapsed clock.
  final _replicationDeadlines =
      <String, ({int stamp, DateTime deadline})>{};
  final _replicationAdmissionDeadlines = <String, DateTime>{};

  void _beginReplicationPublish(String peerHex, String frameId) {
    final key = _key(peerHex, frameId);
    _beginAgePublish(key);
    // Normal replication admission seeds the pending inventory before this
    // call. Only a known-absent row receives a fresh elapsed anchor. A
    // duplicate and a failed retirement may still refer to an older row.
    if (_pendingSeeded && !_pendingKeys.contains(key)) {
      _replicationAdmissionDeadlines.putIfAbsent(
        key,
        () => _owner._retryNow().add(_replicationMaxAge),
      );
    }
  }

  DateTime? _rememberReplicationDeadline(OutboxFrame frame) {
    if (!MessagingService._isReplicationFrame(frame.frameId)) return null;
    final stamp = frame.enqueuedAtMs;
    if (stamp == null || stamp <= 0) return null; // Preserve unknown legacy age.
    final key = _key(frame.peerHex, frame.frameId);
    final prior = _replicationDeadlines[key];
    if (prior?.stamp == stamp) {
      if (!_agePublishing.containsKey(key)) {
        _replicationAdmissionDeadlines.remove(key);
      }
      return prior!.deadline;
    }
    // A newly admitted row takes its elapsed deadline from enqueue, not from
    // the (possibly corrected) calendar at the time of the first flush.
    final deadline = _replicationAdmissionDeadlines.remove(key) ??
        _projectTransientDeadline(stamp, _replicationMaxAge);
    _replicationDeadlines[key] = (stamp: stamp, deadline: deadline);
    return deadline;
  }

  void _observeReplicationSnapshot(
    List<OutboxFrame> pending,
    _OutboxFlushSnapshot snapshot,
  ) {
    final keys = <String>{};
    for (final frame in pending) {
      if (!MessagingService._isReplicationFrame(frame.frameId)) continue;
      final key = _key(frame.peerHex, frame.frameId);
      keys.add(key);
      if (snapshot.contains(frame.peerHex, frame.frameId)) {
        _rememberReplicationDeadline(frame);
      }
    }
    bool absent(String key) =>
        !keys.contains(key) &&
        !snapshot.changedDuringRead(key) &&
        !_agePublishing.containsKey(key) &&
        !_pendingKeys.contains(key);
    // The inventory read may predate a concurrent completed enqueue. Retain
    // its anchor until a subsequent inventory can observe that row.
    _replicationDeadlines.removeWhere((key, _) => absent(key));
    _replicationAdmissionDeadlines.removeWhere((key, _) => absent(key));
  }

  /// How long a queued DIRECT-ENDPOINT share is worth keeping.
  ///
  /// The frame says "these are my dial addresses right now". Delivered an hour
  /// later it does not merely fail to help — it tells the peer to dial an
  /// address that has probably moved. A newly persisted share supersedes the
  /// earlier ones for a peer we still talk to. This covers the other peers.
  /// A phone was measured
  /// re-driving a single endpoint frame to a peer its own P2P policy refused,
  /// with nothing in the design that would ever have stopped.
  static const _endpointMaxAge = Duration(minutes: 30);

  /// Drop expired replication state and direct endpoint announcements.
  ///
  /// This is what stops the pile-up at the source rather than reacting to it:
  /// a peer that stops accepting no longer leaves an unbounded, permanent
  /// backlog behind it. Frames written before stamping carry no time at all,
  /// and an unknown age is treated as "keep" — a migration is no reason to
  /// throw anything away.
  bool _retireStaleReplication(OutboxFrame frame) {
    final isReplication = MessagingService._isReplicationFrame(frame.frameId);
    final isEndpoints = frame.frameId.startsWith(_kP2PEndpointFramePrefix);
    if (!isReplication && !isEndpoints) return false;
    var at = frame.enqueuedAtMs;
    if (isEndpoints) {
      // Legacy rows can acquire a queue stamp on load. The address list
      // still describes the time at which we first advertised it.
      final sharedAt = int.tryParse(
        frame.frameId.substring(_kP2PEndpointFramePrefix.length),
      );
      if (sharedAt != null && sharedAt > 0 && (at == null || sharedAt < at)) {
        at = sharedAt;
      }
    }
    if (at == null || at <= 0) return false;
    final maxAge = isEndpoints ? _endpointMaxAge : _replicationMaxAge;
    final int ageMs;
    if (isReplication) {
      final deadline = _rememberReplicationDeadline(frame);
      if (deadline == null) return false;
      ageMs = maxAge.inMilliseconds +
          _owner._retryNow().difference(deadline).inMilliseconds;
    } else {
      // Address-announcement freshness is deliberately unchanged.
      ageMs = _owner._now().millisecondsSinceEpoch - at;
    }
    if (ageMs <= maxAge.inMilliseconds) return false;
    devLog(
      () =>
          'xVeil[durable]: dropping stale '
          '${isEndpoints ? 'endpoints' : 'replication'} fid=${frame.frameId} '
          'dst=${frame.peerHex.substring(0, 8)} '
          'age=${ageMs ~/ Duration.millisecondsPerMinute}m',
    );
    _owner._retireOutboxFrame(frame.peerHex, frame.frameId);
    return true;
  }

  bool _retireExpiredTransient(OutboxFrame frame) {
    if (!_transientExpired(frame)) return false;
    devLog(
      () => 'xVeil[durable]: retire expired transient frame fid=${frame.frameId}',
    );
    retire(frame.peerHex, frame.frameId);
    return true;
  }

  Future<bool> authorizedGroupCallAck(NodeId peer, String frameId) async {
    final parts = frameId.split(':');
    if (parts.length < 5 || parts.first != 'gcall') return false;
    if (!(await _owner.allowStrangerGroupSync?.call(peer, parts[1]) ?? false)) {
      return false;
    }
    try {
      return (await _owner._storage.pendingOutboxFrames()).any(
        (frame) => frame.frameId == frameId && frame.peerHex == peer.hex,
      );
    } catch (_) {
      return false;
    }
  }

  /// A narrowly scoped external Space proposal can address a non-contact. An
  /// ACK may retire it only when the exact id is still queued for that
  /// authenticated peer; guessed ids and cross-peer acknowledgements remain
  /// inert.
  Future<bool> authorizedExternalSpaceProposalAck(
    NodeId peer,
    String frameId,
  ) async {
    if (!frameId.startsWith('space-join-request:') &&
        !frameId.startsWith('space-join-decision:') &&
        !frameId.startsWith('space-moderation-appeal:') &&
        !frameId.startsWith('space-moderation-appeal-decision:') &&
        !frameId.startsWith('space-abuse-report:') &&
        !frameId.startsWith('space-abuse-report-decision:')) {
      return false;
    }
    try {
      return (await _owner._storage.pendingOutboxFrames()).any(
        (frame) => frame.frameId == frameId && frame.peerHex == peer.hex,
      );
    } catch (_) {
      return false;
    }
  }

  /// Retire a frame the given peer confirmed.
  ///
  /// [peerHex] is not decoration: without it, an accepted contact who knew or
  /// guessed the frameId could ACK it and retire a frame addressed to someone
  /// else, suppressing that delivery entirely (audit XV-02).
  void retire(String peerHex, String frameId) {
    _retirements.start(() async {
      try {
        await _retirePersisted(peerHex, frameId);
      } catch (error) {
        devLog(
          () => 'xVeil[durable]: outbox ACK deferred (${error.runtimeType})',
        );
      }
    });
  }

  /// An explicit device revoke makes every queued transfer to that device
  /// moot. Retire the durable rows together, without waiting for slice ACKs.
  Future<int> discardRevokedPeer(String peerHex) =>
      _retirements.runRequired(() async {
        final pending = await _owner._storage.pendingOutboxFrames();
        final ids = [
          for (final frame in pending)
            if (frame.peerHex == peerHex) frame.frameId,
        ];
        if (ids.isEmpty) return 0;

        for (final id in ids) {
          _invalidateCandidate(peerHex, id);
          _owner._replication._cancelQueuedGroupFrame(peerHex, id);
          _owner._replication._cancelQueuedDocumentFrame(peerHex, id);
        }
        try {
          final retired = await _owner._storage.ackOutboxFrames(
            ids,
            fromPeerHex: peerHex,
          );
          for (final id in retired) {
            _forgetRetiredFrame(peerHex, id);
          }
          _replicationSliceAcks.removeWhere(
            (key, _) => key.startsWith(_key(peerHex, '')),
          );
          return retired.length;
        } finally {
          // A flush may have taken another snapshot during the commit.
          for (final id in ids) {
            _invalidateCandidate(peerHex, id);
          }
        }
      });

  Future<bool> retireGroupTransfer(
    NodeId source,
    String tid, {
    required bool ownDeviceAck,
  }) {
    if (_retirements.isClosed) return Future.value(false);
    return _retirements.runRequired(
      () => _retireReplicationTransfer(source, tid, ownDeviceAck: ownDeviceAck),
    );
  }

  Future<bool> retireDocumentTransfer(NodeId source, String tid) {
    if (_retirements.isClosed) return Future.value(false);
    return _retirements.runRequired(
      () => _retireReplicationTransfer(source, tid, ownDeviceAck: false),
    );
  }

  static String _replicationChunkPrefix(String tid) =>
      tid.startsWith('doc:') ? 'docc:' : 'grpc:';

  static WireKind _replicationChunkKind(String tid) => tid.startsWith('doc:')
      ? WireKind.cloudDocumentChunk
      : WireKind.groupEntryChunk;

  Future<bool> _retireReplicationTransfer(
    NodeId source,
    String tid, {
    required bool ownDeviceAck,
    int? requireSliceCount,
  }) async {
    final destination = NodeId.fromHex(tid.split(':').last);
    if (source != destination &&
        !(ownDeviceAck &&
            (await _owner.isOwnDevice?.call(destination) ?? false))) {
      return false;
    }
    final pending = await _owner._storage.pendingOutboxFrames();
    final ids = <String>[];
    for (final frame in pending) {
      if (frame.peerHex != destination.hex ||
          !frame.frameId.startsWith('${_replicationChunkPrefix(tid)}$tid:')) {
        continue;
      }
      try {
        final envelope = WireEnvelope.decode(frame.wire);
        if (envelope.kind != _replicationChunkKind(tid)) continue;
        final part = parseGroupEntryChunk(envelope.body);
        if (part.transferAck &&
            part.transferId == tid &&
            (requireSliceCount == null ||
                (part.count == requireSliceCount &&
                    part.index >= 0 &&
                    part.index < requireSliceCount)) &&
            frame.frameId ==
                '${_replicationChunkPrefix(tid)}$tid:${part.index}') {
          ids.add(frame.frameId);
        }
      } catch (_) {
        /* malformed queued data cannot consume another namespace */
      }
    }
    if (ids.isEmpty ||
        (requireSliceCount != null && ids.length != requireSliceCount)) {
      return false;
    }
    void invalidate() {
      for (final id in ids) {
        _invalidateCandidate(destination.hex, id);
      }
    }

    invalidate();
    final List<String> retired;
    try {
      retired = await _owner._storage.ackOutboxFrames(
        ids,
        fromPeerHex: destination.hex,
      );
    } finally {
      // A flush can start while the atomic retirement is still waiting.
      invalidate();
    }
    // Change volatile accounting only after the all-or-none storage commit.
    for (final id in retired) {
      _owner._replication._cancelQueuedGroupFrame(destination.hex, id);
      _owner._replication._cancelQueuedDocumentFrame(destination.hex, id);
      _owner._mailboxDelivery.removeStashed(destination.hex, id);
      final key = _key(destination.hex, id);
      _liveBackoff.remove(key);
      _groupMailBackoff.remove(key);
      if (_pendingKeys.remove(key)) {
        final left = (_pendingByPeer[destination.hex] ?? 0) - 1;
        if (left > 0) {
          _pendingByPeer[destination.hex] = left;
        } else {
          _pendingByPeer.remove(destination.hex);
        }
      }
    }
    if (retired.isNotEmpty) {
      _replicationSliceAcks.remove(_key(destination.hex, tid));
    }
    return retired.isNotEmpty;
  }

  static ({String tid, int index, int count})? _optedReplicationSlice(
    String frameId,
    Uint8List wire,
  ) {
    final tid = _MessagingReplication._canonicalReplicationChunkTransfer(
      frameId,
    );
    if (tid == null) return null;
    try {
      final env = WireEnvelope.decode(wire);
      if (env.kind != _replicationChunkKind(tid)) return null;
      final part = parseGroupEntryChunk(env.body);
      if (!part.transferAck ||
          part.transferId != tid ||
          part.count <= 0 ||
          part.count > _kMaxGroupReasmChunks ||
          part.index < 0 ||
          part.index >= part.count ||
          frameId != '${_replicationChunkPrefix(tid)}$tid:${part.index}') {
        return null;
      }
      return (tid: tid, index: part.index, count: part.count);
    } catch (_) {
      return null;
    }
  }

  /// Returns true when an individual ACK belongs to an opted-in transfer and
  /// was handled as transfer progress instead of deleting its recovery bytes.
  Future<bool> _collectReplicationSliceAck(
    String peerHex,
    String frameId,
  ) async {
    final tid = _MessagingReplication._canonicalReplicationChunkTransfer(
      frameId,
    );
    if (tid == null || tid.split(':').last != peerHex) return false;
    final index = int.tryParse(frameId.substring(frameId.lastIndexOf(':') + 1));
    if (index == null ||
        frameId != '${_replicationChunkPrefix(tid)}$tid:$index') {
      return false;
    }
    final key = _key(peerHex, tid);
    var progress = _replicationSliceAcks[key];
    if (progress == null || !progress.knows(index)) {
      // Usually one scan, at the first legacy ACK. Later enqueues update the
      // known set too, so a receiver that ACKs during enqueue need not make
      // every ACK decode the whole transfer again.
      final pending = await _owner._storage.pendingOutboxFrames();
      ({String tid, int index, int count})? target;
      for (final frame in pending) {
        if (frame.peerHex == peerHex && frame.frameId == frameId) {
          target = _optedReplicationSlice(frame.frameId, frame.wire);
          break;
        }
      }
      if (target == null) return false;
      progress = _replicationSliceAcks[key];
      if (progress == null) {
        if (_replicationSliceAcks.length >= _maxReplicationSliceAckTransfers) {
          _replicationSliceAcks.remove(_replicationSliceAcks.keys.first);
        }
        progress = _ReplicationSliceAcks(target.count);
        _replicationSliceAcks[key] = progress;
      }
      if (progress.count != target.count) return true;
      for (final frame in pending) {
        if (frame.peerHex != peerHex ||
            !frame.frameId.startsWith('${_replicationChunkPrefix(tid)}$tid:')) {
          continue;
        }
        final part = _optedReplicationSlice(frame.frameId, frame.wire);
        if (part != null && part.count == progress.count) {
          progress.noteKnown(part.index);
        }
      }
    }
    if (!progress.knows(index)) return true;
    progress.noteAck(index);
    if (progress.ackCount == progress.count) {
      // A final authoritative scan also refuses pre-upgrade orphaned tails or
      // an ACK racing rows that have not all become durable yet.
      await _retireReplicationTransfer(
        NodeId.fromHex(peerHex),
        tid,
        ownDeviceAck: false,
        requireSliceCount: progress.count,
      );
    }
    return true;
  }

  Future<void> _retirePersisted(String peerHex, String frameId) async {
    final key = _key(peerHex, frameId);
    // Preserve synchronous flush invalidation even when chunk ACK handling
    // must await its first authoritative metadata read.
    _invalidateCandidate(peerHex, frameId);
    // Another live/retry copy may have earned this ACK while its first attempt
    // was still waiting behind a different frame. Do not send that stale copy.
    // Storage failure still leaves the durable row for the ordinary retry.
    _owner._replication._cancelQueuedGroupFrame(peerHex, frameId);
    _owner._replication._cancelQueuedDocumentFrame(peerHex, frameId);
    if (_MessagingReplication._canonicalReplicationChunkTransfer(frameId) !=
        null) {
      if (_sendingUnpersisted.contains(key)) {
        _ackedWhileUnpersisted.add(key);
        return;
      }
      // A failed read leaves the ACK mode unknown. Let the caller handle the
      // error before falling through to single-row retirement.
      if (await _collectReplicationSliceAck(peerHex, frameId)) return;
    }
    _forgetRetiredFrame(peerHex, frameId);
    try {
      final storage = _owner._storage;
      if (OutboxFrame.mayWithdrawCallOffer(frameId, peerHex)) {
        final retired = await storage.ackOutboxFrames([
          frameId,
        ], fromPeerHex: peerHex);
        for (final offer in retired) {
          if (offer == frameId) continue;
          _rememberCallOfferWithdrawal(peerHex, offer);
          _forgetRetiredFrame(peerHex, offer);
        }
      } else {
        await storage.ackOutboxFrame(frameId, fromPeerHex: peerHex);
      }
    } finally {
      _invalidateCandidate(peerHex, frameId);
    }
  }

  /// Storage already retired this row, or an authenticated ACK authorizes it.
  /// Keep the synchronous invalidation and early-live ACK race bookkeeping.
  void _forgetRetiredFrame(String peerHex, String frameId) {
    final key = _key(peerHex, frameId);
    _groupSetupPublications.remove(key);
    _owner._realtimeControl._waitingCallFallbacks.remove(key);
    _acceptanceRoutesToRetry.remove(key);
    _owner._contacts.retireAcceptance(peerHex, frameId);
    _callReceiptKeys.remove(key);
    _groupCallReceiptKeys.remove(key);
    if (_MessagingReplication._canonicalGroupTransfer(frameId)) {
      _owner._realtimeControl._snapshotReceipts.remove((
        peerHex,
        _snapshotToken(frameId),
      ));
    }
    _invalidateCandidate(peerHex, frameId);
    if (_sendingUnpersisted.contains(key)) {
      // The row is still being written. Remember the ACK so the sender retires
      // it the moment it exists — otherwise this call deletes nothing and the
      // frame is left pending forever.
      _ackedWhileUnpersisted.add(key);
    }
    _fastCallRetryTimers.remove(frameId)?.cancel();
    _owner._mailboxDelivery.removeStashed(peerHex, frameId);
    _liveBackoff.remove(key);
    _groupMailBackoff.remove(key);
    if (_pendingKeys.remove(key)) {
      final left = (_pendingByPeer[peerHex] ?? 0) - 1;
      if (left > 0) {
        _pendingByPeer[peerHex] = left;
      } else {
        _pendingByPeer.remove(peerHex);
      }
    }
  }

  void dispose() {
    _flushReads.close();
    _callReceiptKeys.clear();
    _groupCallReceiptKeys.clear();
    _owner._realtimeControl._snapshotReceipts.clear();
    _transientDeadlines.clear();
    _replicationDeadlines.clear();
    _replicationAdmissionDeadlines.clear();
    _agePublishing.clear();
    _withdrawnCallOffers.clear();
    _groupSetupPublications.clear();
    _acceptanceRoutesToRetry.clear();
    _pendingFullRecovery = false;
    _pendingCallRecovery = false;
    _flushSnapshot?.cancel();
    _callRecoverySnapshot?.cancel();
    _activeLiveLanes.clear();
    _checkedRequestRoutes.clear();
    _requestSends.clear();
    for (final timer in _fastCallRetryTimers.values) {
      timer.cancel();
    }
    _fastCallRetryTimers.clear();
  }

  /// Accepted ACKs can require metadata reads before storage admits the actual
  /// write. Stop new retirements after ingress settles and join those reads
  /// and commits before the host releases the container.
  Future<void> quiesceRetirements() async {
    try {
      await _retirements.close();
    } catch (error) {
      devLog(() => 'xVeil[durable]: ACK drain failed (${error.runtimeType})');
    } finally {
      _replicationSliceAcks.clear();
    }
  }
}
