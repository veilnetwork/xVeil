part of 'messaging_core.dart';

/// The wire kinds whose handling spends an ACCEPTED CONTACT's privileges, and
/// which therefore may not run on a delivery that only CLAIMS to be one (audit
/// X/V-01).
///
/// The list is short on purpose, and it is not "everything contact-gated". A
/// contact gate answers "do I know this name"; this answers "did this delivery
/// come from it", and only the second question is worth refusing a message
/// over. The membership rule is cost of being wrong:
///
/// * it writes a row into that contact's conversation and notifies the user
///   ([WireKind.message], [WireKind.spaceRecommendation], [WireKind.fileMeta] /
///   [WireKind.fileChunk], [WireKind.chatDeleted]) — a stranger would be
///   putting words in a contact's mouth, which is the whole of X/V-01;
/// * it rewrites or erases what that contact already said ([WireKind.edit],
///   [WireKind.del], [WireKind.clear], [WireKind.reaction]) — and [clear] needs
///   no secret at all, just a sequence number, to wipe a whole conversation;
/// * it hands this device addresses it will then dial
///   ([WireKind.p2pEndpoints]).
/// * its receipt is used to establish that a file source has relearned the
///   requester's authenticated device ([WireKind.contentReoffer]). Refuse a
///   merely claimed request before the generic ACK/dedup gate.
///
/// * a sync beacon can redirect missing chat rows to a specific device,
///   return authored messages or advance a stream past a missing row.
///   A revoked device can still present the contact's name.
///
/// Everything else deliberately stays out. Delivery acks, piece
/// requests and chunk plumbing carry no attribution a user ever sees, are bound
/// to ids the honest sender minted, and legitimately arrive over paths that are
/// [SenderProvenance.claimed] BY CONSTRUCTION — the anonymous one-time reply
/// circuit an ack rides is exactly such a path. Refusing them would cost the
/// messenger far more than it would deny an attacker. Group, Space and cloud
/// frames have their own signed membership checks. Call offers are checked
/// separately below; only follow-ups may rely on an existing call capability.
const _contactPrivilegedKinds = <WireKind>{
  WireKind.message,
  WireKind.sync,
  WireKind.voidSeq,
  WireKind.edit,
  WireKind.del,
  WireKind.clear,
  WireKind.reaction,
  WireKind.spaceRecommendation,
  WireKind.chatDeleted,
  WireKind.p2pEndpoints,
  WireKind.fileMeta,
  WireKind.fileChunk,
  WireKind.disappearingSet,
  WireKind.profileAvatar,
  WireKind.contentReoffer,
  WireKind.contentGone,
};

/// Serialized, fail-closed dispatch for authenticated durable wire frames.
///
/// Parsing remains behind the contact/consent and replay gates established by
/// [MessagingService]. Keeping every [WireKind] branch in one module makes the
/// inbound protocol surface auditable without mixing it with send APIs.
extension _MessagingInboundDispatch on MessagingService {
  /// Chat rows dedup on their durable message id, including after a restart.
  /// A separate transport frame id must not retire before that effect either.
  Future<void> _settleStoredPost(
    InboundMessage message,
    String? id,
    String? fid, {
    bool direct = false,
    bool groupCall = false,
    Object? contactEpoch,
  }) async {
    if (id != null) {
      await _ackTo(message, id, direct: direct, storedPost: true);
    }
    if (fid != null && fid != id) {
      await _ackFrame(
        message,
        fid,
        direct: contactEpoch != null && direct,
        callControl: groupCall,
        admitTransport: contactEpoch == null
            ? null
            : () => _realtimeControl._consentCurrent(message.src, contactEpoch),
      );
    }
  }

  Future<void> _queueStoredPostReceipt(
    InboundMessage message,
    String? id,
    String? fid, {
    required bool direct,
    bool groupCall = false,
    required Object? contactEpoch,
  }) {
    // Never retain a large original body, mailbox callback or reassembly lease
    // while its best-effort ACK waits. Only addressing/reply metadata is used.
    final compact = InboundMessage(
      src: message.src,
      srcDevice: message.srcDevice,
      provenance: message.provenance,
      replyId: message.replyId,
      payload: Uint8List(0),
    );
    final bytes = 256 + 6 * ((id?.length ?? 0) + (fid?.length ?? 0));
    // A stalled room member must not delay chat receipts or another device.
    final queue = groupCall ? _roomReceipts : _postReceipts;
    final key = bytes > queue.maxBytes
        ? 'oversized'
        : crypto.sha256
              .convert(
                utf8.encode(
                  jsonEncode([
                    compact.src.hex,
                    compact.srcDevice?.hex,
                    compact.provenance.name,
                    compact.replyId,
                    direct,
                    groupCall,
                    id,
                    fid,
                  ]),
                ),
              )
              .toString();
    final dropped = queue.dropped;
    final done = queue.submit(
      // A fresh re-delivery can qualify under a different contact decision
      // while a receipt from the old decision is still unwinding.
      key: contactEpoch == null ? key : (key, contactEpoch),
      lane: groupCall ? (compact.srcDevice ?? compact.src).hex : '',
      bytes: bytes,
      send: () => _settleStoredPost(
        compact,
        id,
        fid,
        direct: direct,
        groupCall: groupCall,
        contactEpoch: contactEpoch,
      ),
    );
    final count = queue.dropped;
    if (count != dropped && count & (count - 1) == 0) {
      devLog(
        () =>
            'xVeil[recv]: ${groupCall ? 'room' : 'post'} receipt queue refused $count jobs; '
            'sender retries retain recovery',
      );
    }
    return done;
  }

  /// Remember only a completed durable effect (or a permanent policy refusal).
  /// A storage exception or a missing target leaves the sender's frame live.
  Future<void> _settleMutationFrame(
    InboundMessage message,
    String? fid, {
    String? dedupId,
  }) async {
    if (fid == null) return;
    _outbox.remember(message.src.hex, dedupId ?? fid);
    await _ackFrame(message, fid);
  }

  /// Whether this delivery may act with the privileges of the accepted contact
  /// it NAMES — the question [InboundMessage.src] cannot answer, because the
  /// sender is the one who fills it in.
  ///
  /// [SenderProvenance.claimed] is not a synonym for hostile. It is the correct,
  /// expected level for anything relayed and for the whole anonymous meta-E2E
  /// path, so this is asked only where being wrong is expensive — see
  /// [_contactPrivilegedKinds].
  bool _speaksForContact(InboundMessage m, WireKind kind) {
    if (m.provenance.isAuthenticated) return true;
    devLog(
      () =>
          'xVeil[recv]: ${kind.name} from ${m.src.short} DROPPED — the delivery '
          'is unauthenticated (${m.provenance.name}), so the name is a claim, '
          'not a contact',
    );
    return false;
  }

  /// Record that THIS DEVICE refused [m] for a reason no sibling need share,
  /// so whoever carried the frame can decline to destroy the copy the siblings
  /// still need. See [InboundMessage.onDeclined] for the full argument; the
  /// short version is that acking a mailbox blob deletes every replica under
  /// its content id, so the device that dropped the message must not be the one
  /// to ack it.
  ///
  /// Always logged, even when nobody is listening: a drop with no record is not
  /// reviewable, and these particular drops are the ones that cost a message.
  void _declinedLocally(InboundMessage m, String reason) {
    devLog(
      () =>
          'xVeil[recv]: DECLINED LOCALLY from=${m.src.short} — $reason; '
          'the carrier must not delete the copy our other devices need',
    );
    m.onDeclined?.call(reason);
  }

  Future<void> _dispatch(
    InboundMessage m, {
    required bool live,
    bool blockedWhileReassembling = false,
    void Function(Future<void>)? onReceipt,
  }) async {
    Future<void> settlePost(
      InboundMessage message,
      String? id,
      String? fid, {
      bool direct = false,
      Object? contactEpoch,
    }) {
      if (onReceipt == null) {
        return _settleStoredPost(
          message,
          id,
          fid,
          direct: direct,
          contactEpoch: contactEpoch,
        );
      }
      onReceipt(
        _queueStoredPostReceipt(
          message,
          id,
          fid,
          direct: direct,
          contactEpoch: contactEpoch,
        ),
      );
      return Future<void>.value();
    }

    Future<void> settleHandshake(String frameId, Object epoch) {
      // Replaying a committed handshake means its first receipt may have
      // vanished with the one-time reply circuit. Use the regular send path.
      final first = _outbox.remember(m.src.hex, frameId);
      return settlePost(m, null, frameId, direct: !first, contactEpoch: epoch);
    }

    final env = WireEnvelope.decode(m.payload);
    _realtimeControl.recordInbound(env.kind);
    // What actually arrived. `recv: INBOUND` says a frame came and how big it
    // was, and every gate below says why a frame went — but nothing said WHAT
    // it was, so a snapshot that arrives and vanishes cannot be told from an
    // ack that arrives and is meant to.
    devLog(
      () =>
          'xVeil[recv]: ${env.kind.name} from ${m.src.short} '
          'seq=${env.seq} fid=${env.frameId ?? '-'}',
    );
    // ONE bound on a remote sequence number, ahead of every arm that could
    // store one (message, edit, void, clear, recommendation). Out of range the
    // whole frame goes, rather than being pulled into range — see
    // [isAcceptableWireSeq] for why a sequence may not be clamped the way a
    // send-time is. Placed before the durable ack/dedup gate so an unusable
    // frame never occupies a dedup slot either.
    // The three silent returns below are where an inbound frame goes to die
    // without a word, and finding that out cost most of a day: a device-group
    // snapshot was watched ARRIVING six times (`recv: INBOUND`) and then simply
    // ceasing to exist, with every later gate — including the ones that do log
    // — never reached. A drop is a decision; a decision with no record is not
    // reviewable by anyone, least of all the person whose two devices will not
    // link.
    if (!isAcceptableWireSeq(env.seq)) {
      devLog(
        () =>
            'xVeil[recv]: ${env.kind.name} from ${m.src.short} DROPPED — '
            'seq ${env.seq} is outside the acceptable window',
      );
      return;
    }
    // dispose() drains admitted reactions before closing their storage lane.
    // They still need a current contact revision, but do not create a new
    // realtime authorization. New inbound work is refused at lane admission.
    final drainingReaction = env.kind == WireKind.reaction;
    final consent = await _inboundReads.read(
      (
        'contact',
        m.src.hex,
        _realtimeControl._consentEpoch(m.src),
        drainingReaction,
      ),
      () => _realtimeControl._readContactConsent(
        m.src,
        allowDuringDrain: drainingReaction,
      ),
      const Duration(seconds: 2),
      onClosed: () => null,
      rejectIfTimedOut: true,
    );
    if (consent == null ||
        !_realtimeControl._consentRevisionCurrent(m.src, consent.epoch) ||
        (_disposed && !drainingReaction)) {
      _declinedLocally(m, 'contact changed during admission');
      return;
    }
    final existing = consent.contact;
    if (existing?.status == ContactStatus.blocked ||
        (blockedWhileReassembling &&
            existing?.status == ContactStatus.accepted)) {
      if (env.kind == WireKind.callSignal) {
        _realtimeControl.recordCallDecision(
          null,
          _CallSignalDecision.rejectedContact,
        );
      }
      // A MESSAGE from a blocked contact is kept aside up to the payload cap,
      // out of the chat, and acknowledged so its sender stops re-sending it.
      // When it was dropped without an ACK, the sender re-drove it until the
      // block lifted and it simply appeared.
      // The owner's decision (2026-09-27): hold it hidden, and on unblock let
      // the person choose to see it or not.
      if (env.kind == WireKind.message &&
          m.provenance.isAuthenticated &&
          env.id != null) {
        // A whole compatibility copy, user Show/Delete, or an earlier retry
        // may already have settled this ID. A later joined copy must not
        // recreate its held banner or retain discarded text a second time.
        if (await _mirrorStoredMessageIfPresent(m.src, env.id!)) {
          await _ackTo(m, env.id!, direct: true);
          return;
        }
        if (await _storage.isMessageDeleted(m.src.hex, env.id!)) {
          await _mutations.applyIncomingDelete(m.src, env.id!);
          await _ackTo(m, env.id!, direct: true);
          return;
        }
        if (await _storage.isBlockedMessage(m.src.hex, env.id!) ||
            await _contacts.isHeld(m.src, env.id!)) {
          await _ackTo(m, env.id!, direct: true);
          return;
        }
        // Keep an id-local marker even at the 200-message cap. A retry after
        // unblock must neither show a held message before Show nor resurrect
        // one the person discarded. The marker also fills its gap-fill slot.
        await _storage.recordBlockedMessage(
          m.src.hex,
          m.src.hex,
          env.id!,
          env.seq,
        );
        // Fix the refusal durably before storing the optional held body. A
        // file-write fault must not leave an unmarked message whose retry can
        // enter the ordinary chat after unblock.
        bool? held;
        try {
          held = await _contacts.holdWhileBlocked(m.src, env.id!, m.payload);
        } catch (error, stack) {
          errorJournal.record(
            kind: 'held-messages-write',
            error: error,
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
          devLog(
            () =>
                'xVeil[recv]: blocked message could not be held '
                '(${error.runtimeType})',
          );
        }
        // Acked as a message is — by its id, not a frame id (it has none).
        await _ackTo(m, env.id!, direct: true);
        if (held case final bool retained) {
          devLog(
            () => retained
                ? 'xVeil[recv]: message from blocked ${m.src.short} held aside '
                      '— shown only if the person asks after unblocking'
                : 'xVeil[recv]: message from blocked ${m.src.short} dropped '
                      'at the held-message limit',
          );
        }
        return;
      }
      devLog(
        () =>
            'xVeil[recv]: ${env.kind.name} from ${m.src.short} DROPPED — '
            'the sender is blocked',
      );
      return; // drop blocked
    }
    if (existing?.status == ContactStatus.accepted) {
      _realtimeControl._cacheAccepted(m.src, consent.epoch);
    }

    if (env.kind == WireKind.unknown) {
      if (_browserCalls.hasListener &&
          live &&
          !_anonymous &&
          m.provenance.isAuthenticated &&
          existing?.status == ContactStatus.accepted &&
          _realtimeControl._consentCurrent(m.src, consent.epoch)) {
        final signal = BrowserCallSignal.tryDecode(m.payload);
        if (signal != null) _browserCalls.add((peer: m.src, signal: signal));
      }
      return;
    }

    if (env.kind == WireKind.deviceLinkFreshness) {
      final pairing = _devicePairingOverlay;
      if (live && env.frameId == null && pairing != null) {
        unawaited(pairing.receive(env.body, replyId: m.replyId));
      }
      return;
    }

    // Hearing from a peer is the mailbox backoff's only recovery signal — see
    // [_MessagingMailboxDelivery.notePeerReachable] for why it had none, and why
    // this one is gated on provenance rather than on `m.src` alone.
    if (m.provenance.isAuthenticated) {
      _mailboxDelivery.notePeerReachable(m.src.hex);
      // The same evidence answers a different question: when was this peer last
      // really here. Gated on provenance for the same reason — an unauthenticated
      // `src` is a name the sender wrote, and a device that has been gone for
      // months must not look present because somebody claimed its id.
      unawaited(notePeerSeen(m.src));
      // And the DEVICE the session proved, when it named one. My own devices
      // are listed — and judged for unlinking — by device id, while their
      // frames arrive under our shared identity: recorded under the identity
      // alone, a sibling that talks every day read as never seen.
      _noteAuthenticatedDevice(m);
    }

    // ── X/V-01: the name is not the sender ────────────────────────────────
    // Every gate below reads `m.src` as though it were an identity. It is a
    // NAME the sender wrote, and there is nothing at this layer to check it
    // with: a WireEnvelope carries no signature, no MAC, and no sender field at
    // all. The one piece of evidence is the one veil now hands over with the
    // delivery — decided from the authenticated peer of the session the frame
    // arrived on, never from anything the frame says about itself.
    //
    // So an unauthenticated delivery gets a STRANGER's treatment on the kinds
    // that spend a contact's privileges, which on those kinds is none. That is
    // not a ban on unauthenticated delivery and must never become one: an
    // anonymous message from someone we do not know is a supported thing, and
    // arrives as a `request` on the pre-consent path below, which asks for no
    // evidence because there is no relationship to speak for yet. What stops is
    // a stranger wearing a contact's name.
    //
    // Refusing costs latency, not delivery: every kind in the set is also
    // deposited at our mailbox by its sender, and mail is recovered with its
    // sidecar signature verified — the one attribution this app proves for
    // itself, and the reason [SenderProvenance.signed] can carry a decision.
    //
    // Placed HERE, ahead of the durable ack/dedup gate, and not inside the
    // switch arms. That gate acks the frame and consumes the frameId's dedup
    // slot; a frame refused after it would have retired the slot the honest
    // copy needs, so a forged `del:<id>` would SUPPRESS the real one and this
    // fix would become the denial it exists to prevent.
    if (_contactPrivilegedKinds.contains(env.kind) &&
        !_speaksForContact(m, env.kind)) {
      return;
    }

    // Durable-frame ack + dedup (generic, any kind): a frame sent via
    // [sendDurable] carries a frameId. Ack it so the sender retires it from its
    // outbox, and process it only ONCE — a re-drive (the sender never got our
    // ack, or we restarted) is re-acked but not re-processed. Consent-gated:
    // only accepted peers reach the durable handlers below.
    final fid = env.frameId;
    if (!_replication.acceptsFrameKind(env.kind, fid)) return;
    // A peer may dial us first. Signed traffic can also have arrived
    // through a relay, so check the session table before switching.
    if (live &&
        m.provenance.isAuthenticated &&
        existing?.status == ContactStatus.accepted &&
        _pendingManifestRoutes.containsKey(m.src)) {
      if (m.provenance == SenderProvenance.sessionPeer) {
        _notifyManifestRoute(m.src);
      } else {
        unawaited(_checkManifestRoute(m.src));
      }
    }
    // A live sync beacon can wake a paused download. Receipts, repeated
    // manifests and mailbox deliveries can predate the pause.
    if (live &&
        m.provenance.isAuthenticated &&
        existing?.status == ContactStatus.accepted &&
        env.kind == WireKind.sync) {
      _downloadResume.noteHolderReachable(m.src, device: m.srcDevice);
    }
    final callSignal = env.kind == WireKind.callSignal
        ? CallSignal.tryDecode(env.body)
        : null;
    if (env.kind == WireKind.callSignal) {
      _realtimeControl.recordCallDecision(
        callSignal,
        callSignal == null
            ? _CallSignalDecision.malformed
            : _CallSignalDecision.decoded,
      );
    }
    // Match the realtime lane before acknowledging or remembering this ID.
    // A contact row or an old device's readable ciphertext cannot prove a new
    // call offer. Follow-ups retain the active call's bearer capability.
    if ((callSignal?.type == CallSignalType.offer ||
            callSignal?.isOfferCheckControl == true) &&
        !_speaksForContact(m, env.kind)) {
      _realtimeControl.recordCallDecision(
        callSignal,
        _CallSignalDecision.rejectedProvenance,
      );
      return;
    }
    final activeCallDevice =
        callSignal != null &&
        (acceptsCallDeviceSignal?.call(m.src, callSignal) ?? false);
    if (callSignal != null &&
        !_realtimeControl.admitCallEnding(m, callSignal)) {
      _realtimeControl.recordCallDecision(
        callSignal,
        _CallSignalDecision.rejectedEnding,
      );
      return;
    }
    final deferredPersistenceAck =
        env.kind == WireKind.cloudDocument ||
        env.kind == WireKind.cloudDocumentChunk ||
        env.kind == WireKind.spaceInvite ||
        env.kind == WireKind.spaceInviteDecision ||
        env.kind == WireKind.spaceJoinRequest ||
        env.kind == WireKind.spaceJoinDecision ||
        env.kind == WireKind.spaceModerationAppeal ||
        env.kind == WireKind.spaceModerationAppealDecision ||
        env.kind == WireKind.spaceAbuseReport ||
        env.kind == WireKind.spaceAbuseReportDecision ||
        env.kind == WireKind.edit ||
        env.kind == WireKind.voidSeq ||
        env.kind == WireKind.del ||
        env.kind == WireKind.clear ||
        env.kind == WireKind.reaction ||
        env.kind == WireKind.disappearingSet;
    final deferredGroupCallAck = env.kind == WireKind.groupCallSignal;
    final deferredGroupSnapshotAck =
        env.kind == WireKind.groupEntry || env.kind == WireKind.groupEntryChunk;
    final deferredHandshakeAck =
        existing?.status == ContactStatus.accepted &&
        (env.kind == WireKind.request || env.kind == WireKind.reconnect);
    // Older senders used the same frame ID for concurrent edits at one
    // revision. ACK that wire ID, but deduplicate its actual value locally.
    final persistenceDedupId = env.kind == WireKind.edit && fid != null
        ? '$fid:${messageEditContentHash(env.body, env.customEmoji)}'
        : fid;
    final deferredChatAck =
        env.kind == WireKind.message ||
        env.kind == WireKind.spaceRecommendation ||
        env.kind == WireKind.chatDeleted;
    final skipGenericAck =
        // Endpoint receipts follow the final contact/device check below.
        env.kind == WireKind.p2pEndpoints ||
        env.kind == WireKind.profileAvatar ||
        env.kind == WireKind.deviceHistory ||
        env.kind == WireKind.groupContentReceipt ||
        env.kind == WireKind.groupContentManifest ||
        env.kind == WireKind.spacePublicFeedRequest ||
        env.kind == WireKind.spacePublicFeedChunk ||
        env.kind == WireKind.spacePublicMediaGrantRequest;
    void queueRoomReceipt(String frameId) {
      // The room verifier can yield while the sender is being blocked.
      // Share pending ordinary ACKs with realtime ingress, retaining only
      // addressing metadata while the next live frame is dispatched.
      if (!_realtimeControl._consentCurrent(m.src, consent.epoch)) return;
      final done = _queueStoredPostReceipt(
        m,
        null,
        frameId,
        direct: false,
        groupCall: true,
        contactEpoch: consent.epoch,
      );
      _outbox.remember(m.src.hex, frameId);
      onReceipt?.call(done);
    }

    if (fid != null &&
        deferredGroupCallAck &&
        _outbox.hasSeen(m.src.hex, fid)) {
      // This exact frame passed membership+AEAD+signature once already. A
      // re-drive means our prior ACK was lost; re-ACK without reprocessing.
      queueRoomReceipt(fid);
      return;
    }
    // MY OWN DEVICE acks and dedups like an accepted contact. Without this a
    // sibling's durable frames were processed on EVERY re-drive (no remember)
    // and never acked (no retire at the sender): measured as 124 receipts of
    // the same snapshot chunks per log window while the sender's outbox held
    // them forever and its deposits kept the shared mailbox clogged.
    final ownDeviceSender = await isOwnDevice?.call(m.src) ?? false;
    if (_disposed && !drainingReaction) return;
    if (!ownDeviceSender &&
        (callSignal?.type == CallSignalType.offer ||
            env.kind == WireKind.p2pEndpoints) &&
        !_realtimeControl._consentCurrent(m.src, consent.epoch)) {
      _declinedLocally(m, 'contact changed during control admission');
      return;
    }
    if (fid != null &&
        !skipGenericAck &&
        (existing?.status == ContactStatus.accepted ||
            ownDeviceSender ||
            activeCallDevice)) {
      if (deferredHandshakeAck) {
        // Re-introduction owes a durable acceptance, not just recognition of
        // this wire ID. A failed enqueue must leave the sender able to retry.
        // Reprocess the same ID even after success: its prior response may
        // have been ACKed before the peer lost its local relationship state.
      } else if (deferredGroupSnapshotAck) {
        // Receipt and dedup belong to the completed group write. Partial
        // slices must remain in the sender's outbox across a receiver crash.
      } else if (deferredChatAck) {
        // These branches ACK only after storage AND own-device publication.
        // Retry uses the stored row, so no RAM frame-seen gate is needed.
      } else if (env.kind == WireKind.accept &&
          existing?.status == ContactStatus.accepted) {
        // A repeated acceptance may need another receipt even after restart.
        // Waiting for its reverse route here would block the next inbound
        // message from an already accepted contact.
        if (!_realtimeControl._consentCurrent(m.src, consent.epoch)) {
          _declinedLocally(m, 'contact changed during repeated acceptance');
          return;
        }
        await settleHandshake(fid, consent.epoch);
        return;
      } else if (callSignal != null) {
        // The call consumer admits/deduplicates and ACKs at its synchronous
        // handoff below. An unattached CallService must leave retries live.
      } else if (deferredGroupCallAck) {
        // Authorization is the group frame itself, not ContactStatus. The
        // groupCallSignal switch arm ACKs only after the group layer accepts.
      } else if (env.kind == WireKind.cloudDocument ||
          env.kind == WireKind.cloudDocumentChunk) {
        // A replacement document handler cannot inherit the old store's
        // receipts. The aggregate path never marks individual slices seen.
        if (existing?.status == ContactStatus.accepted &&
            _replication.hasDocumentReceipt(m.src, fid)) {
          await _ackTerminalDocumentFrame(m, fid);
          return;
        }
      } else if (deferredPersistenceAck) {
        if (_outbox.hasSeen(m.src.hex, persistenceDedupId!)) {
          await _ackFrame(m, fid);
          return;
        }
      } else {
        await _ackFrame(m, fid);
        // A CONTENT REQUEST is a read and must be served again on retry.
        // A `creq:` frame id is reused while the download requests chunks from
        // the same holder in the same format, so the outbox holds one row.
        // The second request with that ID used to be dropped here as a
        // duplicate and merely re-acked: a transfer that lost a chunk could
        // never ask again, and the file became permanently undownloadable
        // while both sides reported health.
        //
        // Measured on the four-device stand (2026-09-21): a 40 KB file sent to
        // an identity was served once, 3 of its 10 chunks arrived, and the 43
        // and 32 retries the two devices made were answered with
        // `re-ack … already stashed` instead of bytes. An image behaved
        // identically once its first request had been spent — the sender could
        // still serve it and simply was not asked to.
        //
        // Serving is a READ. Re-serving the same request sends the same bytes
        // to the peer that asked for them, which is the whole point of the
        // retry; nothing is stored, nothing is consumed, and the requester
        // only asks while it is still missing chunks.
        final reprocessSafely =
            env.kind == WireKind.cloudDocumentChunk ||
            env.kind == WireKind.pieceRequest;
        if (!_outbox.remember(m.src.hex, fid) && !reprocessSafely) {
          // A re-drive of a frame this device already took. Ordinary — except
          // when the first take DID NOT achieve what it was for, which is
          // exactly the device-linking case: the snapshot is processed once,
          // the adoption refuses somewhere downstream, and every retry after
          // that is dropped here as a duplicate. Saying so is the difference
          // between "it was already handled" and "it was handled once and did
          // nothing, and it will never be handled again".
          devLog(
            () =>
                'xVeil[recv]: ${env.kind.name} from ${m.src.short} DROPPED — '
                'this exact frame was already processed (re-acked)',
          );
          return; // already processed — re-acked above
        }
      }
    }

    Future<void> receiveContactRequest() async {
      final handled = await _handleRequestOrReconnect(m, env, existing?.status);
      if (handled && deferredHandshakeAck && fid != null) {
        // Use the existing bounded receipt lane, after durable admission.
        // Explicit delivery callers join it; the serialized inbox does not.
        await settleHandshake(fid, consent.epoch);
      }
    }

    switch (env.kind) {
      case WireKind.request:
        await receiveContactRequest();
      case WireKind.accept:
        // Only honour an accept for a request we actually sent.
        if (existing?.hasOutgoingRequest == true) {
          final changed = await _contacts.acceptOutgoingRequest(
            m.src,
            consent.epoch,
            env.contactRequestId,
          );
          // A concurrent local/mirrored accept needs its receipt too. Ensure
          // the relationship is still accepted after durable queue cleanup.
          final epoch = await _realtimeControl._acceptedContactEpoch(m.src);
          bool isCurrent() => _realtimeControl._consentCurrent(m.src, epoch);
          if (epoch == null || !isCurrent()) {
            _declinedLocally(m, 'contact changed during acceptance');
            return;
          }
          if (changed) unawaited(_shareAvatarAfterAcceptance(m.src));
          // The durable-frame gate above only acks ACCEPTED senders — but an
          // accept is the very frame that CREATES that state, so the honoured
          // accept is acked here instead: the accepting side retires it from
          // its outbox. Later duplicates use the accepted-sender path above.
          if (fid != null && isCurrent()) {
            await settleHandshake(fid, epoch);
          }
        } else {
          // Pending outgoing intent can live on the requesting device only.
          // Its sibling must not delete the shared mailbox copy by ignoring it.
          if (existing?.status != ContactStatus.accepted) {
            _declinedLocally(m, 'no outgoing contact request on this device');
          }
          return;
        }
      case WireKind.message:
        // Consent gate: only deliver from accepted peers; drop the rest.
        if (existing?.status != ContactStatus.accepted) {
          // Tell the carrier the refusal was OURS, not the identity's. This
          // device does not (yet) know the sender; a sibling may already have
          // accepted them, and the copy at the relay is the only one that
          // sibling can still get. Without this, the mailbox drain acked the
          // blob and the relay dropped every replica under that content id —
          // measured live as a message that reached NEITHER device (F54).
          _declinedLocally(
            m,
            'sender not accepted on this device '
            '(status=${existing?.status.name ?? "no contact row"})',
          );
          return;
        }
        final id = env.id ?? fid;
        if (isServiceEchoBody(env.body)) {
          if (id != null) await settlePost(m, id, fid, direct: true);
          return;
        }
        // The durable recommendation marker is reserved for the typed wire
        // kind. Refuse it on the ordinary text path so callers cannot bypass
        // campaign consent, rate limits and capability validation via sendText.
        if (isSpaceRecommendationMessageBody(env.body)) {
          if (id != null) await settlePost(m, id, fid, direct: true);
          return;
        }
        // [timeline] inbound receipt: id + whether it carried a reply path. id +
        // replyId only (no body) — lets us separate receive-latency from the ACK
        // round-trip when reading a session's logs.
        devLog(
          () =>
              'xVeil[timeline]: recv id=$id replyId=${m.replyId} '
              't=${DateTime.now().millisecondsSinceEpoch}',
        );
        if (await _inboundExpiry.post(m.src, id, _wireSentAt(env), env.seq)) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        if (id != null &&
            await _mutations.applyDeleteBeforePost(m.src, id, env.seq)) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        // Dedup re-sent messages (the sender's local outbox re-sends un-acked
        // ones): finish any failed own-device publication before re-ACKing.
        if (id != null && await _mirrorStoredMessageIfPresent(m.src, id)) {
          devLog(
            () =>
                'xVeil[recv]: message $id from ${m.src.short} DROPPED — already '
                'stored (re-send); acked so the sender stops',
          );
          await settlePost(m, id, fid, direct: true);
          return;
        }
        // Deniability: if we DELETED this message, a re-delivery must NOT
        // resurrect it. Re-ack so the sender stops re-sending, then drop.
        if (id != null && await _storage.isMessageDeleted(m.src.hex, id)) {
          // A previous delivery may have committed the tombstone but failed
          // its scrub or own-device journal write. Finish before re-ACKing.
          await _mutations.applyIncomingDelete(m.src, id);
          final seq = env.seq;
          if (seq != null) {
            // A sibling may have erased this id before its position was known.
            await _storage.applyRemoteVoid(m.src.hex, m.src.hex, seq);
          }
          // Both of these answer the sender and keep nothing, which is exactly
          // what "delivered, but the chat stayed empty" looks like from the
          // outside. Reported by the user after clearing history: everything
          // the peer sent afterwards was acked and never appeared.
          devLog(
            () =>
                'xVeil[recv]: message $id from ${m.src.short} DROPPED — marked '
                'deleted here; acked so the sender stops',
          );
          await settlePost(m, id, fid, direct: true);
          return;
        }
        if (id != null &&
            !_contacts.isReleasingHeld(m.src, id) &&
            (await _storage.isBlockedMessage(m.src.hex, id) ||
                await _contacts.isHeld(m.src, id))) {
          // A sender can retry after unblock because its earlier ack was lost.
          // That retry is not the person's choice to Show, even if the held
          // copy was later discarded or the 200-message cap dropped it.
          await settlePost(m, id, fid, direct: true);
          return;
        }
        // The peer's edit/delete of this message may have DRAINED FIRST (mailbox
        // blobs are unordered): when they sent then edited/unsent it while we
        // were offline, both deposits arrive on reconnect in arbitrary order.
        final pending = id == null
            ? null
            : _mutations.takePending(m.src, id, retain: true);
        // A device-journal delete can have arrived during the reads above.
        if (pending?.isDelete == true) {
          if (!await _mutations.applyDeleteBeforePost(m.src, id!, env.seq)) {
            throw StateError('Pending delete changed before admission');
          }
          await settlePost(m, id, fid, direct: true);
          return;
        }
        if (pending != null) _mutations.takePending(m.src, id!);
        // Apply a buffered edit by storing the edited body directly, so the
        // latest text shows on first paint (no flash of the superseded text, and
        // the original body never hits the container — nothing to scrub).
        final body = pending?.body ?? env.body;
        final stored = await _store(
          m.src,
          MessageDirection.incoming,
          body,
          MessageStatus.delivered,
          id: id,
          timestamp: _wireSentAt(env),
          claimedSentAtMs: env.sentAtMs,
          replyToId: env.replyTo,
          forwardedFrom: env.forwardedFrom,
          customEmoji: pending == null ? env.customEmoji : pending.customEmoji,
          // Fold under the SENDER's seq (R4) so the (author, seq) is identical on
          // both devices — the basis for gap detection. Null from an older sender
          // → storage allocates locally (no cross-device convergence for them).
          seq: env.seq,
        );
        if (stored == null) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        if (live && m.provenance.isAuthenticated) {
          _downloadResume.noteHolderReachable(
            m.src,
            device: m.srcDevice,
            advanceRetry: true,
          );
        }
        if (id != null && pending?.body != null && pending?.seq != null) {
          await _storage.editMessage(
            m.src.hex,
            id,
            body,
            seq: pending!.seq,
            customEmoji: pending.customEmoji,
          );
          await _deviceMirror.onMessageEdited?.call(
            m.src,
            id,
            body,
            pending.customEmoji,
          );
        }
        _emitIncoming(m.src, body, isFile: false, messageId: id);
        if (id != null) {
          await settlePost(m, id, fid);
        }
      case WireKind.ack:
        // Consent gate, like every other inbound arm: only an accepted contact
        // can flip our message state. Without this any non-blocked peer could
        // ack an arbitrary (guessed) id to forge a "delivered" mark and cancel
        // our retry backoff in any conversation. A legit ack only comes from a
        // peer we already accepted (we send messages — hence acks — only to them).
        // The peer confirms delivery of our message [env.id] — stop re-sending.
        final ackId = env.id;
        final ownDeviceAck = await isOwnDevice?.call(m.src) ?? false;
        if (existing?.status != ContactStatus.accepted && !ownDeviceAck) {
          if (ackId == null ||
              (!await _authorizedGroupCallAck(m.src, ackId) &&
                  !await _replication.authorizedCommitAck(m.src, ackId) &&
                  !await _authorizedExternalSpaceProposalAck(m.src, ackId))) {
            return;
          }
        }
        if (ackId != null) {
          if (ackId.startsWith('request:') &&
              existing?.status == ContactStatus.accepted) {
            bool isCurrent() =>
                _realtimeControl._consentCurrent(m.src, consent.epoch);
            // A request receipt can arrive before recovery of an acceptance
            // that already committed. Preserve the greeting before retiring.
            final handled = await _outbox.retireRequests(
              m.src,
              isCurrent: isCurrent,
              retryGreetings: true,
              onlyFrameId: ackId,
            );
            if (handled || !isCurrent()) return;
          }
          if (ackId.startsWith('doca:')) {
            final transfer = _MessagingReplication.committedDocumentTransferAck(
              ackId,
            );
            if (existing?.status == ContactStatus.accepted &&
                transfer != null) {
              await _outbox.retireDocumentTransfer(m.src, transfer);
            }
            return;
          }
          if (ackId.startsWith('grpa:')) {
            final transfer = _MessagingReplication.committedTransferAck(ackId);
            if (transfer != null) {
              await _outbox.retireGroupTransfer(
                m.src,
                transfer,
                ownDeviceAck: ownDeviceAck,
              );
            }
            return;
          }
          if (_contentAvailability.confirmRetryReoffer(m, ackId)) return;
          // Retire a durable control frame the peer just confirmed (sign, edit,
          // del, clear, accept, reconnect): stop re-driving + re-stashing it.
          // A no-op when ackId is an ordinary message id (not in the outbox).
          _retireOutboxFrame(m.src.hex, ackId);
          if (ownDeviceAck) {
            // Attribution collapse: a sibling's ack arrives AS the identity,
            // while the frame it confirms sits keyed under the DEVICE we
            // addressed. Without this the sibling's group-sync backlog
            // re-drove forever (measured: 237 grpc frames, 645 KB, hours) and
            // its deposits kept the shared mailbox too clogged for anything
            // else. Retire the id wherever it is pending — but only under a
            // holder that is itself my own device, so the XV-02 property
            // stands: no ack ever retires a frame addressed to a third party.
            try {
              final held = await _storage.pendingOutboxFrames();
              for (final frame in held) {
                if (frame.frameId != ackId || frame.peerHex == m.src.hex) {
                  continue;
                }
                final NodeId holder;
                try {
                  holder = NodeId.fromHex(frame.peerHex);
                } catch (_) {
                  continue;
                }
                if (await isOwnDevice?.call(holder) ?? false) {
                  _retireOutboxFrame(frame.peerHex, ackId);
                }
              }
            } catch (_) {
              // Best-effort: the direct retire above already ran.
            }
          }
          // Idempotent: the peer's drain re-acks every cycle until its relay
          // blob ages out, so duplicate acks arrive in a storm. Mark delivered +
          // log + write storage only ONCE per id — re-doing it on every dup was
          // hammering the store (the user-visible "storage opens slowly").
          if (_messageDelivery.noteAck(m.src.hex, ackId)) {
            // [timeline] sender-side "delivered" moment — pair with the send t0
            // to get the full perceived round-trip. id + time only.
            devLog(
              () =>
                  'xVeil[timeline]: delivered id=$ackId '
                  't=${DateTime.now().millisecondsSinceEpoch}',
            );
            // Scope by the sender's conversation (m.src.hex) so the status can
            // only land on a message that lives in THIS peer's chat.
            final moved = await _messageDelivery.persistAckStatus(
              m.src.hex,
              ackId,
            );
            // MY OTHER DEVICES CANNOT LEARN THIS ANY OTHER WAY. The peer sends
            // its acknowledgement to whoever it was talking to, and that is
            // this device alone; a sibling holds the mirrored copy at the
            // status it was stored with and would sit on one tick forever.
            //
            // Only when the status actually MOVED. An ack names a FRAME id,
            // and most durable frames are not messages — an unsend, an edit, a
            // clear, a content request. Storage already refuses to write a
            // status for an id that names no message here, and announcing one
            // anyway put a row in the device-group fold per control frame the
            // peer ever acknowledged, keyed by something no device can ever
            // apply it to. Seen on the stand as `msgStatus|del:<id>`.
            if (moved) {
              onMessageStatusChanged?.call(
                m.src,
                ackId,
                MessageStatus.delivered,
              );
            }
            // The recipient says it STORED this — the ack is sent after the
            // write, not on receipt. That is what lets the mailbox deposit be
            // skipped: a relay copy of something already on the recipient's
            // disk is pure cost.
            _mailboxDelivery.noteAcknowledged(m.src.hex, ackId);
          }
        }
      case WireKind.edit:
        // The peer edited a message THEY sent us. Apply only to an INCOMING
        // message we hold from this peer — a peer must never be able to rewrite
        // our own outgoing messages (the id travels on the wire, so they know
        // it; the direction check is the real authorization gate).
        if (existing?.status != ContactStatus.accepted) return;
        if (await _mutations.applyIncomingEdit(m.src, env)) {
          await _settleMutationFrame(m, fid, dedupId: persistenceDedupId);
        }
      case WireKind.del:
        // The peer unsent a message THEY sent us — purge + scrub our copy too.
        // Same authorization gate: only their incoming messages, never ours.
        if (existing?.status != ContactStatus.accepted) return;
        // Receiver policy: a contact we've forbidden from deleting-at-us has its
        // unsend DECLINED — our copy stays. Buffering is skipped too, so an
        // out-of-order del can't apply once the message lands. No oracle: the
        // peer is never told the delete was ignored.
        if (existing?.allowPeerDelete == false) {
          await _settleMutationFrame(m, fid);
          return;
        }
        final delId = env.id;
        if (delId == null ||
            await _mutations.applyIncomingDelete(m.src, delId)) {
          await _settleMutationFrame(m, fid);
        }
      case WireKind.sync:
        // Event-log gap-fill beacon (§15, 3c): the peer tells us what it holds
        // per author; we re-ship every event it is missing above its high-water.
        // Consent-gated (R2) — never reconcile a conversation with a non-accepted
        // node. We also beacon back so the peer heals OUR gaps in the same round.
        if (existing?.status != ContactStatus.accepted) return;
        await _handlePeerSync(m.src, env.body, device: m.srcDevice);
        return;
      case WireKind.voidSeq:
        // An inert seq placeholder from the peer's gap-fill: record the void slot
        // so our high-water for the peer's stream advances past a deleted/
        // superseded event it never delivered (renders nothing, no resurrection).
        if (existing?.status != ContactStatus.accepted) return;
        final vseq = env.seq;
        if (vseq != null) {
          await _storage.applyRemoteVoid(m.src.hex, m.src.hex, vseq);
          await _settleMutationFrame(m, fid);
        }
        return;
      case WireKind.clear:
        // The peer asks us to EMPTY the conversation, up to a per-author seq
        // watermark. Consent-gated (R2); the requester is bound to the
        // AUTHENTICATED sender (R1, m.src).
        //
        // WHOSE REQUEST COUNTS IS THE READER'S TO DECIDE. This used to be one
        // bit shared with the single-message unsend, so it could only say
        // always or never — and its default said always, silently. Measured on
        // the stand (2026-09-21): 37 messages at the peer, gone in nine
        // seconds, while the sender's own dialog called the act local and
        // unannounced. The four-valued answer lives on the contact; a 1:1 chat
        // has no administrators, so "admins only" declines here honestly
        // rather than pretending the sender has a rank it cannot have.
        //
        // The requester is never told which way it went — the no-oracle rule
        // this layer keeps everywhere else.
        if (existing?.status != ContactStatus.accepted) return;
        Future<void> applyClearRequest() async {
          final verdict = clearRequestVerdict(
            policy: existing?.clearPolicy ?? kDefaultClearRequestPolicy,
            requesterIsAdmin: false,
          );
          if (verdict == ClearRequestVerdict.decline) return;
          // The durable frame id scopes a clear even after a reinstall
          // reuses its sequence. Old frames have just three components.
          String? stream;
          if (fid != null && fid.startsWith('clear:')) {
            if (fid.length > 160) return;
            final parts = fid.split(':');
            if (parts.length > 4) return;
            if (parts.length == 4) {
              if (!validDirectStream(parts.last)) return;
              stream = parts.last;
            }
          }
          final cseq = env.seq;
          if (cseq != null) {
            Map<String, int> wm;
            try {
              final raw = jsonDecode(env.body);
              wm = raw is Map
                  ? raw.map((k, v) => MapEntry(k as String, v as int))
                  : <String, int>{};
            } catch (_) {
              return; // malformed watermark → drop
            }
            // The watermark's VALUES are sequence numbers too, and take the same
            // bound as the frame's own — one opinion for both, not two.
            if (wm.values.any((hw) => !isAcceptableWireSeq(hw))) return;
            // RE-SPELLED IN OUR NAMES before anything acts on it. The keys are
            // the SENDER's, and the two sides do not use the same ones — see
            // [clearWatermarkInOurNames], which is also where the measurement
            // that found this lives.
            wm = clearWatermarkInOurNames(
              watermark: wm,
              theirLabel: m.src.hex,
              ourLabel: await _selfHex(),
              ourIdentity: await selfIdentityHex?.call(),
            );
            if (verdict == ClearRequestVerdict.askThePerson) {
              // ASKING IS NOT ACTING. The messages stay exactly where they are;
              // what is kept is the watermark, ALREADY in our names, because the
              // translation depends on which names the requester used and the
              // record does not keep those.
              await _conversationAdmin.rememberClearRequest(
                PendingClearRequest(
                  chatHex: m.src.hex,
                  requesterHex: m.src.hex,
                  atMs: _now().millisecondsSinceEpoch,
                  seq: cseq,
                  beforeLogId: await _storage.captureClearBoundary(),
                  peerStream: stream,
                  watermark: wm,
                ),
              );
              devLog(
                () =>
                    'xVeil[clear]: request from ${m.src.short} held for an '
                    'answer — this chat asks before clearing',
              );
              return;
            }
            await _storage.applyRemoteClear(
              m.src,
              m.src.hex,
              cseq,
              wm,
              peerStream: stream,
              selfHex: await _selfHex(),
            );
            _signal();
          }
        }
        await applyClearRequest();
        await _settleMutationFrame(m, fid);
        return;
      case WireKind.fileQuery:
        // A gap-fill probe for a file (§15 3c, resumable): the peer still holds
        // file <tid> and asks what we're missing. Reply with a fileNack naming
        // the gaps (or "all" if we hold no chunk yet). The peer then re-sends only
        // those chunks, instead of re-pushing the whole blob each round.
        if (existing?.status != ContactStatus.accepted) return;
        await _fileTransfer.handleQuery(m, parseFileMeta(env.body));
        return;
      case WireKind.fileNack:
        // The receiver lists the chunks it still needs of a file WE sent
        // (null = all). Re-send only those, rate-limited per (peer, transfer) so
        // a NACK flood can't drive a re-send storm.
        if (existing?.status != ContactStatus.accepted) return;
        final nack = parseFileNack(env.body);
        await _fileTransfer.handleNack(m.src, nack.transferId, nack.missing);
        return;
      case WireKind.reconnect:
        // "We were connected — re-establish." Treated exactly like a request: a
        // peer who wiped its chat data (Case-A) no longer holds us, so our normal
        // messages/beacons hit its consent gate and drop; this re-intros us so it
        // can re-accept. Disambiguated by OUR state in _handleRequestOrReconnect
        // (accepted→re-ack; unknown/pending→pending intro; blocked→already
        // dropped). Falls through to _signal() so the pending surfaces in the UI.
        await receiveContactRequest();
      case WireKind.fileStream:
        // Reserved abandoned push-stream prototype. No production sender ever
        // emitted this kind; the shipped any-size path is contentManifest + a
        // receiver-initiated content-id-bound pull stream. Reusing the same
        // accept loop for a pushed blob would create an ambiguous protocol and
        // bypass manifest/hash/opt-in checks, so legacy experimental frames stay
        // an authenticated, consent-gated silent drop. Keep the enum slot so all
        // later wire indices remain stable.
        if (existing?.status != ContactStatus.accepted) return;
        devLog(
          () =>
              'xVeil[recv]: reserved fileStream frame '
              '${parseFileMeta(env.body).transferId} — dropped',
        );
        return;
      case WireKind.contentManifest:
        // A peer advertises a content manifest (the "torrent"): verify it,
        // register a transfer, request the pieces we lack.
        final groupCid = _groupScopedManifestContentId(env.body);
        if (groupCid != null && _groupPullSourceAllowed(m.src, groupCid)) {
          // Compatibility with the preceding build, whose live group-holder
          // hint reused contentManifest. Check this before the contact gate:
          // co-members may also be accepted contacts, but the eventless,
          // exact-(peer,cid)-scoped hint must still avoid the 1:1 offer path.
          await _onGroupContentManifest(m.src, env.body);
          return;
        }
        if (existing?.status != ContactStatus.accepted) {
          devLog(
            () =>
                'xVeil[content]: manifest DROPPED — ${m.src.short} '
                'not accepted (status=${existing?.status})',
          );
          _declinedLocally(m, 'manifest sender not accepted on this device');
          return;
        }
        // Same class as a message, one arm later: an offer surfaces a row in
        // this contact's chat and, under an auto-download policy, makes the
        // device fetch bytes the offerer chose. Gated HERE rather than with the
        // set above because the group holder-hint branch runs first and is
        // authorized by folded membership, not by contact consent — hoisting
        // this would close a path that never depended on `src` being proven.
        // Mailbox-backed like the rest: a manifest is deposited under `mf:<id>`
        // and comes back signed.
        if (!_speaksForContact(m, env.kind)) return;
        devLog(
          () =>
              'xVeil[content]: manifest frame ${env.body.length}B '
              '<- ${m.src.short}',
        );
        await _onContentManifest(m.src, env.body, device: m.srcDevice);
        return;
      case WireKind.groupContentManifest:
        // A live holder hint for an already-scoped group pull. The group
        // receive path validates the exact (peer,cid) scope and deliberately
        // creates no chat offer, auto-download, ACK, or membership oracle.
        if (ownDeviceSender && !m.provenance.isAuthenticated) return;
        final holder = ownDeviceSender ? m.srcDevice ?? m.src : m.src;
        if (holder != m.src && !(await isOwnDevice?.call(holder) ?? false)) {
          return;
        }
        await _onGroupContentManifest(holder, env.body);
        return;
      case WireKind.contentReoffer:
        // A peer lost the manifest handle (restart) but still holds the offer —
        // re-advertise if we are still serving (or can re-open a durable source).
        if (existing?.status != ContactStatus.accepted) return;
        await _onContentReoffer(m.src, env.body, consent.epoch);
        return;
      case WireKind.contentGone:
        // A holder answered a reoffer with "I no longer have those bytes" —
        // stop retrying against them and, once no source remains, surface the
        // terminal ask-for-a-re-send state instead of spinning forever.
        if (existing?.status != ContactStatus.accepted) return;
        await _onContentGone(m.src, env.body);
        return;
      case WireKind.pieceRequest:
        // A peer asks for pieces of content we serve — send the requested
        // pieces as chunks (paced).
        if (existing?.status == ContactStatus.accepted) {
          _onPieceRequest(m.src, parsePieceRequest(env.body));
          return;
        }
        if (!ownDeviceSender || !m.provenance.isAuthenticated) return;
        // The authenticated sender may be our shared identity. Reply only
        // to the specific member that holds the signed request's grant.
        final recipient = m.srcDevice ?? m.src;
        final request = parsePieceRequest(env.body);
        if (_groupServeGranted(recipient, request.contentId) &&
            (recipient == m.src || (await isOwnDevice?.call(recipient) ?? false))) {
          _onPieceRequest(recipient, request);
        }
        return;
      case WireKind.pieceChunk:
        // One chunk of one piece: buffer + verify-on-complete; finish the
        // transfer when every piece is verified.
        final sibling = ownDeviceSender && m.provenance.isAuthenticated;
        if (!sibling && existing?.status != ContactStatus.accepted) return;
        final chunk = parsePieceChunk(env.body);
        final holder = sibling ? m.srcDevice ?? m.src : m.src;
        if (sibling &&
            (!_groupPullSourceAllowed(holder, chunk.contentId) ||
                (holder != m.src &&
                    !(await isOwnDevice?.call(holder) ?? false)))) {
          return;
        }
        if (m.provenance.isAuthenticated &&
            (_contentFetching.acceptProbeChunk(holder, chunk) ||
                _contentFetching.requestUpdatedChunkLayout(holder, chunk))) {
          return;
        }
        await _onPieceChunk(holder, chunk);
        return;
      case WireKind.signRequest:
        // A peer asks us to attest authorship of one of OUR messages. Consent-
        // gated; the policy (ask / auto / refuse) decides what happens next.
        if (existing?.status != ContactStatus.accepted) return;
        await _onSignRequest(m.src, env);
        return;
      case WireKind.signResponse:
        // The author answered our signature request — verify + record.
        if (existing?.status != ContactStatus.accepted) return;
        await _onSignResponse(m.src, env);
        return;
      case WireKind.callSignal:
        // Call control plane (voice/video/screen). Consent-gated; a durable
        // signal is ACKed/deduplicated at the consumer handoff below. A
        // missing call service leaves the frame available for retry. MY OWN
        // DEVICE passes without a contact row: the device fan-out's relayed offers
        // and answered-elsewhere signals ride this lane between siblings.
        if (existing?.status != ContactStatus.accepted &&
            !ownDeviceSender &&
            !activeCallDevice) {
          _realtimeControl.recordCallDecision(
            callSignal,
            _CallSignalDecision.rejectedContact,
          );
          devLog(
            () =>
                'xVeil[call-sig]: ${callSignal?.type.name ?? "invalid"} '
                'from ${m.src.short} refused: contact=${existing?.status} '
                'provenance=${m.provenance.name} activeCallDevice=$activeCallDevice',
          );
          return;
        }
        final callSig = callSignal;
        if (callSig != null) {
          if ((callSig.type == CallSignalType.offer || callSig.isOfferCheckControl) &&
              !ownDeviceSender &&
              !_realtimeControl._consentCurrent(m.src, consent.epoch) &&
              !_realtimeControl._cacheAccepted(
                m.src,
                await _realtimeControl._acceptedContactEpoch(m.src),
              )) {
            return;
          }
          devLog(() {
            final at = callSig.sentAtMs;
            final age = at == null
                ? 'n/a'
                : '${_now().millisecondsSinceEpoch - at}ms';
            return 'xVeil[call-sig]: in type=${callSig.type.name} '
                'call=${callSig.callId} from=${m.src.short} age=$age';
          });
          _realtimeControl.dispatchCallSignal(m, callSig, frameId: fid);
        }
        return;
      case WireKind.p2pEndpoints:
        // A contact shared its direct dial endpoints (P2P epic). Consent-gated
        // at transport admission; the endpoint service re-checks the local P2P
        // policy (mutual consent) before acting on or answering it. MY OWN
        // DEVICE has no contact row and passes on that fact alone — the
        // sibling ladder's exchange arrives on this lane via the mailbox.
        if (existing?.status != ContactStatus.accepted &&
            !(await isOwnDevice?.call(m.src) ?? false)) {
          return;
        }
        if (_disposed) return;
        if (!ownDeviceSender &&
            !_realtimeControl._consentCurrent(m.src, consent.epoch) &&
            !_realtimeControl._cacheAccepted(
              m.src,
              await _realtimeControl._acceptedContactEpoch(m.src),
            )) {
          return;
        }
        if (!_realtimeControl._acceptEndpointFrame(
          m,
          env,
          onReceipt: onReceipt,
        )) {
          return;
        }
        devLog(
          () =>
              'xVeil[p2p]: in endpoints from=${m.src.short} '
              '(${env.body.length} B)',
        );
        final endpointsHandler = onP2PEndpoints;
        if (endpointsHandler == null) {
          // Mirror of the realtime-path guard: a null callback means the
          // endpoint service was never instantiated — log instead of
          // silently losing the peer's endpoint share.
          devLog(
            () =>
                'xVeil[p2p]: endpoints frame from ${m.src.short} dropped '
                '(no endpoint service attached)',
          );
        } else {
          endpointsHandler(m.src, env.body);
        }
        return;
      case WireKind.profileAvatar:
        if (existing?.status != ContactStatus.accepted) return;
        await _receiveAvatar(m, env.body);
        return;
      case WireKind.modelInventoryRequest:
        // "What models have you got?" Accepted contacts only: the answer names
        // the languages this device holds, which says something about who is
        // reading what, and that is not a question a stranger gets to ask.
        //
        // Nothing is acked or stored. If no service is attached the question
        // is simply not answered — silence is a legitimate response here, and
        // it is indistinguishable from having no models, which is the point.
        if (existing?.status != ContactStatus.accepted) return;
        onModelInventoryRequest?.call(m.src);
        return;
      case WireKind.modelInventoryOffer:
        // An answer. Contact-gated for the same reason and, at the service,
        // matched against a question this device actually asked — an
        // unsolicited list is a way to put entries in front of someone who
        // never opened the screen.
        if (existing?.status != ContactStatus.accepted) return;
        onModelInventoryOffer?.call(m.src, env.body);
        return;
      case WireKind.spaceInvite:
        // A proposal, not authorization. Keep it contact-gated and let the
        // Space layer validate the authenticated sender and explicit target.
        if (existing?.status != ContactStatus.accepted) return;
        final inviteHandler = onSpaceInvite;
        if (inviteHandler == null) return;
        await inviteHandler(m.src, env.body);
        if (fid != null) {
          await _ackFrame(m, fid);
          _outbox.remember(m.src.hex, fid);
        }
        return;
      case WireKind.spaceInviteDecision:
        // The authenticated invitee explicitly accepted/declined. The Space
        // layer matches it to a durable outgoing proposal before mutating
        // membership; an arbitrary decision frame grants nothing by itself.
        if (existing?.status != ContactStatus.accepted) return;
        final decisionHandler = onSpaceInviteDecision;
        if (decisionHandler == null) return;
        await decisionHandler(m.src, env.body);
        if (fid != null) {
          await _ackFrame(m, fid);
          _outbox.remember(m.src.hex, fid);
        }
        return;
      case WireKind.spaceJoinRequest:
        // The opaque ticket capability replaces contact consent for this one
        // narrow frame. Persist+policy validation happens before ACK; invalid,
        // revoked, rate-limited and blocked requests receive no response.
        if (fid != null && _outbox.hasSeen(m.src.hex, fid)) {
          await _ackFrame(m, fid);
          return;
        }
        final joinRequestHandler = onSpaceJoinRequest;
        if (joinRequestHandler == null ||
            !await joinRequestHandler(m.src, env.body)) {
          return;
        }
        if (fid != null) {
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        return;
      case WireKind.spaceJoinDecision:
        // The requester already holds the exact outgoing request+ticket. The
        // decision is status only; a signed addMember snapshot remains the
        // sole authority for materialization.
        if (fid != null && _outbox.hasSeen(m.src.hex, fid)) {
          await _ackFrame(m, fid);
          return;
        }
        final joinDecisionHandler = onSpaceJoinDecision;
        if (joinDecisionHandler == null ||
            !await joinDecisionHandler(m.src, env.body)) {
          return;
        }
        if (fid != null) {
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        return;
      case WireKind.spaceModerationAppeal:
        // Like a public join request, this narrow external proposal carries
        // its own node-id-bound authorization. Persist only after the Space
        // owner validates the exact action and one-per-action admission rule.
        if (fid != null && _outbox.hasSeen(m.src.hex, fid)) {
          await _ackFrame(m, fid);
          return;
        }
        final appealHandler = onSpaceModerationAppeal;
        if (appealHandler == null || !await appealHandler(m.src, env.body)) {
          return;
        }
        if (fid != null) {
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        return;
      case WireKind.spaceModerationAppealDecision:
        if (fid != null && _outbox.hasSeen(m.src.hex, fid)) {
          await _ackFrame(m, fid);
          return;
        }
        final appealDecisionHandler = onSpaceModerationAppealDecision;
        if (appealDecisionHandler == null ||
            !await appealDecisionHandler(m.src, env.body)) {
          return;
        }
        if (fid != null) {
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        return;
      case WireKind.spaceAbuseReport:
        // This external proposal is deliberately not contact-gated. The
        // Space layer binds it to the authenticated reporter, exact retained
        // content, current owner route and per-reporter quota before ACK.
        if (fid != null && _outbox.hasSeen(m.src.hex, fid)) {
          await _ackFrame(m, fid);
          return;
        }
        final abuseReportHandler = onSpaceAbuseReport;
        if (abuseReportHandler == null ||
            !await abuseReportHandler(m.src, env.body)) {
          return;
        }
        if (fid != null) {
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        return;
      case WireKind.spaceAbuseReportDecision:
        if (fid != null && _outbox.hasSeen(m.src.hex, fid)) {
          await _ackFrame(m, fid);
          return;
        }
        final abuseDecisionHandler = onSpaceAbuseReportDecision;
        if (abuseDecisionHandler == null ||
            !await abuseDecisionHandler(m.src, env.body)) {
          return;
        }
        if (fid != null) {
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        return;
      case WireKind.spaceRecommendation:
        // A card is still a user-visible 1:1 message, so contact consent,
        // message-id dedup, deletion tombstones and ACK semantics all apply.
        if (existing?.status != ContactStatus.accepted) return;
        final id = env.id;
        if (id == null) {
          await settlePost(m, null, fid);
          return;
        }
        if (await _mirrorStoredMessageIfPresent(m.src, id)) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        if (await _storage.isMessageDeleted(m.src.hex, id)) {
          await _mutations.applyIncomingDelete(m.src, id);
          await settlePost(m, id, fid, direct: true);
          return;
        }
        final SpaceRecommendationCard? card;
        try {
          card = SpaceRecommendationCard.fromJson(jsonDecode(env.body));
        } catch (_) {
          await settlePost(m, null, fid);
          return;
        }
        if (card == null) {
          await settlePost(m, null, fid);
          return;
        }
        try {
          final ticket = SpaceJoinCode.parse(card.joinCode);
          if (ticket.spaceId != card.spaceId ||
              ticket.isExpiredAt(_now().millisecondsSinceEpoch)) {
            await settlePost(m, id, fid, direct: true);
            return;
          }
        } catch (_) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        if (!await spaceRecommendationsEnabled()) {
          // Receiver opt-out is intentionally silent: ACK and discard so the
          // sender gets no preference oracle and retries cannot create spam.
          await settlePost(m, id, fid, direct: true);
          return;
        }
        final recommendationGate = onSpaceRecommendation;
        if (recommendationGate != null &&
            !await recommendationGate(m.src, card)) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        final stored = await _store(
          m.src,
          MessageDirection.incoming,
          encodeSpaceRecommendationMessage(card),
          MessageStatus.delivered,
          id: id,
          timestamp: _wireSentAt(env),
          claimedSentAtMs: env.sentAtMs,
          seq: env.seq,
        );
        if (stored == null) {
          await settlePost(m, id, fid, direct: true);
          return;
        }
        _emitIncoming(m.src, 'Community: ${card.name}', isFile: false);
        await settlePost(m, id, fid);
        return;
      case WireKind.reaction:
        // The peer reacted to a message in THIS conversation. A side annotation
        // (not an event-log event). Reactor = the authenticated sender.
        // Retire the sender's frame only after publishing the value AND its
        // ordering floor. A failed write must leave this same ID eligible for
        // retry; remembering/ACKing it at the generic gate lost the reaction.
        if (existing?.status != ContactStatus.accepted) return;
        Future<void> settleReaction() async {
          if (fid == null) return;
          _outbox.remember(m.src.hex, fid);
          await _ackFrame(m, fid);
        }
        final targetId = env.id;
        if (targetId == null) {
          // A malformed target is a permanent refusal, not a container error.
          await settleReaction();
          return;
        }
        await _applyReaction(
          m.src.hex,
          targetId,
          m.src.hex,
          env.body,
          atMs: env.sentAtMs,
        );
        _signal();
        onPeerReactionReceived?.call(
          m.src,
          targetId,
          env.body,
          env.sentAtMs ?? _now().millisecondsSinceEpoch,
        );
        await settleReaction();
        return;
      case WireKind.groupEntry:
        await _replication.ingestGroupFrame(
          m,
          env.body,
          fid,
          onReceipt: onReceipt,
          fromStranger: existing?.status != ContactStatus.accepted,
          allowSeenAck:
              existing?.status == ContactStatus.accepted || ownDeviceSender,
        );
        return;
      case WireKind.groupEntryChunk:
        await _replication.ingestGroupChunk(
          m,
          env.body,
          fid,
          onReceipt: onReceipt,
          fromStranger: existing?.status != ContactStatus.accepted,
          allowSeenAck:
              existing?.status == ContactStatus.accepted || ownDeviceSender,
        );
        return;
      case WireKind.groupContentRequest:
        // A signed membership-authorized fetch request (groups content path).
        // Deliberately NOT contact-gated: the signature + membership proof
        // inside is the authorization; the group layer verifies against its
        // own folded state and grants (or silently drops — no oracle).
        onGroupContentRequest?.call(m.src, env.body);
        return;
      case WireKind.groupContentReceipt:
        // Live-only proof that this authenticated requester completed one
        // exact signed request. The group layer requires the source-bound,
        // single-use RAM challenge and current authorization. Never ACK:
        // a response would create both a membership oracle and a durable read
        // receipt surface.
        onGroupContentReceipt?.call(m.src, env.body);
        return;
      case WireKind.spacePublicFeedRequest:
        // Live-only and contact-independent. The Space layer binds the signed
        // requester to this authenticated source, applies a RAM-only quota and
        // serves only hashes committed by its verified descriptor/manifest.
        await onSpacePublicFeedRequest?.call(m.src, env.body);
        return;
      case WireKind.spacePublicFeedChunk:
        // No ACK or unsolicited allocation: the Space layer accepts this only
        // for an exact pending (holder, nonce, Space, manifest, object) tuple.
        onSpacePublicFeedChunk?.call(m.src, env.body);
        return;
      case WireKind.spacePublicMediaGrantRequest:
        // Public readers are not members. The Space layer may mint only one
        // short-lived `(authenticated source, CID)` content-stream grant after
        // matching the signed request to an exact verified public projection.
        // No ACK/outbox/chat row: denial is intentionally silent.
        await onSpacePublicMediaGrantRequest?.call(m.src, env.body);
        return;
      case WireKind.groupCallSignal:
        // No contact gate: current group membership + epoch AEAD + node-bound
        // signature are the authorization. Invalid/removed/stale senders are
        // silently dropped by the group layer (no membership/read oracle).
        final accepted =
            await onGroupCallSignal?.call(m.src, env.body) ?? false;
        if (accepted && fid != null) queueRoomReceipt(fid);
        return;
      case WireKind.deviceGone:
        if (!m.provenance.isAuthenticated) return;
        if (m.src.hex != await selfIdentityHex?.call() &&
            !(await isOwnDevice?.call(m.src) ?? false)) {
          return;
        }
        await _deviceMirror.handleErasureFrame(m, env.body);
        return;
      case WireKind.deviceHistory:
        _ownHistory.enqueue(m, env.body);
        return;
      case WireKind.presence:
        // One of MY devices is online: it is heard, its queue rewinds, and —
        // unless this is already the answer — it is answered once.
        if (!m.provenance.isAuthenticated) return;
        if (m.src.hex != await selfIdentityHex?.call() &&
            !(await isOwnDevice?.call(m.src) ?? false)) {
          return;
        }
        final parts = env.body.split('|');
        NodeId? device = m.srcDevice != null && m.srcDevice != m.src
            ? m.srcDevice
            : null;
        if (device == null) {
          try {
            device = NodeId.fromHex(parts.first);
          } catch (_) {
            return;
          }
        }
        final mine = await myOtherDevices?.call() ?? const <NodeId>[];
        if (_disposed || !mine.contains(device)) return;
        if (live) _downloadResume.noteHolderReachable(device);
        _ownHistory.wake(device);
        if (_outbox.noteHeard(device.hex)) unawaited(_retryFlush());
        // A sibling that is back may have erased what this device still
        // shows, or the other way round: compare while both are here.
        unawaited(_deviceMirror.askSiblingForErasures(device));
        if (parts.length > 1 && parts[1] == 'r') return;
        try {
          await _send(
            device,
            WireEnvelope.presence(await _selfHex(), reply: true).encode(),
            cancelOnDispose: true,
          );
        } catch (_) {
          // Best-effort: its own queue to us rewinds at our next frame anyway.
        }
        return;
      case WireKind.disappearingSet:
        // The peer chose a disappearing window for this conversation. Accepted
        // contacts only: the window governs what THIS device deletes, so a
        // stranger being able to set it would be a way to erase a chat we
        // never agreed to have with them.
        if (existing?.status != ContactStatus.accepted) return;
        // Acked HERE rather than by the generic gate (report12 X-H4). What the
        // sender is waiting on is the durable apply below, and the ack is what
        // retires the frame from its outbox — so an ack that goes first turns
        // a failed apply into a permanent divergence: the sender believes the
        // conversation is on a one-minute window and this device keeps
        // everything. For disappearing messages that divergence IS the
        // feature failing, and nothing retries, because the frame is also
        // remembered as processed.
        //
        // A decision still acks, whichever way it went. A refusal is not a
        // thing a re-drive fixes, and an outbox that can never drain is its
        // own cost.
        Future<void> settleDisappearing() async {
          if (fid == null) return;
          await _ackFrame(m, fid);
          _outbox.remember(m.src.hex, fid);
        }

        final Map<String, Object?> body;
        try {
          body = jsonDecode(env.body) as Map<String, Object?>;
        } catch (_) {
          await settleDisappearing();
          return;
        }
        // Sender identity comes from the ENVELOPE, never the body — otherwise
        // a peer could announce a window in somebody else's name and win the
        // tie-break with it.
        final announced = DisappearingSetting.fromWireJson(body, m.src);
        if (announced == null) {
          await settleDisappearing();
          return;
        }
        try {
          await _conversationAdmin.adoptDisappearing(m.src, announced);
        } catch (e) {
          // Deliberately NOT settled: a full container or a busy space is the
          // retryable kind of failure, and this is the one frame whose whole
          // purpose is the write that just failed. The sender keeps it; the
          // gate above re-acks without reprocessing once it does land.
          devLog(
            () =>
                'xVeil[recv]: disappearingSet from ${m.src.short} NOT applied '
                '($e) — left unacked so the sender re-drives it',
          );
          _declinedLocally(m, 'disappearing policy could not be stored');
          return;
        }
        await settleDisappearing();
        return;
      case WireKind.chatDeleted:
        // The peer deleted this conversation on their device and explicitly
        // opted into telling us. Accepted contacts only (a stranger/pending
        // peer gets the usual silent drop — no oracle). Leave a LOCAL
        // system-notice marker in the chat via the normal store path, so
        // unread/notification behave like any incoming event.
        if (existing?.status != ContactStatus.accepted) return;
        // A DETERMINISTIC id, so a re-delivery cannot mint a second marker.
        // This is the only branch here that writes a chat row without a
        // content-level dedup: its sole guard was `_outbox.remember`, whose
        // seen-set lives in RAM and is gone after a restart. The sender's copy
        // sits in the mailbox until acked, so "marker written, app killed,
        // blob re-drained" produced a duplicate row and a duplicate
        // notification. Every sibling branch that writes a row (message,
        // spaceRecommendation, file offers) already dedups on content.
        final markerId = 'sys:chatdel:${fid ?? m.src.hex}';
        if (await _mirrorStoredMessageIfPresent(m.src, markerId)) {
          await settlePost(m, null, fid);
          return;
        }
        if (await _storage.isMessageDeleted(m.src.hex, markerId)) {
          await _mutations.applyIncomingDelete(m.src, markerId);
          await settlePost(m, null, fid);
          return;
        }
        final stored = await _store(
          m.src,
          MessageDirection.incoming,
          kChatDeletedMarkerBody,
          MessageStatus.delivered,
          id: markerId,
          // Fall back to receive time: an unstamped marker would sort into
          // the middle of the chat instead of closing it.
          timestamp: _wireSentAt(env) ?? _now(),
          // A LOCAL annotation, not an event from the sender's (just wiped)
          // log — see [_store.selfAuthored] for the ordering rationale.
          selfAuthored: true,
        );
        if (stored == null) {
          await settlePost(m, null, fid, direct: true);
          return;
        }
        _emitIncoming(m.src, '🗑️', isFile: false);
        await settlePost(m, null, fid);
        return;
      case WireKind.cloudDocument:
        if (existing?.status != ContactStatus.accepted) return;
        if (await _deliverCloudDocumentFrame(m.src, env.body)) {
          await _ackTerminalDocumentFrame(m, fid);
        }
        return;
      case WireKind.cloudDocumentChunk:
        if (existing?.status != ContactStatus.accepted) return;
        await _ingestCloudDocumentChunk(m, env.body, fid);
        return;
      case WireKind.deviceLinkFreshness:
      case WireKind.unknown:
        // A structured (v:2) frame from a NEWER build whose kind we don't know —
        // the decoder already mapped it to this drop sentinel (RULE WC). Ignore.
        return;
      case WireKind.fileMeta:
        if (existing?.status != ContactStatus.accepted) {
          devLog(
            () =>
                'xVeil[recv]: fileMeta DROPPED — ${m.src.short} '
                'not accepted (status=${existing?.status})',
          );
          _declinedLocally(m, 'fileMeta sender not accepted on this device');
          return;
        }
        await _fileTransfer.handleMeta(m, parseFileMeta(env.body));
        return;
      case WireKind.fileChunk:
        if (existing?.status != ContactStatus.accepted) {
          devLog(
            () =>
                'xVeil[recv]: fileChunk DROPPED — ${m.src.short} '
                'not accepted (status=${existing?.status})',
          );
          _declinedLocally(m, 'fileChunk sender not accepted on this device');
          return;
        }
        await _fileTransfer.handleChunk(m, parseFileChunk(env.body));
        return;
    }
    _signal();
  }
}
