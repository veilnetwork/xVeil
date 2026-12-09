part of 'messaging_core.dart';

extension MessagingProfiles on MessagingService {
  void _requireProfileOwner() {
    if (_disposed) throw StateError('profile session is closed');
  }

  /// No mailbox, outbox, presence subscription or third-party image host.
  /// Cached profile is refreshed when a conversation/avatar is opened again.
  Future<void> requestPeerAvatar(NodeId peer) async {
    try {
      final consent = await _realtimeControl._acceptedContactEpoch(peer);
      if (consent == null || !_realtimeControl._consentCurrent(peer, consent)) {
        return;
      }
      // Request throttling measures elapsed process time, not the OS clock.
      final now = _retryNow();
      final last = _avatarRequestedAt[peer.hex];
      if (last != null && now.difference(last) < const Duration(minutes: 1)) {
        return;
      }
      if (_avatarRequestedAt.length >= 512) {
        _avatarRequestedAt.remove(_avatarRequestedAt.keys.first);
      }
      _avatarRequestedAt[peer.hex] = now;
      await _send(
        peer,
        const WireEnvelope(WireKind.profileAvatar, '?').encode(),
      );
    } catch (_) {
      /* offline/closing storage is not an error in the chat UI */
    }
  }

  Future<String?> loadAvatar({NodeId? peer}) async {
    // Cache/backfill reads are best effort during teardown. They must neither
    // access a replacement identity nor turn ordinary shutdown into a failure.
    if (_disposed) return null;
    final raw = await _storage.getSetting(
      peer == null ? kSelfAvatarSetting : peerAvatarSetting(peer.hex),
    );
    return _disposed ? null : raw;
  }

  // Serialize the local revision read and write with mirrored profile changes.
  // Two edits starting in the same tick must not allocate the same revision.
  Future<T> _serializeAvatarMutation<T>(Future<T> Function() mutate) async {
    _requireProfileOwner();
    final previous = _avatarMutationTail;
    final done = Completer<void>();
    _avatarMutationTail = done.future;
    try {
      await previous;
      _requireProfileOwner();
      return await mutate();
    } finally {
      done.complete();
    }
  }

  Future<String> setSelfAvatar(Uint8List? bytes) =>
      _serializeAvatarMutation(() => _setSelfAvatar(bytes));

  Future<String> _setSelfAvatar(Uint8List? bytes) async {
    _requireProfileOwner();
    final old = await loadAvatar();
    _requireProfileOwner();
    final previous = old == null ? null : ProfileAvatar.decode(old);
    final floor = await _loadAvatarRevisionFloor();
    _requireProfileOwner();
    final stored = previous?.updatedAt ?? -1;
    final latest = stored > floor ? stored : floor;
    // Keep the v1 wire field compatible with old clients. Only a first
    // avatar needs a legacy wall-time seed. After that, advance the stored
    // revision, not the clock: a forward correction must not manufacture
    // years of ordering distance between consecutive edits.
    final stamp = latest < 0 ? _now().millisecondsSinceEpoch : latest + 1;
    final raw = ProfileAvatar(stamp, bytes).encode();
    if (ProfileAvatar.decode(raw) == null) {
      throw ArgumentError('Invalid avatar');
    }
    await _applySelfAvatar(raw);
    return raw;
  }

  Future<int> _loadAvatarRevisionFloor() async {
    _requireProfileOwner();
    final raw = await _storage.getSetting(kSelfAvatarRevisionFloorSetting);
    _requireProfileOwner();
    final floor = int.tryParse(raw ?? '');
    return floor != null && floor >= 0 && floor <= 9007199254740991
        ? floor
        : -1;
  }

  Future<void> applySelfAvatar(String raw) =>
      _serializeAvatarMutation(() => _applySelfAvatar(raw));

  Future<void> _applySelfAvatar(String raw) async {
    _requireProfileOwner();
    final value = ProfileAvatar.decode(raw);
    if (value == null) return;
    final old = await loadAvatar();
    // The shared Storage facade may already name another space after lock.
    // Refuse before both the no-op decision and the next write admission.
    _requireProfileOwner();
    if (old == raw) return;
    // The device journal's LWW fold decides sibling conflicts, as it does for
    // nicknames; do not replace that ordering with an independent local clock.
    // Remember a superseded higher legacy revision before replacing it. The
    // next local edit must still advance beyond what contacts have cached.
    final previous = old == null ? null : ProfileAvatar.decode(old);
    if (previous != null && value.updatedAt < previous.updatedAt) {
      final floor = await _loadAvatarRevisionFloor();
      if (floor < previous.updatedAt) {
        _requireProfileOwner();
        await _storage.putSetting(
          kSelfAvatarRevisionFloorSetting,
          '${previous.updatedAt}',
        );
      }
      _requireProfileOwner();
    }
    await _storage.putSetting(kSelfAvatarSetting, raw);
    // A recent answer described the previous value. If its live update was
    // lost, a newly opened peer must still be able to ask for this revision.
    // Clear only after a changed value commits; repeats/no-ops stay limited.
    _avatarRepliedAt.clear();
    _signal();
  }

  Future<void> announceSelfAvatar() async {
    final raw = await loadAvatar();
    if (raw == null || ProfileAvatar.decode(raw) == null) return;
    // Deliberate contact consent, including after a block or contact removal.
    for (final conversation in await _storage.loadConversations()) {
      final contact = conversation.peer;
      if (_disposed) return;
      if (contact.status != ContactStatus.accepted) continue;
      try {
        // A conversation snapshot may precede a local or mirrored block. Use
        // the same revision witness as call consent at live-send admission.
        final consent = await _realtimeControl._acceptedContactEpoch(
          contact.nodeId,
        );
        if (consent == null ||
            !_realtimeControl._consentCurrent(contact.nodeId, consent)) {
          continue;
        }
        await _send(
          contact.nodeId,
          WireEnvelope(WireKind.profileAvatar, raw).encode(),
        );
      } catch (_) {
        /* next profile request refreshes an offline contact */
      }
    }
  }

  /// Complete the live profile exchange after the peer accepted our request.
  /// Their earlier avatar question may have arrived while we were still
  /// pendingOutgoing and been refused. The accepted transition happens once;
  /// don't wait for its best-effort profile send inside the serialized inbox.
  Future<void> _shareAvatarAfterAcceptance(NodeId peer) async {
    try {
      final consent = await _realtimeControl._acceptedContactEpoch(peer);
      if (consent == null || !_realtimeControl._consentCurrent(peer, consent)) {
        return;
      }
      final raw = await loadAvatar();
      if (!_realtimeControl._consentCurrent(peer, consent) ||
          raw == null ||
          ProfileAvatar.decode(raw) == null) {
        return;
      }
      await _send(peer, WireEnvelope(WireKind.profileAvatar, raw).encode());
    } catch (_) {
      /* best effort; opening the contact can request it again */
    }
  }

  Future<void> _receiveAvatar(InboundMessage message, String body) async {
    final consent = await _realtimeControl._acceptedContactEpoch(message.src);
    if (consent == null ||
        !_realtimeControl._consentCurrent(message.src, consent)) {
      return;
    }
    if (body == '?') {
      final now = _retryNow();
      final last = _avatarRepliedAt[message.src.hex];
      if (last != null && now.difference(last) < const Duration(seconds: 10)) {
        return;
      }
      if (_avatarRepliedAt.length >= 512) {
        _avatarRepliedAt.remove(_avatarRepliedAt.keys.first);
      }
      _avatarRepliedAt[message.src.hex] = now;
      final raw = await loadAvatar();
      if (_realtimeControl._consentCurrent(message.src, consent) &&
          raw != null &&
          ProfileAvatar.decode(raw) != null) {
        await _send(
          message.src,
          WireEnvelope(WireKind.profileAvatar, raw).encode(),
        );
      }
      return;
    }
    final value = ProfileAvatar.decode(body);
    if (value == null) return;
    final key = peerAvatarSetting(message.src.hex);
    final old = await _storage.getSetting(key);
    if (!_realtimeControl._consentCurrent(message.src, consent)) return;
    if (old == body) return;
    final previous = old == null ? null : ProfileAvatar.decode(old);
    if (previous != null &&
        (value.updatedAt < previous.updatedAt ||
            (value.updatedAt == previous.updatedAt &&
                body.compareTo(old!) <= 0))) {
      return;
    }
    await _storage.putSetting(key, body);
    _signal();
  }
}
