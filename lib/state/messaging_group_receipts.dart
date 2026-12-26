part of 'messaging_core.dart';

/// Transport work after a group snapshot has already been applied durably.
/// Group validation/reassembly and the committed-receipt markers stay inside
/// serialized dispatch; a slow return route cannot hold its subsequent frames.
extension _GroupCommittedReceipts on _MessagingReplication {
  Future<void> _queueGroupReceipt(
    InboundMessage message,
    String id, {
    required int epoch,
    required bool repeat,
    List<NodeId>? ownDeviceTargets,
    void Function(Future<void>)? onReceipt,
  }) {
    if (!_currentGroupEpoch(epoch)) return Future<void>.value();
    final compact = InboundMessage(
      src: message.src,
      srcDevice: message.srcDevice,
      provenance: message.provenance,
      // Replays always take the direct path. Their unused reply circuits
      // must not create separate jobs for the same pending direct ACK.
      replyId: repeat ? 0 : message.replyId,
      payload: Uint8List(0),
    );
    final targets = ownDeviceTargets == null
        ? null
        : List<NodeId>.unmodifiable(ownDeviceTargets);
    final bytes = 256 + 6 * id.length + 128 * (targets?.length ?? 0);
    final queue = _owner._groupReceiptQueue;
    // Bound before constructing a key. No payload, admission reservation,
    // mailbox callback, reconstructed snapshot or partial map is retained.
    final key = bytes > queue.maxBytes
        ? 'oversized'
        : crypto.sha256
              .convert(
                utf8.encode(
                  jsonEncode([
                    epoch,
                    compact.src.hex,
                    compact.srcDevice?.hex,
                    compact.provenance.name,
                    compact.replyId,
                    repeat,
                    id,
                    if (targets != null)
                      [for (final device in targets) device.hex],
                  ]),
                ),
              )
              .toString();
    final realtime = _owner._realtimeControl;
    final consent = realtime._consentEpoch(compact.src);
    bool current() =>
        _currentGroupEpoch(epoch) &&
        realtime._consentCurrent(compact.src, consent);
    final dropped = queue.dropped;
    final done = queue.submit(
      key: key,
      // Identity-scoped ACKs can fan out to several devices. Preserve their
      // order without stalling receipts for unrelated group members.
      lane: compact.src.hex,
      bytes: bytes,
      send: () async {
        // Provider replacement/rebinding can happen while another ACK waits.
        // An old receipt must not execute in its successor's group context.
        if (!current()) return;
        if (!repeat && await realtime._sendSnapshotReceipt(compact, id)) {
          devLog(() => 'xVeil[group]: direct snapshot receipt confirmed');
          return;
        }
        if (!current()) return;
        await _owner._ackTo(
          compact,
          id,
          direct: repeat,
          groupCommit: true,
          repeat: repeat,
          // Device resolution and transport preparation may both yield.
          admitTransport: current,
          ownDeviceTargets: targets,
        );
      },
    );
    final count = queue.dropped;
    if (count != dropped && count & (count - 1) == 0) {
      devLog(
        () =>
            'xVeil[group]: committed receipt queue refused $count jobs; sender retries retain recovery',
      );
    }
    if (onReceipt == null) return done;
    onReceipt(done);
    return Future<void>.value();
  }
}

// Never send the group id or snapshot id as realtime metadata. The token
// identifies a pending frame only. Authentication comes from the session.
String _snapshotToken(String id) =>
    'gs1:${crypto.sha256.convert(utf8.encode('xveil.group.receipt.v1\u0000$id'))}';

extension _DirectSnapshotReceipts on _MessagingRealtimeControl {
  bool _singleRoute(NodeId peer) {
    try {
      return _racesCallPaths && (_owner.routeFor?.call(peer) ?? peer) == peer;
    } catch (_) {
      // A stale device resolver must never prevent the ordinary ACK.
      return false;
    }
  }

  void _trackSnapshot(NodeId peer, String id, int epoch) {
    if (!_singleRoute(peer) ||
        !_MessagingReplication._canonicalGroupTransfer(id) ||
        !id.endsWith(':${peer.hex}')) {
      return;
    }
    final key = (peer.hex, _snapshotToken(id));
    if (!_snapshotReceipts.containsKey(key) &&
        _snapshotReceipts.length >= 512) {
      _snapshotReceipts.remove(_snapshotReceipts.keys.first);
    }
    _snapshotReceipts[key] = (
      id: id,
      consent: _consentEpoch(peer),
      epoch: epoch,
    );
  }

  bool _directReceiptPeer(InboundMessage m) =>
      m.provenance.isAuthenticated &&
      m.replyId == 0 &&
      (m.srcDevice == null || m.srcDevice == m.src) &&
      _singleRoute(m.src);

  // Neither a successful IPC submission nor a transport timeout proves
  // delivery. Only a matching direct response may suppress the first ACK.
  // Never wait on a stuck transport, or free its slot before it settles.
  void _submitSnapshotToken(
    NodeId peer,
    String token, {
    void Function()? refused,
  }) {
    _sendingSnapshotReceipts++;
    unawaited(
      Future<void>.sync(
            () => sendRealtime(peer, WireEnvelope.ack(token).encode()),
          )
          .catchError((Object _) {
            refused?.call();
          })
          .whenComplete(() {
            _sendingSnapshotReceipts--;
          }),
    );
  }

  Future<bool> _sendSnapshotReceipt(InboundMessage m, String id) async {
    if (_sendingSnapshotReceipts >= 16 ||
        _snapshotConfirmations.length >= 16 ||
        !_MessagingReplication._canonicalGroupTransfer(id) ||
        !isAccepted(m.src) ||
        !_directReceiptPeer(m)) {
      return false;
    }
    final token = _snapshotToken(id);
    final key = (m.src.hex, 'gs2:${token.substring(4)}');
    if (_snapshotConfirmations.containsKey(key)) return false;
    final confirmation = Completer<bool>();
    final consent = _consentEpoch(m.src);
    _snapshotConfirmations[key] = confirmation;
    try {
      _submitSnapshotToken(
        m.src,
        token,
        refused: () {
          if (!confirmation.isCompleted) confirmation.complete(false);
        },
      );
      final received = await confirmation.future.timeout(
        const Duration(milliseconds: 100),
        onTimeout: () => false,
      );
      return received && _consentCurrent(m.src, consent) && _singleRoute(m.src);
    } finally {
      _snapshotConfirmations.remove(key);
    }
  }

  Future<void> _receiveSnapshotReceipt(InboundMessage m, String token) async {
    if (token.length != 68 || !_directReceiptPeer(m)) return;
    final key = (m.src.hex, token);
    final pending = _snapshotReceipts[key];
    final confirmation = _snapshotConfirmations[key];
    if (pending == null && confirmation == null) return;
    final expected = WireEnvelope.ack(token).encode();
    if (m.payload.length != expected.length) return;
    for (var i = 0; i < expected.length; i++) {
      if (m.payload[i] != expected[i]) return;
    }
    // A confirmation can only end this short wait. It can never retire
    // an outbox row or trigger another response.
    if (confirmation != null) {
      if (!confirmation.isCompleted) confirmation.complete(true);
      return;
    }
    if (pending == null ||
        !identical(await _acceptedContactEpoch(m.src), pending.consent)) {
      return;
    }
    if (!_consentCurrent(m.src, pending.consent) ||
        !_owner._replication._currentGroupEpoch(pending.epoch) ||
        !_singleRoute(m.src) ||
        _snapshotReceipts[key] != pending) {
      return;
    }
    _snapshotReceipts.remove(key);
    _owner._outbox.retire(m.src.hex, pending.id);
    if (_sendingSnapshotReceipts < 16) {
      _submitSnapshotToken(m.src, 'gs2:${token.substring(4)}');
    }
    devLog(() => 'xVeil[group]: direct snapshot receipt accepted');
  }
}
