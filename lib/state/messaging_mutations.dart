part of 'messaging_core.dart';

/// Edit, delete, unsend, and out-of-order mutation handling for 1:1 messages.
class _MessagingMutations {
  _MessagingMutations(this._owner);

  final MessagingService _owner;

  Future<void> _deletionTail = Future<void>.value();
  Future<int>? _repair;
  String? _repairCursor;

  Future<T> _sequenceDeletion<T>(Future<T> Function() action) {
    final result = _deletionTail.then((_) {
      if (_owner._disposed) throw StateError('messaging is disposing');
      return action();
    });
    _deletionTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace trace) {},
    );
    return result;
  }

  final _deletionEffects = <(String, String), Future<bool>>{};

  Future<void> quiesce() async {
    await _deletionTail;
    await Future.wait(
      _deletionEffects.values.map(
        (work) => work.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      ),
    );
  }

  /// Coalesce background retries. A failed first page must not starve later
  /// decisions, and repeated retry ticks must not build an unbounded queue.
  Future<int> retryPendingDeletions() {
    final active = _repair;
    if (active != null) return active;
    if (_owner._disposed) return Future<int>.value(0);
    late final Future<int> run;
    run =
        _sequenceDeletion(() async {
          final publisher = _owner.onMessageDeleted;
          final publishBatch = _owner.publishObservedMessageDeletions;
          final rows = await _owner._storage.pendingMessageDeletions(
            afterKey: _repairCursor,
            includeMirrorOnly: publisher != null || publishBatch != null,
          );
          if (rows.isEmpty) {
            _repairCursor = null;
            return 0;
          }
          var complete = 0;
          final batches = <String, List<String>>{};
          for (final row in rows) {
            if (_owner._disposed || _deletionEffects.length >= 16) break;
            _repairCursor = pendingMessageDeletionKey(row);
            if (_deletionEffects.containsKey((
              row.conversationId,
              row.messageId,
            ))) {
              continue;
            }
            if (publishBatch != null &&
                row.observedClear &&
                !row.peerPending &&
                row.contentId == null &&
                row.messageId.length <= deviceMessageDeletionBatchIdLimit) {
              (batches[row.conversationId] ??= []).add(row.messageId);
              continue;
            }
            try {
              if (await _finishDeletion(
                row,
                publisher: publisher,
              ).timeout(const Duration(seconds: 2))) {
                complete++;
              }
            } catch (_) {
              /* the tombstone retains every unfinished effect */
            }
          }
          if (publishBatch != null) {
            for (final batch in batches.entries) {
              if (_owner._disposed ||
                  !identical(
                    publishBatch,
                    _owner.publishObservedMessageDeletions,
                  )) {
                break;
              }
              try {
                await publishBatch(
                  NodeId.fromHex(batch.key),
                  batch.value,
                ).timeout(const Duration(seconds: 2));
                if (identical(
                  publishBatch,
                  _owner.publishObservedMessageDeletions,
                )) {
                  await _owner._storage.completeObservedMessagePublication(
                    batch.key,
                    batch.value,
                  );
                  complete += batch.value.length;
                }
              } catch (_) {
                // The exact ids stay queued in the tombstones for retry.
              }
            }
          }
          return complete;
        }).catchError((Object _) => 0).whenComplete(() {
          if (identical(_repair, run)) _repair = null;
        });
    _repair = run;
    return run;
  }

  Future<bool> _finishDeletion(
    PendingMessageDeletion pending, {
    FutureOr<void> Function(NodeId, String)? publisher,
  }) {
    final key = (pending.conversationId, pending.messageId);
    return _deletionEffects.putIfAbsent(key, () {
      late final Future<bool> work;
      work = _finishDeletionNow(pending, publisher: publisher).whenComplete(() {
        if (identical(_deletionEffects[key], work)) {
          _deletionEffects.remove(key);
        }
      });
      return work;
    });
  }

  Future<bool> _finishDeletionNow(
    PendingMessageDeletion pending, {
    FutureOr<void> Function(NodeId, String)? publisher,
  }) async {
    // The pending-intent read has already completed committed physical scrubs.
    final peer = NodeId.fromHex(pending.conversationId);
    final id = pending.messageId;
    Object? failure;
    StackTrace? failureTrace;
    Future<void> attempt(Future<void> Function() operation) async {
      try {
        await operation();
      } catch (error, trace) {
        failure ??= error;
        failureTrace ??= trace;
      }
    }

    var peerDone = !pending.peerPending;
    var mirrorDone = !pending.mirrorPending;
    var servingDone = pending.contentId == null;
    // Peer handoff is independent of the device journal. The existing durable
    // send persists first and attempts live delivery without waiting for a
    // general outbox flush. DEL never goes through mailbox.
    if (pending.peerPending) {
      await attempt(() async {
        final frameId = 'del:$id';
        await _owner.sendDurable(peer, frameId, WireEnvelope.del(id));
        await _owner._storage.completeMessageDeletion(peer.hex, id, peer: true);
        peerDone = true;
      });
    }
    if (pending.contentId != null) {
      await attempt(() async {
        await _releaseServeStateForContent(pending.contentId!);
        await _owner._storage.completeMessageDeletion(
          peer.hex,
          id,
          serving: true,
        );
        await _owner._storage.scrubDeleted();
        servingDone = true;
      });
    }
    final publish = publisher ?? _owner.onMessageDeleted;
    if (pending.mirrorPending &&
        publish != null &&
        identical(publish, _owner.onMessageDeleted)) {
      // A provider can be replaced while the tombstone is committing. Never
      // call its closed publisher or substitute a different owner here. Leave
      // the durable obligation for a fresh retry under the current binding.
      await attempt(() async {
        await publish(peer, id);
        // A binding replacement may represent a new device-group owner. Keep
        // the obligation until the currently bound publisher has committed it.
        if (identical(publish, _owner.onMessageDeleted)) {
          await _owner._storage.completeMessageDeletion(
            peer.hex,
            id,
            mirror: true,
          );
          mirrorDone = true;
        }
      });
    }
    if (failure != null) Error.throwWithStackTrace(failure!, failureTrace!);
    final complete = peerDone && mirrorDone && servingDone;
    if (complete) rememberDeleteCompleted(peer, id);
    return complete;
  }

  Future<void> _retryDeletedId(
    String id, {
    String? conversationId,
    FutureOr<void> Function(NodeId, String)? publisher,
  }) async {
    // Only already-authorized intents can be recovered without a live row.
    for (final row in await _owner._storage.pendingMessageDeletions(
      messageId: id,
      conversationId: conversationId,
      limit: 256,
    )) {
      if (conversationId != null && row.conversationId != conversationId) {
        continue;
      }
      await _finishDeletion(row, publisher: publisher);
    }
  }

  /// Edit/delete operations that drained before their target message.
  ///
  /// In-memory, insertion-ordered, and bounded. A peer frame waiting here is
  /// NOT ACKed: its durable sender outbox owns recovery after our restart or
  /// eviction. Own-device mutations are replayed from the signed device log.
  final Map<String, ({int order, _PendingOp op})> _pending = {};
  int _pendingOrder = 0;
  final Set<String> _completedDeletes = {};

  Future<bool> hasMessage(NodeId peer, String id) async {
    return await _findInConversation(peer.hex, id) != null;
  }

  /// True only when [id] is a message the authenticated [peer] sent us.
  Future<bool> isIncomingFrom(NodeId peer, String id) async {
    final message = await _findInConversation(peer.hex, id);
    return message?.direction == MessageDirection.incoming;
  }

  String _key(NodeId peer, String id, bool incomingOnly) =>
      '${peer.hex}|$id|${incomingOnly ? 'peer' : 'device'}';

  _PendingOp? takePending(
    NodeId peer,
    String id, {
    MessageDirection direction = MessageDirection.incoming,
    bool retain = false,
  }) {
    ({int order, _PendingOp op})? read(bool incomingOnly) {
      final key = _key(peer, id, incomingOnly);
      return retain ? _pending[key] : _pending.remove(key);
    }

    final candidates = [?read(false), ?read(true)]
      ..sort((a, b) => a.order.compareTo(b.order));
    _PendingOp? winner;
    for (final candidate in candidates) {
      if (candidate.op.incomingOnly && direction != MessageDirection.incoming) {
        continue;
      }
      if (winner == null || _pendingEditWins(candidate.op, winner)) {
        winner = candidate.op;
      }
    }
    return winner;
  }

  /// A delayed post proves the target of an earlier unsend. Record its slot
  /// without saving or mirroring the body, even if publishing the deletion
  /// later fails. Keep the buffered decision until the storage work succeeds.
  Future<bool> applyDeleteBeforePost(NodeId peer, String id, int? seq) async {
    if (_pending.isEmpty ||
        takePending(peer, id, retain: true)?.isDelete != true) {
      return false;
    }
    return _sequenceDeletion(() async {
      final pending = takePending(peer, id, retain: true);
      if (pending?.isDelete != true) return false;
      final notifyDevices = pending!.incomingOnly;
      final storage = _owner._storage;
      final recorded = await storage.recordUnseenMessageDeletion(
        peer.hex,
        id,
        author: peer.hex,
        seq: seq,
        notifyDevices: notifyDevices,
      );
      if (!recorded && !await storage.isMessageDeleted(peer.hex, id)) {
        // A mirror can have supplied the target while the post was waiting.
        // An earlier peer deletion still cannot erase an outgoing row.
        final target = await storage.loadMessageById(peer.hex, id);
        if (target == null) {
          throw StateError('Pending delete target unavailable');
        }
        if (!notifyDevices || target.direction == MessageDirection.incoming) {
          await completeDelete(peer, id, notifyDevices: notifyDevices);
        }
      } else if (!isDeleteCompleted(peer, id)) {
        final publisher = notifyDevices ? _owner.onMessageDeleted : null;
        if (publisher == null) {
          rememberDeleteCompleted(peer, id);
        } else if (!await _finishDeletion((
          conversationId: peer.hex,
          messageId: id,
          mirrorPending: true,
          observedClear: false,
          peerPending: false,
          contentId: null,
        ), publisher: publisher)) {
          throw StateError('Pending delete publication deferred');
        }
      }
      takePending(peer, id);
      return true;
    });
  }

  /// Resolve an incoming attachment's deletion before admitting its data.
  Future<bool> discardDeletedFilePost(NodeId peer, String id, int? seq) async {
    if (await applyDeleteBeforePost(peer, id, seq)) return true;
    final storage = _owner._storage;
    if (!await storage.isMessageDeleted(peer.hex, id)) return false;
    // A linked device can erase the id before its original slot is known.
    if (seq != null) await storage.applyRemoteVoid(peer.hex, peer.hex, seq);
    return true;
  }

  bool _pendingEditWins(_PendingOp candidate, _PendingOp held) {
    if (held.isDelete) return false;
    if (candidate.isDelete) return true;
    if (candidate.seq == null) return held.seq == null;
    return messageEditWins(
      revision: candidate.seq!,
      contentHash: messageEditContentHash(
        candidate.body!,
        candidate.customEmoji,
      ),
      heldRevision: held.seq,
      heldContentHash: messageEditContentHash(held.body!, held.customEmoji),
    );
  }

  void bufferPending(NodeId peer, String id, _PendingOp operation) {
    final key = _key(peer, id, operation.incomingOnly);
    final existing = _pending[key];
    if (existing != null && !_pendingEditWins(operation, existing.op)) return;
    if (!_pending.containsKey(key) && _pending.length >= kMaxPendingOps) {
      _pending.remove(_pending.keys.first);
    }
    _pending[key] = (order: ++_pendingOrder, op: operation);
  }

  /// Apply an edit only to a message authored by the peer, or buffer it until
  /// that message arrives. A peer can never rewrite our outgoing row.
  /// False means only volatile buffering happened: do not ACK the frame yet.
  Future<bool> applyIncomingEdit(NodeId peer, WireEnvelope envelope) async {
    final id = envelope.id;
    if (id == null) return true;
    if (await isIncomingFrom(peer, id)) {
      final target = await _findInConversation(peer.hex, id);
      if (target == null ||
          isSpaceRecommendationMessageBody(target.body) ||
          isSpaceRecommendationMessageBody(envelope.body)) {
        return true;
      }
      if (await _owner._inboundExpiry.edit(peer, target)) {
        await _owner._inboundExpiry.deletedEdit(peer, id, envelope.seq);
        return true;
      }
      // Fold under the editor's seq so both devices converge on (author, seq).
      //
      // NOT scrubbed: an edit is a pure APPEND (a new row at a fresh seq), and
      // the superseded bodies are RETAINED on purpose so the edit history reads
      // back — they are reclaimed only by an explicit clear-history or panic
      // erase. So a vacuum here can free nothing, while costing a full sweep of
      // the container and the loss of the warm fold cache. Measured on a real
      // container: ten edits in a row, zero chunks reclaimed each time (a
      // delete, by contrast, frees one per message).
      await _owner._storage.editMessage(
        peer.hex,
        id,
        envelope.body,
        seq: envelope.seq,
        customEmoji: envelope.customEmoji,
      );
      // The durable edit can finish after the ORIGINAL post's lifetime.
      // Refuse publication and consume only this authenticated peer's slot;
      // a failed erase/publication leaves the frame unacknowledged for retry.
      if (await _owner._inboundExpiry.edit(peer, target)) {
        await _owner._inboundExpiry.deletedEdit(peer, id, envelope.seq);
        return true;
      }
      // Only the device the peer reached heard this. The others keep showing
      // the text the sender replaced.
      await _owner._deviceMirror.onMessageEdited?.call(
        peer,
        id,
        envelope.body,
        envelope.customEmoji,
      );
    } else if (await _owner._storage.isMessageDeleted(peer.hex, id)) {
      await _owner._inboundExpiry.deletedEdit(peer, id, envelope.seq);
    } else if (!await hasMessage(peer, id)) {
      bufferPending(
        peer,
        id,
        _PendingOp.edit(
          envelope.body,
          envelope.customEmoji,
          incomingOnly: true,
          seq: envelope.seq,
        ),
      );
      return false;
    }
    return true;
  }

  /// Apply an authenticated peer unsend, or buffer it until the post arrives.
  /// False leaves recovery with the sender's durable outbox.
  Future<bool> applyIncomingDelete(NodeId peer, String id) async {
    final deleted = await _owner._storage.isMessageDeleted(peer.hex, id);
    if (deleted && isDeleteCompleted(peer, id)) return true;
    if (deleted || await isIncomingFrom(peer, id)) {
      // A preceding attempt can have committed its tombstone but failed the
      // forensic scrub. A retry must finish that work even with no live row.
      await completeDelete(peer, id, notifyDevices: true);
    } else if (!await hasMessage(peer, id)) {
      bufferPending(peer, id, _PendingOp.delete(incomingOnly: true));
      return false;
    }
    return true;
  }

  bool isDeleteCompleted(NodeId peer, String id) =>
      _completedDeletes.contains(_key(peer, id, true));

  void rememberDeleteCompleted(NodeId peer, String id) {
    _completedDeletes.add(_key(peer, id, true));
    if (_completedDeletes.length > kMaxPendingOps) {
      _completedDeletes.remove(_completedDeletes.first);
    }
  }

  /// The caller has authorized the now-known target's direction. A peer
  /// mutation must enter our durable device log; a deletion FROM that log
  /// must not echo back. Cache completion only after scrub AND publication.
  Future<void> completeDelete(
    NodeId peer,
    String id, {
    required bool notifyDevices,
  }) async {
    final contentId = (await _owner._storage.loadMessageById(
      peer.hex,
      id,
    ))?.fileContentId;
    await _owner._storage.deleteMessage(peer.hex, id);
    if (contentId != null) {
      await _owner._downloadResume.retireAutomaticAfterDeletion(contentId);
    }
    await _owner._storage.scrubDeleted();
    // The local erasure already happened even if publishing to our own
    // devices fails. Do not leave the deleted body visible until another event.
    _owner._signal();
    if (notifyDevices) {
      await _owner._deviceMirror.onMessageDeleted?.call(peer, id);
    }
    rememberDeleteCompleted(peer, id);
  }

  /// Delete a message from this device and immediately scrub its plaintext.
  ///
  /// "This device" was the whole of it until 2026-09-21, and that made the
  /// strongest act in the app the least effective one: `deleteForEveryone`
  /// calls straight through here, so a message erased for the PEER stayed
  /// readable on the person's own second device. The design this path comes
  /// from (doc/MESSAGE-EDIT-DELETE-DESIGN.md) is built for a container opened
  /// under coercion — a surviving sibling copy is precisely the outcome it
  /// exists to prevent, so a delete is now told to the device group.
  Future<void> deleteLocally(String messageId, {String? conversationId}) {
    final publisher = _owner.onMessageDeleted;
    return _sequenceDeletion(
      () => _deleteLocalDecision(
        messageId,
        conversationId: conversationId,
        intent: MessageDeletionIntent.devices,
        publisher: publisher,
      ),
    );
  }

  Future<void> _deleteLocalDecision(
    String messageId, {
    required MessageDeletionIntent intent,
    String? conversationId,
    FutureOr<void> Function(NodeId, String)? publisher,
  }) async {
    final message = await _findForMutation(messageId, conversationId);
    if (message == null) {
      await _retryDeletedId(
        messageId,
        conversationId: conversationId,
        publisher: publisher,
      );
      return;
    }
    if (intent == MessageDeletionIntent.everyone &&
        message.direction != MessageDirection.outgoing) {
      return;
    }
    try {
      await _owner._storage.deleteMessage(
        message.conversationId,
        messageId,
        intent: intent,
      );
    } finally {
      // Eager blob cleanup can fail AFTER its atomic tombstone commit.
      _owner._signal();
    }
    await _owner._storage.scrubDeleted();
    await _retryDeletedId(
      messageId,
      conversationId: message.conversationId,
      publisher: publisher,
    );
  }

  /// Drop live and durable serve state unless another post references it.
  /// Failure is retried from the body-less tombstone, not silently forgotten.
  Future<void> _releaseServeStateForContent(String contentId) async {
    await _owner._downloadResume.retireAutomaticAfterDeletion(contentId);
    if (await _contentReferencedByAnyMessage(contentId)) return;
    final live = _owner._serving[contentId];
    if (live?.source != null) await live!.source!.close();
    if (identical(_owner._serving[contentId], live)) {
      _owner._serving.remove(contentId);
    }
    await _owner._storage.putSetting('served:$contentId', '');
    devLog(() => 'xVeil[content]: released deleted message serve state');
  }

  Future<bool> _contentReferencedByAnyMessage(String contentId) async {
    for (final conversation in await _owner._storage.loadConversations()) {
      for (final message in await _owner._storage.loadMessages(
        conversation.id,
      )) {
        if (message.fileContentId == contentId || message.fileId == contentId) {
          return true;
        }
      }
    }
    return false;
  }

  /// Delete one of our sent messages locally and durably unsend it at the peer.
  Future<void> deleteForEveryone(String messageId, {String? conversationId}) {
    final publisher = _owner.onMessageDeleted;
    return _sequenceDeletion(
      () => _deleteLocalDecision(
        messageId,
        conversationId: conversationId,
        intent: MessageDeletionIntent.everyone,
        publisher: publisher,
      ),
    );
  }

  /// Revoke only the recommendation card originally sent to [peer].
  ///
  /// Binding both the authenticated conversation and the reserved typed body
  /// prevents an audit row (or an API caller) from turning this into an
  /// arbitrary-message deletion primitive.
  Future<bool> revokeSpaceRecommendation(NodeId peer, String messageId) async {
    final message = await _findInConversation(peer.hex, messageId);
    if (message == null ||
        message.direction != MessageDirection.outgoing ||
        message.conversationId != peer.hex ||
        parseSpaceRecommendationMessage(message.body) == null) {
      return false;
    }
    await deleteForEveryone(messageId, conversationId: peer.hex);
    return true;
  }

  /// Edit one of our sent messages and durably propagate the new version.
  Future<void> editOwnMessage(
    String messageId,
    String newBody, {
    String? conversationId,
    List<InlineCustomEmoji> customEmoji = const [],
  }) async {
    final trimmed = newBody.trim();
    if (trimmed.isEmpty) return;
    if (isSpaceRecommendationMessageBody(trimmed)) return;
    if (!isValidInlineCustomEmoji(trimmed, customEmoji)) return;
    final message = await _findForMutation(messageId, conversationId);
    if (message == null || message.direction != MessageDirection.outgoing) {
      return;
    }
    if (isSpaceRecommendationMessageBody(message.body)) return;
    final destination = NodeId.fromHex(message.conversationId);
    if (await _owner._inboundExpiry.edit(destination, message)) return;
    // Append-only, like the incoming edit above — no chunk is orphaned, so
    // there is nothing for a vacuum to reclaim (see [applyIncomingEdit]).
    final editSeq = await _owner._storage.editMessage(
      message.conversationId,
      messageId,
      trimmed,
      customEmoji: customEmoji,
    );
    if (await _owner._inboundExpiry.edit(destination, message)) return;
    _owner._signal();
    // A compact value-specific ID distinguishes concurrent revisions without
    // adding the body or a long target ID to the delivery envelope.
    final operation = crypto.sha256
        .convert(
          utf8.encode(
            jsonEncode([
              messageId,
              editSeq ?? _uuid.v4(),
              messageEditContentHash(trimmed, customEmoji),
            ]),
          ),
        )
        .toString()
        .substring(0, 32);
    Object? failure;
    StackTrace? failureTrace;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } catch (error, trace) {
        failure ??= error;
        failureTrace ??= trace;
      }
    }

    // Preserve the peer obligation before waiting for sibling publication.
    // Network I/O can proceed independently after the durable enqueue.
    await attempt(
      () => _owner.sendDurable(
        destination,
        'edit:$operation',
        WireEnvelope.edit(
          messageId,
          trimmed,
          seq: editSeq,
          customEmoji: customEmoji,
        ),
        awaitLive: false,
      ),
    );
    // My other devices hold their own copy and hear no `edit:` — that frame
    // goes to the PEER. Keep awaiting their durable publication as before.
    // Try both independent effects even if either persistence step fails, and
    // report failure rather than claiming that sibling publication succeeded.
    await attempt(() async {
      // The queue commit above can outlive the post too. Keep this inside
      // attempt: an earlier peer-persistence failure must still be reported,
      // and a live edit must still try its independent sibling publication.
      if (await _owner._inboundExpiry.edit(destination, message)) return;
      await _owner._deviceMirror.onMessageEdited?.call(
        destination,
        messageId,
        trimmed,
        customEmoji,
      );
    });
    if (failure != null) Error.throwWithStackTrace(failure!, failureTrace!);
  }

  /// UI mutations know their conversation already. Never scan/project/sort
  /// unrelated histories, and never fall back to a same-ID row elsewhere
  /// when the named row is absent. Keep the old ID-only path for callers
  /// that genuinely do not have a conversation, such as legacy automation.
  Future<Message?> _findForMutation(
    String messageId,
    String? conversationId,
  ) async {
    if (conversationId != null) {
      return _findInConversation(conversationId, messageId);
    }
    for (final conversation in await _owner._storage.loadConversations()) {
      for (final message in await _owner._storage.loadMessages(
        conversation.id,
      )) {
        if (message.id == messageId) return message;
      }
    }
    return null;
  }

  // A per-ID check must not project and sort the whole history for every
  // mirror or mutation. Storage applies the same live-row/status overlays.
  Future<Message?> _findInConversation(
    String conversationId,
    String messageId,
  ) => _owner._storage.loadMessageById(conversationId, messageId);
}
