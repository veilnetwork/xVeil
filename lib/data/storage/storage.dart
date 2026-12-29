import 'dart:async';
import 'dart:typed_data';
import '../../domain/peer_authorization.dart';

import 'kv_log_store.dart' show SlotUtilization;
import '../../core/ids.dart';
import '../../domain/call_log.dart';
import '../../domain/call_signal.dart';
import '../../domain/chat.dart';
import '../../domain/event.dart';
import '../../domain/message_deletion.dart';
import '../../domain/identity.dart';
import '../../domain/inline_custom_emoji.dart';
import '../../domain/roster.dart';
import '../transport/wire_envelope.dart';

export '../../domain/message_deletion.dart';

final _sharedContentWrites = Expando<Map<String, Future<void>>>();
final _sharedContentWriteEpochs = Expando<int>();
final _sharedContentPins = Expando<Map<String, int>>();

/// Keep staged pieces alive between independent, short write transactions.
Future<T> withSharedContentPin<T>(
  Storage storage,
  String contentId,
  Future<T> Function() work,
) async {
  final pins = _sharedContentPins[storage] ??= {};
  pins.update(contentId, (count) => count + 1, ifAbsent: () => 1);
  _sharedContentWriteEpochs[storage] = sharedContentWriteEpoch(storage) + 1;
  try {
    return await work();
  } finally {
    final count = pins[contentId]!;
    if (count == 1) {
      pins.remove(contentId);
    } else {
      pins[contentId] = count - 1;
    }
    _sharedContentWriteEpochs[storage] = sharedContentWriteEpoch(storage) + 1;
  }
}

int sharedContentWriteEpoch(Storage storage) =>
    _sharedContentWriteEpochs[storage] ?? 0;

/// A staged payload may not yet have a manifest or a referencing row.
bool sharedContentWriteInProgress(Storage storage, String contentId) =>
    _sharedContentWrites[storage]?.containsKey(contentId) == true ||
    _sharedContentPins[storage]?.containsKey(contentId) == true;

/// Keep content-addressed staging and publication together for the collector.
/// Distinct content IDs can make progress independently.
Future<T> withSharedContentWrite<T>(
  Storage storage,
  String contentId,
  Future<T> Function() write, {
  String? previewId,
}) => _withSharedContentLanes(
  storage,
  {contentId, ?previewId},
  write,
  publishing: true,
);

Future<T> _withSharedContentLanes<T>(
  Storage storage,
  Set<String> contentIds,
  Future<T> Function() write, {
  bool publishing = false,
}) async {
  final lanes = _sharedContentWrites[storage] ??= {};
  final previous = <Future<void>>{for (final id in contentIds) ?lanes[id]};
  final done = Completer<void>();
  if (publishing) {
    _sharedContentWriteEpochs[storage] = sharedContentWriteEpoch(storage) + 1;
  }
  for (final id in contentIds) {
    lanes[id] = done.future;
  }
  try {
    await Future.wait(previous);
    return await write();
  } finally {
    if (publishing) {
      _sharedContentWriteEpochs[storage] = sharedContentWriteEpoch(storage) + 1;
    }
    for (final id in contentIds) {
      if (identical(lanes[id], done.future)) lanes.remove(id);
    }
    done.complete();
  }
}

Future<bool> tryPurgeSharedContent(
  Storage storage,
  String contentId,
  int observedWriteEpoch,
  Future<void> Function() purge,
) async {
  if (sharedContentWriteEpoch(storage) != observedWriteEpoch ||
      sharedContentWriteInProgress(storage, contentId)) {
    return false;
  }
  await _withSharedContentLanes(storage, {contentId}, purge);
  return true;
}

/// Settings key recording HOW this space's node identity came to be:
/// `'phrase'` — derived from the onboarding recovery phrase (P2), so the
/// phrase restores it; `'mined'` — minted at random (extra identities, or
/// builds without the native generator). ABSENT on spaces provisioned before
/// the marker existed (legacy) — treat as "no phrase". Local metadata only;
/// it never leaves the deniable container.
const kIdentityOriginSetting = 'identity.origin';

/// One durable local publication obligation. The opaque token identifies the
/// exact stored revision, so acknowledging it cannot remove a newer result.
class PendingCallLogSync {
  const PendingCallLogSync({required this.entry, required this.token});
  final CallLogEntry entry;
  final String token;
}

/// A local consent decision not yet handed to the committed device journal.
/// The original timestamp survives retries; [token] protects acknowledgement
/// against a newer local decision for the same contact.
class PendingContactDecision {
  const PendingContactDecision({
    required this.peer,
    required this.status,
    required this.atMs,
    required this.token,
  });
  final NodeId peer;
  final ContactStatus status;
  final int atMs;
  final String token;
}

/// A newer relationship decision took effect while acceptance was queued.
final class ContactAcceptanceSuperseded implements Exception {
  const ContactAcceptanceSuperseded();

  @override
  String toString() => 'Contact decision changed before acceptance';
}

/// An immutable preference snapshot not yet handed to the device journal.
class PendingContactPreferences {
  const PendingContactPreferences({
    required this.peer,
    required this.atMs,
    required this.payload,
    required this.token,
  });
  final NodeId peer;
  final int atMs;
  final Map<String, Object?> payload;
  final String token;
}

/// Domain-oriented persistence port.
///
/// The production adapter is backed by `hidden-volume`: a [open] call unlocks
/// one space with the user's password; identity/settings map to KV
/// namespaces (SETTINGS, CONTACTS) and ALL conversations' messages go into a
/// SINGLE shared MESSAGE_LOG append-log, each entry tagged with its
/// conversation id (there is NO per-conversation namespace today — see
/// doc/EVENT-LOG-SYNC-DESIGN.md §14.2). Keeping the port domain-shaped (not
/// KV-shaped) means the UI never sees namespace bytes or commit sequencing.
/// A coordinator must join an accepted opener before releasing its facade:
/// close alone cannot cancel native preparation that has not returned yet.
abstract interface class StorageOpeningOwner {
  Future<void> settleOpening();
}

/// Permanent facade retirement. Closing an ordinary session is reversible;
/// replacing/erasing a profile must also reject stale password/key openers.
abstract interface class StorageRetirementOwner {
  void retireOpening();
}

/// Destructive maintenance may not interpret an unreadable roster as absent.
abstract interface class RosterMaintenanceReader {
  Future<List<RosterEntry>?> loadRosterForMaintenance();
}

/// Optional one-pass lookup of incoming file offers in the local message log.
abstract interface class IncomingContentSourceLookup {
  Future<List<NodeId>> incomingContentSourcePeers(String contentId);
}

/// A durable random stream per conversation and local writer.
abstract interface class DirectMessageStreams {
  Future<String> directMessageStream(NodeId peer, String author);

  /// An unverified legacy echo cannot establish which side of a local
  /// history clear it belongs to. Signed device recovery stays available.
  Future<bool> hasLocalHistoryCut(String conversationId);
}

abstract interface class Storage {
  /// Unlock (or create on first run) the user's space with [password].
  /// Returns false if the password does not unlock any space.
  Future<bool> open({required String password, bool createIfMissing = false});

  bool get isOpen;

  /// Open a child space directly from its [keys] (master mode) — no password.
  /// Returns false if the keys match no space, or keys-based open isn't
  /// configured. Mirrors [open] but via stored `SpaceKeys`.
  Future<bool> openWithKeys(Uint8List keys);

  /// Export this open space's opaque `SpaceKeys` (64 bytes) so a master roster
  /// can store it and later reopen this space without a password. **Sensitive**
  /// — never log; lives only inside a master space. Async because the backing
  /// store now runs off the UI isolate (worker), so the keys cross an isolate
  /// boundary.
  Future<Uint8List> exportSpaceKeys();

  /// Persist the parts of the owner a person chose. NOT the node id — that
  /// belongs to this space's node config and is derived from it (audit XV-06).
  /// Writing it here as well gave the container two answers to "who am I".
  ///
  /// Also the marker that says "this space belongs to an identity", which the
  /// clash guards read before writing a roster over it. Written when the space
  /// is created, even if the person named nothing yet.
  Future<void> saveProfile(UserProfile profile);

  /// This space's profile record.
  ///
  /// Three outcomes, and callers MUST keep them apart (audit XV-13):
  ///  * a [UserProfile] — the record is there and readable;
  ///  * `null` — there is NO record. A fresh or erased space.
  ///  * throws [CorruptIdentityRecord] — a record EXISTS but will not parse.
  ///
  /// The last one used to come back as `null` too, so "damaged" was handled as
  /// "empty": the app minted a random identity and looked healthy, and the
  /// "is this space free to write into?" checks (roster conversion, decoy
  /// master) read the same `null` as "nothing here" and would have overwritten
  /// the damaged record. Whatever a caller does on `null`, it must not do on a
  /// throw.
  Future<UserProfile?> loadProfile();

  Future<void> putSetting(String key, String value);
  Future<String?> getSetting(String key);

  /// Persist this identity's veil node config (TOML from `veil_config_init`,
  /// carrying the node keypair) INSIDE the deniable space — so the private key
  /// never lives in a plaintext `config.toml` on disk. Loaded at unlock to boot
  /// the embedded node via deferred-init + apply-config.
  Future<void> saveNodeConfig(String configToml);

  /// The stored node config for this identity, or null if none is saved yet.
  Future<String?> loadNodeConfig();

  /// Persist this space's **master roster** — the list of child identities it
  /// manages (label + each child's opaque `SpaceKeys`). Stored as a KV blob
  /// inside the space, so it inherits the space's deniability; writing one is
  /// what makes a space a *master*. The keys are sensitive — they live only
  /// here, never logged.
  Future<void> saveRoster(List<RosterEntry> entries);

  /// The roster stored in this space, or null if it is a plain identity space
  /// (no roster blob). Null-vs-list is the master-vs-identity discriminator the
  /// app uses after unlock — there is no on-disk flag (deniability).
  /// An invalid explicit storage locator is refused, never reinterpreted as
  /// a legacy-container child or a missing roster.
  Future<List<RosterEntry>?> loadRoster();

  Future<void> upsertContact(Contact contact);

  /// Prepare an incoming/outgoing request against the latest relationship
  /// under the contact write lock. Existing acceptance/block decisions are
  /// preserved; return the effective status so stale work cannot undo consent.
  /// An outgoing [requestId] initializes the pending handshake once. An
  /// incoming ID records what the next local approval must echo.
  Future<ContactStatus> prepareContactRequest(
    NodeId peer, {
    bool incoming = false,
    String? requestId,
  });

  /// Apply a synchronous preference transform to the latest contact while
  /// holding its storage write turn. No creation and no relationship change.
  /// Null from the transform declines the update. The returned record is the
  /// committed one; callbacks must not publish an earlier caller snapshot.
  Future<Contact?> updateContactPrefs(
    NodeId peer,
    Contact? Function(Contact current) update, {
    bool queueForSync = false,
    String? onlyIfLocalPrefsToken,
  });

  Future<List<PendingContactPreferences>> pendingContactPreferences({
    int limit = 64,
    String? afterPeerHex,
  });
  Future<bool> acknowledgeContactPreferences(PendingContactPreferences record);

  /// Apply a peer's accept only to a still-pending local outgoing request,
  /// including a crossed incoming request. Check and write under the same
  /// contact lock as local block/accept decisions. [requestId] must match the
  /// stored ID, including null for a legacy request. [isCurrent] fences the
  /// observed request through the final commit admission.
  /// False leaves the current decision and its durable floor unchanged.
  Future<bool> acceptOutgoingContactRequest(
    NodeId peer, {
    String? requestId,
    bool Function()? isCurrent,
  });

  /// Change a local relationship, preserving its current other fields.
  /// Accepted/blocked decisions queue device publication in the same commit.
  Future<void> setContactStatus(NodeId peer, ContactStatus status);

  /// Apply a verified, effective device-journal decision without echoing it.
  /// Persist its ordering floor so delayed events cannot undo a newer local
  /// decision, even before that local decision reaches the device journal.
  Future<bool> applyContactDecision(
    NodeId peer,
    ContactStatus status,
    int atMs,
  );

  Future<PendingContactDecision?> contactDecisionFloor(NodeId peer);

  Future<List<PendingContactDecision>> pendingContactDecisions({
    int limit = 64,
    String? afterPeerHex,
  });

  Future<bool> acknowledgeContactDecision(PendingContactDecision record);

  /// Persist the local acceptance and its destination-bound response in one
  /// transaction. Preserve the contact's other current fields and the age of
  /// the current pending response. A lost commit reply may leave both durable;
  /// an uncommitted failure must not publish only the accepted status.
  /// A reply to an already accepted peer makes no new local decision and only
  /// proceeds while that relationship is current. Replies bound to different
  /// requests are queued separately and acknowledged by frame ID.
  /// Null means the operation was superseded. A superseded local approval may
  /// throw [ContactAcceptanceSuperseded].
  Future<ContactAcceptanceAdmission?> acceptContactAndEnqueue(
    NodeId peer,
    String frameId,
    Uint8List wire, {
    bool replyOnly = false,
  });

  /// Admit a first request only while the originating owner/lifetime is current
  /// and the durable contact still carries outgoing request intent. Crossed
  /// incoming requests retain it. Check and enqueue under outbox/contact lanes;
  /// newer decisions or retraction cannot authorize this obsolete operation.
  /// Publish [route], when supplied, atomically with the new outbox row.
  Future<bool> admitInitialContactRequest(
    OutboxFrame request, {
    ContactRequestRoute? route,
    required bool Function() isCurrent,
  });

  /// The stored contact for [nodeId], or null if we have no record of them.
  Future<Contact?> getContact(NodeId nodeId);

  Future<List<Conversation>> loadConversations();

  /// Mark [conversationId] read up to its latest message, so its unread count
  /// (the incoming messages since last read, surfaced as [Conversation.unread])
  /// resets to zero. Called when the user opens the conversation.
  Future<void> markRead(String conversationId);

  /// Millis of the latest message marked read in [conversationId]
  /// (0 = never read → every incoming message counts as unread).
  Future<int> readMarker(String conversationId);

  /// Advance the read watermark of [conversationId] to [tsMs]. Monotonic —
  /// an older mark never regresses it (multi-device readMark apply path).
  Future<void> setReadMarker(String conversationId, int tsMs);

  /// Portable read positions, excluding locally allocated legacy sequences.
  Future<Map<String, int>?> readPositions(String conversationId);

  /// Merge one admitted own-device read position, never regressing it.
  Future<void> setReadPosition(String conversationId, String author, int seq);

  /// Incoming messages not covered by the current local read position.
  Future<List<Message>> loadUnreadMessages(String conversationId);

  /// All messages of [conversationId], oldest-first. When [limit] is set,
  /// return only the most-recent [limit] (the tail) — the read side of chat
  /// pagination ("load the latest N, fetch earlier on demand"). Omitting
  /// [limit] returns the whole conversation (used by the internal
  /// find/dedup/flush paths that need every message).
  Future<List<Message>> loadMessages(String conversationId, {int? limit});

  /// ONE live message of [conversationId] by id, or null when there is none —
  /// deleted, unknown, or belonging to a different conversation.
  ///
  /// Scoped by BOTH ids for the same reason as the edit/delete path it shares a
  /// lookup with: a bare id is attacker-chosen, and resolving on it alone would
  /// name records in someone else's chat.
  ///
  /// Exists because [loadMessages] is the wrong shape for "is this id here":
  /// it projects the whole log, filters it to the conversation and SORTS the
  /// result into display order before the caller can look at one row. The
  /// authenticated file fetch did that on every call, for a message it could
  /// name exactly.
  Future<Message?> loadMessageById(String conversationId, String messageId);

  /// Message id -> the seq of the edit whose text it now shows, for every
  /// edited message of the conversation. A row's own `seq` is its POST's; the
  /// edit that won is numbered separately, and two holders of one message
  /// compare texts by it.
  Future<Map<String, int>> editSeqs(String conversationId);

  /// Ids of the messages of [conversationId] this store holds a tombstone
  /// for — erased here, by any route. Legacy tombstones without a
  /// conversation are not listed.
  Future<Set<String>> deletedMessageIds(String conversationId);

  /// A blocked contact's message was received and intentionally kept out of
  /// the chat. Unlike a deletion, this local marker does not propagate to my
  /// other devices; a later sender retry must wait for the person's choice.
  /// [seq] may be absent on messages from older peers. When present, the marker
  /// also fills the sender's gap-fill slot without exposing the message body.
  Future<void> recordBlockedMessage(
    String conversationId,
    String author,
    String messageId,
    int? seq,
  );

  Future<bool> isBlockedMessage(String conversationId, String messageId);

  /// Persist [message] and return it AS STORED — with its event-log (author,
  /// seq) filled in (the caller passes seq for a wire-delivered event to keep
  /// the sender's; otherwise storage allocates the next gap-free one). The
  /// sender reads the returned seq to put it on the wire.
  Future<Message> appendMessage(Message message);

  /// Publish an outgoing streamed file message and its local restart source
  /// in one commit. The source record stays in this device's settings.
  Future<Message> appendMessageWithSource(Message message, String servedSource);

  /// Persist a pre-consent introduction only while the latest contact remains
  /// pending. The contact write turn also excludes accept/block during append.
  /// [isCurrent] is a pure synchronous owner/consent lease check; no I/O.
  /// Null declines without appending. Storage faults still throw.
  Future<Message?> appendPendingContactIntroduction(
    Message message, {
    required bool Function() isCurrent,
  });

  /// Apply a discovered intro-cap eviction only to a still-pending contact.
  /// Logical deletion holds the contact write turn; its required scrub then
  /// finishes outside that lane before return. No async callbacks/network I/O.
  Future<bool> trimPendingContactIntroductions(
    NodeId peer,
    List<String> messageIds, {
    required bool Function() isCurrent,
  });

  /// Adopt authenticated device-journal ordering for a provisional outgoing
  /// echo, only while its raw (author, seq) still matches the supplied pair.
  /// Metadata only: never inserts a post or replaces body/status/attachments,
  /// and never turns the peer's echo into an exportable own wire event.
  Future<bool> adoptMessageOrdering(
    String conversationId,
    String messageId, {
    required String provisionalAuthor,
    required int provisionalSeq,
    required String author,
    required int seq,
  });

  /// The event-log sync state of [conversationId] (§15, RULE HW / RULE NH): per
  /// author seen in the local log, the contiguous high-water and the named holes
  /// (see [ConversationSync]). Derived from the durable (author, seq) the records
  /// carry — every post, edit, void, and delete tombstone consumes a seq, so a
  /// deleted message keeps its slot (R4) and high-water advances past it rather
  /// than stalling on a permanent gap. The sync layer advertises high-water as
  /// an ack + "ship me anything newer" and names holes for targeted re-request,
  /// so gap-fill self-heals the log over a best-effort transport.
  Future<ConversationSync> conversationSync(String conversationId);

  /// Raise the durable gap-fill FLOOR for [author]'s stream in
  /// [conversationId]: [conversationSync] then treats every seq ≤ [floor] as
  /// consumed (no hole, high-water starts there). Monotonic max-merge.
  ///
  /// TWO writers reach this, with DIFFERENT warrants, and the difference
  /// matters to anyone reasoning about what a floor means.
  ///
  /// 1. The author's own declaration, carried on its sync beacon: nothing
  ///    at/below it still exists AT THE SOURCE — its early history was
  ///    cleared/erased, so those seqs are unfillable by ANY re-request.
  ///    Without it, a receiver holding only the author's newer events named
  ///    the missing prefix as holes and re-triggered the same futile re-ship
  ///    on every beacon round, forever (the observed sync ping-pong).
  ///
  /// 2. The RECEIVER giving up on a hole nobody filled — see
  ///    `_MessagingPeerSync._giveUpOnStuckHoles`. That is a statement about
  ///    how long WE waited, not about what exists at the source, and it is
  ///    load-bearing for the same reason: a high-water is a claim of
  ///    contiguity, so one sequence nobody supplies pins it forever and the
  ///    peer re-ships the whole tail above it every round — measured at 316
  ///    frames and 1.4 MB per round between two idle devices.
  ///
  /// The consequence of (2) is worth stating plainly, because the first
  /// warrant does not imply it: those seqs are never REQUESTED again, and the
  /// peer re-ships from our high-water, so nothing offers them either. They
  /// are not refused — this floor is read only by [conversationSync], never on
  /// the store path, so a copy that arrives by any route is still stored.
  ///
  /// Collapsing the two into one monotonic integer is the compromise: a
  /// receiver-side timeout cannot be told from a source-side erasure once it
  /// is written. Separating them needs either sparse accepted-ranges or an
  /// explicit signed skip on the wire, which is a protocol change and not one
  /// this field can carry.
  Future<void> applyAuthorSyncFloor(
    String conversationId,
    String author,
    int floor,
  );

  /// The floor THIS device can honestly declare for its OWN stream ([author] =
  /// our identity hex) in [conversationId]: one below the lowest own event
  /// still stored, or the next-seq counter minus one when nothing is stored —
  /// i.e. exactly the prefix we can no longer re-ship. 0 = nothing to declare.
  Future<int> ownSyncFloor(String conversationId, String author);

  /// Update the delivery [status] of message [messageId] in conversation
  /// [conversationId] (e.g. `sent → delivered` on an ack). Folded over the
  /// append-log, so it never mutates history in place. Scoped by conversation
  /// for the same reason as [editMessage]: an ack is driven by a peer's wire
  /// envelope whose claimed id is attacker-chosen, so a status op only applies
  /// to a message that actually lives in that peer's conversation.
  ///
  /// Answers whether a status was actually RECORDED — false when the id names
  /// no message of this conversation, and false when the message is already at
  /// this status. Callers that tell other devices about the move need that
  /// answer: an ack carries a FRAME id, and most durable frames are not
  /// messages at all (an unsend, an edit, a clear, a content request), so
  /// without it every control frame the peer acknowledges posts a status event
  /// about a message that does not exist.
  Future<bool> markMessageStatus(
    String conversationId,
    String messageId,
    MessageStatus status,
  );

  /// Update the opt-in attestation state of a message (the "request signature"
  /// feature). Folded onto the message like a status op — latest wins.
  Future<void> markMessageSignature(
    String conversationId,
    String messageId,
    MessageSignature signature,
  );

  // ── Call journal ───────────────────────────────────────────────────────────
  // One immutable row per finished call, in its own tiny append-log namespace.
  // The journal must never be a single rewritten KV value: the at-rest store
  // bounds one commit's DataBatch (~4KB) and a hot key's accumulated versions
  // made whole-journal rewrites throw PayloadTooLarge after ~11 rows, silently
  // losing calls from the journal.

  /// Append a call revision when it outranks the current record under
  /// [compareCallLogEntries]. Identical/older observations return false.
  /// Keep the newest [cap] calls by logical order, with legacy dates and call
  /// ids as fallbacks. Appending precedes a separate cleanup commit;
  /// interrupted cleanup must not expose duplicate logical calls.
  /// A previously unknown call older than a full journal returns true but is
  /// immediately aged out, as for ordinary journal retention.
  /// [queueForSync] allocates an order for new local calls and commits the
  /// publication obligation atomically with the accepted revision.
  /// Mirrored projections must leave it false to avoid publication echoes.
  Future<bool> appendCallLogEntry(
    CallLogEntry entry, {
    required int cap,
    bool queueForSync = false,
  });

  /// Every call-journal row, newest-first (by [CallLogEntry.atMs]).
  /// Namespace read failures propagate: callers must not treat unavailable
  /// history as an empty, successfully migrated or restored journal.
  Future<List<CallLogEntry>> callLogEntries();

  /// Stage a retained legacy result for publication, without changing history.
  Future<void> queueCallLogSync(CallLogEntry entry);

  /// Pending results in stable key order. [afterCallId] is an exclusive cursor
  /// into that order; failed records must not starve subsequent pages.
  Future<List<PendingCallLogSync>> pendingCallLogSync({
    int limit = 64,
    String? afterCallId,
  });

  /// Clear only the exact revision handed off to the durable device journal.
  Future<bool> acknowledgeCallLogSync(PendingCallLogSync record);

  // ── Durable frame outbox ───────────────────────────────────────────────────
  // Persist a control frame that MUST reach a peer so a flush re-drives it (live
  // + mailbox) across restarts until acked. Chat messages have their own durable
  // path; this covers everything else (sign, edit, delete, clear, accept, …).

  /// Persist [wire] addressed to [peerHex] under [frameId]. Idempotent on
  /// [frameId] — enqueueing the same id twice keeps one pending entry.
  Future<void> enqueueOutboxFrame(
    String frameId,
    String peerHex,
    Uint8List wire,
  );

  /// Admit a manual request retry only while the contact is pendingOutgoing.
  /// Check contact, caller lease and optional exact prior frame under the
  /// contact/outbox write lanes. A retired/replaced prior frame is refused.
  /// Null [expected] supports old requests without a durable Outbox copy.
  /// [isCurrent] is a synchronous, side-effect-free cancellation/owner check;
  /// it must not call storage. False makes no new queue entry. Storage faults
  /// still throw. Identical held rows keep their original enqueue age.
  /// A retry creating a missing row can include the original staged [route].
  Future<bool> admitContactRequestRetry(
    OutboxFrame request, {
    ContactRequestRoute? route,
    OutboxFrame? expected,
    required bool Function() isCurrent,
  });

  /// Admit one complete immutable transfer with ONE atomic index publication, before any
  /// part is sent. Failure leaves either no new rows or the complete image
  /// (a reply can be lost after commit), never an admitted prefix. Existing
  /// IDs must match exact destination/wire; retries retain their original age.
  /// Bounded to 4096 unique frames, one recipient and 16 MiB of wire bytes.
  Future<void> enqueueOutboxTransfer(List<OutboxFrame> frames);

  /// Exact current destination/wire membership, without scanning the queue.
  /// A sender uses this after admission waits so ACK/expiry cannot be undone
  /// by re-enqueueing an obsolete initial-send copy.
  Future<bool> containsOutboxFrame(OutboxFrame expected);

  /// Mark [frameId] delivered (recipient acked) so the flush stops re-driving it.
  /// Retire the durable frame [frameId], but only if it was addressed to
  /// [fromPeerHex]. See `HiddenVolumeStorage.ackOutboxFrame` (audit XV-02).
  /// An acknowledged call ending also retires its obsolete offer.
  /// A retirement accepted before orderly closure settles before the store closes.
  Future<void> ackOutboxFrame(String frameId, {required String fromPeerHex});

  /// Retire matching rows in ONE atomic commit. Return only IDs addressed to
  /// [fromPeerHex]. A failure must never expose a partially retired batch.
  /// An acknowledged call ending also retires its obsolete offer.
  /// Accepted batches settle before orderly closure, like [ackOutboxFrame].
  Future<List<String>> ackOutboxFrames(
    Iterable<String> frameIds, {
    required String fromPeerHex,
  });

  /// The frames still awaiting delivery (enqueued and not yet acked).
  /// Throws if the queue cannot be read. An empty list confirms there are no
  /// pending frames.
  Future<List<OutboxFrame>> pendingOutboxFrames();

  /// Replace a complete immutable transfer locally, without claiming a peer ACK.
  /// Compare every expected destination/wire first. Persist ALL replacement
  /// rows before atomically retiring the old index set; a failed staging write
  /// retains the complete old copy. New IDs may already exist from a retry but
  /// must carry identical bytes. Keeps replacement enqueue timestamps.
  /// An empty replacement is an explicit local discard, still compared and
  /// retired atomically with its durable scrub obligation; it is not an ACK.
  Future<bool> replaceOutboxFrames(
    List<OutboxFrame> expected,
    List<OutboxFrame> replacement,
  );

  /// Complete durable orphan-payload/vacuum work left by local replacements.
  /// Failure retains its retry obligation across reopen.
  Future<void> finishOutboxCleanup();

  /// Append a new edit event for message [messageId] in conversation
  /// [conversationId] with [newBody]; the fold collapses to the latest text and
  /// the prior versions stay as history until a scrub reclaims them. Scoped by
  /// [conversationId] because an edit can be driven by a peer's wire envelope
  /// whose claimed id is attacker-chosen — resolving on the bare id would let a
  /// peer rewrite a message in someone else's chat.
  ///
  /// Returns the per-(conv, author) seq the edit event was written under (so the
  /// caller can put it on the wire for the peer to fold under the SAME identity,
  /// §15 R4/R5), or null if the id is unknown in that conversation (a no-op).
  /// Pass [seq] when FOLDING a wire-delivered edit (keep the editor's seq, do not
  /// allocate); omit it for a locally-originated edit (allocate the next seq).
  /// [reflected] records a queried counterpart's copy without claiming a slot
  /// in the original author's replayable event stream; it requires [seq].
  Future<int?> editMessage(
    String conversationId,
    String messageId,
    String newBody, {
    int? seq,
    List<InlineCustomEmoji> customEmoji = const [],
    bool reflected = false,
  });

  /// The forward log events authored by [author] in [conversationId] with seq
  /// strictly greater than [fromSeq], oldest-first, capped at [limit] (the
  /// gap-fill re-ship batch, §15 step 3c). Each is a [LogEvent]: a live post/edit
  /// carries its body; a deleted/superseded slot surfaces as an inert
  /// [EventKind.void_] (seq only, no id/body — §12.1) so the peer can advance its
  /// high-water past it without resurrecting anything. Drives the receiver-named
  /// gap-fill: ship the peer every event it is missing above its high-water.
  Future<List<LogEvent>> loadEventsSince(
    String conversationId,
    String author,
    int fromSeq, {
    int limit,
  });

  /// Record an inert void at (author=[author], [seq]) in [conversationId] (a
  /// gap-fill [WireKind.voidSeq] from the peer): occupies the seq slot so the
  /// per-author high-water advances past a deleted/superseded event the peer
  /// never delivered, without resurrecting any message (renders nothing).
  /// Idempotent — a slot already present is a no-op.
  Future<void> applyRemoteVoid(String conversationId, String author, int seq);

  /// The edit history of message [messageId] in [conversationId], oldest-first:
  /// the original post followed by each retained edit, with per-version
  /// metadata (author, seq, time). Empty if the message is unknown / deleted. In
  /// the "keep history" model the superseded versions live in the log until a
  /// clear-history scrub or retention pass reclaims them, so this returns just
  /// the current version when nothing prior was retained.
  Future<List<MessageVersion>> loadMessageHistory(
    String conversationId,
    String messageId,
  );

  /// Permanently remove message [messageId] in conversation [conversationId]
  /// (incl. a received one). Tombstones the SAME log record so the body no
  /// longer reads back, then the prior chunk is reclaimed by [scrubDeleted] for
  /// true (forensic) erasure. Legacy exclusive blobs are removed atomically;
  /// shared 64-hex content ids are quarantined for the global chat/cloud/group
  /// reachability collector. No-op if the id is unknown IN THAT CONVERSATION
  /// (scoped for the same reason as [editMessage]).
  /// When [intent] is supplied, persist its recovery obligations in the SAME
  /// commit as the tombstone. A peer or mirrored erase leaves it null.
  Future<void> deleteMessage(
    String conversationId,
    String messageId, {
    MessageDeletionIntent? intent,
  });

  /// Local deletion obligations survive loss of the source row and restart.
  /// Completes committed deletion scrubs before yielding recovery work.
  /// The cursor is an opaque [pendingMessageDeletionKey], not a new log seq.
  /// With both IDs known, query the exact conversation's recovery intent.
  Future<List<PendingMessageDeletion>> pendingMessageDeletions({
    String? messageId,
    String? conversationId,
    String? afterKey,
    int limit = 64,
    bool includeMirrorOnly = true,
  });

  /// Clear only the effects whose durable handoff/cleanup succeeded.
  Future<void> completeMessageDeletion(
    String conversationId,
    String messageId, {
    bool mirror = false,
    bool peer = false,
    bool serving = false,
  });

  /// Whether [messageId] in conversation [conversationId] was deleted (a
  /// tombstone exists for it). Lets the messaging layer refuse to RESURRECT a
  /// deleted message if the sender re-delivers it (deniability: deleted stays
  /// deleted). Stays true forever — there is no un-delete.
  Future<bool> isMessageDeleted(String conversationId, String messageId);

  /// Consume an already-expired unseen message without storing its body.
  /// The local tombstone prevents a replay after TTL is disabled or the wall
  /// clock moves back. A supplied original author/seq keeps its gap-fill slot;
  /// absent legacy positions never allocate an outgoing sequence. Never
  /// overwrites a live row or requests deletion on another device.
  Future<bool> recordExpiredMessage(
    String conversationId,
    String messageId, {
    String? author,
    int? seq,
  });

  /// Consume an unseen post after an authorized deletion arrived first.
  /// Atomically preserve the original sequence slot and, when requested, the
  /// own-device publication obligation. Never stores or overwrites a body.
  Future<bool> recordUnseenMessageDeletion(
    String conversationId,
    String messageId, {
    String? author,
    int? seq,
    bool notifyDevices = false,
  });

  /// Remove a whole conversation with [peer]: forensically delete its messages,
  /// drop the contact record + its chat-list index entry, and scrub. This is
  /// unconditional, irreversible conversation deletion. Pending-request UI
  /// actions must use [cancelPendingContactRequest] instead.
  Future<void> removeConversation(NodeId peer);

  /// Retract only a still-pending local outgoing request. Check consent and erase
  /// under the same contact write serialization: a delayed cancel action must
  /// not delete an accepted conversation, an incoming-only request or a block.
  /// [isCurrent] keeps an action waiting in this lane tied to its own request.
  /// Returns false without modifying storage when the request is no longer
  /// locally requested (including crossed requests). Explicit conversation
  /// deletion remains unconditional.
  Future<bool> cancelPendingContactRequest(
    NodeId peer, {
    required bool Function() isCurrent,
  });

  /// Forensically delete every message of [peer]'s conversation whose ORIGINAL
  /// post time is older than [retentionDays] days (edits do NOT refresh the
  /// clock — the original send time governs, so a year-old message edited
  /// yesterday is still pruned under a 3-month policy). Tombstones the posts,
  /// retires their blob references, voids retained edit rows, then scrubs so no
  /// superseded text survives; globally shared hash-CIDs follow the delayed
  /// reachability collector. No-op when [retentionDays] <= 0
  /// (unlimited). Returns how many messages were pruned. Local-only.
  /// A recorded local elapsed observation keeps that original age through
  /// calendar corrections within a boot. Legacy or unmatched observations
  /// use the calendar cutoff.
  Future<int> pruneConversation(NodeId peer, int retentionDays);

  /// The same forensic prune as [pruneConversation], expressed as an INSTANT
  /// rather than a number of days.
  ///
  /// Disappearing messages needs a window measured in seconds, and "0 days"
  /// cannot say "thirty seconds ago". Both entry points share one
  /// implementation so a message that disappears and a message that ages out
  /// leave the store in exactly the same state — the same tombstones, the same
  /// voided edit rows, the same scrub. Returns how many messages were pruned.
  Future<int> pruneConversationBefore(NodeId peer, DateTime cutoff);

  /// Erase every message of the conversation with [peer] but KEEP the contact +
  /// chat-list entry — the chat stays, emptied. Tombstones + scrubs exactly like
  /// [removeConversation]; shared hash-CID blobs enter global GC quarantine.
  /// Cleared messages cannot resurrect if the peer re-delivers them.
  /// Local-only; the peer is not notified. Irreversible.
  Future<void> clearMessages(NodeId peer);

  /// Clear the conversation with [peer] AND emit a propagatable + replayable
  /// clear EVENT: a per-author seq watermark (= the current high-water) under
  /// [selfHex]'s next seq. Scrubs + tombstones locally like [clearMessages]; the
  /// watermark additionally lets ANOTHER device (the peer, or the author's own
  /// other device) reach the same emptied state on replay. Returns the event
  /// (author, seq, watermark) so the caller ships it on the wire. Only the
  /// watermark travels — no cleared id/text (no oracle).
  ///
  /// Exact linked-device erasures, including [observedHeldIds], are saved
  /// with the local tombstones. Only the watermark is sent to the contact.
  Future<({String author, int seq, Map<String, int> watermark, int atMs})>
  emitClearConversation(
    NodeId peer,
    String selfHex, {
    Set<String> observedHeldIds = const {},
  });

  /// Exclusive boundary for an incoming request awaiting local consent.
  Future<int> captureClearBoundary();

  /// Apply a clear event received from [author] for [peer]'s conversation: record
  /// the [watermark], scrub + tombstone every local message at/below it (keep
  /// anything newer), and occupy the clear's own ([author], [seq]) slot so the
  /// per-author stream stays gap-free. Idempotent on (author, seq).
  ///
  /// The watermark names BOTH sides on purpose — "clear for everyone" that only
  /// erased the sender's half of a conversation would leave the other half
  /// behind. [selfHex] is our own author id, needed because the entry for OUR
  /// stream is bounded here by what we actually hold: a sender can ask for what
  /// exists to go, never for what has not happened yet.
  ///
  /// [ownClearAtMs] applies only when [author] is [selfHex] — a clear of this
  /// identity's own making, arriving from one of its other devices. The
  /// bounding above drops every watermark key that is neither the author nor
  /// ourselves, and when WE are the author the dropped key is THE PEER, which
  /// is half the conversation; so our own clear is bounded by that moment as
  /// well, held down to our own clock so a fast sibling cannot reach into our
  /// future.
  Future<void> applyRemoteClear(
    NodeId peer,
    String author,
    int seq,
    Map<String, int> watermark, {
    required String selfHex,
    int? ownClearAtMs,
    int? beforeLogId,
    String? peerStream,
    bool fromOwnDevice = false,
  });

  /// Erase precisely the ids observed by an authenticated linked device.
  /// Tombstones also cover copies that have yet to arrive.
  Future<void> applyObservedMessageDeletions(NodeId peer, Set<String> ids);

  /// Retire the linked-device publication obligation for an admitted batch.
  Future<void> completeObservedMessagePublication(
    String conversationId,
    List<String> ids,
  );

  /// FORENSICALLY erase this whole space — every namespace (identity, contacts,
  /// messages, file blobs) — then scrub orphaned chunks, so the deleted
  /// identity's data can no longer be recovered even by a password-holder.
  /// Irreversible. The caller must have this space OPEN.
  Future<void> eraseSpace();

  /// Reclaim/overwrite chunks orphaned by edits and deletes so the prior
  /// plaintext is no longer recoverable from the container even by a
  /// password-holder. Backed by hidden-volume's vacuum/compact; a no-op on the
  /// in-memory fake (which never persists). MUST be run after edit/delete to
  /// make erasure deniable rather than merely rely on logical tombstones.
  Future<void> scrubDeleted();

  /// Bench/debug relief: erase the file-blob namespace WHOLESALE (every stored
  /// manifest, attachment and streamed piece), freeing its log-index slots —
  /// [deleteFile]-style scrubbing overwrites records in place and can never
  /// shrink the per-namespace index, so a long-running soak bench eventually
  /// hits the index cap (HvException.IndexFull) even though everything was
  /// "deleted". Erasing the namespace drops it from the commit roots entirely;
  /// the next store recreates it fresh. Stale `file:*` KV metadata is dropped by
  /// [sweepSettingsGarbage] (wholesale). Returns the number of erased entries.
  /// NOT for product UI.
  Future<int> purgeFileStore();

  /// How much of the container file is still live data, as this space sees it
  /// — or null when the backing cannot say (locked, in-memory fake, shared
  /// multi-space handle).
  ///
  /// The one number the maintenance UI was missing. Nothing else in this port
  /// distinguishes a 7 GB container holding 5 MB of messages from a 7 GB
  /// container holding 7 GB of them, so the app could only ever show a size
  /// and leave the user to guess whether compacting was worth a password and a
  /// reconnect. See [SlotUtilization] for why the file grows that way.
  ///
  /// Read-only and cheap: it reports, it never repacks.
  Future<SlotUtilization?> containerUtilization();

  /// Read the container's sticky hardening failure and, if there is one this
  /// store has not written down yet, KEEP it.
  ///
  /// The container holds that record in memory only, so a warning nobody read
  /// before the app closed is gone on the next open — and what it says is that
  /// a commit's size is readable to a multi-snapshot adversary, or that the
  /// slots it reused stand alone in a snapshot diff (report12 HV-L4). The
  /// durable copy is what survives the restart the in-memory one does not.
  ///
  /// Returns what is now on record, container-fresh or previously kept, and
  /// null when there is nothing and when the store cannot answer — a null is
  /// "not reported", never "there was none".
  ///
  /// It deliberately does NOT acknowledge the record to the container.
  /// Acknowledging means "I have shown this to the person", and writing it to
  /// a settings key shows it to nobody.
  Future<String?> retainHardeningWarning();

  /// Forget the kept warning — "I have shown this to the person".
  ///
  /// Clears BOTH copies: the container's own sticky record first, then this
  /// store's durable one. Acknowledging only one would leave the other to
  /// re-report it forever, and the container's contract for its half is
  /// exactly this sentence.
  ///
  /// THROWS if the container refuses, and then nothing is cleared: an
  /// acknowledgement that half happened must read as not having happened, or
  /// the app side hides a record the container is still holding.
  ///
  /// Clearing is not a tombstone. A later hardening failure — a padding, churn
  /// or sync step that fails next week — is a new record and is reported
  /// again; only THIS one is dismissed.
  Future<void> acknowledgeHardeningWarning();

  /// Bench/debug: entry counts per storage namespace, for diagnosing which
  /// namespace is approaching the log-index cap. Message-log diagnostics also
  /// split the total into legacy/sharded rows and report the active shard count.
  Future<Map<String, int>> namespaceCounts();

  /// Raw keys of the settings namespace (every key family: `set:*`, `file:*`,
  /// `conv_seq:*`, …), for diagnostics and garbage-collection audits.
  Future<List<String>> settingsKeys();

  /// Garbage-collect dead bookkeeping keys from the settings namespace. The
  /// namespace's B+ index has a hard entry budget (HvException.IndexFull), and
  /// several per-content key families (`set:saved:<cid>`, `set:served:<cid>`)
  /// outlive the data they describe, so an aged store wedges every new file
  /// piece write. Always drops `set:saved:<cid>` records whose content id no
  /// message references. With [wholesale] (after purgeFileStore+purgeMessageLog) also
  /// drops the file-store bookkeeping families (`file:*`, `filepiece:*`,
  /// `set:served:*`, `set:gone:*`) that describe the just-erased namespaces.
  /// Cursors (`conv_seq:*`, `set:sync_floor:*`, `msg_next_id`,
  /// `file_next_log`) and identity/config records are never touched.
  /// Returns the number of keys deleted.
  Future<int> sweepSettingsGarbage({bool wholesale = false});

  /// Bench/debug relief: erase the WHOLE message log (every conversation's
  /// rows) to free its log-index slots. Contacts and the per-author `conv_seq`
  /// cursors (settings KV) survive, so subsequent events keep gap-free,
  /// never-reused seqs and peers fold them normally. NOT for product UI.
  Future<int> purgeMessageLog();

  /// Persist a file deniably inside the container under [fileId].
  /// [retireHints] names obsolete files that may be scrubbed atomically with
  /// publication. Callers must prove no other logical reference needs them.
  /// This is a bounded optimization, not a cleanup receipt: implementations
  /// may ignore any hint. The caller must still [deleteStoredFile] every
  /// obsolete file after publication and retain its usual retry descriptor.
  /// [fileId] itself must not be a hint.
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  });

  /// Load a previously stored file, or null if unknown / incomplete.
  ///
  /// THIS HOLDS THE WHOLE FILE IN RAM. [maxBytes], when given, is a hard
  /// ceiling enforced against the RECORDED SIZE before a byte is read: a file
  /// larger than it comes back null rather than being reassembled. Prefer
  /// [readFileRange] wherever the caller can stream.
  ///
  /// The ceiling lives here rather than at the call sites because here is where
  /// the size is actually KNOWN. A caller checking a size it was handed —
  /// `(media.size ?? 0) > limit` — passes an absent size as zero and reads a
  /// file of any size at all, which is exactly what a hostile sender omits
  /// (audit report8).
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes});

  /// Remove one stored blob from either encrypted tier. The implementation
  /// atomically scrubs its in-volume key/chunk metadata before best-effort
  /// ciphertext unlink. Call [scrubDeleted] afterwards to vacuum overwritten
  /// in-volume records. Higher layers must prove the cid is no longer shared
  /// by another logical reference before calling this deduplicated-blob API.
  Future<void> deleteStoredFile(String fileId);

  /// One fail-closed snapshot of the shared content-addressed blob namespace.
  /// [storedContentIds] contains every 64-hex payload with either payload or
  /// `mf:<cid>` metadata. [referencedContentIds] is the union of live personal
  /// chat and personal-cloud references. Group/Space references deliberately
  /// remain in GroupService, which is the only layer able to validate signed
  /// rows, decrypt protected channels, and apply retention correctly.
  ///
  /// When [complete] is false a caller MUST NOT delete anything: a malformed or
  /// unreadable durable root is uncertainty, not proof that its blobs are dead.
  /// Download authorization also requires a complete snapshot. A failed
  /// scan revokes cached grants. Pin the identity and capture the storage
  /// fence before scanning, then discard the result if either changes.
  /// Only live references authorize reads, including subsequent ranges.
  Future<SharedContentReferenceSnapshot> sharedContentReferenceSnapshot();

  /// True iff a blob is already stored under [fileId] — a cheap existence check
  /// (no chunk reads). Content dedup: a received file whose contentId we already
  /// hold is referenced (a fresh filePost event), not re-fetched over the network.
  Future<bool> hasFile(String fileId);

  /// Store ONE piece of a STREAMED file incrementally (its own record-run), so a
  /// large file is never held whole in RAM and its size is bounded by disk, not
  /// [kMaxStoredFileBytes]. [hasFile] becomes true once all [pieceCount] pieces
  /// are stored. Idempotent per (fileId, pieceIndex).
  Future<void> storeFilePiece(
    String fileId,
    int pieceIndex,
    int pieceCount,
    int pieceSize,
    int totalSize,
    Uint8List bytes, {
    String? name,
  });

  /// Read [length] bytes at [offset] of a stored file WITHOUT loading it whole
  /// (reads only the covering records) — lets the sender serve a wire chunk
  /// straight from disk. Null if unknown / a needed record is missing.
  Future<Uint8List?> readFileRange(String fileId, int offset, int length);

  /// Byte length of a stored file, or null if unknown / incomplete.
  ///
  /// The missing half of [readFileRange]: a caller that wants to stream a blob
  /// needs its length to walk the ranges and to answer HTTP `Content-Length` /
  /// `Content-Range`, and without this the only way to learn it was
  /// [loadFile] — reading the whole blob into RAM to find out how big it is,
  /// which is exactly what streaming exists to avoid.
  Future<int?> fileSize(String fileId);

  // --- Ratchet sessions ---------------------------------------------------
  //
  // veil agrees the keys and advances the chains; it keeps none of it. Its one
  // database belongs to the mailbox and is reachable from neither the send path
  // nor the frame dispatcher, so the durable half of forward secrecy is the
  // host's, and in this app the host's durable store is the deniable container.
  //
  // The unit is one CONVERSATION, named by the 64-byte key veil hands out
  // (`our device ‖ their node ‖ their device`), and its value is an opaque blob
  // in which EVERY BYTE IS KEY MATERIAL: never parsed, never logged, never
  // diffed, never put in an error report.

  /// Every conversation key with state stored in this space.
  ///
  /// Read once at startup: each one has to be handed back to veil BEFORE
  /// traffic flows, because a frame for a conversation that was not restored
  /// cannot be opened and — unlike a dropped packet — the sender has already
  /// advanced its chain, so nothing will ever re-send it in a readable form.
  Future<List<Uint8List>> ratchetConversationKeys();

  /// The stored state of one conversation, or null when nothing complete is
  /// held under [conversationKey]. Never returns a partial blob: half a session
  /// is a session with the wrong keys.
  Future<Uint8List?> loadRatchetState(Uint8List conversationKey);

  /// Persist [entries] — the conversations veil has just named as changed.
  ///
  /// Called after every send and every receive, before the operation counts as
  /// finished. A write that is skipped is a message key that exists nowhere,
  /// and the message that needed it never opens and never says why.
  ///
  /// Each conversation lands atomically: a torn write would restore a session
  /// whose halves came from different points in the chain.
  Future<void> saveRatchetStates(List<RatchetStateEntry> entries);

  /// Signed peer revocation floors in this identity's protected storage.
  /// Corrupt or partial records throw; they must never become an empty cache.
  Future<List<PeerAuthorizationEntry>> loadPeerAuthorization();

  /// Reconcile one bounded native snapshot. Each document update is atomic.
  /// The native store never evicts revocations; absent ordinary cache rows may
  /// be removed first to keep the number of stored peers bounded on a crash.
  Future<void> replacePeerAuthorization(List<PeerAuthorizationEntry> entries);

  /// Drop the stored state of [conversationKeys]. Returns how many were held.
  ///
  /// Irreversible by nature — nothing public can rebuild a chain — so this is
  /// for a deleted chat, a forgotten contact or a device that is no longer
  /// ours, never for eviction.
  Future<int> forgetRatchetStates(Iterable<Uint8List> conversationKeys);

  /// Lock the space and zeroize in-memory key material.
  Future<void> close();
}

/// Byte length of a conversation key: `our device (16) ‖ their node (32) ‖
/// their device (16)`. Mirrors `VEIL_RATCHET_KEY_LEN`.
///
/// Flat and reversible rather than a digest, deliberately: a host dropping a
/// removed device or a forgotten contact decides what to drop by READING the
/// key, instead of keeping a side table back to peers. Nothing in it is secret
/// — all three identifiers already travel on the wire.
const int kRatchetKeyLen = 64;

/// Offset of the peer's 32-byte node id inside a conversation key.
const int kRatchetKeyPeerNodeOffset = 16;

/// Upper bound on one conversation's exported state. Mirrors
/// `VEIL_RATCHET_MAX_STATE_LEN`.
///
/// Ordinary state is about 1.4 kB. Crossed initiation retains at most two
/// ratchets with bounded skipped keys and tree nodes. This ceiling covers
/// their combined worst case; buffers are sized to actual exported bytes.
const int kRatchetMaxStateLen = 1024 * 1024;

/// One conversation's persisted ratchet state.
///
/// [blob] is opaque and wholly secret. It is produced by `veil_ratchet_export`
/// and consumed by `veil_ratchet_import`, and nothing between the two may look
/// inside it.
final class RatchetStateEntry {
  const RatchetStateEntry(
    this.conversationKey,
    this.blob, {
    this.sendReservation,
  });

  /// 64 bytes; see [kRatchetKeyLen].
  final Uint8List conversationKey;

  /// The exported session. EVERY BYTE IS KEY MATERIAL.
  final Uint8List blob;

  /// Optional encoded sending floor, committed WITH this snapshot by
  /// [AtomicRatchetSnapshotReservations]. This is metadata, not a permit:
  /// the host still attempts its rollback anchor before native publication.
  /// Writers without that capability must not be handed paired entries.
  final String? sendReservation;

  /// The peer's node id — the 32 bytes in the middle of the key.
  ///
  /// The one field a host is meant to read: it is what makes "forget everything
  /// belonging to this contact" answerable without a side table.
  Uint8List get peerNodeId => Uint8List.sublistView(
    conversationKey,
    kRatchetKeyPeerNodeOffset,
    kRatchetKeyPeerNodeOffset + 32,
  );
}

/// Capability of [Storage.saveRatchetStates]: each paired entry is atomic,
/// including its reservation setting. Earlier complete entries may survive a
/// later failure; return does not itself grant any native publication floor.
abstract interface class AtomicRatchetSnapshotReservations {}

/// A paired entry exceeds the bounded transaction budget. The caller may
/// retry unpaired snapshots through the original separate-reservation path.
final class RatchetSnapshotReservationTooLarge implements Exception {
  const RatchetSnapshotReservationTooLarge();
}

/// Canonical settings key shared by snapshot writers and recovery readers.
String ratchetReservationSettingKey(Uint8List conversationKey) =>
    'ratchet_reserve:${[for (final b in conversationKey) b.toRadixString(16).padLeft(2, '0')].join()}';

/// Capture before walking attachment references. A session switch, erasure
/// or publication of a new cloud index invalidates a previous observation.
abstract interface class AttachmentReadFence {
  /// Remains pinned to one open storage session across range reads.
  bool Function() captureAttachmentSession();

  /// Invalidated by changes to the references within that session.
  bool Function() captureAttachmentReadFence();
}

/// Storage-owned half of a global MediaObject reachability scan.
final class SharedContentReferenceSnapshot {
  const SharedContentReferenceSnapshot({
    required this.storedContentIds,
    required this.referencedContentIds,
    this.downloadableContentIds,
    required this.complete,
  });

  final Set<String> storedContentIds;
  final Set<String> referencedContentIds;

  /// When present, only these references authorize direct API downloads.
  /// GC additionally retains local trash and recovery-only index slots.
  final Set<String>? downloadableContentIds;
  final bool complete;
}

/// Local encrypted metadata for one pending request. Never sent on the wire.
typedef ContactRequestRoute = ({NodeId peer, String requestId, String value});

String contactRequestRouteKey(NodeId peer) => 'ygg.req.1.${peer.hex}';

/// One persisted, not-yet-delivered control frame in the durable outbox.
class OutboxFrame {
  const OutboxFrame({
    required this.frameId,
    required this.peerHex,
    required this.wire,
    this.enqueuedAtMs,
  });

  /// Caller-chosen id (e.g. `sigreq:<msgId>`); also the ack key.
  final String frameId;

  /// Recipient node-id hex.
  final String peerHex;

  /// The exact bytes to (re-)send / (re-)stash.
  final Uint8List wire;

  /// When this frame was queued, if the record carries it.
  ///
  /// `null` for rows written before frames were stamped. Age-based retention
  /// must therefore treat null as "unknown", never as "ancient" — the whole
  /// point of the queue is that a peer away for a day still finds its frames,
  /// and a migration is no reason to drop them.
  final int? enqueuedAtMs;

  static bool mayWithdrawCallOffer(String frameId, String peerHex) =>
      frameId.startsWith('call:') &&
      (frameId.endsWith(':cancel:$peerHex') ||
          frameId.endsWith(':end:$peerHex'));

  static String? callOfferWithdrawnBy(CallSignal signal, String peerHex) =>
      switch (signal.type) {
        CallSignalType.cancel ||
        CallSignalType.end => 'call:${signal.callId}:offer:$peerHex',
        _ => null,
      };

  String? get withdrawnCallOfferFrameId {
    if (!mayWithdrawCallOffer(frameId, peerHex)) return null;
    final signal = _readCallSignal();
    return signal == null ? null : callOfferWithdrawnBy(signal, peerHex);
  }

  bool get isCallOffer =>
      frameId.endsWith(':offer:$peerHex') &&
      _readCallSignal()?.type == CallSignalType.offer;

  CallSignal? _readCallSignal() {
    try {
      final envelope = WireEnvelope.decode(wire);
      if (envelope.kind != WireKind.callSignal ||
          envelope.frameId != frameId ||
          envelope.seq != null) {
        return null;
      }
      final signal = CallSignal.tryDecode(envelope.body);
      if (signal == null ||
          frameId != 'call:${signal.callId}:${signal.type.name}:$peerHex') {
        return null;
      }
      return signal;
    } catch (_) {
      // An unreadable row cannot authorize removing another frame.
      return null;
    }
  }
}

typedef ContactAcceptanceAdmission = ({
  OutboxFrame frame,
  List<String> retiredFrameIds,
});

/// Local sync work for a whole group or community, including receipts.
/// An empty queue does not prove that every member has read a post.
abstract interface class GroupOutboxReader {
  Future<bool> hasPendingGroupSync(NodeId group);
}

/// Optional atomic retirement of moot state, guarded by a retained successor.
/// All rows must still exist with the exact peer and wire bytes. A missing or
/// changed successor returns false; it must never be recreated after its ACK.
abstract interface class GuardedOutboxRetirement {
  Future<bool> retireOutboxFramesIfCurrent({
    required List<OutboxFrame> obsolete,
    required OutboxFrame retained,
  });
}
