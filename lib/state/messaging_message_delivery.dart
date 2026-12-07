part of 'messaging_core.dart';

typedef _PersistedAckStatus = ({bool moved, bool delivered});

class _MessageRetryLease {
  bool retryOnSettlement = false;
}

/// Take a fresh observation after ratchet waits. Check its witness and the
/// original post's clock at handoff, including between fragments.
class _StoredPostEligibility {
  _StoredPostEligibility(MessagingService owner, NodeId peer, Message post)
    : this.forEvent(owner, peer, post.id, post.timestamp);

  _StoredPostEligibility.forEvent(
    this._owner,
    this._peer,
    this._messageId,
    this._timestamp,
  );

  final MessagingService _owner;
  final NodeId _peer;
  final String _messageId;
  final DateTime? _timestamp;
  bool Function()? _current;
  DisappearingSetting? _setting;

  bool get hasReceipt =>
      _owner._messageDelivery._hasDeliveryReceipt(_peer.hex, _messageId);

  /// True only when the whole payload reached the transport. An earlier
  /// receipt stops further carriers, including the chunks of a small file.
  /// History requests can explicitly ask for a previously acknowledged row.
  Future<bool> send(
    Uint8List frame,
    Object epoch, {
    bool wantReply = false,
    bool background = false,
    NodeId? destination,
    bool stopOnReceipt = true,
    void Function()? onAdmitted,
  }) async {
    bool canAttempt() =>
        _owner._realtimeControl._consentCurrent(_peer, epoch) &&
        (!stopOnReceipt || !hasReceipt);
    if (!canAttempt()) return false;

    bool? admitted;
    await _owner._send(
      destination ?? _peer,
      frame,
      wantReply: wantReply,
      background: background,
      prepareTransport: () => canAttempt() ? prepare() : null,
      admitTransport: () {
        final allowed = canAttempt() && canSend;
        if (allowed && admitted == null) {
          onAdmitted?.call();
          if (wantReply) {
            devLog(
              () =>
                  'xVeil[timeline]: send id=$_messageId '
                  't0=${_timestamp?.millisecondsSinceEpoch} wantReply=true',
            );
          }
        }
        admitted = allowed;
        return allowed;
      },
    );
    return admitted == true;
  }

  Future<void>? prepare() => _current?.call() == true ? null : _read();

  Future<void> _read() async {
    _setting = null;
    final storage = _owner._storage;
    final current = storage is MessageSendReadFence
        ? (storage as MessageSendReadFence).captureMessageSendReadFence()
        : null;
    _current = current;
    if (current?.call() == false) return;
    final setting = await _owner.disappearingOf(_peer);
    if (current?.call() == false) return;
    if (!await storage.isMessageDeleted(_peer.hex, _messageId)) {
      _setting = setting;
    }
  }

  bool get canSend {
    final setting = _setting;
    final timestamp = _timestamp;
    return setting != null &&
        _current?.call() != false &&
        (timestamp == null
            ? !setting.isOn
            : !setting.hasExpired(timestamp, _owner._now()));
  }
}

/// Retry, acknowledgement and bounded reconnect lifecycle for ordinary chat
/// messages.
///
/// Durable control frames and mailbox sealing have their own collaborators.
/// This subsystem coordinates those paths with the event-log message outbox,
/// keeping all session-only delivery state together and off the service core.
class _MessagingMessageDelivery {
  _MessagingMessageDelivery(this._owner);

  final MessagingService _owner;

  // Coalesce timer/reconnect/manual passes. A later caller starts no duplicate
  // jobs and need not wait behind another caller's unfinished journal write.
  Future<void>? _conversationPass;
  bool _conversationRetryPending = false;
  final Map<String, _MessageRetryLease> _activeMessageSends = {};
  static const _retryPeerLanes = 4;

  // Only offers explicitly sent during a call enter this queue. Their body
  // stays in the regular message store and is rebuilt by the normal retry path.
  final _callFileOffers =
      <
        (String, String),
        ({NodeId peer, Object epoch, DateTime firstRetryAt})
      >{};

  void trackCallFileOffer(NodeId peer, String id, Object epoch) {
    if (!_owner.backgroundStashPaused ||
        !_owner._realtimeControl._consentCurrent(peer, epoch) ||
        _hasDeliveryReceipt(peer.hex, id)) {
      return;
    }
    _callFileOffers[(peer.hex, id)] = (
      peer: peer,
      epoch: epoch,
      firstRetryAt: _owner._retryNow().add(_retryInterval),
    );
  }

  /// Per-message live-resend backoff. The outbox flush fires every 3s, but
  /// re-sending every un-acked message on every tick becomes an onion/FFI storm
  /// under persistent loss. The first retry remains immediate; later retries
  /// back off 3s, 6s, 12s, 24s and stay capped there.
  final _retryBackoff = <(String, String), ({int count, DateTime nextAt})>{};

  /// Bounds inbound-triggered retry rewinds to one per peer per retry interval.
  final Map<String, DateTime> _lastNudgeAt = {};

  /// Steady inbound can nudge durable controls without rewinding messages.
  /// It must not consume the retry opportunity of a restored direct route.
  /// Silence-ending inbound and direct-route events share this throttle so
  /// those two recovery signals cannot immediately duplicate each other.
  final Map<String, DateTime> _lastRecoveryNudgeAt = {};

  /// When each peer was last heard from, on the service clock — whether that
  /// inbound rewound anything or not (see [nudge]).
  final Map<String, DateTime> _lastHeardAt = {};

  /// Session early-cancel and ACK dedup. Durable delivered status remains the
  /// source of truth across restart.
  final _delivered = DeliveryAckCache();

  // Received receipts awaiting their local durable effect. Keep this distinct
  // from settled dedup: a failed write needs no new packet from the recipient.
  final _pendingAckStatus = <(String, String), Object>{};
  final _ackStatusWrites = <(String, String), Future<_PersistedAckStatus>>{};
  Future<void>? _ackRetryPass;
  static const _ackRetryBatch = 64;

  // A trusted sibling can report delivery before this device receives the
  // mirror. Keep that bounded evidence separate: an ordinary peer's ACK for
  // an absent row must not authorize a future append's initial status.
  final _mirroredDelivery = DeliveryAckCache();

  bool hasMirroredDelivery(String peerHex, String messageId) =>
      _mirroredDelivery.contains(peerHex, messageId);

  void noteMirroredDelivery(String peerHex, String messageId) {
    _mirroredDelivery.remember(peerHex, messageId);
    _callFileOffers.remove((peerHex, messageId));
    _retryBackoff.remove((peerHex, messageId));
    _lastReconnectAt.remove(peerHex);
  }

  bool _hasDeliveryReceipt(String peerHex, String messageId) =>
      _delivered.contains(peerHex, messageId) ||
      _pendingAckStatus.containsKey((peerHex, messageId)) ||
      hasMirroredDelivery(peerHex, messageId);

  /// Per-peer reconnect probe throttle. Give-up itself is per message below.
  final Map<String, DateTime> _lastReconnectAt = {};

  static const _retryInterval = Duration(seconds: 3);
  static const _earlyRetryGap = Duration(milliseconds: 2500);
  static const _earlyRetryWindow = Duration(seconds: 12);
  static const _maxRetryBackoff = Duration(seconds: 24);
  static const _reconnectThreshold = Duration(minutes: 2);
  static const _reconnectInterval = Duration(minutes: 15);
  static const _reconnectGiveUpAge = Duration(minutes: 90);

  Duration get retryInterval => _retryInterval;

  /// Stop retrying immediately, reset the peer's recovery throttle and return
  /// whether this ACK is absent from the bounded session receipt window.
  bool noteAck(String peerHex, String messageId) {
    _callFileOffers.remove((peerHex, messageId));
    _retryBackoff.remove((peerHex, messageId));
    _lastReconnectAt.remove(peerHex);
    final first = _delivered.remember(peerHex, messageId);
    if (first) diagnosticJournal.record(DiagnosticEvent.messageAcknowledged);
    return first || _pendingAckStatus.containsKey((peerHex, messageId));
  }

  /// Coalesce inbound and maintenance writers. Only the initiating caller
  /// receives `moved=true`, so a joined retry cannot publish the same change.
  Future<bool> persistAckStatus(String peerHex, String messageId) =>
      _persistAckStatusResult(
        peerHex,
        messageId,
      ).then((result) => result.moved);

  Future<_PersistedAckStatus> _persistAckStatusResult(
    String peerHex,
    String messageId,
  ) {
    if (_owner._disposed) {
      return Future<_PersistedAckStatus>.error(
        StateError('messaging is closed'),
      );
    }
    final key = (peerHex, messageId);
    final active = _ackStatusWrites[key];
    if (active != null) {
      return active.then(
        (result) => (moved: false, delivered: result.delivered),
      );
    }
    final receipt = _pendingAckStatus.putIfAbsent(key, Object.new);
    if (_pendingAckStatus.length > _delivered.capacity) {
      final oldest = _pendingAckStatus.keys.first;
      _pendingAckStatus.remove(oldest);
      _delivered.forget(oldest.$1, oldest.$2);
    }
    late final Future<_PersistedAckStatus> work;
    work = _persistAckStatus(key, receipt).whenComplete(() {
      if (identical(_ackStatusWrites[key], work)) _ackStatusWrites.remove(key);
    });
    _ackStatusWrites[key] = work;
    return work;
  }

  Future<_PersistedAckStatus> _persistAckStatus(
    (String, String) key,
    Object receipt,
  ) async {
    final (peerHex, messageId) = key;
    try {
      final moved = await _owner._storage.markMessageStatus(
        peerHex,
        messageId,
        MessageStatus.delivered,
      );
      var delivered = moved;
      if (!moved) {
        // false also covers a failed target read. Cache only a settled row or
        // an absent control-frame id, never a readable row still awaiting ACK.
        if (_owner._disposed) throw StateError('messaging is closed');
        final target = await _owner._storage.loadMessageById(
          peerHex,
          messageId,
        );
        if (target != null && target.status != MessageStatus.delivered) {
          throw StateError('Delivery status was not saved');
        }
        delivered = target?.status == MessageStatus.delivered;
      }
      if (identical(_pendingAckStatus[key], receipt)) {
        _pendingAckStatus.remove(key);
      }
      _delivered.remember(peerHex, messageId);
      return (moved: moved, delivered: delivered);
    } catch (_) {
      // A capped-out receipt falls back to the ordinary network retry path.
      // Retained work suppresses both re-sending and the terminal-age policy.
      if (!_pendingAckStatus.containsKey(key)) {
        _delivered.forget(peerHex, messageId);
      }
      rethrow;
    }
  }

  Future<void> _retryAckStatuses() {
    if (_ackRetryPass != null ||
        _owner._disposed ||
        _owner.backgroundStashPaused) {
      return Future<void>.value();
    }
    final keys = _pendingAckStatus.keys.take(_ackRetryBatch).toList();
    if (keys.isEmpty) return Future<void>.value();
    late final Future<void> work;
    work =
        (() async {
          var next = 0;
          Future<void> worker() async {
            while (next < keys.length) {
              if (_owner._disposed ||
                  _owner.backgroundStashPaused ||
                  _ackStatusWrites.length >= 16) {
                break;
              }
              final key = keys[next++];
              if (!_pendingAckStatus.containsKey(key)) continue;
              // An inbound writer already owns this effect. Maintenance must not
              // wait behind its I/O or hold up unrelated conversation retries.
              if (_ackStatusWrites.containsKey(key)) continue;
              try {
                await (() async {
                  final result = await _persistAckStatusResult(key.$1, key.$2);
                  if (_owner._disposed) return;
                  if (result.moved) {
                    try {
                      _owner.onMessageStatusChanged?.call(
                        NodeId.fromHex(key.$1),
                        key.$2,
                        MessageStatus.delivered,
                      );
                    } finally {
                      _owner._signal();
                    }
                  } else if (result.delivered) {
                    // A lost commit response left the open chat on its old view.
                    // Refresh from the verified read-back, without inventing a
                    // second transition for the own-device journal.
                    _owner._signal();
                  }
                  _owner._mailboxDelivery.noteAcknowledged(key.$1, key.$2);
                })().timeout(const Duration(seconds: 2));
              } catch (_) {
                // Rotate failures so a damaged first page cannot starve other ACKs.
                final receipt = _pendingAckStatus.remove(key);
                if (receipt != null) _pendingAckStatus[key] = receipt;
              }
            }
          }

          await Future.wait<void>([
            for (var i = 0; i < keys.length && i < 4; i++) worker(),
          ]);
        })().whenComplete(() {
          if (identical(_ackRetryPass, work)) _ackRetryPass = null;
        });
    _ackRetryPass = work;
    return work;
  }

  Future<void> quiesce() async {
    _retryReads.close();
    try {
      // A retry may be committing a failure status or repairing the durable
      // device log. Keep its storage alive until that admitted work settles.
      await _conversationPass;
    } catch (error) {
      devLog(
        () => 'xVeil[retry]: conversation pass failed (${error.runtimeType})',
      );
    }
    try {
      await _terminalWrites.close();
    } catch (error) {
      devLog(
        () =>
            'xVeil[retry]: terminal status drain failed (${error.runtimeType})',
      );
    }
    const ackDrainBudget = Duration(seconds: 3);
    final drain = Stopwatch()..start();
    try {
      await Future.wait<void>([
        ?_ackRetryPass,
        for (final write in _ackStatusWrites.values) write.then<void>((_) {}),
      ]).timeout(ackDrainBudget);
    } catch (error) {
      devLog(
        () => 'xVeil[ack]: persistence did not quiesce (${error.runtimeType})',
      );
    }
    // Ingress has stopped and the container is still open. One local pass can
    // save receipts that failed earlier, even when the recipient is offline.
    // Share the existing shutdown budget with any writes already in flight.
    for (final (peer, id) in _pendingAckStatus.keys.toList()) {
      final remaining = ackDrainBudget - drain.elapsed;
      if (remaining <= Duration.zero || !_owner._storage.isOpen) break;
      try {
        await _owner._storage
            .markMessageStatus(peer, id, MessageStatus.delivered)
            .timeout(remaining);
      } catch (_) {
        // A failed row must not stop other receipts within the budget.
      }
    }
    _pendingAckStatus.clear();
  }

  /// Any authenticated inbound proves the peer's path is healthy now. Rewind
  /// pending retry windows without resetting their exponential-backoff counts.
  ///
  /// Messages are rewound only when a SILENCE ends ([force] for a direct
  /// session coming up). A peer that keeps talking is not coming back, and
  /// rewinding on its every frame re-sent every un-acked message each retry
  /// interval: measured on the stand after a restart, the counterpart was
  /// processing ~10 frames a second, nearly all of them re-sends, and a new
  /// message waited ~100 s behind them — its ack later still, so the re-sends
  /// fed the queue that delayed the acks that would have stopped them.
  void nudge(String peerHex, {bool force = false}) {
    final at = _owner._retryNow();
    final heard = _lastHeardAt[peerHex];
    _lastHeardAt[peerHex] = at;
    final silenceEnded =
        force || heard == null || at.difference(heard) >= _maxRetryBackoff;
    final last = (force ? _lastRecoveryNudgeAt : _lastNudgeAt)[peerHex];
    if (last != null && at.difference(last) < _retryInterval) return;
    _lastNudgeAt[peerHex] = at;
    if (silenceEnded) {
      _lastRecoveryNudgeAt[peerHex] = at;
      _activeMessageSends[peerHex]?.retryOnSettlement = true;
    }
    final nudged = silenceEnded && _rewindPeerRetries(peerHex);
    // Durable control frames use the same alive-now rewind as messages.
    final controlNudged = _owner._outbox.nudge(peerHex);
    if (nudged) {
      _retryAfterRecovery();
    } else if (controlNudged) {
      unawaited(_owner._retryFlush());
    }
  }

  bool _rewindPeerRetries(String peerHex) {
    final now = _owner._retryNow();
    var pending = false;
    for (final entry in _retryBackoff.entries) {
      final backoff = entry.value;
      if (entry.key.$1 != peerHex) continue;
      // A retry already due still needs a wake when the route returns.
      pending = true;
      if (!backoff.nextAt.isAfter(now)) continue;
      _retryBackoff[entry.key] = (count: backoff.count, nextAt: now);
    }
    return pending;
  }

  /// A new session may provide a route for backed-off message deliveries.
  /// Retain the per-peer recovery cooldown even when several sessions return.
  void onOverlayRestored() {
    if (_retryBackoff.isEmpty && _activeMessageSends.isEmpty) return;
    final now = _owner._retryNow();
    bool canNudge(String peer) {
      final last = _lastRecoveryNudgeAt[peer];
      return last == null || now.difference(last) >= _retryInterval;
    }

    // A send may still be preparing its first transport attempt. It holds
    // the peer's lane before the first backoff entry is recorded.
    final peers = _activeMessageSends.keys.where(canNudge).toSet();
    for (final entry in _retryBackoff.entries) {
      final backoff = entry.value;
      final peer = entry.key.$1;
      if (!canNudge(peer)) continue;
      peers.add(peer);
      if (backoff.nextAt.isAfter(now)) {
        _retryBackoff[entry.key] = (count: backoff.count, nextAt: now);
      }
    }
    if (peers.isEmpty) return;
    // Share the recovery cooldown with peer-specific route and inbound hints.
    for (final peer in peers) {
      _lastNudgeAt[peer] = now;
      _lastRecoveryNudgeAt[peer] = now;
      _activeMessageSends[peer]?.retryOnSettlement = true;
    }
    _retryAfterRecovery();
  }

  void _retryAfterRecovery() {
    if (_owner._disposed) return;
    _conversationRetryPending = true;
    unawaited(_owner._retryFlush());
  }

  Future<void> _flushRecoveredConversations() async {
    try {
      await _flushConversations();
    } catch (error) {
      devLog(() => 'xVeil[retry]: recovery pass failed (${error.runtimeType})');
    }
  }

  /// Re-drive durable control frames, reconciliation beacons and ordinary
  /// messages. Public callers continue to use [MessagingService.flushOutbox].
  Future<void> flush({bool waitForAckStatus = true}) async {
    // Each job has its own state and admission rules. A control
    // read or live-leg deadline must not defer unrelated conversation retries.
    // Join both even on failure, so a finished pass owns no detached work.
    final ackStatus = _retryAckStatuses();
    // The periodic driver must stay available while one local write waits.
    // This coalesced job remains owned and is joined during service teardown.
    if (!waitForAckStatus) unawaited(ackStatus);
    await Future.wait<void>([
      _owner._flushOutboxFrames(),
      if (waitForAckStatus) ackStatus,
      _flushConversations(),
    ]);
  }

  Future<void> _flushConversations() {
    if (_conversationPass != null || _owner._disposed) {
      return Future<void>.value();
    }
    _conversationRetryPending = false;
    late final Future<void> work;
    work = _runConversationPass().whenComplete(() {
      if (!identical(_conversationPass, work)) return;
      _conversationPass = null;
      // The active pass may already have visited the recovered peer. Retain
      // one follow-up for all such signals, using the normal retry fences.
      if (_conversationRetryPending && !_owner._disposed) {
        unawaited(_flushRecoveredConversations());
      }
    });
    _conversationPass = work;
    return work;
  }

  Future<void> _runConversationPass() async {
    if (_owner._disposed || _owner._expiryLifecycle.pending) return;
    if (_owner.backgroundStashPaused) return _retryCallFileOffers();
    _callFileOffers.clear();
    final conversations = await _retryReads.read(
      'conversation-inventory',
      _owner._storage.loadConversations,
      const Duration(seconds: 2),
      onClosed: () => <Conversation>[],
    );
    final accepted = {
      for (final conversation in conversations)
        if (conversation.peer.status == ContactStatus.accepted)
          conversation.peer.nodeId.hex,
    };
    _retryBackoff.removeWhere((key, _) => !accepted.contains(key.$1));
    _lastNudgeAt.removeWhere((peer, _) => !accepted.contains(peer));
    _lastRecoveryNudgeAt.removeWhere((peer, _) => !accepted.contains(peer));
    _lastHeardAt.removeWhere((peer, _) => !accepted.contains(peer));
    _lastReconnectAt.removeWhere((peer, _) => !accepted.contains(peer));
    var next = 0;
    Object? firstError;
    StackTrace? firstStack;
    Future<void> worker() async {
      while (!_owner._disposed &&
          !_owner.backgroundStashPaused &&
          next < conversations.length) {
        final conversation = conversations[next++];
        if (conversation.peer.status != ContactStatus.accepted) continue;
        try {
          await _retryConversation(conversation);
        } catch (error, stack) {
          // A damaged history for one contact must not skip every later one.
          // Keep the failure observable after all other admitted jobs finish.
          firstError ??= error;
          firstStack ??= stack;
        }
      }
    }

    await Future.wait<void>([
      for (var i = 0; i < conversations.length && i < _retryPeerLanes; i++)
        worker(),
    ]);
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }

  Future<void> _retryCallFileOffers() async {
    // At most one offer per pass. Call signaling and media retain their
    // budget, and no contact scan, history sync or mailbox work is needed.
    final now = _owner._retryNow();
    for (final entry in _callFileOffers.entries.toList()) {
      if (_owner._disposed || !_owner.backgroundStashPaused) return;
      final (peerHex, id) = entry.key;
      final pending = entry.value;
      final peer = pending.peer;
      bool isCurrent() =>
          _owner.backgroundStashPaused &&
          _callFileOffers[entry.key] == pending &&
          _owner._realtimeControl._consentCurrent(peer, pending.epoch) &&
          !_hasDeliveryReceipt(peerHex, id);

      if (!isCurrent()) {
        _callFileOffers.remove(entry.key);
        continue;
      }
      if (now.isBefore(pending.firstRetryAt) ||
          _activeMessageSends.containsKey(peerHex) ||
          (_retryBackoff[entry.key]?.nextAt.isAfter(now) ?? false)) {
        continue;
      }
      final message = await _owner._storage.loadMessageById(peerHex, id);
      if (message == null ||
          message.direction != MessageDirection.outgoing ||
          message.reflectedEdit ||
          message.status != MessageStatus.sent ||
          !message.isFile ||
          !await _canRetry(peer, message, isCurrent)) {
        _callFileOffers.remove(entry.key);
        continue;
      }
      // Move this offer behind other waiting offers even if preparation or
      // transport admission fails before the ordinary backoff starts.
      _callFileOffers.remove(entry.key);
      _callFileOffers[entry.key] = pending;
      await _retryMessages(peer, [message], const {}, isCurrent);
      return;
    }
  }

  final _retryReads = AsyncReadScope();
  final _terminalWrites = AsyncTasks();
  int _terminalStatusPending = 0;

  Future<List<Message>> _retryHistory(String id) {
    final storage = _owner._storage;
    return _retryReads.read(
      ('history', id),
      () => storage is PendingRetryMessageReader
          ? (storage as PendingRetryMessageReader).loadPendingRetryMessages(id)
          : storage.loadMessages(id),
      const Duration(seconds: 2),
      onClosed: () => <Message>[],
    );
  }

  Future<void> _retryConversation(Conversation conversation) async {
    final peer = conversation.peer.nodeId;
    final consent = _owner._realtimeControl;
    final epoch = await _retryReads.read(
      ('consent', peer.hex, consent._consentEpoch(peer)),
      () => consent._acceptedContactEpoch(peer),
      const Duration(seconds: 2),
      onClosed: () => null,
    );
    bool isCurrent() =>
        !_owner.backgroundStashPaused && consent._consentCurrent(peer, epoch);
    if (!isCurrent()) return;
    _owner._sendSyncBestEffort(peer);
    final cutoff = await _retryReads.read(
      ('cutoff', peer.hex),
      () => _owner.disappearingCutoffOf(peer),
      const Duration(seconds: 2),
      onClosed: () => throw StateError('retry closing'),
    );
    if (!isCurrent()) return;
    final messages = [
      for (final message in await _retryHistory(conversation.id))
        if (cutoff == null || message.timestamp.isAfter(cutoff)) message,
    ];
    if (!isCurrent()) return;
    // Runs before unresolved-peer backoff so dead identities still terminate.
    final (expired, maintenanceError) = await _maybeReconnect(
      peer,
      messages,
      isCurrent: isCurrent,
    );
    if (isCurrent()) {
      final retryable = {
        for (final message in messages)
          if (message.direction == MessageDirection.outgoing &&
              !message.reflectedEdit &&
              message.status == MessageStatus.sent &&
              !expired.contains(message.id) &&
              !_hasDeliveryReceipt(peer.hex, message.id))
            message.id,
      };
      // Other peer lanes are running and own their backoff entries.
      _retryBackoff.removeWhere(
        (key, _) => key.$1 == peer.hex && !retryable.contains(key.$2),
      );
      await _retryMessages(peer, messages, expired, isCurrent);
    }
    if (maintenanceError != null) {
      Error.throwWithStackTrace(
        maintenanceError.error,
        maintenanceError.stackTrace,
      );
    }
  }

  Future<void> _retryMessages(
    NodeId peer,
    Iterable<Message> messages,
    Set<String> expired,
    bool Function() isCurrent,
  ) async {
    if (_activeMessageSends.containsKey(peer.hex)) return;
    for (final message in messages) {
      if (!isCurrent()) return;
      if (message.direction != MessageDirection.outgoing ||
          message.reflectedEdit ||
          message.status != MessageStatus.sent ||
          expired.contains(message.id) ||
          _hasDeliveryReceipt(peer.hex, message.id)) {
        continue;
      }

      final now = _owner._retryNow();
      final retryKey = (peer.hex, message.id);
      final backoff = _retryBackoff[retryKey];
      if (backoff != null && now.isBefore(backoff.nextAt)) continue;

      // The conversation row becomes visible before its required device-log
      // commit. A timer/reconnect retry must respect the same durable boundary
      // as the initial send, including repair after an interrupted write.
      if (!await _retryReads.read(
        ('handoff', peer.hex, message.id),
        () => _owner._deviceMirror.prepareStoredRetry(peer, message),
        const Duration(seconds: 2),
        onClosed: () => false,
      )) {
        continue;
      }

      if (!isCurrent()) return;
      if (_hasDeliveryReceipt(peer.hex, message.id)) continue;
      if (!await _canRetry(peer, message, isCurrent)) continue;
      if (!isCurrent()) return;
      if (_hasDeliveryReceipt(peer.hex, message.id)) continue;

      // A file message re-drives its OFFER — the manifest naming the content,
      // the same frame the original send built and deposited. The bytes are
      // never re-driven: the recipient pulls them on its own terms, and
      // re-pushing them on a 3s tick is the cost that used to justify
      // dropping file messages from this loop altogether. A message with no
      // manifest to offer (a small inline file, whose bytes ARE the send)
      // yields null and is skipped, so that cost cannot reappear here.
      //
      // Preserve the original timestamp and author sequence so retry and
      // gap-fill fold into the same convergent event on the recipient.
      final Uint8List wire;
      if (message.isFile) {
        final offer = await _retryReads.read(
          (
            'offer',
            peer.hex,
            message.id,
            message.fileContentId ?? message.fileId,
          ),
          () => _owner._fileOfferRetryFrame(message),
          const Duration(seconds: 2),
          onClosed: () => null,
        );
        if (offer == null) continue;
        wire = offer;
        if (!await _canRetry(peer, message, isCurrent)) continue;
      } else {
        final recommendation = parseSpaceRecommendationMessage(message.body);
        wire =
            (recommendation == null
                    ? WireEnvelope.message(
                        message.body,
                        id: message.id,
                        sentAtMs: message.timestamp.millisecondsSinceEpoch,
                        seq: message.seq,
                        replyTo: message.replyToId,
                        forwardedFrom: message.forwardedFrom,
                        customEmoji: message.customEmoji,
                      )
                    : WireEnvelope.spaceRecommendation(
                        recommendation,
                        id: message.id,
                        sentAtMs: message.timestamp.millisecondsSinceEpoch,
                        seq: message.seq,
                      ))
                .encode();
      }
      // Only the initial send creates a one-shot reply circuit. Retrying that
      // setup every three seconds was the dominant circuit-build load.
      // Bound this live retry so one unreachable peer does not hold every
      // later conversation's retry behind its dial.
      if (!isCurrent()) return;
      if (_hasDeliveryReceipt(peer.hex, message.id)) continue;
      final eligibility = _StoredPostEligibility(_owner, peer, message);
      final canAlternate =
          !message.isFile &&
          !_owner._anonymous &&
          _owner._transport is RelayRetryTransport &&
          wire.length <= RelayRetryTransport.maxPayloadBytes;
      var admitted = false;
      bool admitTransport() {
        if (!isCurrent() ||
            _hasDeliveryReceipt(peer.hex, message.id) ||
            !eligibility.canSend) {
          return false;
        }
        if (!admitted) {
          // Ratchet persistence can wait. Start backoff only when transport
          // can take the retry, once even for a fragmented message.
          admitted = true;
          final count = (backoff?.count ?? 0) + 1;
          final now = _owner._now();
          // Give both routes another chance while a fresh message is still
          // interactive. Leave room for admission and polling jitter so a
          // deadline just past the next tick does not add a whole interval.
          final early =
              canAlternate &&
              count <= 3 &&
              now.difference(message.timestamp) <= _earlyRetryWindow;
          final delay = early
              ? _earlyRetryGap
              : Duration(
                  milliseconds:
                      (_retryInterval.inMilliseconds *
                              (1 << (count - 1).clamp(0, 10)))
                          .clamp(0, _maxRetryBackoff.inMilliseconds),
                );
          _retryBackoff[retryKey] = (
            count: count,
            nextAt: _owner._retryNow().add(delay),
          );
          diagnosticJournal.record(
            DiagnosticEvent.messageRetry,
            values: {DiagnosticMetric.attempt: count},
            minInterval: const Duration(seconds: 1),
          );
          devLog(
            () =>
                'xVeil[timeline]: retry id=${message.id} '
                't=${now.millisecondsSinceEpoch}',
          );
        }
        return true;
      }

      final lease = _MessageRetryLease();
      _activeMessageSends[peer.hex] = lease;
      var settled = false;
      final live = _owner
          ._send(
            peer,
            wire,
            // Alternate routes while waiting for a receipt. A live direct
            // session may still point to the recipient's old network.
            retryViaRelay: canAlternate && (backoff?.count ?? 0).isEven,
            prepareTransport: () =>
                isCurrent() && !_hasDeliveryReceipt(peer.hex, message.id)
                ? eligibility.prepare()
                : null,
            admitTransport: admitTransport,
          )
          .whenComplete(() {
            settled = true;
            if (identical(_activeMessageSends[peer.hex], lease)) {
              _activeMessageSends.remove(peer.hex);
              // A recovery pass may have skipped this peer while the timed
              // out live leg still owned it. Retry through the usual fences.
              if (lease.retryOnSettlement && !_owner._disposed) {
                _rewindPeerRetries(peer.hex);
                _retryAfterRecovery();
              }
            }
          });
      await _owner._outbox.boundedLiveLeg(live);
      // A deadline stops waiting, not the transport. Do not stack the next
      // message or a later pass on this contact until the actual send settles.
      if (!settled) return;
    }
  }

  Future<bool> _canRetry(
    NodeId peer,
    Message message,
    bool Function() isCurrent,
  ) async {
    if (await _retryReads.read(
      ('deleted', peer.hex, message.id),
      () => _owner._storage.isMessageDeleted(peer.hex, message.id),
      const Duration(seconds: 2),
      onClosed: () => true,
    )) {
      return false;
    }
    final setting = await _retryReads.read(
      ('ttl', peer.hex),
      () => _owner.disappearingOf(peer),
      const Duration(seconds: 2),
      onClosed: () => throw StateError('retry closing'),
    );
    return isCurrent() && !setting.hasExpired(message.timestamp, _owner._now());
  }

  /// Re-introduce a peer that may have forgotten us, and give each old message
  /// its own terminal deadline so new traffic cannot keep stale work alive.
  Future<(Set<String>, AsyncError?)> _maybeReconnect(
    NodeId peer,
    List<Message> messages, {
    required bool Function() isCurrent,
  }) async {
    final now = _owner._now();
    final expired = <String>{};
    AsyncError? maintenanceError;
    var anyTrying = false;
    var terminalDeferred = false;
    for (final message in messages) {
      if (!isCurrent()) break;
      if (message.direction != MessageDirection.outgoing ||
          message.reflectedEdit ||
          message.status != MessageStatus.sent ||
          _hasDeliveryReceipt(peer.hex, message.id) ||
          now.difference(message.timestamp) <= _reconnectThreshold) {
        continue;
      }
      if (now.difference(message.timestamp) > _reconnectGiveUpAge) {
        expired.add(message.id);
        if (terminalDeferred || _terminalStatusPending >= 16) continue;
        try {
          await _retryReads.read(
            ('terminal-status', peer.hex, message.id),
            () => _terminalWrites.runRequired(() async {
              _terminalStatusPending++;
              try {
                final changed = await _owner._storage.markMessageStatus(
                  peer.hex,
                  message.id,
                  MessageStatus.failed,
                );
                if (changed && !_owner._disposed) _owner._signal();
                return changed;
              } finally {
                _terminalStatusPending--;
              }
            }),
            const Duration(seconds: 2),
            onClosed: () => false,
          );
        } catch (error, stack) {
          // Keep this row for the next maintenance pass without retrying its
          // delivery or skipping the other messages in the conversation.
          maintenanceError ??= AsyncError(error, stack);
          if (error is TimeoutException) terminalDeferred = true;
        }
      } else {
        anyTrying = true;
      }
    }
    if (!isCurrent()) return (expired, maintenanceError);

    final reconnectFrameId = 'reconnect:${peer.hex}';
    if (!anyTrying) {
      if (_lastReconnectAt.remove(peer.hex) != null ||
          _owner._outbox.hasLiveEntry(peer.hex, reconnectFrameId)) {
        _owner._retireOutboxFrame(peer.hex, reconnectFrameId);
      }
      return (expired, maintenanceError);
    }
    final last = _lastReconnectAt[peer.hex];
    final retryNow = _owner._retryNow();
    if (last != null && retryNow.difference(last) < _reconnectInterval) {
      return (expired, maintenanceError);
    }
    try {
      // A reconnect is ordinary durable work. Keep its actual admission
      // owned by this per-peer flight even after the pass stops waiting.
      // Only a successful durable enqueue starts the long probe cooldown.
      await _retryReads.read<void>(
        ('reconnect-enqueue', peer.hex),
        () async {
          if (!isCurrent()) return;
          _owner._mailboxDelivery.removeStashed(peer.hex, reconnectFrameId);
          await _owner._outbox.send(
            peer,
            reconnectFrameId,
            const WireEnvelope.reconnect(''),
            liveSender: (wire) =>
                _owner._send(peer, wire, admitTransport: isCurrent),
            awaitLive: false,
            canPublish: isCurrent,
            ownEnqueue: _terminalWrites.runRequired,
            onEnqueued: () {
              if (isCurrent()) _lastReconnectAt[peer.hex] = _owner._retryNow();
            },
          );
          devLog(() => 'xVeil[reconnect]: -> ${peer.short}');
        },
        const Duration(seconds: 2),
        onClosed: () {},
        rejectIfTimedOut: true,
      );
    } catch (error, stack) {
      maintenanceError ??= AsyncError(error, stack);
    }
    return (expired, maintenanceError);
  }
}
