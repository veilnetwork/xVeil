part of 'messaging_core.dart';

/// Local conversation administration that does not own inbound dispatch or
/// the message/content pipelines. Keeping it behind [MessagingService]
/// preserves the service's public API while isolating encrypted contact
/// preferences, chat folders, read markers, and destructive chat actions.
class _MessagingConversationAdmin {
  _MessagingConversationAdmin(this._owner);

  final MessagingService _owner;

  // Own complete read operations through teardown. Only first-show clock
  // updates share a per-conversation lane: holding it while markRead scans
  // messages would deadlock history publication's visibility check.
  final _readOperations = <Future<void>>{};
  final _shownTails = <String, Future<void>>{};
  // Only live showing entries retain an elapsed start. The stored pair keeps
  // the original wall date for a subsequent process; elapsed dates are never
  // written to the store.
  final _shownClock = LocalShowingClock<String>();
  bool _readStateClosed = false;
  Future<void>? _readStateClosing;
  bool get _readStateLive => !_readStateClosed && !_owner._disposed;

  Future<T> _ownReadState<T>(Future<T> Function() action) {
    if (!_readStateLive) {
      return Future.error(StateError('read-state owner is closing'));
    }
    final result = Future<T>.sync(action);
    late final Future<void> settled;
    settled = result
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() => _readOperations.remove(settled));
    _readOperations.add(settled);
    return result;
  }

  Future<T> _withShownState<T>(
    String conversation,
    Future<T> Function() action,
  ) => _ownReadState(() {
    final previous = _shownTails[conversation] ?? Future<void>.value();
    final result = previous.then((_) {
      if (!_readStateLive) throw StateError('read-state owner is closing');
      return action();
    });
    late final Future<void> tail;
    tail = result
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_shownTails[conversation], tail)) {
            _shownTails.remove(conversation);
          }
        });
    _shownTails[conversation] = tail;
    return result;
  });

  Future<void> closeReadState() {
    _readStateClosed = true;
    return _readStateClosing ??= Future.wait(
      _readOperations.toList(),
    ).then((_) => _shownClock.clear());
  }

  static const _kFoldersKey = 'chat_folders';

  Future<void> setContactName(NodeId peer, String? name) async {
    final trimmed = name?.trim();
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(
        name: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      ),
    );
  }

  Future<void> setContactMutedUntil(
    NodeId peer,
    DateTime? until, {
    NotificationMuteMode mode = NotificationMuteMode.none,
  }) async {
    // This is an explicit local selection (including a reselection of the
    // same calendar date). Anchor it before any asynchronous storage wait.
    final evidence = _owner._notificationClock.capture(until, mode);
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(
        mutedUntil: until,
        notificationMuteMode: mode,
        localMuteDeadline: evidence,
      ),
    );
  }

  Future<void> setContactArchived(NodeId peer, bool archived) async {
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(archived: archived),
    );
  }

  Future<void> setContactAllowPeerDelete(NodeId peer, bool allow) async {
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(allowPeerDelete: allow),
    );
  }

  /// Whose request to EMPTY this conversation this device will honour.
  ///
  /// Distinct from [setContactAllowPeerDelete], which keeps its own job of
  /// gating a single-message unsend — "ask me" is a sensible answer to "erase
  /// this whole conversation" and an unbearable one to "take back this
  /// message", where it would mean a prompt per message.
  Future<void> setContactClearPolicy(
    NodeId peer,
    ClearRequestPolicy policy,
  ) async {
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(clearPolicy: policy),
    );
  }

  Future<void> setContactP2POverride(
    NodeId peer,
    ContactP2POverride value,
  ) async {
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(p2pOverride: value),
      mirror: false,
    );
  }

  Future<void> setContactPinned(NodeId peer, bool pinned) async {
    await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(pinned: pinned),
    );
  }

  Future<void> setContactRetention(NodeId peer, int? days) async {
    final window = (days == null || days <= 0) ? null : days;
    final updated = await _owner._updateContactPrefs(
      peer,
      (current) => current.copyWith(retentionDays: window),
    );
    if (updated != null && window != null && !_owner._disposed) {
      await _owner._storage.pruneConversation(peer, window);
      _owner._signal();
    }
  }

  /// Read the conversation's shared disappearing-message setting.
  Future<DisappearingSetting> disappearingOf(NodeId peer) async {
    return DisappearingSetting.fromContact(
      await _owner._storage.getContact(peer),
    );
  }

  /// Choose a disappearing window for this conversation and tell the peer.
  ///
  /// `seconds == null` (or <= 0) turns it off. The order matters: the setting
  /// is persisted and applied HERE first, and only then announced. A send that
  /// fails must still leave this device honouring what its owner asked for —
  /// the peer's copy catches up on the next announcement, but a person who
  /// asked for 30 seconds and got "the network was down" would have neither.
  Future<void> setContactDisappearing(NodeId peer, int? seconds) =>
      _setHalf(peer, ttl: (seconds,), hideAfterRead: null);

  /// Choose the READ-clock window: how long a message stays on screen after
  /// this device first showed it. Announced the same way and by the same
  /// frame, because the two windows are one setting with one stamp.
  Future<void> setContactHideAfterRead(NodeId peer, int? seconds) =>
      _setHalf(peer, ttl: null, hideAfterRead: (seconds,));

  /// One writer for both halves.
  ///
  /// A record passed as `(value,)` is being CHANGED (to `value`, which may be
  /// null for off); a plain `null` means "leave this half alone". Written as
  /// one method because two independent setters each building a whole
  /// [DisappearingSetting] would each have to remember to carry the other half
  /// — and the one that forgot would silently clear a window its owner set,
  /// then announce the erasure to the peer as a fresh decision.
  Future<void> _setHalf(
    NodeId peer, {
    required (int?,)? ttl,
    required (int?,)? hideAfterRead,
  }) async {
    if (_owner._disposed) throw StateError('messaging service is closed');
    int? clamp(int? seconds) => (seconds == null || seconds <= 0)
        ? null
        : seconds.clamp(1, kDisappearingMaxSeconds);
    final selfHex = await _owner._selfHex();
    final updated = await _owner._updateContactPrefs(peer, (current) {
      final now = _owner._now().millisecondsSinceEpoch;
      // Two local edits, including the other half, need different revisions
      // even in one clock tick; otherwise the peer keeps its first tie.
      final stamp = now > current.disappearingSetAtMs
          ? now
          : current.disappearingSetAtMs + 1;
      return _withDisappearing(
        current,
        DisappearingSetting(
          ttlSeconds: ttl == null
              ? current.disappearingTtlSeconds
              : clamp(ttl.$1),
          hideAfterReadSeconds: hideAfterRead == null
              ? current.hideAfterReadSeconds
              : clamp(hideAfterRead.$1),
          setAtMs: stamp,
          setBy: selfHex,
        ),
      );
    });
    if (updated == null) return;
    final setting = _settingOf(updated);
    await _finishDisappearing(peer, setting, incoming: false);
    if (!_owner._disposed) await _announceDisappearing(peer, setting);
  }

  static DisappearingSetting _settingOf(Contact current) => DisappearingSetting(
    ttlSeconds: current.disappearingTtlSeconds,
    setAtMs: current.disappearingSetAtMs,
    setBy: current.disappearingSetBy,
    hideAfterReadSeconds: current.hideAfterReadSeconds,
  );

  static Contact _withDisappearing(
    Contact current,
    DisappearingSetting setting,
  ) => current.copyWith(
    disappearingTtlSeconds: setting.ttlSeconds,
    disappearingSetAtMs: setting.setAtMs,
    disappearingSetBy: setting.setBy,
    hideAfterReadSeconds: setting.hideAfterReadSeconds,
  );

  /// Check the winner INSIDE the same turn that writes the current contact.
  Future<bool> adoptDisappearing(
    NodeId peer,
    DisappearingSetting incoming,
  ) async {
    final updated = await _owner._updateContactPrefs(
      peer,
      (current) =>
          identical(
            DisappearingSetting.winner(_settingOf(current), incoming),
            incoming,
          )
          ? _withDisappearing(current, incoming)
          : null,
    );
    if (updated == null) return false;
    await _finishDisappearing(peer, _settingOf(updated), incoming: true);
    return true;
  }

  Future<void> _finishDisappearing(
    NodeId peer,
    DisappearingSetting setting, {
    required bool incoming,
  }) async {
    if (_owner._disposed) return;
    await _writeDisappearingMarker(peer, setting, incoming: incoming);
    if (!_owner._disposed) await sweepDisappearing(peer);
  }

  Future<void> _writeDisappearingMarker(
    NodeId peer,
    DisappearingSetting setting, {
    required bool incoming,
  }) async {
    // Deterministic id — the stamp and the setter, nothing per-delivery in it.
    // That is the WHOLE dedup: the event log folds by message id, so a
    // re-delivered announcement lands on the same row, and a row the owner
    // deleted stays deleted because its tombstone is keyed the same way.
    //
    // Deliberately no belt-and-braces "have I seen this id" read in front of
    // it. Two guards used to sit here and neither could be told apart from the
    // fold by any test — code a break-check cannot make fail is code that
    // silently stops being true. The tests pin the two observable properties
    // instead (a replay adds no second notice; a replay resurrects no deleted
    // one), and those go red if the fold ever changes.
    //
    // The chat-deleted marker cannot do this: its id embeds the frame id, so a
    // redelivery genuinely does mint a second row and genuinely does need a
    // guard.
    final id = 'sys:disap:${setting.setAtMs}:${setting.setBy}';
    await _owner._store(
      peer,
      incoming ? MessageDirection.incoming : MessageDirection.outgoing,
      _disappearingMarkerBody(setting),
      MessageStatus.delivered,
      id: id,
      timestamp: DateTime.fromMillisecondsSinceEpoch(setting.setAtMs),
      selfAuthored: true,
    );
  }

  /// The stored body for a policy marker.
  ///
  /// The read-window is appended only when there IS one, so a marker without it
  /// stays byte-identical to what earlier builds wrote. Carrying it at all is
  /// the point: a setting of "hide after reading, no post-time window" used to
  /// store `…:0` and render as "Disappearing messages turned off".
  static String _disappearingMarkerBody(DisappearingSetting setting) {
    final ttl = setting.ttlSeconds ?? 0;
    final read = setting.hideAfterReadSeconds;
    return read != null && read > 0
        ? '$kDisappearingMarkerPrefix$ttl:r$read'
        : '$kDisappearingMarkerPrefix$ttl';
  }

  Future<void> _announceDisappearing(
    NodeId peer,
    DisappearingSetting setting,
  ) async {
    final selfHex = await _owner._selfHex();
    if (peer.hex == selfHex) return;
    final contact = await _owner._storage.getContact(peer);
    if (contact == null || contact.status != ContactStatus.accepted) return;
    // Durable, like `clearConversation` beside it and for the same reason:
    // this is a control frame whose loss is silent, and the loss is the whole
    // conversation going on NOT disappearing at the other end while the switch
    // here says it is.
    //
    // The live send used to sit in a catch whose comment read "the durable copy
    // below still carries it". Below was `_maybeStash` — a mailbox DEPOSIT, not
    // an outbox entry. A deposit fails too (a peer whose mailbox is
    // unresolvable, a relay that is down), its catch swallowed that as well,
    // and nothing retried: both channels could be unavailable for a moment and
    // the policy simply never left this device.
    //
    // The frame id binds the recipient AND revision rather than a fresh uuid.
    // Concurrent devices can share identity/clock but choose different values;
    // bind those values too, so one policy ACK cannot retire the other.
    // Two contacts can be edited in one tick by the same author, while the
    // durable outbox is keyed by frame id across all recipients. Re-announcing the
    // same policy — a reconnect, a second device applying it — then reuses the
    // row instead of queueing another frame for a fact already queued, and the
    // receiver's dedup recognises it as the same announcement.
    await _owner.sendDurable(
      peer,
      'disap:${peer.hex}:${setting.setAtMs}:${setting.setBy}:${setting.ttlSeconds ?? 0}:${setting.hideAfterReadSeconds ?? 0}',
      WireEnvelope(
        WireKind.disappearingSet,
        jsonEncode(setting.toWireJson()),
        sentAtMs: setting.setAtMs,
      ),
    );
  }

  /// Delete everything in this conversation that has outlived the window.
  ///
  /// Cheap and idempotent by design, so it can be called on chat open, after
  /// an inbound message, and on a timer without anyone having to reason about
  /// which of those already ran.
  Future<int> sweepDisappearing(NodeId peer) async {
    try {
      final setting = await disappearingOf(peer);
      final cutoff = setting.cutoffAt(_owner._now());
      if (cutoff == null) return 0;
      final pruned = await _owner._storage.pruneConversationBefore(
        peer,
        // Storage's generic retention primitive is strictly BEFORE. TTL is
        // inclusive at post+window; keep the following microsecond intact.
        cutoff.add(const Duration(microseconds: 1)),
      );
      if (pruned > 0) _owner._signal();
      return pruned;
    } catch (_) {
      // Best-effort, like [pruneConversation]: a locked store means the sweep
      // happens on the next call, not that the caller fails.
      return 0;
    }
  }

  Future<void> pruneConversation(NodeId peer) async {
    try {
      final c = await _owner._storage.getContact(peer);
      final days = c?.retentionDays;
      if (days == null || days <= 0) return;
      final pruned = await _owner._storage.pruneConversation(peer, days);
      if (pruned > 0) _owner._signal();
    } catch (_) {
      // Best-effort on open (like markRead): storage locked/unavailable → skip.
    }
  }

  Future<void> deleteConversation(
    NodeId peer, {
    bool notifyPeer = false,
  }) async {
    if (notifyPeer) await _sendChatDeletedFarewell(peer);
    // MY OTHER DEVICES KEEP THE WHOLE CHAT OTHERWISE.
    //
    // The same sentence [clearConversation] finishes, for the stronger action:
    // deleting a chat emptied it here and at the peer and left it untouched on
    // the person's other device — so the strongest thing they can do to a
    // conversation still left it readable on a device they also own.
    //
    // The HISTORY travels, the CONTACT does not. Emptying is recoverable in the
    // sense that matters (the contact is still there to write to), while
    // removing a contact on every device from one tap is not — the peer would
    // have to be added again, and nothing undoes it. So a sibling ends up with
    // the conversation emptied and the contact intact, which is a deliberate
    // difference from this device and not an omission.
    //
    // BEFORE the removal, so the clear row this appends does not land in a
    // conversation that has just been tombstoned. Not for the watermark's sake:
    // that comes from the conversation's SYNC high-water, which the removal
    // leaves alone — checked by moving this call after the removal and watching
    // the guard below pass, so the ordering is a tidiness rule and the tests do
    // not pretend to prove more.
    await _tellMyDevicesToEmpty(peer);
    await _owner._contacts._withConsentWrite(peer, () async {
      final consent = _owner._realtimeControl;
      final epoch = consent._consentEpoch(peer);
      // The old greeting must not remain queued after the contact is gone.
      // Revoking this consent also invalidates cleanup started by an accept.
      await _owner._outbox.retireRequests(
        peer,
        isCurrent: () => consent._consentCurrent(peer, epoch),
      );
      await _owner._storage.removeConversation(peer);
    });
    await _owner._contacts.discardHeld(peer);
    // The chat is gone; its ratchet must go with it. AFTER the farewell, which
    // is itself a send and would re-open a session we were about to drop.
    //
    // Both devices of a two-device contact go, and that is exactly why the key
    // is flat: everything with this node id in its middle 32 bytes belongs to
    // this chat, and no side table is needed to say so. Irreversible by
    // construction — nothing public rebuilds a chain — which is right for a
    // deletion and wrong for anything else.
    await _owner._forgetRatchetWith(peer, 'chat deleted');
    _owner._mailboxDelivery.clearPeerBackoff(peer.hex);
    await _removeFromAllFolders(peer.hex);
    _owner._signal();
  }

  /// Tell my own devices to empty this conversation, as a clear would.
  ///
  /// Deliberately the clear event and not a delete of its own: emptying is
  /// exactly the half of a delete that is safe to hand another device, the
  /// applier for it is already written and measured, and the watermark is what
  /// stops a mirror of a message from BEFORE the delete reappearing on a device
  /// running minutes behind — which on a device group is the ordinary case.
  ///
  /// Best-effort by construction. A person asked for this chat to go, and a
  /// device-group hiccup must not be what stands between them and that; the
  /// refusal names itself so it is not read as success.
  Future<void> _tellMyDevicesToEmpty(NodeId peer) async {
    try {
      final selfHex = await _owner._selfHex();
      if (peer.hex == selfHex) return;
      final ev = await _owner._storage.emitClearConversation(peer, selfHex);
      _owner._deviceMirror.onConversationCleared?.call(
        peer,
        ev.author,
        ev.seq,
        ev.watermark,
        ev.atMs,
      );
    } catch (caught) {
      devLog(
        () =>
            'xVeil[chat]: deleting ${peer.short} — my other devices were NOT '
            'told to empty it: $caught',
      );
    }
  }

  Future<void> _sendChatDeletedFarewell(NodeId peer) async {
    final selfHex = await _owner._selfHex();
    if (peer.hex == selfHex) return;
    final contact = await _owner._storage.getContact(peer);
    if (contact == null || contact.status != ContactStatus.accepted) return;
    final fid = 'chatdel:${_uuid.v4()}';
    final wire = WireEnvelope(
      WireKind.chatDeleted,
      '',
      sentAtMs: _owner._now().millisecondsSinceEpoch,
    ).withFrameId(fid).encode();
    try {
      await _owner._send(peer, wire);
    } catch (_) {
      // Best-effort farewell; the local deletion is already complete.
    }
  }

  Future<List<ChatFolder>> _readFolders() async =>
      ChatFolder.decodeList(await _owner._storage.getSetting(_kFoldersKey));

  Future<List<ChatFolder>> loadFolders() async {
    try {
      return await _readFolders();
    } catch (_) {
      return const [];
    }
  }

  // A replacement messaging service can use the same storage while the
  // retiring service is still finishing a write.
  static final _folderWrites = Expando<Future<void>>();
  Future<void>? _folderWrite;

  Future<void>? get pendingFolderWrites => _folderWrite;

  Future<T> _withFolderWrite<T>(Future<T> Function() write) async {
    if (_owner._disposed) throw StateError('chat folder owner is closing');
    final storage = _owner._storage;
    final previous = _folderWrites[storage];
    final done = Completer<void>();
    _folderWrites[storage] = _folderWrite = done.future;
    try {
      await previous;
      return await write();
    } finally {
      done.complete();
      if (identical(_folderWrite, done.future)) _folderWrite = null;
      if (identical(_folderWrites[storage], done.future)) {
        _folderWrites[storage] = null;
      }
    }
  }

  Future<T> _editFolders<T>(Future<T> Function(List<ChatFolder>) edit) =>
      _withFolderWrite(() async {
        // A read failure must never become the starting point for a rewrite.
        return edit(await _readFolders());
      });

  Future<void> _saveFolders(List<ChatFolder> folders) async {
    await _owner._storage.putSetting(
      _kFoldersKey,
      ChatFolder.encodeList(folders),
    );
    _owner._signal();
  }

  Future<ChatFolder> createFolder(
    String name, {
    List<String> members = const [],
  }) {
    final folder = ChatFolder(
      id: _uuid.v4(),
      name: name.trim(),
      memberHexes: List.of(members),
    );
    return _editFolders((folders) async {
      await _saveFolders([...folders, folder]);
      return folder;
    });
  }

  Future<void> renameFolder(String folderId, String name) => _editFolders(
    (folders) => _saveFolders([
      for (final f in folders)
        if (f.id == folderId) f.copyWith(name: name.trim()) else f,
    ]),
  );

  Future<void> deleteFolder(String folderId) => _editFolders(
    (folders) => _saveFolders(folders.where((f) => f.id != folderId).toList()),
  );

  Future<void> setFolderMembership(
    String folderId,
    String peerHex,
    bool member,
  ) => _editFolders(
    (folders) => _saveFolders([
      for (final f in folders)
        if (f.id != folderId)
          f
        else
          f.copyWith(
            memberHexes: member
                ? (f.contains(peerHex)
                      ? f.memberHexes
                      : [...f.memberHexes, peerHex])
                : f.memberHexes.where((h) => h != peerHex).toList(),
          ),
    ]),
  );

  Future<void> _removeFromAllFolders(String peerHex) =>
      _withFolderWrite(() async {
        // Chat deletion already committed. A read failure skips this cleanup
        // without rewriting the folder list.
        final folders = await loadFolders();
        if (!folders.any((f) => f.contains(peerHex))) return;
        await _saveFolders([
          for (final f in folders)
            f.copyWith(
              memberHexes: f.memberHexes.where((h) => h != peerHex).toList(),
            ),
        ]);
      });

  /// Empty a conversation here, at the peer, and on my other devices.
  ///
  /// The last of those was missing until 2026-09-21, which is not an oversight
  /// so much as a sentence nobody came back to: the storage comment on
  /// `emitClearConversation` says the watermark is what brings another device —
  /// "the peer, or, once multi-device lands, the author's own" — to the same
  /// emptied state, and the wire handler for a peer's clear says the same. The
  /// epic landed; this call still spoke only to the peer, so a person who
  /// cleared a chat found it whole on their other device.
  Future<void> clearConversation(NodeId peer) async {
    final selfHex = await _owner._selfHex();
    final ev = await _owner._storage.emitClearConversation(peer, selfHex);
    await _owner._contacts.discardHeld(peer);
    await _owner.sendDurable(
      peer,
      'clear:${peer.hex}:${ev.seq}',
      WireEnvelope.clear(jsonEncode(ev.watermark), seq: ev.seq),
    );
    _owner._deviceMirror.onConversationCleared?.call(
      peer,
      ev.author,
      ev.seq,
      ev.watermark,
      ev.atMs,
    );
    _owner._signal();
  }

  // ── Requests to empty a conversation, waiting for an answer ──────────────
  //
  // Only a chat whose policy is [ClearRequestPolicy.ask] ever records one. The
  // messages stay untouched; the record keeps what is needed to carry the
  // request out later, unchanged, if the person says yes.

  Future<List<PendingClearRequest>> pendingClearRequests() async =>
      decodePendingClearRequests(
        await _owner._storage.getSetting(kPendingClearRequestsKey),
      );

  // The fallback messaging provider can be replaced on the same container.
  static final _clearRequestTails = Expando<Future<void>>();
  Future<void>? _clearRequestTail;

  Future<void>? get pendingClearRequestWrites => _clearRequestTail;

  Future<T> _withClearRequests<T>(Future<T> Function() action) {
    // Direct, group and UI actions update the same stored list.
    if (_owner._disposed) {
      return Future.error(StateError('clear request owner is closing'));
    }
    final storage = _owner._storage;
    final previous = _clearRequestTails[storage] ?? Future<void>.value();
    final result = previous.then((_) => action());
    late final Future<void> tail;
    tail = result.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_clearRequestTail, tail)) _clearRequestTail = null;
      if (identical(_clearRequestTails[storage], tail)) {
        _clearRequestTails[storage] = null;
      }
    });
    _clearRequestTails[storage] = _clearRequestTail = tail;
    return result;
  }

  /// Remember a request nobody has answered yet.
  ///
  /// The watermark is stored ALREADY in this device's names, because the
  /// translation depends on which names the requester used and the record does
  /// not keep those — re-deriving it a day later would be guessing.
  Future<void> rememberClearRequest(PendingClearRequest request) =>
      _withClearRequests(() async {
        final folded = foldPendingClearRequest(
          await pendingClearRequests(),
          request,
        );
        await _owner._storage.putSetting(
          kPendingClearRequestsKey,
          encodePendingClearRequests(folded),
        );
        _owner._signal();
      });

  /// Answer one: [accept] carries it out, otherwise it is simply forgotten.
  ///
  /// Only the exact revision shown to the user may be answered. Rejected or
  /// successfully applied requests are removed locally.
  Future<bool> answerClearRequest(
    PendingClearRequest request, {
    required bool accept,
  }) {
    final watermark = Map.of(request.watermark);
    return _withClearRequests(() async {
      final pending = await pendingClearRequests();
      final held = pending.where((held) => held.key == request.key).firstOrNull;
      if (held == null ||
          held.atMs != request.atMs ||
          held.seq != request.seq ||
          held.watermark.length != watermark.length ||
          watermark.entries.any((e) => held.watermark[e.key] != e.value)) {
        return false;
      }
      if (accept && held.isGroup) {
        final apply = _owner.onGroupClearAccepted;
        if (apply == null) return false;
        await apply(held);
      } else if (accept) {
        await _owner._storage.applyRemoteClear(
          NodeId.fromHex(held.chatHex),
          held.requesterHex,
          held.seq,
          held.watermark,
          selfHex: await _owner._selfHex(),
        );
      }
      await _owner._storage.putSetting(
        kPendingClearRequestsKey,
        encodePendingClearRequests([
          for (final other in pending)
            if (other.key != held.key) other,
        ]),
      );
      _owner._signal();
      return accept;
    });
  }

  Future<void> markRead(String conversationId) async {
    try {
      await _ownReadState(() async {
        await _owner._storage.markRead(conversationId);
        if (!_readStateLive) return;
        _owner._signal();
        final ts = await _owner._storage.readMarker(conversationId);
        if (!_readStateLive) return;
        if (_owner.onConversationReadPositions != null) {
          final positions = await _owner._storage.readPositions(conversationId);
          if (_readStateLive && positions != null && positions.isNotEmpty) {
            _owner.onConversationReadPositions?.call(conversationId, positions);
          }
        }
        if (!_readStateLive) return;
        if (ts > 0) {
          await _recordShown(conversationId, ts);
          if (_readStateLive) {
            _owner.onConversationRead?.call(conversationId, ts);
          }
        }
      });
    } catch (_) {
      // storage locked / unavailable — skip the badge clear.
    }
  }

  // ── What this device has SHOWN, and when.
  //
  // The read-after window needs a per-message answer to "when did I first see
  // this", and the obvious shape — a stamp per message id — is the wrong one.
  // It grows for the life of the conversation, while the thing it describes is
  // interesting for minutes; and once an entry is dropped the message it
  // covered would reappear, because "no stamp" reads as "never shown".
  //
  // What is stored instead is the SHOWING: "at wall-clock `atMs` this device
  // had shown everything posted up to `throughTs`". That is one entry per
  // visit to the chat, and the moment its window has passed it collapses into
  // a single watermark — every message at or below `throughTs` is hidden from
  // then on, forever, with one integer holding the fact.
  //
  // The monotone quantity it rides on already existed: the read marker, which
  // `markRead` advances to the newest message in the conversation. This just
  // records WHEN each advance happened.

  static const _kShownPrefix = 'disap.shown.v1:';

  /// Entries kept before the oldest two are merged. A merge keeps the larger
  /// coverage and the earlier moment, so it can only hide slightly SOONER than
  /// the truth — never later, and never resurrect anything.
  static const _kShownMaxEntries = 64;

  String _shownKey(String conversationId) => '$_kShownPrefix$conversationId';

  Future<void> _recordShown(String conversationId, int throughTs) =>
      _withShownState(
        conversationId,
        () => _recordShownNow(conversationId, throughTs),
      );

  Future<void> _recordShownNow(String conversationId, int throughTs) async {
    final nowMs = _owner._now().millisecondsSinceEpoch;
    final elapsed = _owner._retryNow().millisecondsSinceEpoch;
    // A message's timestamp is its SENDER's clock, and the read marker rises
    // to the newest one. Left uncapped, a peer dating a message to the year
    // 3000 would push one showing event over the whole conversation and hide
    // all of it once the window passed. Coverage therefore stops at our own
    // now: a message claiming the future is not something we have shown, and
    // it stays visible rather than taking the history with it.
    final covered = throughTs < nowMs ? throughTs : nowMs;
    if (covered <= 0) return;
    final state = await _loadShown(conversationId);
    if (!_readStateLive) return;
    final starts = _shownClock.observe(
      conversationId, state.entries, wallMs: nowMs, elapsedMs: elapsed,
    );
    if (covered <= state.watermark) return;
    final entries = [...state.entries];
    // First showing wins: an entry that already covers this much keeps its own
    // earlier moment rather than being refreshed by re-opening the chat.
    if (entries.isNotEmpty && entries.last.$1 >= covered) return;
    final nextStarts = Map.of(starts);
    LocalShowingClock.append(
      entries, nextStarts, (covered, nowMs),
      elapsedMs: elapsed, cap: _kShownMaxEntries,
    );
    await _saveShown(conversationId, state.watermark, entries);
    if (_readStateLive) _shownClock.replace(conversationId, nextStarts);
  }

  /// Messages posted at or before this instant are hidden on this device by
  /// the read-after window. Zero when the window is off or nothing qualifies.
  ///
  /// Folds and PERSISTS the collapse as a side effect, which is what keeps the
  /// entry list short without a separate maintenance pass.
  Future<int> hiddenThroughTs(NodeId peer) async {
    try {
      return await _ownReadState(() => _hiddenThroughTs(peer));
    } catch (_) {
      // Best-effort, like [markRead] and [sweepDisappearing] beside it. This
      // runs on the chat's fifteen-second timer, which keeps firing while a
      // screen tears down and the container closes under it; a locked store
      // must mean "ask again next tick", not an exception out of a timer.
      // Hiding nothing is also the direction that cannot lose a message.
      return 0;
    }
  }

  Future<int> _hiddenThroughTs(NodeId peer) async {
    final setting = await disappearingOf(peer);
    return _hiddenThroughTsForSetting(peer, setting);
  }

  Future<int> _hiddenThroughTsForSetting(
    NodeId peer,
    DisappearingSetting setting,
  ) async {
    final window = setting.hideWindow;
    if (window == null) return 0;
    final conversationId = peer.hex;
    return _withShownState(conversationId, () async {
      final state = await _loadShown(conversationId);
      if (!_readStateLive) return 0;
      final elapsed = _owner._retryNow().millisecondsSinceEpoch;
      final starts = _shownClock.observe(
        conversationId, state.entries,
        wallMs: _owner._now().millisecondsSinceEpoch, elapsedMs: elapsed,
      );
      var watermark = state.watermark;
      final live = <(int, int)>[];
      for (final entry in state.entries) {
        if (elapsed - starts[entry]! >= window.inMilliseconds) {
          if (entry.$1 > watermark) watermark = entry.$1;
        } else {
          live.add(entry);
        }
      }
      if (watermark != state.watermark || live.length != state.entries.length) {
        await _saveShown(conversationId, watermark, live);
        if (_readStateLive) {
          _shownClock.replace(conversationId, {
            for (final entry in live) entry: starts[entry]!,
          });
        }
      }
      return _readStateLive ? watermark : 0;
    });
  }

  Future<({int watermark, List<(int, int)> entries})> _loadShown(
    String conversationId,
  ) async {
    try {
      final raw = await _owner._storage.getSetting(_shownKey(conversationId));
      if (raw == null || raw.isEmpty) {
        return (watermark: 0, entries: const <(int, int)>[]);
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return (watermark: 0, entries: const <(int, int)>[]);
      final entries = <(int, int)>[];
      for (final row in (decoded['e'] as List? ?? const [])) {
        if (row is List && row.length == 2 && row[0] is int && row[1] is int) {
          entries.add((row[0] as int, row[1] as int));
        }
      }
      return (watermark: decoded['w'] as int? ?? 0, entries: entries);
    } catch (_) {
      // A corrupt record must not hide a conversation, nor reveal one that is
      // already hidden by the post-time window. Starting over means the read
      // clock restarts, which is the visible-for-longer direction.
      return (watermark: 0, entries: const <(int, int)>[]);
    }
  }

  Future<void> _saveShown(
    String conversationId,
    int watermark,
    List<(int, int)> entries,
  ) async {
    if (!_readStateLive) return;
    await _owner._storage.putSetting(
      _shownKey(conversationId),
      jsonEncode({
        'w': watermark,
        'e': [
          for (final e in entries) [e.$1, e.$2],
        ],
      }),
    );
  }

  Future<void> applyMirroredReadPosition(
    String conversationId, String author, int seq,
  ) => _ownReadState(() async {
    if (!_readStateLive) throw const DeviceSyncApplyDeferred();
    await _owner._storage.setReadPosition(conversationId, author, seq);
    if (!_readStateLive) throw const DeviceSyncApplyDeferred();
    _owner._signal();
  });

  Future<bool> applyMirroredReadMark(String conversationId, int tsMs) async {
    try {
      return await _ownReadState(() async {
        final held = await _owner._storage.readMarker(conversationId);
        if (!_readStateLive || held >= tsMs) return false;
        await _owner._storage.setReadMarker(conversationId, tsMs);
        if (!_readStateLive) return false;
        _owner._signal();
        return true;
      });
    } catch (_) {
      return false;
    }
  }
}
