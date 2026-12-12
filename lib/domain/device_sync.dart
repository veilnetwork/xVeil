// Multi-device epic, brick 1 (doc/MULTIDEVICE-DESIGN.md): the sync-event
// vocabulary that rides the device group's message-log. Pure domain — events
// travel as group-message BODIES (signed per device like any group message),
// so the wire/persistence/admission machinery is the groups foundation as-is.

import 'dart:async';
import 'dart:convert';

import '../core/ids.dart';
import '../crypto/blake3.dart';
import 'chat.dart' show MessageStatus, isAcceptableWireSeq;
import 'device_preference_causality.dart'
    show DevicePreferenceChange, isPlainDevicePreferenceRow;
import 'disappearing_messages.dart';
import 'group_message.dart';
import 'inline_custom_emoji.dart';
import 'message_edit.dart';
import 'call_log.dart';

/// What a sync event describes. Serialized BY NAME (like ControlOp) so the
/// enum can grow without renumbering.
enum DeviceSyncKind {
  /// A 1:1 message mirrored from the device that sent/received it.
  msgMirror,

  /// How far one of MY OWN outgoing messages has got — sent, delivered,
  /// failed. Keyed by the message id.
  ///
  /// NOT folded into [msgMirror], although it is about the same message: a
  /// mirror's timestamp is the MESSAGE's own time, which is where the chat
  /// puts it on screen. Re-posting a mirror to carry a newer status would have
  /// to stamp it later to win the fold, and the message would jump in the
  /// conversation every time a tick arrived.
  ///
  /// Only the sending device learns this — the acknowledgement comes back to
  /// it alone — so without an event of its own a sibling shows the message at
  /// the status it was stored with and never moves. Reported by the owner:
  /// a message sent from one device stayed on one tick on the other while the
  /// sender showed two.
  /// A history mirror can include an already known terminal initial status;
  /// subsequent transitions still use this independent, freshly stamped key.
  msgStatus,

  /// A message DELETED, keyed by the message id.
  ///
  /// The one kind that takes something away rather than adding it, and the
  /// reason it has to exist is `doc/MESSAGE-EDIT-DELETE-DESIGN.md`: delete in
  /// this app is not "hide the row", it is a forensic erase, because the
  /// threat is a container unlocked under coercion. A sibling that never
  /// hears about the erase keeps the plaintext — so the strongest thing a
  /// person can do to a message was leaving a readable copy on their own
  /// other device. Measured on the two-device stand (2026-09-21): "delete for
  /// everyone" removed it here and at the peer, and left it on the sibling.
  ///
  /// NOT folded into [msgMirror], for the same reason [msgStatus] is not: a
  /// mirror is stamped with the MESSAGE's time, which is where the chat puts
  /// it, while a deletion's own time is when it was decided.
  msgGone,

  /// A message's TEXT replaced, keyed by the message id.
  ///
  /// The `edit:` frame goes to the PEER; only the device that sent or received
  /// it hears about the change, so a sibling showed the superseded text for
  /// good — including after the peer edited their own message, where the one
  /// device the sender reached was the only one that learned.
  ///
  /// Keyed by the message so the fold keeps the LATEST text per message rather
  /// than one row per keystroke of regret.
  msgEdit,

  /// Legacy linked-device conversation clear with a calendar cutoff, keyed by
  /// peer hex. New clears publish batches of exact message ids.
  convClear,

  /// A conversation read-watermark (peer + ts).
  readMark,

  /// A contact upsert (alias, per-contact settings).
  contactUp,

  /// An app-level setting (platform-local keys excluded by the caller).
  settingSet,

  /// A call-journal entry.
  callLog,

  /// A logical personal-cloud item (upsert or tombstone). The bytes stay in
  /// the content-addressed store; this is the replicated index row.
  cloudEntry,

  /// One device's claim that it holds and has verified one item cid. The v2
  /// convergence key includes cid so concurrent note heads can coexist.
  /// The applier additionally binds the claimed device id to the message
  /// author, so a member cannot manufacture another device's replica.
  cloudReplica,

  /// Encrypted public-capability registry row or revoke tombstone. The event
  /// travels only inside the sovereign device group; it contains the random
  /// per-share seed/link needed for another owner device to host the same
  /// pseudonymous alias, never in the public DHT advertisement.
  cloudCapability,

  /// One device's signed identity document, announced to the others.
  ///
  /// The event that makes several devices ONE identity rather than several
  /// nodes wearing the same name. Devices set up from the same master phrase
  /// each start with a document naming only themselves while all of them derive
  /// the same node_id — it is BLAKE3 of that master key. Every one of them
  /// publishes under that id, the last publisher displaces the rest, and the
  /// displaced devices stay online believing they are reachable. Announcing the
  /// document lets whoever receives it merge: append itself if it is not named,
  /// adopt if it is.
  ///
  /// Keyed by the ANNOUNCING device, so each device owns its own row and two
  /// announcements never overwrite one another.
  identityDoc,

  /// One device asking another for the history it was linked too late to see.
  ///
  /// NOT a piece of state, unlike every kind above it — a COMMAND, and the one
  /// event in this vocabulary that asks a device to do something rather than
  /// telling it something. It is keyed by the ASKING device so the log holds
  /// one row per device rather than one per press, and the device it names
  /// answers with ordinary events of the kinds above: the receiving side needs
  /// no new applier, because a replayed mirror is the same mirror a sibling
  /// that had been online would have sent.
  ///
  /// Being a command, it needs its own idempotence. The folded state is
  /// replayed into the appliers on every bridge build, so an answered ask that
  /// left no record would be answered again on every app start; the answering
  /// device therefore keeps a durable watermark per asking device.
  historyAsk,

  /// A personal-cloud folder (upsert or tombstone). Folders are private
  /// organization of the owner's own index — they carry no content refs and
  /// never leave the sovereign device group. Devices from before this
  /// vocabulary entry skip the kind entirely (unknown-kind events parse to
  /// null), so mixed device groups degrade to a flat view, never to loss.
  cloudFolder,

  /// MY reaction to a message in a 1:1 chat, keyed `<peer hex>|<message id>`.
  ///
  /// The reaction frame goes to the PEER; nothing told my other devices, so
  /// each showed only the reaction it had made itself — measured on the stand:
  /// one device showing 👍, its sibling 🔥, and the counterpart 🔥 (it keeps
  /// one reaction per identity). Applied on the sibling as ITS OWN reaction,
  /// so every device converges on the identity's latest, as the peer does.
  reaction,

  /// The message pinned at the top of a 1:1 chat, keyed by the peer hex;
  /// payload `{'v': <encoded pin>}`, empty for "unpinned". The chat pin, the
  /// alias and the mute already travel between my devices — this one stayed
  /// on the device where it was set.
  msgPin,

  /// A group's notification policy (mute), keyed by the group id hex; payload
  /// `{'v': <stored policy>}`, empty for "notify". A 1:1 chat's mute already
  /// travels between my devices; a group's stayed on the device that set it,
  /// so muting a group on one device left the other ringing.
  groupNotify,

  /// Any other per-group preference of mine, keyed `<pref>|<group id hex>`,
  /// payload `{'v': <stored value>}`. Today `clp`: whose clear requests I
  /// honour — which a 1:1 chat already carries between my devices, and which
  /// left one device erasing a group's history on a member's request while
  /// the other kept it.
  groupPref,

  /// The COUNTERPART's reaction to a message in a 1:1 chat, keyed
  /// `<peer hex>|<message id>`, payload `{'e': emoji}` ('' = removed), stamped
  /// with the reaction's own time. The peer sends it to my identity, which
  /// lands it on ONE of my devices; nothing told the others — measured on the
  /// stand, the second device saw the counterpart's reaction in 1 of 3 tries
  /// (only when a mailbox copy happened to reach it). Messages from the peer
  /// already travel this way; its reactions did not.
  peerReaction,

  /// One of my sticker packs, keyed by its id: payload `{name, cid?}` — the
  /// pack container, as group content the other devices pull (see the
  /// attachment on the event) — or `{del: true}`. The owner's decision
  /// (2026-09-27): stickers go to my other devices together with their images.
  stickerPack,

  /// One direct-chat author's gap-free read position. Independent of calendar
  /// order; the signed device-journal admission still applies as usual.
  readPosition,

  /// A group read position scoped to one validated author chain.
  groupReadPosition,

  /// Exact message ids erased together in one conversation on a linked device.
  /// Different chunks and concurrent clears accumulate independently.
  msgGoneBatch;

  static DeviceSyncKind? fromName(String? n) {
    for (final k in values) {
      if (k.name == n) return k;
    }
    return null;
  }
}

/// One sync event. [key] is the event's CONVERGENCE identity within its kind
/// (msgId for mirrors, peer hex for read-marks, setting key, …): the fold
/// keeps one event per (kind, key). Outgoing message positions rank provenance
/// first; call records rank final evidence first. Other state and ties within
/// a provenance rank use last-write-wins.
class DeviceSyncEvent {
  const DeviceSyncEvent({
    required this.kind,
    required this.key,
    required this.tsMs,
    required this.payload,
  }) : _documentPosition = null;

  DeviceSyncEvent._admittedDocument(
    DeviceSyncEvent body,
    this._documentPosition,
  ) : kind = body.kind,
      key = body.key,
      tsMs = body.tsMs,
      payload = body.payload;

  final DeviceSyncKind kind;
  final String key;
  final int tsMs;
  final Map<String, dynamic> payload;
  final ({String group, String rowRef, bool ownerAuthor, int seq})?
  _documentPosition;

  /// Project a document from a row already admitted by the sovereign journal.
  /// The ordering evidence belongs to the signed outer row, never to its JSON
  /// body. A device can supply that evidence only for its own physical key.
  DeviceSyncEvent withAdmittedDocumentPosition(GroupMessage row, NodeId owner) {
    if (kind != DeviceSyncKind.identityDoc ||
        payload['d'] is! String ||
        (payload['d'] as String).isEmpty ||
        !isPlainDevicePreferenceRow(row) ||
        !isAcceptableWireSeq(row.seq) ||
        row.authorPubKey.length != 32 ||
        (row.author != owner && row.author.hex != key) ||
        NodeId(blake3Hash(row.authorPubKey)).hex != key) {
      return this;
    }
    return DeviceSyncEvent._admittedDocument(this, (
      group: row.groupId.hex,
      rowRef: row.ref,
      ownerAuthor: row.author == owner,
      seq: row.seq,
    ));
  }

  bool get hasAdmittedDocumentPosition => _documentPosition != null;
  bool get documentSignedAsGroupOwner => _documentPosition?.ownerAuthor == true;
  String? get identityDocumentGroup => _documentPosition?.group;
  String? get identityDocumentRowRef => _documentPosition?.rowRef;

  /// The group-message body this event travels as.
  String toBody() =>
      jsonEncode({'v': 1, 'k': kind.name, 'id': key, 'ts': tsMs, 'p': payload});

  /// Parse a body; null for anything malformed or from a newer vocabulary
  /// (unknown kind) — the applier just skips what it cannot understand.
  static DeviceSyncEvent? fromBody(String body, {bool requireV1 = false}) {
    try {
      final d = jsonDecode(body);
      if (d is! Map || (requireV1 && d['v'] != 1)) return null;
      final k = d['k'];
      final kind = DeviceSyncKind.fromName(k is String ? k : null);
      final key = d['id'], ts = d['ts'], p = d['p'];
      if (kind == null || key is! String || key.isEmpty || ts is! int) {
        return null;
      }
      return DeviceSyncEvent(
        kind: kind,
        key: key,
        tsMs: ts,
        payload: p is Map ? Map<String, dynamic>.from(p) : const {},
      );
    } catch (_) {
      return null;
    }
  }
}

/// Logical watermark carried by an admitted device-journal event.
({String conversationId, String author, int seq})? deviceReadPosition(
  DeviceSyncEvent event,
) {
  if (event.kind != DeviceSyncKind.readPosition) return null;
  final keys = event.key.split('|');
  final seq = event.payload['sq'];
  final hex = RegExp(r'^[0-9a-f]{64}$');
  if (keys.length != 2 ||
      !hex.hasMatch(keys[0]) ||
      keys[1] != keys[0] ||
      seq is! int || seq <= 0 || !isAcceptableWireSeq(seq)) {
    return null;
  }
  return (conversationId: keys[0], author: keys[1], seq: seq);
}

Iterable<DeviceSyncEvent> deviceReadPositionEvents(
  String conversationId,
  Map<String, int>? positions,
  int Function() nextStamp,
) sync* {
  if (positions == null) return;
  for (final entry in positions.entries) {
    final event = DeviceSyncEvent(
      kind: DeviceSyncKind.readPosition,
      key: '$conversationId|${entry.key}',
      tsMs: nextStamp(),
      payload: {'sq': entry.value},
    );
    if (deviceReadPosition(event) != null) yield event;
  }
}

/// Group read positions use a hash of the full existing chain scope. The
/// position is only local read-state metadata, not permission to access a row.
({String groupId, String scope, int seq})? deviceGroupReadPosition(
  DeviceSyncEvent event,
) {
  if (event.kind != DeviceSyncKind.groupReadPosition) return null;
  final keys = event.key.split('|');
  final seq = event.payload['sq'];
  final hex = RegExp(r'^[0-9a-f]{64}$');
  if (keys.length != 2 || !hex.hasMatch(keys[0]) ||
      !hex.hasMatch(keys[1]) || seq is! int || seq < 0) {
    return null;
  }
  return (groupId: keys[0], scope: keys[1], seq: seq);
}

/// Whether this device's identity document needs a new group event. An
/// unchanged announcement stays in the device log for siblings that were
/// offline; their boot sync retrieves it without minting another signed row.
bool identityDocumentAnnouncementNeeded(
  DeviceSyncEvent? current, {
  required String documentB64,
  required bool ownsGroup,
}) =>
    current == null ||
    current.kind != DeviceSyncKind.identityDoc ||
    current.payload['d'] != documentB64 ||
    (current.payload['o'] == true) != ownsGroup;

/// A validated device-group message projected into its sync-event payload and
/// signed author. Author is retained for event kinds (replica claims) whose key
/// must be bound to the device that actually signed the group message.
typedef DeviceSyncRecord = ({DeviceSyncEvent event, NodeId author});

final _deviceMessagePeerPattern = RegExp(
  r'^[0-9a-f]{64}$',
  caseSensitive: false,
);

({String peer, MessageStatus status})? deviceMessageStatus(
  DeviceSyncEvent event,
) {
  if (event.kind != DeviceSyncKind.msgStatus || event.key.isEmpty) return null;
  final peer = event.payload['peer'];
  if (peer is! String || !_deviceMessagePeerPattern.hasMatch(peer)) return null;
  final status = switch (event.payload['st']) {
    'sending' => MessageStatus.sending,
    'sent' => MessageStatus.sent,
    'delivered' => MessageStatus.delivered,
    'failed' => MessageStatus.failed,
    _ => null,
  };
  return status == null ? null : (peer: peer, status: status);
}

bool isDeviceDeliveryReceipt(DeviceSyncEvent event) =>
    event.kind == DeviceSyncKind.msgStatus &&
    event.payload['st'] == 'delivered' &&
    deviceMessageStatus(event) != null;

String? deviceMessageDeletionPeer(DeviceSyncEvent event) {
  if (event.kind != DeviceSyncKind.msgGone || event.key.isEmpty) return null;
  final peer = event.payload['peer'];
  return peer is String && _deviceMessagePeerPattern.hasMatch(peer)
      ? peer.toLowerCase()
      : null;
}

const deviceMessageDeletionBatchLimit = 64;
const deviceMessageDeletionBatchIdLimit = 512;

String _deletionBatchKey(String peer, List<String> ids) =>
    NodeId(blake3Hash(utf8.encode(jsonEncode([peer, ids])))).hex;

DeviceSyncEvent messageDeletionBatch(String peer, List<String> ids, int atMs) {
  final sorted = List<String>.of(ids)..sort();
  return DeviceSyncEvent(
    kind: DeviceSyncKind.msgGoneBatch,
    key: _deletionBatchKey(peer, sorted),
    tsMs: atMs,
    payload: {'peer': peer, 'ids': sorted},
  );
}

({String peer, Set<String> ids})? deviceMessageDeletionBatch(
  DeviceSyncEvent event,
) {
  if (event.kind != DeviceSyncKind.msgGoneBatch) return null;
  final peer = event.payload['peer'];
  final ids = event.payload['ids'];
  if (peer is! String ||
      !_deviceMessagePeerPattern.hasMatch(peer) ||
      peer != peer.toLowerCase() ||
      ids is! List ||
      ids.isEmpty ||
      ids.length > deviceMessageDeletionBatchLimit) {
    return null;
  }
  final ordered = <String>[];
  for (final id in ids) {
    if (id is! String ||
        id.isEmpty ||
        id.length > deviceMessageDeletionBatchIdLimit ||
        (ordered.isNotEmpty && ordered.last.compareTo(id) >= 0)) {
      return null;
    }
    ordered.add(id);
  }
  if (event.key != _deletionBatchKey(peer, ordered)) return null;
  return (peer: peer, ids: ordered.toSet());
}

({String peer, String body, int? revision})? deviceMessageEdit(
  DeviceSyncEvent event,
) {
  if (event.kind != DeviceSyncKind.msgEdit || event.key.isEmpty) return null;
  final peer = event.payload['peer'];
  final body = event.payload['body'];
  final revision = event.payload['sq'];
  if (peer is! String ||
      !_deviceMessagePeerPattern.hasMatch(peer) ||
      body is! String ||
      (revision != null && (revision is! int || !isAcceptableWireSeq(revision)))) {
    return null;
  }
  return (peer: peer.toLowerCase(), body: body, revision: revision as int?);
}

CallLogEntry? deviceCallLogEntry(DeviceSyncEvent event) {
  if (event.kind != DeviceSyncKind.callLog) return null;
  final row = CallLogEntry.fromJson(event.payload);
  return row?.id == event.key ? row : null;
}

/// Deterministic fold per (kind, key). For outgoing message positions,
/// verified > legacy/unknown > explicitly provisional; within one rank, and
/// call records prefer final evidence; edits use revision then content hash;
/// other kinds use newest wins with
/// jsonEncode(payload) as the tie break.
/// The comparator is a total order, including malformed/colliding slots.
Map<(DeviceSyncKind, String), DeviceSyncEvent> foldDeviceSync(
  Iterable<DeviceSyncEvent> events,
) {
  final out = <(DeviceSyncKind, String), DeviceSyncEvent>{};
  for (final e in events) {
    final id = (e.kind, e.key);
    final cur = out[id];
    if (cur == null || _newer(e, cur)) out[id] = e;
  }
  return out;
}

bool _newer(DeviceSyncEvent a, DeviceSyncEvent b) {
  if (a.kind == DeviceSyncKind.identityDoc && b.kind == a.kind) {
    final first = a._documentPosition, second = b._documentPosition;
    if ((first == null) != (second == null)) return first != null;
    if (first != null && second != null) {
      final group = first.group.compareTo(second.group);
      if (group != 0) return group > 0;
      if (first.ownerAuthor != second.ownerAuthor) return first.ownerAuthor;
      if (first.seq != second.seq) return first.seq > second.seq;
      return jsonEncode(a.payload).compareTo(jsonEncode(b.payload)) > 0;
    }
  }
  if (a.kind == DeviceSyncKind.readPosition && b.kind == a.kind) {
    final first = deviceReadPosition(a), second = deviceReadPosition(b);
    if ((first == null) != (second == null)) return first != null;
    if (first != null && second != null && first.seq != second.seq) {
      return first.seq > second.seq;
    }
  }
  if (a.kind == DeviceSyncKind.groupReadPosition && b.kind == a.kind) {
    final first = deviceGroupReadPosition(a), second = deviceGroupReadPosition(b);
    if ((first == null) != (second == null)) return first != null;
    if (first != null && second != null && first.seq != second.seq) {
      return first.seq > second.seq;
    }
  }
  if (a.kind == DeviceSyncKind.contactUp &&
      b.kind == a.kind &&
      a.key == b.key &&
      RegExp(r'^d:[0-9a-f]{64}$').hasMatch(a.key)) {
    DisappearingSetting? policy(DeviceSyncEvent event) {
      final value = DisappearingSetting.fromMirrorFields(event.payload);
      return value != null && value.setAtMs == event.tsMs ? value : null;
    }

    final first = policy(a), second = policy(b);
    if ((first == null) != (second == null)) return first != null;
    if (first != null && second != null) {
      final order = DisappearingSetting.compare(first, second);
      if (order != 0) return order > 0;
    }
  }

  if (a.kind == DeviceSyncKind.msgEdit && b.kind == a.kind) {
    final first = deviceMessageEdit(a), second = deviceMessageEdit(b);
    if ((first == null) != (second == null)) return first != null;
    if (first != null && second != null) {
      final firstSeq = first.revision, secondSeq = second.revision;
      if ((firstSeq == null) != (secondSeq == null)) return firstSeq != null;
      if (firstSeq != null && secondSeq != null) {
        final peer = first.peer.compareTo(second.peer);
        if (peer != 0) return peer > 0;
        if (firstSeq != secondSeq) return firstSeq > secondSeq;
        String hash(DeviceSyncEvent event, String body) => messageEditContentHash(
          body,
          parseInlineCustomEmoji(body, event.payload['ce']),
        );
        final content = hash(a, first.body).compareTo(hash(b, second.body));
        if (content != 0) return content > 0;
      }
    }
  }
  if (a.kind == DeviceSyncKind.msgGone && b.kind == a.kind) {
    final first = deviceMessageDeletionPeer(a);
    final second = deviceMessageDeletionPeer(b);
    if ((first == null) != (second == null)) return first != null;
  }
  if (a.kind == DeviceSyncKind.msgGoneBatch && b.kind == a.kind) {
    final first = deviceMessageDeletionBatch(a);
    final second = deviceMessageDeletionBatch(b);
    if ((first == null) != (second == null)) return first != null;
  }
  if (a.kind == DeviceSyncKind.callLog && b.kind == a.kind) {
    final first = deviceCallLogEntry(a), second = deviceCallLogEntry(b);
    // An invalid later event must not compact away a valid call record.
    if ((first == null) != (second == null)) return first != null;
    if (first != null && second != null) {
      final quality = compareCallLogEntries(first, second);
      if (quality != 0) return quality > 0;
    }
  }
  if (a.kind == DeviceSyncKind.msgStatus && b.kind == a.kind) {
    // The local message store already treats delivery as final. Preserve
    // that evidence when compaction sees a retry stamped much later.
    int rank(DeviceSyncEvent event) =>
        switch (deviceMessageStatus(event)?.status) {
          MessageStatus.delivered => 2,
          null => 0,
          _ => 1,
        };
    final order = rank(a).compareTo(rank(b));
    if (order != 0) return order > 0;
  }
  // A replay of a peer's own-message echo can have the same message time and
  // a lexically larger payload than the original device position. Keeping it
  // as LWW winner then deletes the authentic metadata during compaction.
  // Compare provenance before time for copies in this message's journal slot.
  // Legacy provenance remains between verified and explicitly provisional.
  if (a.kind == DeviceSyncKind.msgMirror && b.kind == a.kind) {
    final rank = _mirrorPositionRank(a).compareTo(_mirrorPositionRank(b));
    if (rank != 0) return rank > 0;
  }
  if (a.tsMs != b.tsMs) return a.tsMs > b.tsMs;
  // The original message time cannot change just because a replay knows its
  // delivery outcome. Preserve that initial terminal evidence on compaction.
  // This is a global tuple component, not a pair-dependent comparison: order
  // remains transitive across different payloads/provenance/timestamps.
  if (a.kind == DeviceSyncKind.msgMirror && b.kind == a.kind) {
    final status = _mirrorDeliveryRank(a).compareTo(_mirrorDeliveryRank(b));
    if (status != 0) return status > 0;
  }
  return jsonEncode(a.payload).compareTo(jsonEncode(b.payload)) > 0;
}

int _mirrorDeliveryRank(DeviceSyncEvent event) {
  if (event.payload['dir'] != 'outgoing') return 0;
  return switch (event.payload['st']) {
    'delivered' => 2,
    'failed' => 1,
    _ => 0,
  };
}

int _mirrorPositionRank(DeviceSyncEvent event) {
  if (event.payload['dir'] != 'outgoing') return 1;
  final value = event.payload['pv'];
  final author = event.payload['au'], seq = event.payload['sq'];
  if (value is! bool) return 1;
  if (author is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(author) ||
      seq is! int ||
      !isAcceptableWireSeq(seq)) {
    return 0;
  }
  return value ? 2 : 0;
}

/// The fold's ordering, exposed for LIVE appliers: would [a] beat [b] in
/// [foldDeviceSync]? A live guard must use exactly this (not a bare timestamp
/// compare) or same-millisecond edits diverge from what a later re-fold says.
bool isNewerDeviceSync(DeviceSyncEvent a, DeviceSyncEvent b) => _newer(a, b);

/// How far ahead of the RECEIVING device's own clock a sync event may claim to
/// be and still take effect right now.
///
/// The fold above ranks by a timestamp the AUTHOR chose, and every author here
/// is a device the owner linked. A compromised one therefore stamps itself
/// years ahead, wins every key it touches for as long as that lasts — and the
/// log compactor then makes it permanent, because a row that lost its key is
/// deleted from disk on the next pass. Nothing in the group can contradict a
/// clock: there is no time authority in this network and there is not going to
/// be one.
///
/// So the bound is a DEFERRAL, never a rejection. A row that is not effective
/// yet stays in the log, loses no key, and starts winning the moment wall clock
/// reaches it. A device that is honestly a few minutes fast loses nothing, and
/// what the attacker loses is the word "forever": a future stamp buys at most
/// [kDeviceSyncClockSkew] of suppression past the moment it is read, not the
/// rest of the identity's life.
///
/// Five minutes is the same tolerance the public-space carriers already apply
/// to a stranger's `issuedAt` (`kSpacePublicClockSkew`) — one skew convention
/// in the project, not a second one.
const Duration kDeviceSyncClockSkew = Duration(minutes: 5);

/// Whether [event] may take effect on a device whose wall clock reads [nowMs].
///
/// Deliberately a predicate over a caller-supplied clock rather than a call to
/// [DateTime.now]: every path that turns log rows into effective state has a
/// clock already (the group service's `_now`, the applier's injected one), and
/// a shared predicate is what keeps them from drifting into three rules.
/// A linked device's terminal results, logical positions and scoped message
/// mutations carry their own evidence. The calendar remains available as
/// metadata.
bool deviceSyncEffectiveAt(DeviceSyncEvent event, int nowMs) =>
    event.tsMs <= nowMs + kDeviceSyncClockSkew.inMilliseconds ||
    event.hasAdmittedDocumentPosition ||
    isDeviceDeliveryReceipt(event) ||
    deviceCallLogEntry(event) != null ||
    deviceReadPosition(event) != null ||
    deviceGroupReadPosition(event) != null ||
    deviceMessageDeletionPeer(event) != null ||
    deviceMessageDeletionBatch(event) != null ||
    deviceMessageEdit(event)?.revision != null;

/// The rules a LIVE applier needs, which a re-fold of the whole log gets for
/// free — held in one place because a streaming applier has to reproduce them
/// by hand and got them wrong in three different ways.
///
/// * Newest-wins per (kind, key), ranked by exactly [isNewerDeviceSync]. A bare
///   timestamp compare disagrees with [foldDeviceSync] on same-millisecond
///   ties, so the live view and a later re-fold would drift apart.
/// * Calendar-ranked events wait for the bound in [deviceSyncEffectiveAt].
/// * A slot moves only for events that were actually APPLIED. This is why
///   [offer] takes a plan rather than a decision: an applier that marks its
///   progress first and validates second lets a refused event leave a
///   watermark behind, and every honest event ranked below that watermark is
///   then dropped without ever being looked at.
/// * One slot applies serially; slots apply in parallel. Deciding an order and
///   then starting the work concurrently decides nothing — the applies are
///   read-modify-write against storage, so whichever finishes last is what the
///   user gets, which is not the same thing as whichever event is newest.
/// Whether an event of [kind] that THIS device posted is also offered to its
/// own apply gate.
///
/// The gate ranks the newest event per slot, but it only ever saw events from
/// the device group's incoming stream. A local change is written straight to
/// state and posted; the gate never heard of it, so a sibling's OLDER event
/// that arrived afterwards found the slot empty (or older still) and wrote
/// over it. The fold, which sees both, named the local one the winner, and the
/// device showed the other one for good. Measured on the stand under a mixed
/// load: A pinned one message at :23, B another at :27; A showed B's, B showed
/// A's — each device the other's choice.
///
/// Offered like any sibling event, the local one takes the slot (re-applying
/// its own value, which is idempotent) and the older arrival is refused; and a
/// sibling event that slipped in between the local write and the post loses
/// to it and is written over again.
///
/// Only the kinds that are one value per key. Rows keyed by their own id
/// (messages, statuses, calls, reactions) do not compete, commands (a history
/// ask) must not be run on the device that asked, and the identity document
/// has its own merge.
bool deviceSyncOwnEventRidesGate(DeviceSyncKind kind) => switch (kind) {
  DeviceSyncKind.contactUp ||
  DeviceSyncKind.settingSet ||
  DeviceSyncKind.groupPref ||
  DeviceSyncKind.groupNotify ||
  DeviceSyncKind.msgPin ||
  DeviceSyncKind.stickerPack => true,
  _ => false,
};

/// The event is valid, but an attachment is missing or its owner is closing.
/// A later retry may offer the same event without counting this as a failed
/// local write or letting it outrank a newer event admitted in the meantime.
class DeviceSyncApplyDeferred implements Exception {
  const DeviceSyncApplyDeferred();
}

class DeviceSyncApplyGate {
  /// [nowMs] is the reading device's wall clock — injected so tests can hold
  /// it still rather than race it.
  DeviceSyncApplyGate({
    int Function()? nowMs,
    this.onClockDeferred,
  }) : _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// Notification only. Callers must reload the validated journal before
  /// retrying; this hook does not grant admission to the deferred event.
  final void Function(DeviceSyncEvent event)? onClockDeferred;

  final int Function() _now;
  bool _closed = false;

  /// Stop new offers and queued plans; already-running work is joined.
  Future<void> close() {
    _closed = true;
    return settle();
  }

  /// Slot -> the newest event actually applied to it.
  final Map<String, DeviceSyncEvent> _applied = {};

  /// The last event for a slot whose write actually SUCCEEDED.
  ///
  /// [_applied] is the admission watermark: it moves before the work runs,
  /// because admission has to be decided in one go. That makes it the wrong
  /// thing for a failure to fall back to — the entry it displaced may be an
  /// event that is also still in flight, or one that has already failed
  /// (report27 X07).
  final Map<String, DeviceSyncEvent> _committed = {};

  /// How many queued writes threw.
  ///
  /// A failed apply is survivable — it must not poison the slot behind it —
  /// but it is not nothing, and the gate used to swallow it whole: `settle`
  /// returned normally and a caller standing in front of a screen was told
  /// the merge was done (report27 X06).
  int _failedApplies = 0;

  /// Writes that threw since this gate was made. Non-zero means part of what
  /// was offered is NOT on disk.
  int get failedApplies => _failedApplies;

  /// Slot -> the tail of that slot's apply chain, present only while work for
  /// it is outstanding. Deliberately per slot and not one chain for everything:
  /// a single chain would make a slow contact write hold up an unrelated
  /// setting, and a catch-up burst arrives as hundreds of unrelated slots.
  final Map<String, Future<void>> _chains = {};

  /// The convergence identity an event competes for: its (kind, key) pair, the
  /// same one [foldDeviceSync] folds on.
  static String slotOf(DeviceSyncEvent event) =>
      '${event.kind.name}|${event.key}';

  /// Offer [event] to the applier.
  ///
  /// [plan] is called only if the event is effective and beats what this slot
  /// last applied. It validates the event and returns the work to do, or null
  /// to REFUSE it — a refused event changes nothing at all, so the honest event
  /// behind it is still judged against the last thing that really landed.
  ///
  /// The work runs after everything already queued for the SAME slot and
  /// alongside every other slot, so two events that both beat the guard land in
  /// the order the guard admitted them.
  ///
  /// Returns whether the work was accepted.
  bool offer(DeviceSyncEvent event, Future<void> Function()? Function() plan) {
    if (_closed) return false;
    final now = _now();
    if (!deviceSyncEffectiveAt(event, now)) {
      onClockDeferred?.call(event);
      return false;
    }
    final slot = slotOf(event);
    final applied = _applied[slot];
    final oldGroup = applied?.identityDocumentGroup;
    final group = event.identityDocumentGroup;
    final changedGroup = oldGroup != null && group != null && oldGroup != group;
    if (applied != null &&
        !changedGroup &&
        !isNewerDeviceSync(event, applied)) {
      // A corrected clock can move the previous UI value out of the
      // effective fold. Let the live view follow the journal in that case.
      if (event.kind != DeviceSyncKind.settingSet ||
          !DevicePreferenceChange.presentationKeys.contains(event.key) ||
          deviceSyncEffectiveAt(applied, now)) {
        return false;
      }
      onClockDeferred?.call(applied);
    }
    final run = plan();
    if (run == null) return false;
    _applied[slot] = event;
    final queued = (_chains[slot] ?? Future<void>.value())
        .then((_) {
          if (_closed) throw const DeviceSyncApplyDeferred();
          // The write may have waited behind another slot operation while
          // the wall clock was corrected. Recheck the same admission rule.
          if (!deviceSyncEffectiveAt(event, _now())) {
            onClockDeferred?.call(event);
            throw const DeviceSyncApplyDeferred();
          }
          return run();
        })
        // A failed apply must not poison the slot for everything behind it —
        // and must not be REMEMBERED as applied either. The watermark is moved
        // above, before the work runs, because admission has to be decided in
        // one go; if the work then throws, this puts it back.
        //
        // The old comment claimed a later re-fold would retry. It does not:
        // a re-fold offers the SAME event, which loses to the watermark this
        // very failure left behind, so one transient write error froze that
        // slot — a contact status, a setting, a read mark — for the life of
        // the gate, while everything reported success (report24 CH-M3).
        //
        // Restored only if nothing NEWER was admitted meanwhile: rolling that
        // back would let an older event win a race it already lost.
        .then((_) {
          // WHAT ACTUALLY LANDED, kept apart from what was admitted. The
          // rollback below restores this, not the admission it displaced.
          _committed[slot] = event;
        })
        .catchError((Object error) {
          if (error is! DeviceSyncApplyDeferred) _failedApplies += 1;
          if (!identical(_applied[slot], event)) return;
          // NOT `previous`. Two events for one slot are admitted before
          // either writes, so `previous` can be an event that is ALSO still
          // pending — and when both writes failed, the second one's rollback
          // restored the first as though it had landed. A retry of that first
          // event then lost to a watermark set by its own failure, and the
          // slot kept an applied-mark for a write that never happened
          // (report27 X07). The last COMMIT is the only thing a failure may
          // fall back to.
          final landed = _committed[slot];
          if (landed == null) {
            _applied.remove(slot);
          } else {
            _applied[slot] = landed;
          }
        });
    _chains[slot] = queued;
    unawaited(
      queued.whenComplete(() {
        // Only the slot's CURRENT tail may clear it — anything queued behind
        // this one has already replaced the entry and is still to run.
        if (identical(_chains[slot], queued)) _chains.remove(slot);
      }),
    );
    return true;
  }

  /// Test seam: slots with work still outstanding. A drained gate must report
  /// zero — the chains are per key, so leaving them behind would grow a map
  /// entry per conversation, setting and journal row for the bridge's lifetime.
  int get pendingSlots => _chains.length;

  /// Join only this event's slot. A status plan may replay preferences after
  /// materializing a contact; waiting for the whole gate there waits for
  /// itself. Keep the replay ordered with already admitted preference work.
  Future<void> settleSlot(DeviceSyncEvent event, {int rounds = 64}) async {
    final slot = slotOf(event);
    for (var i = 0; i < rounds; i++) {
      final pending = _chains[slot];
      if (pending == null) return;
      await pending;
    }
  }

  /// Wait for everything admitted so far to finish.
  ///
  /// [offer] returns as soon as it has DECIDED — the write itself is queued
  /// behind that slot's own chain. For the live stream that is the right
  /// shape: nobody is waiting. An offline import is the other case: a person
  /// is standing in front of a screen that will say "merged", and saying it
  /// while the writes are still queued makes the word mean nothing.
  ///
  /// Loops because a chain may enqueue behind itself while being awaited; the
  /// bound is there so a slot that somehow keeps refilling cannot hold the
  /// caller forever.
  Future<void> settle({int rounds = 64}) async {
    for (var i = 0; i < rounds && _chains.isNotEmpty; i++) {
      await Future.wait(List<Future<void>>.of(_chains.values));
    }
  }
}
