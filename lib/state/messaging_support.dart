part of 'messaging_core.dart';

const _uuid = Uuid();
Future<bool> _denyP2PStream(NodeId peer) async => false;
Future<String?> _noVideoThumb(String path) async => null;
Future<String?> _noImageThumb(Uint8List bytes) async => null;

/// Candidate mailbox relays derived from configured bootstrap identity keys.
/// Pure-Dart and shared by Flutter and headless hosts.
List<NodeId> mailboxRelayCandidates(List<BootstrapPeerCfg> peers) {
  final out = <NodeId>[];
  final seen = <NodeId>{};
  for (final p in peers) {
    try {
      final node = NodeId(blake3Hash(base64.decode(p.publicKey)));
      if (seen.add(node)) out.add(node);
    } catch (_) {
      // Malformed public key: skip without creating a config oracle.
    }
  }
  return out;
}

/// The candidates a mailbox may register with: the configured ones first, then
/// the peers the node actually has.
///
/// The configured list used to be the whole answer, and on the production
/// network that list is EMPTY BY DESIGN — `assets/prod/seeds.json` ships `[]`
/// and veil's own `seeds.rs` says a production build carries no builtin seeds
/// either. Peers come from discovery now (the open index, Nostr, the LAN), and
/// the node finds them by itself: a device can sit there reporting "connected,
/// 2 peers" while this list is empty, no mailbox is ever built, and every
/// deposit fails. A contact request is the one send with no retry, so that
/// combination means first contact cannot be made at all.
///
/// Order matters and is not alphabetical: an operator's own nodes come first
/// because they are the ones chosen deliberately and kept running. Discovered
/// peers follow as the fallback that makes a stock install work. Neither is
/// trusted by being here — [MailboxService.start] keeps only the candidates
/// whose relay key actually resolves.
///
/// A discovered peer that said in its handshake it is NOT a relay is left out
/// before that. It would drop out there too, but not for free: a peer that is
/// no relay does not answer the key lookup with "no", it lets it run to its
/// timeout — 3 s on the stand, per such peer, ahead of every drain while
/// registration keeps retrying — and discovery hands a device every ordinary
/// peer it meets. A peer whose flags the node does not know stays: unknown is
/// what an older node reports, and dropping on it would empty the list on the
/// production network, where the configured part is empty by design.
List<NodeId> mergeMailboxRelayCandidates(
  List<NodeId> configured,
  List<PeerInfo> peers,
) {
  final out = <NodeId>[];
  final seen = <NodeId>{};
  for (final node in configured) {
    if (seen.add(node)) out.add(node);
  }
  for (final peer in peers) {
    if (!peer.isActive) continue;
    if (peer.relayCapable == false) continue;
    if (seen.add(peer.nodeId)) out.add(peer.nodeId);
  }
  return out;
}

/// The candidate list to hand [MailboxService.start], asked at the moment it is
/// needed: [configured] first, then whoever the node has found.
///
/// Takes the peer lookup as a function rather than a transport so the decision
/// is testable without a node — the two hosts that call it (the app provider
/// and the headless daemon) pass `transport.peers`.
///
/// A lookup that throws falls back to [configured], which is what both hosts
/// did before discovery existed: a transport that cannot answer must not cost
/// an operator the relays they configured by hand.
Future<List<NodeId>> liveMailboxRelayCandidates({
  required Future<List<PeerInfo>> Function() peers,
  required List<NodeId> configured,
}) async {
  var found = const <PeerInfo>[];
  try {
    found = await peers();
  } catch (_) {
    // Keep the configured answer rather than none.
  }
  return mergeMailboxRelayCandidates(configured, found);
}

/// Keep asking for carriers until somebody can carry, then register.
///
/// Asking once is asking too early, and that is not a race — it is the
/// ordinary order of events. A node reports itself CONNECTED when it is up,
/// and its first peers arrive after that: measured on a fresh daemon, three
/// sessions were established a second later, while the mailbox had already
/// been handed an empty list and had nothing to retry with. `MailboxService`
/// retries its registration, but only among the relays it was given, so an
/// empty list stays empty for the life of the process — connected, and unable
/// to be reached first, exactly as if there were no network at all.
///
/// Registering does NOT end the watch: the peer set keeps growing after it, and
/// a set frozen at the first success is the same defect one beat later.
/// Measured on the phone — `candidates — 0 configured + 1 discovered`, one
/// `REGISTERED`, `start done`, and forty seconds later EIGHT active peers
/// including the three relays its correspondent drains. The mailbox was frozen
/// on the one stale peer for the life of the process, so a sender resolving
/// that ad found a relay it cannot reach and first contact was undeliverable
/// while both sides sat on the same three relays.
///
/// `MailboxService` is already built for this — `_tryRegister` registers at
/// EVERY candidate and the drain tick keeps covering the ones still missing —
/// it simply never learned about the ones that arrived late. So the answer is
/// to keep asking and hand it the list again WHEN IT HAS GROWN, which also
/// makes the XOR-deterministic pick mean what its comment claims: deterministic
/// over the peer set, not over whichever subset happened to be connected in the
/// first seconds.
///
/// Keep the mailbox's candidate set current until the transport shuts down.
/// Its own timer retries registration. [attempts] bounds a probe when needed.
Future<void> startMailboxWhenCarriersExist({
  required Future<List<NodeId>> Function() candidates,
  required Future<void> Function(List<NodeId>) start,
  required Completer<void> stopped,
  Duration interval = const Duration(seconds: 10),
  int? attempts,
}) async {
  var handed = <NodeId>{};
  if (stopped.isCompleted) return;
  Completer<void>? pendingPoll;
  unawaited(stopped.future.then((_) {
    final poll = pendingPoll;
    if (poll != null && !poll.isCompleted) poll.complete();
  }));
  for (var attempt = 0; attempts == null || attempt < attempts; attempt++) {
    if (stopped.isCompleted) return;
    final relays = await candidates();
    if (stopped.isCompleted) return;
    final current = relays.toSet();
    if (current.length != handed.length || !handed.containsAll(current)) {
      await start(relays);
      handed = current;
    }
    if (attempt + 1 == attempts || stopped.isCompleted) return;
    final retry = Completer<void>();
    pendingPoll = retry;
    final timer = Timer(interval, retry.complete);
    try {
      await retry.future;
    } finally {
      timer.cancel();
      pendingPoll = null;
    }
  }
}

/// Build a single mailbox for a living session. A temporary local IPC
/// failure must not permanently disable durable delivery until restart.
/// The backoff is bounded, attempts are serialized, and cancellation owns
/// any late successful construction (never attach it to a retired session).
Future<T?> buildMailboxWithRetry<T>({
  required Future<T> Function() build,
  required Future<void> Function(T) discard,
  required Completer<void> stopped,
  required void Function(Object error, int attempt) onFailure,
  Duration initialDelay = const Duration(seconds: 1),
  Duration maxDelay = const Duration(seconds: 30),
}) async {
  if (stopped.isCompleted) return null;
  var delay = initialDelay;
  var attempt = 0;
  Completer<void>? wait;
  unawaited(
    stopped.future.then((_) {
      final pending = wait;
      if (pending != null && !pending.isCompleted) pending.complete();
    }),
  );
  while (!stopped.isCompleted) {
    attempt++;
    T built;
    try {
      built = await build();
    } catch (error) {
      if (stopped.isCompleted) return null;
      onFailure(error, attempt);
      final retry = Completer<void>();
      wait = retry;
      final timer = Timer(delay, retry.complete);
      try {
        await retry.future;
      } finally {
        timer.cancel();
        wait = null;
      }
      delay = Duration(
        milliseconds: (delay.inMilliseconds * 2).clamp(
          0,
          maxDelay.inMilliseconds,
        ),
      );
      continue;
    }
    if (stopped.isCompleted) {
      await discard(built);
      return null;
    }
    return built;
  }
  return null;
}

const _streamRangeParallelismDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_PARALLELISM',
  defaultValue: 0,
);
const _streamRangeTargetBytesDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_TARGET_BYTES',
  defaultValue: 0,
);
const _streamRangeEnabledDartDefine = bool.fromEnvironment(
  'XVEIL_STREAM_RANGE_ENABLED',
  defaultValue: true,
);
const _streamOpenWriteGraceMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_OPEN_WRITE_GRACE_MS',
  defaultValue: 0,
);
const _streamRangePayloadIdleMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_PAYLOAD_IDLE_MS',
  defaultValue: 0,
);
const _streamPayloadIdleMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_PAYLOAD_IDLE_MS',
  defaultValue: 0,
);
const _streamRangeOpenPaceMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_OPEN_PACE_MS',
  defaultValue: 0,
);
const _streamRangeStallAbandonMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_STALL_ABANDON_MS',
  defaultValue: 0,
);
const _streamRangeHedgeMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_HEDGE_MS',
  defaultValue: 0,
);
const _streamRangeRetryOpenMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_RANGE_RETRY_OPEN_MS',
  defaultValue: 0,
);
const _streamRequestTimeoutMsDartDefine = int.fromEnvironment(
  'XVEIL_STREAM_REQUEST_TIMEOUT_MS',
  defaultValue: 0,
);
const _bulkStreamTraceDartDefine = bool.fromEnvironment(
  'XVEIL_BULK_STREAM_TRACE',
  defaultValue: false,
);
// Plain-file saves ride the reliable stream/range path by DEFAULT. This was
// an opt-in while the pinned circuit could reset before the manifest arrived
// and strand a chosen file at 0 bytes — that failure mode is gone (stream
// retries + piece-granular resume + stall-abandon + RACK loss detection, all
// device-proven), while the "safe" chunk fallback is impractically slow for
// large files (it was the pre-stream datagram-era path). The define remains
// an emergency off-switch: --dart-define=XVEIL_PLAIN_FILE_STREAM=false.
const _plainFileStreamDartDefine = bool.fromEnvironment(
  'XVEIL_PLAIN_FILE_STREAM',
  defaultValue: true,
);
const _contentServeBatchDartDefine = int.fromEnvironment(
  'XVEIL_CONTENT_SERVE_BATCH',
  defaultValue: 0,
);
const _contentPacingMsDartDefine = int.fromEnvironment(
  'XVEIL_CONTENT_PACING_MS',
  defaultValue: 0,
);

const _defaultContentPacing = Duration(milliseconds: 20);
const _defaultContentServeBatch = 2;

typedef _ContentManifestRef = ({
  String contentId,
  String name,
  int size,
  String? msgId,
  String? author,
  int? seq,
  int? ts,
  String? thumb,
});

int? xveilConfiguredStreamRangeParallelism() =>
    _streamRangeParallelismDartDefine > 0
    ? _streamRangeParallelismDartDefine
    : null;

int? xveilConfiguredStreamRangeTargetBytes() =>
    _streamRangeTargetBytesDartDefine > 0
    ? _streamRangeTargetBytesDartDefine
    : null;

bool xveilConfiguredStreamRangeEnabled() => _streamRangeEnabledDartDefine;

Duration _configuredStreamOpenWriteGrace() =>
    _streamOpenWriteGraceMsDartDefine > 0
    ? Duration(milliseconds: _streamOpenWriteGraceMsDartDefine)
    : MessagingService._defaultStreamOpenWriteGrace;

Duration _configuredStreamRangeStallAbandon() =>
    _streamRangeStallAbandonMsDartDefine > 0
    ? Duration(milliseconds: _streamRangeStallAbandonMsDartDefine)
    : const Duration(milliseconds: 2500);

Duration _configuredStreamRangeHedgeAfter() => _streamRangeHedgeMsDartDefine > 0
    ? Duration(milliseconds: _streamRangeHedgeMsDartDefine)
    : const Duration(milliseconds: 3000);

Duration _configuredStreamRequestTimeout() =>
    _streamRequestTimeoutMsDartDefine > 0
    ? Duration(milliseconds: _streamRequestTimeoutMsDartDefine)
    : MessagingService._defaultStreamRequestTimeout;

Duration _configuredStreamPayloadIdleTimeout() =>
    _streamPayloadIdleMsDartDefine > 0
    ? Duration(milliseconds: _streamPayloadIdleMsDartDefine)
    : MessagingService._defaultStreamPayloadIdleTimeout;

void _bulkStreamLog(String Function() message) {
  if (_bulkStreamTraceDartDefine) devLog(message);
}

Duration _configuredContentPacing() => _contentPacingMsDartDefine > 0
    ? Duration(milliseconds: _contentPacingMsDartDefine)
    : _defaultContentPacing;

int _configuredContentServeBatch() => _contentServeBatchDartDefine > 0
    ? _clampContentServeBatch(_contentServeBatchDartDefine)
    : _defaultContentServeBatch;

int _clampContentServeBatch(int value) {
  if (value < 1) return 1;
  if (value > 32) return 32;
  return value;
}

/// Raw bytes per wire chunk. The anonymous authenticated send (the live path,
/// veil's auth_deliver) caps ONE message at MAX_AUTH_DELIVER_MSG_BYTES = 6144
/// bytes and silently drops anything larger (fire-and-forget, no retry). A chunk
/// is base64 + JSON-wrapped (~1.35×) plus the AuthDeliver header/signature, so
/// 6000 inflated to ~8099 B and EVERY file chunk was dropped on the live path
/// (text survived only via its mailbox stash; files have none). 4000 → ~5.5 KB
/// encoded, a safe margin under 6144, so file chunks actually traverse the
/// onion. (Mailbox-deposited frames share the same ceiling.)
const _wireChunkBytes = 4000;

/// Group snapshot bytes per [WireKind.groupEntryChunk], and the threshold above
/// which a snapshot is chunked instead of shipped as one [WireKind.groupEntry].
///
/// Smaller than [_wireChunkBytes] because a group chunk is DURABLE: it is stored
/// in the outbox as `{id,p,w:base64(wire)}` in ONE ~4 KB container chunk, and the
/// chunk data is ALREADY base64 inside the frame — so the raw bytes pass through
/// TWO base64 layers (~1.78×) before hitting the outbox's PAYLOAD_CAP≈4040. 1800
/// raw → ~3.2 KB outbox payload, a safe margin (4000 raw threw PayloadTooLarge on
/// enqueueOutboxFrame). File chunks avoid this — they are NOT durable-outbox'd.
const _groupChunkBytes = 1800;

/// Bound the in-RAM group-snapshot reassembly so a hostile peer can't grow it
/// without limit: a single snapshot over this many bytes (matching the stored
/// file cap) is refused, and no more than this many snapshots reassemble at
/// once (older partials evicted). A snapshot lost to eviction / restart re-heals
/// on the sender's next full re-broadcast.
const _kMaxGroupReasmBytes = kMaxStoredFileBytes;
const _kMaxGroupReasmConcurrent = 8;

/// The most slices a chunked transfer can legitimately claim.
///
/// The byte cap bounds what a transfer may WEIGH; nothing bounded how many
/// entries it could put in the parts map, and the two are not the same limit.
/// A sender that claims a count in the billions and then delivers empty slices
/// adds a map entry each time and not one byte, so the weight check never
/// fires (report9 X-10).
///
/// Derived rather than picked: the sender cuts at [_groupChunkBytes], so a
/// transfer that fits under the byte cap cannot need more slices than this.
/// Anything above it is a transfer that could never complete anyway.
const _kMaxGroupReasmChunks =
    (_kMaxGroupReasmBytes + _groupChunkBytes - 1) ~/ _groupChunkBytes;

/// Hard ceiling on a file we will buffer in memory and store. Bound by the
/// at-rest layer: a stored file must be DELETABLE in one atomic commit (≤ 1024
/// records × 8 KiB), so a larger blob can neither be persisted nor scrubbed on
/// delete — see [kMaxStoredFileBytes]. It therefore doubles as (a) the inbound
/// memory-DoS backstop (a hostile accepted peer can't buffer more than this) and
/// (b) the send-side pre-check bound (the UI shows a friendly "too large" error
/// here, instead of the storage layer throwing PayloadTooLarge mid-attach).
const kMaxIncomingFileBytes =
    kMaxStoredFileBytes; // ~8 MiB (1024×8 KiB ceiling)

/// Largest streamed IMAGE we will read back whole (transiently) to generate
/// its embedded micro-thumb. Image decode needs the full file, so this bounds
/// the RAM spike of thumb generation on the sendFileStreaming path; a bigger
/// image simply ships without a thumb (the preview is optional by design).
const kThumbSourceReadCapBytes = 24 * 1024 * 1024;

/// Max simultaneous inbound transfers we will buffer. Without this the
/// per-transfer [kMaxIncomingFileBytes] cap is not enough: a peer could open
/// many transfers at once and still exhaust memory. Together they bound the
/// worst-case buffered total to ~this × [kMaxIncomingFileBytes]. Tunable.
const kMaxConcurrentIncomingFiles = 8;

/// How long an inbound transfer may sit idle (no new chunk) before a fresh
/// transfer arriving at capacity may evict it to reclaim its slot. Without this,
/// an accepted peer that opens [kMaxConcurrentIncomingFiles] transfers and never
/// finishes them blocks all legitimate transfers until an app restart — an
/// availability problem (memory stays bounded regardless). Timeout-evict, not
/// LRU: LRU would let a hostile peer evict a victim's ACTIVE transfer. Tunable.
const kStaleIncomingFileTimeout = Duration(minutes: 5);

/// Max pre-consent intro messages we retain from a single not-yet-accepted
/// peer. Each [WireKind.request] carries an optional greeting we store so the
/// consent prompt can show it; a literal re-send dedups by id, but a hostile
/// peer minting a FRESH id per request could otherwise pile up unbounded
/// intros on the victim's device before they ever accept. We keep the most
/// recent [kMaxPreConsentIntros] and evict the oldest — bounding storage while
/// still surfacing a peer's latest introduction. The consent decision is about
/// the peer, not the text, so a small cap loses nothing. Tunable.
const kMaxPreConsentIntros = 5;

/// Max edit/delete ops we hold waiting for their target message to arrive (see
/// [_MessagingMutations._pending]). Bounds memory against an accepted peer that
/// spams ops for message ids we never receive; the cap evicts oldest-first. A
/// real conversation has at most a handful of in-flight out-of-order ops, so a
/// modest cap loses nothing legitimate. Tunable.
const kMaxPendingOps = 512;

/// An edit/delete that arrived before its target. Peer mutations retain an
/// incoming-only scope; authenticated own-device mutations can affect outgoing
/// history too. Among applicable operations a delete wins over a buffered edit.
class _PendingOp {
  _PendingOp.edit(
    String this.body,
    this.customEmoji, {
    this.incomingOnly = false,
    this.seq,
  }) : isDelete = false;
  _PendingOp.delete({this.incomingOnly = false})
    : isDelete = true,
      body = null,
      seq = null,
      customEmoji = const [];
  final bool isDelete;
  // An authenticated contact can mutate only its own incoming posts. A device
  // mirror can also mutate our outgoing history; buffering must retain that
  // distinction until the target's direction is known.
  final bool incomingOnly;

  /// The replacement text for an edit; null for a delete.
  final String? body;
  final int? seq;
  final List<InlineCustomEmoji> customEmoji;
}

/// A genuinely-new incoming message, emitted on [MessagingService.incoming] for
/// the notification layer (NOT re-deliveries — those are deduped before this
/// fires). Carries only what a notification needs; the privacy decision (show
/// the text/sender or not) is made above, not here.
class IncomingNotice {
  const IncomingNotice({
    required this.from,
    required this.preview,
    required this.isFile,
    this.messageId,
    this.fileName,
    this.sidecar,
  });
  final NodeId from;
  final String preview;
  final bool isFile;
  final String? messageId;

  /// The attachment's container name when [isFile] — voice/vnote/sticker names
  /// are opaque uuids, so the notification layer derives a kind label from it
  /// instead of echoing [preview] (which keeps the raw `📎 <name>` body for
  /// API/headless consumers).
  final String? fileName;

  /// The attachment's `thumb` sidecar (`vw1:`/`vn1:` carry the clip length)
  /// when it already travelled with the offer; null otherwise.
  final String? sidecar;
}

/// An author-side prompt: [peer] asked us to attest authorship of message
/// [msgId] whose text is [body]. Surfaced on [MessagingService.signatureAsks]
/// under [SignaturePolicy.ask]; resolved via
/// [MessagingService.resolveSignatureAsk].
class SignatureAsk {
  const SignatureAsk({
    required this.peer,
    required this.msgId,
    required this.body,
  });
  final NodeId peer;
  final String msgId;
  final String body;
}

/// Outcome of a user-initiated download ([MessagingService.downloadContent] /
/// [MessagingService.downloadContentToFile]).
enum ContentDownloadResult {
  /// The fetch began (or the bytes were already held).
  started,

  /// No live manifest handle — we asked the sender to re-advertise; the download
  /// continues automatically if the sender is still serving, else nothing comes.
  requestedReoffer,

  /// This attempt could not start or continue. A saved request can resume
  /// when an eligible holder becomes available.
  noOffer,
}

/// Retry state for a saved download request.
enum ContentResumeState { retrying, paused }

typedef _ContentDownloadFailure = ({String contentId, bool sourceFailure});

enum _StoredDownloadExport { saved, sourceUnavailable, failed }

class _StoredDownloadSourceUnavailable implements Exception {
  const _StoredDownloadSourceUnavailable(this.reason);

  final Object reason;
}

/// A live byte source the SENDER serves a large file from directly — the user's
/// ORIGINAL file on disk — instead of a stored/duplicated copy. [read] returns
/// exactly [length] bytes at [offset]; [close] releases the underlying handle
/// (the file picker's RandomAccessFile) when serving ends. Held by
/// [MessagingService._serving] and closed on eviction/dispose. The dart:io
/// implementation lives in the UI layer so this stays transport-/io-free.
typedef ServeSource = ({
  Future<Uint8List> Function(int offset, int length) read,
  Future<void> Function() close,
});

/// Where a RECEIVE writes each verified piece when the user chose to download a
/// large file UNENCRYPTED, straight to a plaintext file they picked — instead of
/// the encrypted on-disk tier. [write] places [bytes] at byte [offset];
/// [flush] confirms buffered writes before completion, and [close] releases
/// the sink. The dart:io sink lives in the data layer so the
/// messaging service stays io-free. Null fetch sink ⇒ store via the Storage port
/// (encrypted tier / in-volume) as usual.
typedef _FetchSink = ({
  Object saveOwner,
  String? destinationIdentity,
  Future<void> Function(int offset, Uint8List bytes) write,
  Future<void> Function()? flush,
  Future<void> Function() close,
  // Non-null only on a RESUME reopen of a plain file: reads a piece back so the
  // swarm can hash-verify it off disk and skip the ones a previous run already
  // wrote (byte-level restart resume). Null on a fresh download / encrypted
  // tier (nothing prior to trust).
  Future<Uint8List?> Function(int offset, int length)? read,
});

typedef _PendingFileVerification = ({
  ContentManifest? manifest,
  String name,
  int size,
});
