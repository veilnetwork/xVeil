part of 'messaging_core.dart';

// Two devices of one identity may share endpoints at the same timestamp.
// Keep the wire ID for ACKs and deduplicate the actual announcement locally.
String _endpointFrameDedupId(String frameId, String body) =>
    '$frameId:${crypto.sha256.convert(utf8.encode(body))}';

typedef _EndpointReceiptKey = (String, String?, int, String, Object);

// Stable diagnostic codes, independent of peer/call/frame identifiers. Append
// stages instead of reordering them; dispatched means handed to the callback,
// not accepted by the FSM or received by a remote endpoint.
enum _CallSignalDecision {
  sendRequested,
  decoded,
  malformed,
  rejectedProvenance,
  rejectedContact,
  rejectedEnding,
  duplicate,
  handlerMissing,
  dispatched,
  receiptSendUnproven,
  receiptSendAttempted,
  receiptRejectedShape,
  receiptRejectedProofKnown,
  receiptRejectedProofUnknown,
  receiptRejectedUnknown,
  receiptRejectedConsent,
  receiptAccepted,
  receiptSendIneligible,
  roomReceiptShared,
}

/// Outbox key prefix for a direct-endpoint share. One place, because the code
/// that mints these ids and the code that retires the superseded ones must
/// agree — a silent disagreement leaves the old frames re-driving.
const _kP2PEndpointFramePrefix = 'p2p:ep:';

/// Observation labels belong to the protocol, never a debug scope or payload.
enum _RealtimeControlKind {
  call(
    DiagnosticEvent.callSignalSent,
    DiagnosticEvent.callSignalFailed,
    DiagnosticEvent.callSignalReceived,
    'call-signal-send',
  ),
  p2p(
    DiagnosticEvent.p2pBootstrapSent,
    DiagnosticEvent.p2pBootstrapFailed,
    DiagnosticEvent.p2pBootstrapReceived,
    'p2p-bootstrap-send',
  ),
  modelInventory(
    DiagnosticEvent.modelInventorySent,
    DiagnosticEvent.modelInventoryFailed,
    DiagnosticEvent.modelInventoryReceived,
    'model-inventory-send',
  );

  const _RealtimeControlKind(
    this.sent,
    this.failed,
    this.received,
    this.errorKind,
  );
  final DiagnosticEvent sent, failed, received;
  final String errorKind;
}

/// Latency-critical call and direct-endpoint control plane.
///
/// Owns the dedicated serialized inbound lane, its session-scoped consent
/// cache, and outbound live-lane selection. Durable persistence and re-drive
/// remain owned by [_MessagingOutbox].
class _MessagingRealtimeControl {
  _MessagingRealtimeControl(this._owner);

  final MessagingService _owner;

  /// Follow-up call control is accepted only by CallService's active
  /// `(peer, callId)` FSM. New offers are consent-checked here first.
  void Function(NodeId peer, CallSignal signal)? onCallSignal;

  /// Endpoint exchange can initiate a dial and is therefore always gated by an
  /// accepted relationship before this callback fires.
  void Function(NodeId peer, String bodyJson)? onP2PEndpoints;

  final Set<String> _acceptedPeers = {};
  static final _initialConsentEpoch = Object();
  final Map<String, Object> _consentEpochs = {};
  final Map<String, int> _latestEndpointShare = {};
  final Map<String, int> _publishedEndpointShare = {};
  Future<void> _inboundChain = Future<void>.value();

  // Early sends and both retry schedules share one submission per path for
  // a durable call frame until that transport operation actually settles.
  final _pendingCallSubmissions =
      <({String peer, String frameId, String lane}), Future<bool>>{};

  // The pending submission map allows one fallback per peer and frame.
  // Retirement removes this token even when the ACK beats persistence.
  final _waitingCallFallbacks = <String>{};

  // One random token per recipient and live send. No durable ACK lookup,
  // inbox deduplication, or shared state across application restarts.
  static const _roomAckPrefix = 'room-live:';
  static const _roomReceiptLimit = BoundedReliableTransport.maxPayloadBytes;
  final _roomReceipts = <(NodeId, String), Completer<bool>>{};

  // Two realtime paths can deliver the same accepted room frame together.
  // Share one round of receipts only within that burst. Never extend the
  // window on a duplicate, or let a marked copy suppress an ordinary retry.
  final _roomReceiptBursts =
      <(NodeId, NodeId?, SenderProvenance, String, bool), DateTime>{};

  bool _sharesRoomReceipt(InboundMessage message, String id, bool fastOnly) {
    if (!_racesCallPaths ||
        message.replyId != 0 ||
        message.payload.length > _roomReceiptLimit) {
      return false;
    }
    final now = _owner._retryNow();
    final key = (message.src, message.srcDevice, message.provenance, id, fastOnly);
    final until = _roomReceiptBursts[key];
    if (until != null && now.isBefore(until)) return true;
    _roomReceiptBursts.removeWhere((_, expiry) => !now.isBefore(expiry));
    if (_roomReceiptBursts.length < 128) {
      _roomReceiptBursts[key] = now.add(const Duration(milliseconds: 100));
    }
    return false;
  }

  // Veil 0.12.14 has four reliable credits per session. A sealed control
  // frame can use three. Space ordinary copies without blocking realtime
  // or waiting on network I/O. Under overload leave admission to Veil
  // instead of building an unbounded queue of timers.
  final _nextControl = <String, DateTime>{};

  Future<void>? _paceControl(NodeId peer) {
    const interval = Duration(milliseconds: 140);
    final now = _owner._retryNow();
    _nextControl.removeWhere((_, next) => !next.isAfter(now));
    final next = _nextControl[peer.hex] ?? now;
    final delay = next.difference(now);
    if (_nextControl.length >= 64 || delay > interval * 4) return null;
    _nextControl[peer.hex] = next.add(interval);
    return delay == Duration.zero ? null : Future<void>.delayed(delay);
  }

  bool get _racesCallPaths =>
      !_owner._anonymous && _owner._transport is RealtimeTransport;

  /// This lane's own bound (audit XV-05). Smaller than the durable lane's:
  /// call control and endpoint sets are small frames, so a big one here is
  /// already the wrong shape, and the whole point of the lane is latency —
  /// a deep queue on it is worse than a dropped frame either way.
  final InboundAdmission admission = InboundAdmission(
    label: 'call-sig',
    diagnosticLane: DiagnosticInboundLane.realtime,
    maxBytes: 1 << 20,
    maxFrames: 512,
    maxKnownPeerBytes: 256 << 10,
    maxStrangerPeerBytes: 32 << 10,
    maxStrangerBytes: 128 << 10,
  );

  /// The tail of the serialized chain, for [MessagingService.dispose] to wait
  /// on before the shared container closes underneath it.
  Future<void> get inboundChain => _inboundChain;

  // Only live, single-frame group publications can be acknowledged here.
  // Never look up or retire an arbitrary id supplied by a realtime peer.
  final _snapshotReceipts =
      <(String, String), ({String id, Object consent, int epoch})>{};
  int _sendingSnapshotReceipts = 0;
  final _snapshotConfirmations = <(String, String), Completer<bool>>{};

  bool isAccepted(NodeId peer) => _acceptedPeers.contains(peer.hex);

  Object _consentEpoch(NodeId peer) =>
      _consentEpochs[peer.hex] ?? _initialConsentEpoch;

  bool _consentRevisionCurrent(NodeId peer, Object? epoch) =>
      epoch != null && identical(_consentEpoch(peer), epoch);

  bool _consentCurrent(NodeId peer, Object? epoch) =>
      !_owner._disposed && _consentRevisionCurrent(peer, epoch);

  bool _cacheAccepted(NodeId peer, Object? epoch) {
    if (!_consentCurrent(peer, epoch)) return false;
    _acceptedPeers.add(peer.hex);
    return true;
  }

  void revoke(NodeId peer) {
    _acceptedPeers.remove(peer.hex);
    _snapshotReceipts.removeWhere((key, _) => key.$1 == peer.hex);
    _roomReceiptBursts.removeWhere((key, _) => key.$1 == peer);
    _consentEpochs[peer.hex] = Object();
    _owner._endpointReceipts.cancelPendingWhere(
      (key) => key is _EndpointReceiptKey && key.$1 == peer.hex,
    );
  }

  // A read-only stranger does not allocate a map entry. Mutations invalidate
  // both pending reads and positive cache entries, independently per contact.
  Future<({Contact? contact, Object epoch})?> _readContactConsent(
    NodeId peer, {
    bool allowDuringDrain = false,
  }) async {
    for (
      var attempt = 0;
      attempt < 2 && (allowDuringDrain || !_owner._disposed);
      attempt++
    ) {
      final epoch = _consentEpoch(peer);
      final contact = await _owner._storage.getContact(peer);
      if (_consentRevisionCurrent(peer, epoch) &&
          (allowDuringDrain || !_owner._disposed)) {
        return (contact: contact, epoch: epoch);
      }
    }
    return null;
  }

  Future<Object?> _acceptedContactEpoch(NodeId peer) async {
    final read = await _readContactConsent(peer);
    return read?.contact?.status == ContactStatus.accepted ? read?.epoch : null;
  }

  // In-memory routing hint lifetime, not a signed calendar timestamp.
  final Map<String, ({NodeId identity, NodeId device, DateTime pinnedAtElapsed})>
  _callReplyDevices = {};
  static const _callReplyRouteLifetime = Duration(hours: 6);
  static const _maxCallReplyRoutes = 32;
  static final _callSignalPrefix = utf8.encode(
    '{"t":${WireKind.callSignal.index},',
  );

  void pinCallReplyDevice(String callId, NodeId identity, NodeId device) {
    _callReplyDevices.remove(callId);
    while (_callReplyDevices.length >= _maxCallReplyRoutes) {
      _callReplyDevices.remove(_callReplyDevices.keys.first);
    }
    _callReplyDevices[callId] = (
      identity: identity,
      device: device,
      pinnedAtElapsed: _owner._retryNow(),
    );
  }

  NodeId? routeCallPayload(NodeId peer, Uint8List payload) {
    if (_callReplyDevices.isEmpty) return null;
    if (payload.length < _callSignalPrefix.length) return null;
    for (var i = 0; i < _callSignalPrefix.length; i++) {
      if (payload[i] != _callSignalPrefix[i]) return null;
    }
    try {
      final envelope = WireEnvelope.decode(payload);
      if (envelope.kind != WireKind.callSignal) return null;
      final signal = CallSignal.tryDecode(envelope.body);
      if (signal == null) return null;
      final route = _callReplyDevices[signal.callId];
      if (route == null || route.identity != peer) return null;
      final age = _owner._retryNow().difference(route.pinnedAtElapsed);
      if (age.isNegative || age > _callReplyRouteLifetime) {
        _callReplyDevices.remove(signal.callId);
        return null;
      }
      return route.device;
    } catch (_) {
      return null;
    }
  }

  /// Serialize APP_RT frames independently from the durable inbox. A transient
  /// failure drops only one datagram and cannot poison later answer/end frames.
  Future<void> deliverInbound(InboundMessage message) {
    // Start at Dart admission, before the serialized consent/dispatch lane.
    // This distinguishes local queue/handler waits from the age of a remote
    // signal. It cannot measure daemon/FFI waits or correct remote clock skew.
    final receivedAtMs = _owner._now().millisecondsSinceEpoch;
    final elapsed = Stopwatch()..start();
    final next = _inboundChain.then((_) async {
      final queueMs = elapsed.elapsedMilliseconds;
      try {
        await _handleInbound(
          message,
          receivedAtMs: receivedAtMs,
          elapsed: elapsed,
          queueMs: queueMs,
        );
      } catch (error, stackTrace) {
        devLog(
          () =>
              'xVeil[call-sig]: realtime dispatch FAILED '
              'from=${message.src.short}: $error\n$stackTrace',
        );
      }
    });
    _inboundChain = next;
    return next;
  }

  Future<void> _handleInbound(
    InboundMessage message, {
    required int receivedAtMs,
    required Stopwatch elapsed,
    required int queueMs,
  }) async {
    // Same rule as the durable lane: a frame chained before dispose() must not
    // run against a store that is being closed (audit XV-05).
    if (_owner._disposed) return;
    late final WireEnvelope envelope;
    try {
      envelope = WireEnvelope.decode(message.payload);
    } catch (error) {
      devLog(
        () =>
            'xVeil[call-sig]: realtime decode FAILED '
            'from=${message.src.short}: $error',
      );
      return;
    }
    if (envelope.kind == WireKind.ack) {
      if (envelope.id?.startsWith('gs1:') == true ||
          envelope.id?.startsWith('gs2:') == true) {
        await _receiveSnapshotReceipt(message, envelope.id!);
        return;
      }
      await _receiveCallReceipt(message, envelope);
      return;
    }
    if (envelope.kind == WireKind.groupCallSignal) {
      await _receiveGroupCallSignal(message, envelope);
      return;
    }
    if (envelope.kind != WireKind.callSignal &&
        envelope.kind != WireKind.p2pEndpoints) {
      // Fail closed: APP_RT must not become a route around message consent.
      return;
    }
    recordInbound(envelope.kind);

    if (envelope.kind == WireKind.p2pEndpoints) {
      // BEFORE the contact check, not after: the cache below is primed by any
      // frame that ever looked like it came from this contact, so asking it
      // first would let the very claim under suspicion answer for itself.
      if (!_speaksForContact(message, 'endpoints')) return;
      if (!isAccepted(message.src)) {
        final epoch = await _acceptedContactEpoch(message.src);
        if (!_cacheAccepted(message.src, epoch)) {
          // MY OWN DEVICE: a sibling's share is welcome without a contact
          // row (it has none), but it does not prime the accepted-cache —
          // that cache answers contact questions, and a sibling is not one.
          // The provenance gate above still applies in full: a CLAIMED
          // sibling handing us dial URIs is exactly the attack shape.
          if (!(await _owner.isOwnDevice?.call(message.src) ?? false)) {
            return;
          }
        }
      }
      if (_owner._disposed) return;
      _owner._noteAuthenticatedDevice(message);
      if (!_acceptEndpointFrame(message, envelope)) return;
      _noteInbound(message.src);
      devLog(
        () =>
            'xVeil[p2p]: realtime in endpoints from=${message.src.short} '
            '(${envelope.body.length} B) queue=${queueMs}ms '
            'handler=${elapsed.elapsedMilliseconds - queueMs}ms',
      );
      final endpointsHandler = onP2PEndpoints;
      if (endpointsHandler == null) {
        // The endpoint service registers this callback in start(); losing a
        // frame here means the service was never instantiated (see the eager
        // watch in app.dart) — say so instead of vanishing the frame.
        devLog(
          () =>
              'xVeil[p2p]: endpoints frame from ${message.src.short} dropped '
              '(no endpoint service attached)',
        );
      } else {
        endpointsHandler(message.src, envelope.body);
      }
      return;
    }

    final signal = CallSignal.tryDecode(envelope.body);
    recordCallDecision(
      signal,
      signal == null
          ? _CallSignalDecision.malformed
          : _CallSignalDecision.decoded,
      realtime: true,
    );
    if (signal == null) return;
    if (!admitCallEnding(message, signal)) {
      recordCallDecision(
        signal,
        _CallSignalDecision.rejectedEnding,
        realtime: true,
      );
      return;
    }
    // Only an offer can create a call. Follow-ups avoid a storage read because
    // CallService independently checks the exact active `(peer, callId)`.
    if (signal.type == CallSignalType.offer || signal.isOfferCheckControl) {
      if (!_speaksForContact(message, 'offer')) {
        recordCallDecision(
          signal,
          _CallSignalDecision.rejectedProvenance,
          realtime: true,
        );
        return;
      }
      if (!isAccepted(message.src)) {
        final epoch = await _acceptedContactEpoch(message.src);
        if (!_cacheAccepted(message.src, epoch)) {
          // MY OWN DEVICE: the sibling relay of a call offer (device
          // fan-out) — no contact row, welcome anyway, no cache priming.
          // CallService re-verifies the sender before honoring onBehalfOf.
          if (!(await _owner.isOwnDevice?.call(message.src) ?? false)) {
            recordCallDecision(
              signal,
              _CallSignalDecision.rejectedContact,
              realtime: true,
            );
            return;
          }
        }
      }
    }
    if (_owner._disposed) return;
    _owner._noteAuthenticatedDevice(message);
    _noteInbound(message.src);
    devLog(() {
      final sentAt = signal.sentAtMs;
      final age = sentAt == null
          ? 'n/a'
          : '${_owner._now().millisecondsSinceEpoch - sentAt}ms';
      final receiptAge = sentAt == null ? 'n/a' : '${receivedAtMs - sentAt}ms';
      return 'xVeil[call-sig]: realtime in type=${signal.type.name} '
          'call=${signal.callId} from=${message.src.short} age=$age '
          'receipt_age=$receiptAge queue=${queueMs}ms '
          'handler=${elapsed.elapsedMilliseconds - queueMs}ms';
    });
    dispatchCallSignal(
      message,
      signal,
      frameId: envelope.frameId,
      realtime: true,
    );
  }

  Future<({Contact? contact, Object epoch})?> _groupCallConsent(NodeId peer) async {
    final consent = await _owner._inboundReads.read(
      ('contact', peer.hex, _consentEpoch(peer), false),
      () => _readContactConsent(peer),
      const Duration(seconds: 2),
      onClosed: () => null,
      rejectIfTimedOut: true,
    );
    if (consent == null ||
        !_consentCurrent(peer, consent.epoch) ||
        consent.contact?.status == ContactStatus.blocked) {
      return null;
    }
    return consent;
  }

  Future<void> _receiveGroupCallSignal(
    InboundMessage message,
    WireEnvelope envelope,
  ) async {
    final id = envelope.frameId;
    if (!message.provenance.isAuthenticated ||
        envelope.seq != null ||
        envelope.id != null ||
        (id != null && (!id.startsWith('gcall:') || id.length > 512))) {
      return;
    }
    final consent = await _groupCallConsent(message.src);
    if (consent == null || !_consentCurrent(message.src, consent.epoch)) return;
    recordInbound(envelope.kind);
    _owner._noteAuthenticatedDevice(message);
    // A group member need not be a contact. The same room membership,
    // epoch and signature verifier decides both transports.
    final outbox = _owner._outbox;
    final accepted =
        (id != null && outbox.hasSeen(message.src.hex, id)) ||
        (await _owner.onGroupCallSignal?.call(message.src, envelope.body) ??
            false);
    if (!accepted || !_consentCurrent(message.src, consent.epoch)) return;
    _noteInbound(message.src);
    final token = envelope.roomReceipt;
    if (id == null &&
        token != null &&
        _racesCallPaths &&
        message.replyId == 0 &&
        (message.srcDevice == null || message.srcDevice == message.src) &&
        message.payload.length <= _roomReceiptLimit) {
      final ack = WireEnvelope.ack('$_roomAckPrefix$token').encode();
      unawaited(
        _attempt(
          _RealtimeControlKind.call,
          'call-sig',
          'room presence receipt',
          message.src,
          () => sendRealtime(
            message.src,
            ack,
            admitTransport: () => _consentCurrent(message.src, consent.epoch),
          ),
        ),
      );
    }
    if (id != null) {
      if (_sharesRoomReceipt(message, id, envelope.realtimeRoomAckOnly)) {
        _receiptDecision(_CallSignalDecision.roomReceiptShared, outgoing: true);
        return;
      }
      // Only a verified room event or its accepted duplicate may trigger
      // this receipt. Keep the ordinary fallback for older clients.
      unawaited(sendCallReceipt(message, id, group: true));
      // A cooperating sender keeps an unmarked copy in its outbox.
      // A lost ACK triggers ordinary delivery and unmarked retries.
      if (envelope.realtimeRoomAckOnly &&
          _racesCallPaths &&
          message.replyId == 0 &&
          (message.srcDevice == null || message.srcDevice == message.src) &&
          message.payload.length <= _roomReceiptLimit) {
        outbox.remember(message.src.hex, id);
        return;
      }
      // Receipt delivery can wait for a route. Leave the live lane free to
      // dispatch the next freshness check even if that send stalls.
      unawaited(
        _owner._queueStoredPostReceipt(
          message,
          null,
          id,
          direct: false,
          groupCall: true,
          contactEpoch: consent.epoch,
        ),
      );
      outbox.remember(message.src.hex, id);
    }
  }

  void recordCallDecision(
    CallSignal? signal,
    _CallSignalDecision decision, {
    bool realtime = false,
    bool outgoing = false,
  }) {
    // Heartbeat frequency must not evict the evidence needed to diagnose
    // ringing. Existing call/media counters retain liveness observations.
    if (signal?.type == CallSignalType.health) return;
    diagnosticJournal.record(
      DiagnosticEvent.callSignalDecision,
      values: {
        DiagnosticMetric.code: signal?.type.index ?? -1,
        DiagnosticMetric.state: decision.index,
        DiagnosticMetric.transport: outgoing ? -1 : (realtime ? 1 : 0),
        DiagnosticMetric.direction: outgoing ? 0 : 1,
      },
    );
  }

  void dispatchCallSignal(
    InboundMessage message,
    CallSignal signal, {
    String? frameId,
    bool realtime = false,
  }) {
    Future<void> acknowledge(String id) => _owner._ackFrame(
      message,
      id,
      callControl: id.startsWith('call:') &&
          id.length <= 512 &&
          message.replyId == 0 &&
          !_owner._anonymous,
    );
    final handler = onCallSignal;
    if (handler == null) {
      // A missing consumer did not accept this frame. Keep its ID available
      // for the sender's durable retry after CallService attaches. A copy
      // already dispatched earlier still owes an ACK, even during teardown.
      if (frameId != null && _owner._outbox.hasSeen(message.src.hex, frameId)) {
        unawaited(acknowledge(frameId));
        recordCallDecision(
          signal,
          _CallSignalDecision.duplicate,
          realtime: realtime,
        );
      } else {
        recordCallDecision(
          signal,
          _CallSignalDecision.handlerMissing,
          realtime: realtime,
        );
        _owner._declinedLocally(message, 'call service not attached');
      }
      return;
    }
    if (frameId != null) {
      final fresh = _owner._outbox.remember(message.src.hex, frameId);
      // Snapshot the consumer above; no await separates admission from the
      // synchronous handoff. ACK work must not block the call FSM.
      unawaited(acknowledge(frameId));
      if (!fresh) {
        recordCallDecision(
          signal,
          _CallSignalDecision.duplicate,
          realtime: realtime,
        );
        return;
      }
    }
    recordCallDecision(
      signal,
      _CallSignalDecision.dispatched,
      realtime: realtime,
    );
    handler(message.src, signal);
  }

  /// Count decoded protocol arrivals, before consent/dedup, on either inbox.
  /// Copies on different live paths are arrivals, not distinct logical calls.
  void recordInbound(WireKind wireKind) {
    final kind = switch (wireKind) {
      WireKind.callSignal ||
      WireKind.groupCallSignal => _RealtimeControlKind.call,
      WireKind.p2pEndpoints => _RealtimeControlKind.p2p,
      WireKind.modelInventoryRequest ||
      WireKind.modelInventoryOffer => _RealtimeControlKind.modelInventory,
      _ => null,
    };
    if (kind == null) return;
    diagnosticJournal.record(
      kind.received,
      minInterval: const Duration(seconds: 1),
    );
  }

  /// Whether this delivery may be granted an accepted contact's privileges.
  ///
  /// The gates on this lane used to consult exactly one thing — "is `src` an
  /// accepted contact" — and `src` is the field the sender fills in. veil will
  /// hand the app whatever name a frame carried; what it now also hands over is
  /// how much it KNOWS about that name (audit X/V-01). An unauthenticated frame
  /// naming a contact gets a stranger's treatment, which on this lane is none.
  ///
  /// Not a ban on unauthenticated delivery, and deliberately not one. Anonymous
  /// meta-E2E arrives as [SenderProvenance.claimed] BY DESIGN and stays exactly
  /// as welcome as it was; call follow-ups (answer / end / health) are not
  /// routed through here either, because `CallService` matches them against the
  /// exact live `(peer, callId)` it is already in. What stops is a stranger
  /// wearing a contact's name to ring the phone, or to hand us bootstrap URIs
  /// we would then dial.
  ///
  /// Refusing costs the fast lane and never the delivery: both kinds this lane
  /// carries are sent on the durable contact lane at the same instant (see
  /// [_sendCallLive] and [_sendP2PBootstrap]), so the honest copy still lands.
  bool _speaksForContact(InboundMessage message, String what) {
    if (message.provenance.isAuthenticated) return true;
    devLog(
      () =>
          'xVeil[call-sig]: realtime $what from ${message.src.short} DROPPED — '
          'the delivery is unauthenticated (${message.provenance.name}), so the '
          'name is a claim, not a contact',
    );
    return false;
  }

  Future<void> _receiveCallReceipt(
    InboundMessage message,
    WireEnvelope envelope,
  ) async {
    final id = envelope.id;
    if (id != null &&
        id.length == _roomAckPrefix.length + 36 &&
        id.startsWith(_roomAckPrefix)) {
      if (_racesCallPaths &&
          message.provenance.isAuthenticated &&
          message.replyId == 0 &&
          (message.srcDevice == null || message.srcDevice == message.src) &&
          envelope.body.isEmpty &&
          envelope.seq == null &&
          envelope.frameId == null) {
        final key = (message.src, id.substring(_roomAckPrefix.length));
        if (!_roomReceipts.containsKey(key) ||
            (_owner.routeFor?.call(message.src) ?? message.src) !=
                message.src) {
          return;
        }
        final receipt = _roomReceipts.remove(key);
        if (receipt != null && !receipt.isCompleted) receipt.complete(true);
      }
      return;
    }
    final group = id?.startsWith('gcall:') ?? false;
    if (_owner._anonymous ||
        id == null ||
        id.length > 512 ||
        (!group && !id.startsWith('call:')) ||
        envelope.body.isNotEmpty ||
        envelope.seq != null ||
        envelope.frameId != null) {
      _receiptDecision(_CallSignalDecision.receiptRejectedShape);
      return;
    }
    final known = _owner._outbox.hasRealtimeCallReceipt(message.src.hex, id);
    if (!message.provenance.isAuthenticated) {
      _receiptDecision(
        known
            ? _CallSignalDecision.receiptRejectedProofKnown
            : _CallSignalDecision.receiptRejectedProofUnknown,
      );
      return;
    }
    if (!known) {
      _receiptDecision(_CallSignalDecision.receiptRejectedUnknown);
      return;
    }
    if (group) {
      // The exact pending row authorizes this participant to acknowledge
      // its own delivery without granting contact or endpoint privileges.
      final consent = await _groupCallConsent(message.src);
      if (consent == null || !_consentCurrent(message.src, consent.epoch)) {
        _receiptDecision(_CallSignalDecision.receiptRejectedConsent);
        return;
      }
    } else if (!isAccepted(message.src)) {
      final epoch = await _acceptedContactEpoch(message.src);
      if (!_cacheAccepted(message.src, epoch) &&
          !(await _owner.isOwnDevice?.call(message.src) ?? false)) {
        _receiptDecision(_CallSignalDecision.receiptRejectedConsent);
        return;
      }
    }
    if (_owner._disposed ||
        !_owner._outbox.retireRealtimeCallReceipt(message.src.hex, id)) {
      return;
    }
    if (!group) _noteInbound(message.src);
    _receiptDecision(_CallSignalDecision.receiptAccepted);
    devLog(() => 'xVeil[call-sig]: realtime ack id=$id');
  }

  void _receiptDecision(_CallSignalDecision decision, {bool outgoing = false}) {
    // Source-owned enum codes only, safe in anonymous diagnostic artifacts.
    // No caller-provided label, peer, frame ID, timestamp or payload is stored.
    recordCallDecision(null, decision, realtime: true, outgoing: outgoing);
    devLog(() => 'xVeil[call-ack]: decision=${decision.index}');
  }

  Future<void> sendCallReceipt(
    InboundMessage message,
    String frameId, {
    bool group = false,
  }) async {
    // Keep one-time anonymous reply paths and local posture unchanged. A
    // claimed source never obtains a fast ACK, even for a guessed call id.
    if (_owner._disposed || !frameId.startsWith(group ? 'gcall:' : 'call:')) {
      return;
    }
    if (_owner._anonymous ||
        message.replyId != 0 ||
        frameId.length > 512 ||
        message.payload.length > 8192 ||
        _owner._transport is! RealtimeTransport) {
      _receiptDecision(
        _CallSignalDecision.receiptSendIneligible,
        outgoing: true,
      );
      return;
    }
    try {
      final envelope = WireEnvelope.decode(message.payload);
      final kind = group ? WireKind.groupCallSignal : WireKind.callSignal;
      if (envelope.kind != kind || envelope.frameId != frameId) {
        return;
      }
    } catch (_) {
      return;
    }
    if (!message.provenance.isAuthenticated) {
      _receiptDecision(_CallSignalDecision.receiptSendUnproven, outgoing: true);
      return;
    }
    _receiptDecision(_CallSignalDecision.receiptSendAttempted, outgoing: true);
    final wire = WireEnvelope.ack(frameId).encode();
    final transport = _owner._transport;
    final device = message.srcDevice;
    await Future.wait<void>([
      _attempt(
        _RealtimeControlKind.call,
        'call-sig',
        'realtime ack',
        message.src,
        () =>
            device != null &&
                device != message.src &&
                transport is DeviceRealtimeTransport
            ? (transport as DeviceRealtimeTransport).sendRealtimeToDevice(
                message.src,
                device,
                wire,
              )
            : sendRealtime(message.src, wire),
      ),
      if (transport is RelayRealtimeTransport)
        _attempt(
          _RealtimeControlKind.call,
          'call-sig',
          'relay realtime ack',
          message.src,
          () => _sendRelayRealtime(message.src, wire),
        ),
    ]);
  }

  /// An ending may now suppress a later offer, even with no active call.
  /// Before recording it (or deduplicating its authenticated copy), require
  /// sender proof. Existing active calls still accept their unguessable call
  /// id as the bearer secret, including a verified sibling's relayed ending.
  bool admitCallEnding(InboundMessage message, CallSignal signal) {
    // The confirmation can authorize a new ring, so require authenticated
    // sender provenance even when its call id is known. No relayed claims.
    if (signal.isOfferCheckControl) {
      return message.provenance.isAuthenticated &&
          signal.onBehalfOf == null &&
          signal.validOfferCheckToken;
    }
    if (signal.type != CallSignalType.cancel &&
        signal.type != CallSignalType.end &&
        signal.type != CallSignalType.answerSelected) {
      return true;
    }
    if (message.provenance.isAuthenticated) return true;
    var caller = message.src;
    var directSignal = signal;
    final onBehalfOf = signal.onBehalfOf;
    if (onBehalfOf != null) {
      try {
        caller = NodeId.fromHex(onBehalfOf);
      } catch (_) {
        return false;
      }
      // Only the bearer capability is queried; the original signal is still
      // forwarded to CallService, which verifies sibling membership itself.
      directSignal = CallSignal(callId: signal.callId, type: signal.type);
    }
    if (_owner.acceptsCallDeviceSignal?.call(caller, directSignal) ?? false) {
      return true;
    }
    devLog(
      () =>
          'xVeil[call-sig]: early ${signal.type.name} from '
          '${message.src.short} dropped: unproven sender and no active call',
    );
    return false;
  }

  void _noteInbound(NodeId peer) {
    _owner._peerSync.noteInbound(peer);
    _owner._nudgeRetries(peer.hex);
  }

  Future<void> sendRealtime(
    NodeId peer,
    Uint8List wire, {
    bool Function()? admitTransport,
  }) {
    final transport = _owner._transport;
    if (transport is RealtimeTransport) {
      if (admitTransport?.call() == false) return Future<void>.value();
      if (!_owner._anonymous && transport is DeviceRealtimeTransport) {
        final device = _owner.routeFor?.call(peer);
        final replyDevice = routeCallPayload(peer, wire);
        // A different online sibling cannot receive the active dialog's
        // control. The call's pin alone does not establish an admitted route.
        if (device != null && device != peer && replyDevice == device) {
          return (transport as DeviceRealtimeTransport).sendRealtimeToDevice(
            peer,
            device,
            wire,
          );
        }
      }
      return (transport as RealtimeTransport).sendRealtime(
        peer,
        wire,
        anonymous: _owner._anonymous,
      );
    }
    return _owner._send(peer, wire, admitTransport: admitTransport);
  }

  Future<void> _sendRelayRealtime(
    NodeId peer,
    Uint8List wire, {
    bool Function()? admitTransport,
  }) {
    if (admitTransport?.call() == false) return Future<void>.value();
    final transport = _owner._transport;
    if (transport is RelayRealtimeTransport) {
      return (transport as RelayRealtimeTransport).sendRelayRealtime(
        peer,
        wire,
      );
    }
    return Future<void>.error(
      UnsupportedError('relay realtime transport unavailable'),
    );
  }

  Future<void> _sendRealtimePaths(
    _RealtimeControlKind kind,
    String scope,
    NodeId peer,
    Uint8List wire, {
    bool Function()? admitTransport,
  }) async {
    Future<void> sendDirect() =>
        sendRealtime(peer, wire, admitTransport: admitTransport);
    if (_owner._anonymous) {
      await _observeSend(kind, sendDirect);
      return;
    }
    if (_owner._transport is! RealtimeTransport) {
      await _attempt(kind, scope, 'contact', peer, sendDirect);
      return;
    }
    await Future.wait(
      _realtimeAttempts(
        kind,
        scope,
        peer,
        wire,
        admitTransport: admitTransport,
      ),
    );
  }

  List<Future<bool>> _realtimeAttempts(
    _RealtimeControlKind kind,
    String scope,
    NodeId peer,
    Uint8List wire, {
    bool Function()? admitTransport,
    String? callFrameId,
    bool Function()? roomRelayNeeded,
  }) {
    final direct = _attempt(
      kind,
      scope,
      'realtime direct',
      peer,
      () => sendRealtime(peer, wire, admitTransport: admitTransport),
      callFrameId: callFrameId,
    );
    if (_owner._transport is! RelayRealtimeTransport) return [direct];

    Future<bool> relay() async {
      if (roomRelayNeeded != null) {
        // A live alternative can be another room participant. Give a
        // verified direct receipt one turn to spare that hop. Local
        // acceptance alone cannot cancel it, and rejection wakes it now.
        final rejected = Completer<void>();
        unawaited(direct.then((accepted) {
          if (!accepted) rejected.complete();
        }));
        await rejected.future.timeout(
          const Duration(milliseconds: 100),
          onTimeout: () {},
        );
        try {
          if (!roomRelayNeeded()) {
            devLog(() => 'xVeil[call-sig]: room relay cancelled');
            return false;
          }
        } catch (_) {
          // A failed freshness or consent check cannot authorize a send.
          return false;
        }
      }
      return _attempt(
        kind,
        scope,
        'realtime relay',
        peer,
        () => _sendRelayRealtime(peer, wire, admitTransport: admitTransport),
        callFrameId: callFrameId,
      );
    }

    return [direct, relay()];
  }

  // Look up only addresses already shared with this contact. Membership
  // alone grants neither a mailbox nor permission to use a direct route.
  Future<void> _lookupCallEndpoints(
    NodeId peer,
    bool Function() current, {
    required bool group,
  }) async {
    try {
      if (_owner._anonymous || !current()) return;
      final route = _owner.nostrRouteFor?.call(peer);
      if (route == null ||
          route.peer != peer ||
          route.allowEndpoints == null ||
          (group && !route.groups)) {
        return;
      }
      await route.lookupCallEndpoints(
        (msg) => _owner.deliverInbound(msg, waitForReceipts: false),
        callPending: current,
      );
    } catch (_) {
      // A failed address lookup must leave the live call and outbox intact.
    }
  }

  /// Send one already-signed and epoch-encrypted group-call signal. Lifecycle
  /// transitions are durable; heartbeats stay best-effort because the next one
  /// supersedes stale liveness work.
  Future<void> sendGroupCallSignal(
    NodeId peer,
    GroupCallSignal signal,
    String frameJson, {
    bool Function()? canPublish,
  }) async {
    if (_owner._disposed || canPublish?.call() == false) return;
    final envelope = WireEnvelope.groupCallSignal(
      frameJson,
      sentAtMs: signal.sentAtMs,
    );
    // Like direct calls, race the dedicated realtime connection with the
    // contact identity lane. Transport acceptance on an admitted realtime
    // session does not prove the other endpoint can decrypt its ratchet frame.
    // The signed group event and durable id still deduplicate accepted copies.
    final presence = signal.type == GroupCallSignalType.heartbeat ||
        (signal.type == GroupCallSignalType.announce && signal.liveRefresh);
    if (presence || signal.type.isMediaRepair || signal.type.isFreshnessControl) {
      await _sendCallLive(
        peer,
        envelope.encode(),
        contactIdentity: true,
        presence: presence ? envelope : null,
        admitTransport: canPublish,
      );
      return;
    }
    // The DESTINATION is part of the id, and it was not.
    //
    // The durable outbox keys a row by frame id alone —
    // `enqueueOutboxFrame` returns early on `_outboxById.containsKey(frameId)`
    // — so one signal fanned out to N members enqueued for the FIRST peer and
    // silently did nothing for the rest. They were left with the live leg,
    // which is sent `awaitLive: false` and is nothing at all for a member who
    // is offline: exactly the member a durable control frame exists for.
    final marker = canPublish == null ? '' : _MessagingOutbox._groupSetupMarker;
    final frameId = 'gcall:${signal.groupId.hex}:${signal.callId}:'
        '${signal.type.name}:${signal.nonce}:$marker${peer.hex}';
    final outbox = _owner._outbox;
    final key = _MessagingOutbox._key(peer.hex, frameId);
    bool current() =>
        !_owner._disposed && outbox._groupSetupCurrent(peer.hex, frameId);
    if (canPublish != null) outbox._groupSetupPublications[key] = canPublish;
    var enqueued = false;
    try {
      if (canPublish != null &&
          (signal.type == GroupCallSignalType.announce ||
              signal.type == GroupCallSignalType.join)) {
        unawaited(_lookupCallEndpoints(peer, current, group: true));
      }
      var firstRoomUpdate =
          (signal.type == GroupCallSignalType.renegotiate ||
              signal.type == GroupCallSignalType.leave) &&
          _racesCallPaths &&
          _owner._transport is RealtimeInboundTransport;
      await outbox.send(
        peer,
        frameId,
        envelope,
        // Leave already has an ordinary fallback at 200 ms. Allow a
        // full extra retry interval for its receipt before repeating both
        // paths. Keep setup and track changes on the low-latency ladder.
        firstCallRetry: firstRoomUpdate &&
                signal.type == GroupCallSignalType.leave &&
                (_owner.routeFor?.call(peer) ?? peer) == peer
            ? const Duration(milliseconds: 750)
            : _MessagingOutbox._callSignalLiveResend,
        liveSender: (wire) {
          final first = firstRoomUpdate;
          firstRoomUpdate = false;
          return _sendCallLive(
            peer,
            wire,
            contactIdentity: true,
            callFrameId: frameId,
            firstRoomUpdate: first ? envelope : null,
            admitTransport: current,
          );
        },
        awaitLive: false,
        waitForFastRetry: !_racesCallPaths,
        canPublish: current,
        onEnqueued: () => enqueued = true,
      );
    } finally {
      // The write may have finished after the call ended. Invalidate any
      // flush that already picked up the row, then retire it from storage.
      if (canPublish != null &&
          identical(outbox._groupSetupPublications[key], canPublish)) {
        if (!enqueued) {
          outbox._groupSetupPublications.remove(key);
        } else if (!current()) {
          outbox.retire(peer.hex, frameId);
        }
      }
    }
  }

  /// Start realtime control immediately. A deferred contact copy shares
  /// the same durable ID and can be cancelled by an authenticated ACK.
  Future<void> _sendCallLive(
    NodeId peer,
    Uint8List wire, {
    required bool contactIdentity,
    WireEnvelope? presence,
    WireEnvelope? firstRoomUpdate,
    String? callFrameId,
    bool preferRealtime = false,
    bool Function()? admitTransport,
  }) async {
    if (admitTransport?.call() == false) return;
    if (!_racesCallPaths) {
      await _observeSend(
        _RealtimeControlKind.call,
        () => _owner._anonymous
            ? sendRealtime(peer, wire, admitTransport: admitTransport)
            : _owner._send(
                peer,
                wire,
                requireIdentityAddress: contactIdentity,
                admitTransport: admitTransport,
              ),
      );
      return;
    }
    Future<void> contact(bool Function()? allow) => _owner._send(
          peer,
          wire,
          requireIdentityAddress: contactIdentity,
          // Group heartbeats are superseded by the next update. A slow
          // first hop must not queue stale presence ahead of room changes.
          boundedReliable: true,
          paceControl: true,
          admitTransport: allow,
        );

    // Presence is best effort. A verified realtime receipt can spare
    // the sealed DATA copy. Local acceptance alone cannot. Keep the
    // original untagged fallback for legacy receivers and route failures.
    if (presence != null &&
        _owner._transport is RealtimeInboundTransport &&
        _roomReceipts.length < 64 &&
        // The extra JSON field is 8 bytes plus the 36-byte UUID.
        wire.length <= _roomReceiptLimit - 44 &&
        (_owner.routeFor?.call(peer) ?? peer) == peer) {
      final token = _uuid.v4();
      final tagged = WireEnvelope.groupCallSignal(
        presence.body,
        sentAtMs: presence.sentAtMs,
        roomReceipt: token,
      ).encode();
      final receipt = Completer<bool>();
      final epoch = _consentEpoch(peer);
      final key = (peer, token);
      bool current() =>
          identical(_roomReceipts[key], receipt) &&
          _consentCurrent(peer, epoch) &&
          admitTransport?.call() != false;
      _roomReceipts[key] = receipt;
      try {
        final attempts = _realtimeAttempts(
          _RealtimeControlKind.call,
          'call-sig',
          peer,
          tagged,
          admitTransport: current,
          roomRelayNeeded: current,
        );
        unawaited(
          _firstSubmission(attempts).then((accepted) {
            if (!accepted && !receipt.isCompleted) receipt.complete(false);
          }),
        );
        final accepted = await receipt.future.timeout(
          const Duration(milliseconds: 400),
          onTimeout: () => false,
        );
        if (accepted) {
          devLog(() => 'xVeil[room-presence]: acknowledged');
        } else if (current()) {
          devLog(() => 'xVeil[room-presence]: fallback');
          await _attempt(
            _RealtimeControlKind.call,
            'call-sig',
            'contact',
            peer,
            () => contact(current),
          );
        }
      } finally {
        _roomReceipts.remove(key);
      }
      return;
    }

    // With endpoint routing enabled, a null mapping addresses the identity
    // itself (including single-device peers). A sibling device cannot
    // substitute for the identity, so keep both paths immediate there.
    final routeFor = _owner.routeFor;
    // The opt-in is ephemeral. In particular never write it to the durable
    // row, or restore it when the sender cannot receive realtime receipts.
    Uint8List? firstWire;
    if (firstRoomUpdate != null &&
        callFrameId != null &&
        wire.length <= _roomReceiptLimit &&
        (routeFor?.call(peer) ?? peer) == peer) {
      final tagged = firstRoomUpdate
          .withFrameId(callFrameId, realtimeRoomAckOnly: true)
          .encode();
      if (tagged.length <= _roomReceiptLimit) firstWire = tagged;
    }
    final waitForReceipt =
        firstWire != null ||
        callFrameId != null &&
            (callFrameId.startsWith('gcall:') ||
                (contactIdentity && preferRealtime)) &&
            routeFor != null &&
            (routeFor(peer) ?? peer) == peer;

    Completer<void>? realtimeRejected;
    bool Function()? roomRelayNeeded;
    Future<void> fallback() async {
      final key = _MessagingOutbox._key(peer.hex, callFrameId!);
      final epoch = _consentEpoch(peer);
      bool current() =>
          _waitingCallFallbacks.contains(key) &&
          _consentCurrent(peer, epoch) &&
          admitTransport?.call() != false;

      _waitingCallFallbacks.add(key);
      if (firstWire != null) roomRelayNeeded = current;
      try {
        final rejected = realtimeRejected = Completer<void>();
        await rejected.future.timeout(
          // Allow a second signaling turn for room updates while keeping
          // the original fallback ahead of the first 250 ms redrive.
          firstWire == null
              ? const Duration(milliseconds: 120)
              : const Duration(milliseconds: 200),
          onTimeout: () {},
        );
        if (!current()) {
          devLog(() => 'xVeil[call-sig]: fallback cancelled');
          return;
        }
        devLog(() => rejected.isCompleted
            ? 'xVeil[call-sig]: fallback on rejection'
            : 'xVeil[call-sig]: fallback after grace');
        await contact(current);
      } finally {
        _waitingCallFallbacks.remove(key);
      }
    }

    final reliable = _attempt(
      _RealtimeControlKind.call,
      'call-sig',
      'contact',
      peer,
      waitForReceipt ? fallback : () => contact(admitTransport),
      callFrameId: callFrameId,
    );
    // The realtime endpoint is bound under the identity. A physical device
    // id cannot receive this frame without a device-scoped binding there.
    final realtime = _realtimeAttempts(
      _RealtimeControlKind.call,
      'call-sig',
      peer,
      firstWire ?? wire,
      admitTransport: admitTransport,
      roomRelayNeeded: roomRelayNeeded,
      callFrameId: callFrameId,
    );
    if (callFrameId == null) {
      await Future.wait([reliable, ...realtime]);
      return;
    }
    // If every realtime path rejects the frame, there is no receipt to
    // wait for. Only the owner of the contact attempt has a timer.
    final rejected = realtimeRejected;
    if (rejected != null) {
      unawaited(_firstSubmission(realtime).then((accepted) {
        if (!accepted) rejected.complete();
      }));
    }
    if (!await _firstSubmission([reliable, ...realtime])) {
      throw StateError('All live call signaling paths rejected the frame');
    }
  }

  /// Transport submission finishes the local race. Only a separate ACK
  /// retires the durable frame. Other in-flight paths can settle independently.
  Future<bool> _firstSubmission(List<Future<bool>> attempts) {
    final result = Completer<bool>();
    var remaining = attempts.length;
    for (final attempt in attempts) {
      unawaited(
        attempt.then(
          (submitted) {
            if (result.isCompleted) return;
            if (submitted) {
              result.complete(true);
            } else if (--remaining == 0) {
              result.complete(false);
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!result.isCompleted) result.completeError(error, stack);
          },
        ),
      );
    }
    return result.future;
  }

  /// Endpoint exchange creates the direct session, so race the pre-admission
  /// contact lane with realtime instead of waiting for a mailbox re-drive.
  Future<void> _sendP2PBootstrap(
    NodeId peer,
    Uint8List wire, {
    bool Function()? admitTransport,
  }) async {
    // This frame belongs to a route exchange already in progress. Sending it
    // must not begin another exchange or nudge the mailbox a second time.
    Future<void> sendContact() => _owner._send(
      peer,
      wire,
      warmDirectRoute: false,
      paceControl: true,
      admitTransport: admitTransport,
    );
    if (_owner._transport is! RealtimeTransport) {
      await _observeSend(_RealtimeControlKind.p2p, sendContact);
      return;
    }
    await Future.wait<void>([
      _attempt(
        _RealtimeControlKind.p2p,
        'p2p',
        'bootstrap contact',
        peer,
        sendContact,
      ),
      _sendRealtimePaths(
        _RealtimeControlKind.p2p,
        'p2p bootstrap',
        peer,
        wire,
        admitTransport: admitTransport,
      ),
    ]);
  }

  Future<void> _observeSend(
    _RealtimeControlKind kind,
    Future<void> Function() send,
  ) async {
    try {
      await send();
      diagnosticJournal.record(
        kind.sent,
        minInterval: const Duration(seconds: 1),
      );
    } catch (error, stack) {
      if (kDiagnosticReportEnabled) {
        errorJournal.record(
          kind: kind.errorKind,
          error: error,
          stack: stack,
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
      diagnosticJournal.record(
        kind.failed,
        minInterval: const Duration(seconds: 1),
      );
      rethrow;
    }
  }

  Future<bool> _attempt(
    _RealtimeControlKind kind,
    String scope,
    String lane,
    NodeId peer,
    Future<void> Function() send, {
    String? callFrameId,
  }) {
    Future<bool> observe() async {
      try {
        await _observeSend(kind, send);
        return true;
      } catch (error) {
        devLog(
          () =>
              'xVeil[$scope]: $lane live leg failed '
              'peer=${peer.short}: $error',
        );
        return false;
      }
    }

    if (callFrameId == null) return observe();
    final key = (peer: peer.hex, frameId: callFrameId, lane: lane);
    return _pendingCallSubmissions.putIfAbsent(key, () {
      return observe().whenComplete(() {
        _pendingCallSubmissions.remove(key);
      });
    });
  }

  Future<void> sendCallSignal(
    NodeId peer,
    CallSignal signal, {
    bool Function()? admitHealth,
  }) async {
    if (_owner._disposed || admitHealth?.call() == false) return;
    final outbox = _owner._outbox;
    final stamped = signal.sentAtMs == null
        ? signal.copyWith(sentAtMs: _owner._now().millisecondsSinceEpoch)
        : signal;
    final transientDeadline = outbox._projectTransientDeadline(
      stamped.sentAtMs!, _MessagingOutbox._callSignalTtl,
    );
    final withdrawn = OutboxFrame.callOfferWithdrawnBy(signal, peer.hex);
    if (withdrawn != null) outbox._withdrawCallOffer(peer.hex, withdrawn);
    // MY OWN DEVICE, same shape as [sendP2PEndpoints]: the call fan-out's
    // relayed offers and answered-elsewhere signals address a sibling, which
    // is never a contact — this gate silently ate the whole relay while the
    // service above it logged "fanning offer … out to 1 sibling device(s)".
    recordCallDecision(
      signal,
      _CallSignalDecision.sendRequested,
      outgoing: true,
    );
    final ownDevice = await _owner.isOwnDevice?.call(peer) ?? false;
    var contactIdentity = false;
    if (!ownDevice) {
      final epoch = await _acceptedContactEpoch(peer);
      if (_cacheAccepted(peer, epoch)) {
        contactIdentity = true;
      } else if (!(_owner.acceptsCallDeviceSignal?.call(peer, signal) ??
          false)) {
        recordCallDecision(
          signal,
          _CallSignalDecision.rejectedContact,
          outgoing: true,
        );
        return;
      }
    }
    if (_owner._disposed || admitHealth?.call() == false) return;
    devLog(
      () =>
          'xVeil[call-sig]: out type=${stamped.type.name} '
          'call=${stamped.callId} to=${peer.short}',
    );
    final envelope = WireEnvelope.callSignal(stamped.encode());
    if (stamped.type == CallSignalType.health || stamped.isOfferCheckControl) {
      await _sendRealtimePaths(
        _RealtimeControlKind.call,
        'call-sig',
        peer,
        envelope.encode(),
        admitTransport: admitHealth,
      );
      return;
    }
    // Destination-bound for the same reason as the group signal above: this
    // fan-out addresses sibling devices too — the comment at the top of this
    // method says so — and a shared id meant the first sibling took the only
    // durable row while the others got a live leg that is not awaited.
    final frameId = stamped.type == CallSignalType.transportInfo
        ? 'call:${signal.callId}:${signal.type.name}:${stamped.stateStamp}'
              ':${stamped.transport?.kind.index}:${peer.hex}'
        : stamped.type == CallSignalType.renegotiate
        ? 'call:${signal.callId}:${signal.type.name}:${stamped.stateStamp}'
              ':${peer.hex}'
        : 'call:${signal.callId}:${signal.type.name}:${peer.hex}';
    final canPublish = stamped.type == CallSignalType.offer
        ? () =>
              !_owner._disposed && !outbox._isWithdrawnCallOffer(peer.hex, frameId)
        : null;
    if (canPublish != null &&
        contactIdentity &&
        stamped.posture == CallPosture.direct &&
        stamped.transport?.kind == CallTransportKind.p2p) {
      unawaited(_lookupCallEndpoints(peer, canPublish, group: false));
    }
    // The outbox reuses this callback for fast retries. Only the first
    // attempt at a state change gets a grace period.
    var waitForStateReceipt = stamped.onBehalfOf == null &&
        (stamped.type == CallSignalType.answer ||
            stamped.type == CallSignalType.transportInfo ||
            stamped.type == CallSignalType.renegotiate);
    await outbox.send(
      peer,
      frameId,
      envelope,
      liveSender: (wire) {
        final wait = waitForStateReceipt;
        waitForStateReceipt = false;
        return _sendCallLive(
          peer,
          wire,
          contactIdentity: contactIdentity,
          callFrameId: frameId,
          preferRealtime: wait,
          admitTransport: canPublish,
        );
      },
      awaitLive: false,
      startLiveBeforeEnqueue: true,
      waitForFastRetry: !_racesCallPaths,
      canPublish: canPublish,
      transientDeadline: transientDeadline,
    );
  }

  /// One live model-inventory frame to an accepted contact.
  ///
  /// The accepted check is repeated here rather than trusted from the caller:
  /// this is the last place before the frame leaves, and the thing being sent
  /// is a description of what languages this device holds.
  Future<void> sendModelInventory(NodeId peer, WireEnvelope envelope) async {
    final contact = await _owner._storage.getContact(peer);
    if (contact == null || contact.status != ContactStatus.accepted) return;
    // APP_RT accepts only call control and endpoint exchange. Model inventory
    // belongs to the ordinary live inbox; no outbox or mailbox is created.
    await _attempt(
      _RealtimeControlKind.modelInventory,
      'model-inventory',
      'contact',
      peer,
      () => _owner._send(peer, envelope.encode(), requireIdentityAddress: true),
    );
  }

  // Both inbound paths have already checked sender proof and consent.
  // Never wait on a reverse route before handing the addresses to P2P.
  bool _acceptEndpointFrame(
    InboundMessage message,
    WireEnvelope envelope, {
    void Function(Future<void>)? onReceipt,
  }) {
    if (!message.provenance.isAuthenticated || _owner._disposed) return false;
    final id = envelope.frameId;
    if (id == null) return true;
    final peer = message.src;
    final epoch = _consentEpoch(peer);
    final dedupId = _endpointFrameDedupId(id, envelope.body);
    final fresh = _owner._outbox.remember(peer.hex, dedupId);
    // Keep only addressing metadata. Different devices may share the same
    // timestamp, and a duplicate after completion must repair a lost ACK.
    final compact = InboundMessage(
      src: peer,
      srcDevice: message.srcDevice,
      provenance: message.provenance,
      replyId: message.replyId,
      payload: Uint8List(0),
    );
    final device = compact.srcDevice?.hex;
    final _EndpointReceiptKey key = (
      peer.hex,
      device,
      compact.replyId,
      dedupId,
      epoch,
    );
    final receipt = _owner._endpointReceipts.submit(
      key: key,
      lane: device ?? peer.hex,
      bytes: 384 + 6 * dedupId.length,
      send: () => _owner._ackTo(
        compact,
        id,
        endpoint: true,
        repeat: !fresh,
        admitTransport: () => _consentCurrent(peer, epoch),
      ),
    );
    onReceipt?.call(receipt);
    return fresh;
  }

  Future<bool> sendP2PEndpoints(
    NodeId peer,
    String bodyJson, {
    required int sentAtMs,
  }) async {
    if (_owner._disposed) return false;
    // MY OWN DEVICE bypasses the contact gate but not the accepted-cache:
    // a sibling is never a contact, and this silent return was the reason a
    // sibling's ladder ran to the punch with nothing exchanged — the frame
    // the ladder thought it sent died right here.
    final ownDevice = await _owner.isOwnDevice?.call(peer) ?? false;
    Object? consentEpoch;
    if (!ownDevice) {
      consentEpoch = await _acceptedContactEpoch(peer);
      if (!_cacheAccepted(peer, consentEpoch)) return false;
    }
    if (_owner._disposed) return false;
    final peerHex = peer.hex;
    final previous = _latestEndpointShare[peerHex];
    if (previous != null && sentAtMs <= previous) return false;
    _latestEndpointShare[peerHex] = sentAtMs;
    bool latest() => _latestEndpointShare[peerHex] == sentAtMs;
    bool allowed() => ownDevice || _consentCurrent(peer, consentEpoch);
    bool canPublish() => !_owner._disposed && latest() && allowed();

    var published = false;
    try {
      final queued = await _queuedEndpointShares(peer);
      if (_owner._disposed || !latest()) return false;
      if (queued.any((entry) => entry.timestamp >= sentAtMs)) return false;
      if (!ownDevice && !_consentCurrent(peer, consentEpoch)) {
        consentEpoch = await _acceptedContactEpoch(peer);
        if (!_cacheAccepted(peer, consentEpoch)) return false;
      }
      if (!canPublish()) return false;
      final frameId = '$_kP2PEndpointFramePrefix$sentAtMs';
      devLog(
        () =>
            'xVeil[p2p]: out endpoints to=${peer.short} '
            '(${bodyJson.length} B)',
      );
      await _owner._outbox.send(
        peer,
        frameId,
        WireEnvelope.p2pEndpoints(bodyJson),
        liveSender: (wire) =>
            _sendP2PBootstrap(peer, wire, admitTransport: canPublish),
        awaitLive: false,
        startLiveBeforeEnqueue: true,
        canPublish: canPublish,
        onEnqueued: () {
          published = true;
          final last = _publishedEndpointShare[peerHex];
          if (last == null || last < sentAtMs) {
            _publishedEndpointShare[peerHex] = sentAtMs;
          }
        },
      );
      if (!published || _owner._disposed) return false;
      if (!allowed() || _publishedEndpointShare[peerHex] != sentAtMs) {
        await _owner._outbox._retirePersisted(peerHex, frameId);
        return false;
      }
      // Retire only behind a committed replacement. Read again for older
      // writes that settled while this share was being published.
      for (final entry in await _queuedEndpointShares(peer)) {
        if (entry.timestamp < sentAtMs) {
          _owner._retireOutboxFrame(peerHex, entry.frameId);
        }
      }
      return canPublish();
    } finally {
      if (!published && latest()) {
        if (previous == null) {
          _latestEndpointShare.remove(peerHex);
        } else {
          _latestEndpointShare[peerHex] = previous;
        }
      }
    }
  }

  Future<List<({String frameId, int timestamp})>> _queuedEndpointShares(
    NodeId peer,
  ) async {
    try {
      final queued = <({String frameId, int timestamp})>[];
      for (final frame in await _owner._storage.pendingOutboxFrames()) {
        if (frame.peerHex != peer.hex ||
            !frame.frameId.startsWith(_kP2PEndpointFramePrefix)) {
          continue;
        }
        final timestamp = int.tryParse(
          frame.frameId.substring(_kP2PEndpointFramePrefix.length),
        );
        if (timestamp != null) {
          queued.add((frameId: frame.frameId, timestamp: timestamp));
        }
      }
      return queued;
    } catch (error) {
      devLog(
        () => 'xVeil[p2p]: could not list earlier endpoint shares: $error',
      );
      return const [];
    }
  }
}
