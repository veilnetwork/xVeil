// `prefer_initializing_formals` is suppressed deliberately: the constructor
// takes external NAMED params (`client`, `fetchApp`, …) but the fields are
// private (`_client`, …), and Dart forbids private `this._x` formals as
// cross-library named arguments — so an explicit initializer list is required.
// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart' show visibleForTesting;
import 'veil_transport.dart' show LocalIpcClosed, LocalIpcLane;
import 'package:veil_flutter/veil_ffi.dart' as veil;

import '../../core/ids.dart';
import 'mailbox_deposit_targets.dart';
import 'relay_key_cache.dart';
import 'veil_mailbox.dart';
import 'package:xveil/core/log.dart';

/// BLAKE3("veil.mailbox.v1") — the well-known mailbox built-in app id
/// (veil `veil_mailbox::MAILBOX_APP_ID`). Senders deposit at
/// `(relayNodeId, MAILBOX_APP_ID, putEndpoint)`; receivers fetch from
/// `(myRelayNodeId, MAILBOX_APP_ID, fetchEndpoint)`.
final Uint8List kMailboxAppId = Uint8List.fromList(const [
  0xd4, 0x17, 0xcf, 0x22, 0x72, 0x89, 0x07, 0x40, //
  0xe2, 0xe1, 0xb6, 0xb1, 0xb5, 0x74, 0x12, 0x95,
  0x6b, 0x3e, 0xfc, 0xc6, 0xfd, 0xd4, 0x95, 0x4f,
  0xc4, 0xd4, 0x9b, 0x1c, 0xee, 0x36, 0xf5, 0xbb,
]);

/// Mailbox endpoint ids (veil `veil_mailbox`): PUT deposit, FETCH retrieval.
const int kMailboxPutEndpointId = 1;
const int kMailboxFetchEndpointId = 2;

/// Leading byte of a FETCH request body — see `MailboxFetchRequest` on the
/// veil side. A relay that does not recognise it reads the body as "skip
/// nothing", which is what every relay did before the field existed.
const int _kFetchRequestMagic = 0xF1;

/// Content ids one request may name. Mirrors `MAX_FETCH_SKIP`: a relay
/// truncates past this, so sending more is only waste.
const int kMaxFetchSkip = 64;

/// Encode the "do not serve these" hint carried by a FETCH.
///
/// A relay serves oldest-first under a reply budget, so a blob the caller
/// keeps failing to open sits at the front and is served again on every fetch,
/// spending the slots and bytes everything behind it needs (report14 X14-M4).
/// An empty list encodes to an EMPTY BODY — byte-for-byte what every build
/// before this sent — so nothing changes for a caller with nothing to skip.
Uint8List encodeFetchRequest(List<Uint8List> skip) {
  if (skip.isEmpty) return Uint8List(0);
  final n = skip.length > kMaxFetchSkip ? kMaxFetchSkip : skip.length;
  final out = BytesBuilder();
  out.addByte(_kFetchRequestMagic);
  out.add((ByteData(2)..setUint16(0, n)).buffer.asUint8List());
  for (var i = 0; i < n; i++) {
    final cid = skip[i];
    if (cid.length != 32) continue;
    out.add(cid);
  }
  return out.toBytes();
}

/// The relay that ANNOUNCED an oversized blob, tried before the rest.
///
/// An announcement is a relay saying "I hold this, come and get it", and the
/// slice walk used to ignore who said it: it took the relay list from the top
/// and spent a round trip on every replica that does not hold the blob — at
/// [MailboxNetwork._sliceTimeout] each when they answer nothing at all.
/// Measured across a four-device stand, the reasons those walks reported:
/// 196 x `holds nothing under this id` against 27 timeouts.
///
/// The rest of the list still follows, unchanged and in order: a relay that
/// ages its copy out between the announcement and the walk is covered by the
/// replicas, which is the whole reason the walk tries more than one.
@visibleForTesting
List<Uint8List> announcerFirst(List<Uint8List> relayIds, String? announcer) {
  if (announcer == null) return relayIds;
  final first = <Uint8List>[];
  final rest = <Uint8List>[];
  for (final r in relayIds) {
    (NodeId(r).hex == announcer ? first : rest).add(r);
  }
  return [...first, ...rest];
}

/// Receiver-authenticated SLICE: "give me `content_id` from `offset`".
///
/// The way a blob larger than one FETCH reply comes out of the store. A blob
/// carries one ML-KEM envelope PER RECIPIENT DEVICE, so its size follows the
/// identity rather than the message — past a few devices nothing of any size
/// fits a reply, and the deposit side (chunked, up to a megabyte) was never the
/// limit. A relay predating this endpoint binds nothing and drops the request;
/// the blob then ages out exactly as it did before.
const int kMailboxSliceEndpointId = 5;

/// Receiver-authenticated ACK: "drop my blob `content_id`". Relays older than
/// the endpoint simply have nothing bound there and drop the deliver — the ack
/// is fire-and-forget, so mixed fleets degrade to the old TTL-only behavior.
const int kMailboxAckEndpointId = 3;

/// `replyEndpointId` for a send the target never answers: veil reads 0 as "no
/// reply block", so it builds no ephemeral reply circuit for it. Nothing is
/// ever delivered to endpoint 0, so a block addressed there was undeliverable
/// by construction — which is why the value is free to carry this meaning.
/// A daemon predating the reading builds the unused circuit as before.
const int kNoReplyEndpointId = 0;

/// Encode a `MailboxPutPayload` (veil-proto `ipc.rs`) for the network PUT wire:
///   receiver_id(32) | content_id(32) | sender_id(32) | blob_len(u32 BE) | blob
///   | push_env_len(u16) | cap_token_len(u16) | wake_env_len(u16)
///
/// SECURITY: the wire `sender_id` is the relay's UNTRUSTED hint — the relay
/// overrides it with the authenticated session source (`0` for an anonymous
/// deposit) and the receiver must never trust it. We send ALL-ZERO so the
/// deposit does not deanonymize the sender to the relay; the real sender
/// identity travels sealed inside the opaque E2E [blob]. The optional push /
/// capability / wake-HMAC trailers are absent in this first integration.
Uint8List encodeMailboxPut({
  required Uint8List receiverId,
  required Uint8List contentId,
  required Uint8List blob,
}) {
  assert(receiverId.length == 32);
  assert(contentId.length == 32);
  final b = BytesBuilder(copy: false);
  b.add(receiverId);
  b.add(contentId);
  b.add(Uint8List(32)); // sender_id: 0 = anonymous (untrusted wire hint)
  final lenBe = ByteData(4)..setUint32(0, blob.length, Endian.big);
  b.add(lenBe.buffer.asUint8List());
  b.add(blob);
  b.add(Uint8List(2)); // push_envelope: absent
  b.add(Uint8List(2)); // capability_token: absent
  b.add(Uint8List(2)); // wake_hmac_envelope: absent
  return b.toBytes();
}

/// Max `chunk_data` bytes per PUT chunk — MUST match veil-proto
/// `MAILBOX_PUT_CHUNK_DATA_BYTES`. A deposit travels as a sender-anonymous onion
/// message capped at ONE anonymous cell, so a `MailboxPutPayload` larger than
/// this is split across N chunks; the relay reassembles by `content_id` before
/// storing. (The FETCH reply path already fragments, so only PUT needs this.)
///
/// Was 240, sized against the 512-byte cell veil used until 2026-08-07. The cell
/// is 8192 now and a chunk is one cell on the wire either way, so a ~1.5 KB
/// deposit cost seven whole cells for 1.7 KB of content. At 7680 every deposit
/// that can ever be fetched back is a single chunk (the FETCH reply budget caps
/// a servable blob near 5.6 KB). The Rust side pins this against the real cell
/// budget in `a_full_deposit_chunk_fits_one_anonymous_cell`.
const int kMailboxPutChunkDataBytes = 7680;

/// Encode one `MailboxPutChunkPayload` (veil-proto `ipc.rs`):
///   content_id(32) | chunk_index(u16 BE) | chunk_total(u16 BE) | chunk_data
Uint8List encodeMailboxPutChunk({
  required Uint8List contentId,
  required int chunkIndex,
  required int chunkTotal,
  required Uint8List chunkData,
}) {
  assert(contentId.length == 32);
  final b = BytesBuilder(copy: false);
  b.add(contentId);
  final hdr = ByteData(4)
    ..setUint16(0, chunkIndex, Endian.big)
    ..setUint16(2, chunkTotal, Endian.big);
  b.add(hdr.buffer.asUint8List());
  b.add(chunkData);
  return b.toBytes();
}

/// Split an encoded `MailboxPutPayload` into PUT chunks of ≤
/// [kMailboxPutChunkDataBytes], each keyed by [contentId] for relay reassembly.
List<Uint8List> chunkMailboxPut(Uint8List contentId, Uint8List payload) {
  final total =
      (payload.length + kMailboxPutChunkDataBytes - 1) ~/
      kMailboxPutChunkDataBytes;
  return [
    for (var i = 0; i < total; i++)
      encodeMailboxPutChunk(
        contentId: contentId,
        chunkIndex: i,
        chunkTotal: total,
        chunkData: Uint8List.sublistView(
          payload,
          i * kMailboxPutChunkDataBytes,
          ((i + 1) * kMailboxPutChunkDataBytes).clamp(0, payload.length),
        ),
      ),
  ];
}

/// Decode a `MailboxFetchRespPayload` (veil-proto `ipc.rs`) from a FETCH reply:
///   count(u16 BE) | [ sender_id(32) | content_id(32) | deposited_at(u64 BE)
///                      | blob_len(u32 BE) | blob ] * count
///
/// An empty list means "nothing for you" (the relay cannot distinguish that
/// from an un-served request). Throws [FormatException] on a malformed reply so
/// a single corrupt frame surfaces rather than silently dropping a drain.
List<StoredMailboxBlob> decodeMailboxFetchResp(Uint8List data) {
  if (data.length < 2) {
    throw const FormatException('mailbox fetch reply too short for count');
  }
  final bd = ByteData.sublistView(data);
  final count = bd.getUint16(0, Endian.big);
  final out = <StoredMailboxBlob>[];
  var off = 2;
  for (var i = 0; i < count; i++) {
    const header = 32 + 32 + 8 + 4;
    if (off + header > data.length) {
      throw FormatException(
        'mailbox fetch reply truncated at entry $i (need ${off + header}, '
        'have ${data.length})',
      );
    }
    final senderId = Uint8List.fromList(data.sublist(off, off + 32));
    final contentId = Uint8List.fromList(data.sublist(off + 32, off + 64));
    // deposited_at (off+64..off+72) is informational — not surfaced here.
    final blobLen = bd.getUint32(off + 72, Endian.big);
    final blobStart = off + header;
    final blobEnd = blobStart + blobLen;
    if (blobEnd > data.length) {
      throw FormatException(
        'mailbox fetch reply blob $i overruns (need $blobEnd, '
        'have ${data.length})',
      );
    }
    out.add(
      StoredMailboxBlob(
        senderId: NodeId(senderId),
        contentId: contentId,
        blob: Uint8List.fromList(data.sublist(blobStart, blobEnd)),
      ),
    );
    off = blobEnd;
  }
  return out;
}

/// Encode a `MailboxSliceReqPayload` (veil-proto `ipc.rs`):
///   content_id(32) | offset(u32 BE)
Uint8List encodeMailboxSliceReq(Uint8List contentId, int offset) {
  if (contentId.length != 32) {
    throw ArgumentError('content id must be 32 bytes');
  }
  final out = Uint8List(36);
  out.setRange(0, 32, contentId);
  ByteData.sublistView(out).setUint32(32, offset, Endian.big);
  return out;
}

/// One window of a stored blob, as the relay answers a slice request.
class MailboxSlice {
  const MailboxSlice({
    required this.contentId,
    required this.offset,
    required this.totalLen,
    required this.bytes,
  });

  final Uint8List contentId;
  final int offset;

  /// Full length of the blob, stated in EVERY slice. Zero means the relay holds
  /// no such blob for us — an answer, not an empty window, so a blob that aged
  /// out or was acked from another device ends the walk instead of repeating it.
  final int totalLen;
  final Uint8List bytes;
}

/// Decode a `MailboxSlicePayload`:
///   content_id(32) | offset(u32 BE) | total_len(u32 BE) | len(u32 BE) | bytes
///
/// Throws [FormatException] on anything malformed — including a length that
/// overruns the frame, which is the shape a hostile relay would use to make us
/// allocate on its word rather than on its bytes.
MailboxSlice decodeMailboxSliceResp(Uint8List data) {
  const header = 32 + 4 + 4 + 4;
  if (data.length < header) {
    throw const FormatException('mailbox slice reply too short for header');
  }
  final bd = ByteData.sublistView(data);
  final len = bd.getUint32(40, Endian.big);
  if (header + len > data.length) {
    throw FormatException(
      'mailbox slice reply overruns (need ${header + len}, '
      'have ${data.length})',
    );
  }
  return MailboxSlice(
    contentId: Uint8List.fromList(data.sublist(0, 32)),
    offset: bd.getUint32(32, Endian.big),
    totalLen: bd.getUint32(36, Endian.big),
    bytes: Uint8List.fromList(data.sublist(header, header + len)),
  );
}

/// Network-path mailbox relay transport — the PROVEN anonymous onion path,
/// satisfying the same [VeilMailboxRelay] port the dormant [MailboxOrchestrator]
/// already drives. Unlike the local-IPC adapter ([VeilFlutterMailboxRelay],
/// `put/fetch/ack` against a directly-connected relay with an `authCookie`),
/// this reaches a REMOTE relay over anonymous circuits:
///
///   * [put]   — resolve the receiver's published rendezvous replicas
///     ([veil.VeilMailbox.lookupRendezvousReplicas]) and fan a sender-anonymous
///     `sendAnonymousDirect` deposit out to each (K-replica redundancy; the
///     service is fire-and-forget — no per-put ack on the wire).
///   * [fetch] — resolve OUR OWN published relay and send an AUTHENTICATED
///     `sendAnonymousAuthenticatedWithReply` to its FETCH endpoint; the relay
///     verifies our cryptographic identity (NO cookie — the verified identity
///     IS the authorization) and answers our pending blobs over the one-time
///     reply path, which surfaces on [fetchApp]'s reply endpoint.
///   * [ack]   — NO-OP. There is no network ack endpoint; FETCH is
///     non-destructive (blobs age out via the relay's quota / validity window),
///     so de-duplication is receiver-side by `contentId` (the orchestrator's
///     `alreadyHave` check). Re-fetching simply re-returns not-yet-aged blobs.
///
/// The receiver must have registered a rendezvous publisher advertising its
/// relay (+ that relay's KEM key) BEFORE either side can address it — that
/// startup wiring lives outside this transport.
/// Thrown by [VeilNetworkMailboxRelay.fetch] when EVERY known relay was tried
/// but none answered (send threw / no reply in the window). Distinct from a
/// relay answering with an empty mailbox: an unreachable drain leaves the
/// receiver UNCERTAIN whether mail is waiting, so the drain loop must keep
/// polling at a bounded cadence rather than treat it as an idle/empty inbox and
/// back off exponentially (which strands pending mail at the relay for minutes).
class MailboxDrainUnreachable implements Exception {
  MailboxDrainUnreachable(this.relaysTried, this.lastError);

  /// How many relays were attempted before giving up this round.
  final int relaysTried;

  /// The last underlying send/timeout error (for diagnostics).
  final Object? lastError;

  @override
  String toString() =>
      'MailboxDrainUnreachable($relaysTried relay(s) tried, last: $lastError)';
}

/// The largest SEALED blob a relay will store, and the per-blob header it
/// charges on top.
///
/// Not a policy of ours — the relay's, mirrored (`MAX_BLOB_BYTES`). It used to
/// be a FETCH reply's worth, 5632 bytes, because a reply was the only way out
/// of the store and a blob nobody could fetch sat at the head of an
/// oldest-first queue starving everything behind it.
///
/// That ceiling refused messages nobody could have made smaller. A blob carries
/// one ML-KEM envelope PER RECIPIENT DEVICE, so its weight follows the identity
/// rather than the message: measured on the stand, a 2874-byte frame sealed to
/// 13937 bytes for an identity with two other devices, and every deposit to
/// that identity was refused. Shrinking what the app sends could not help — the
/// cost is charged per blob and it is the ENVELOPES that grow.
///
/// The relay now announces such a blob in its FETCH reply and serves it a
/// window at a time from [kMailboxSliceEndpointId], so the deposit cap is the
/// store's own again.
///
/// Mirrored rather than asked for because the PUT is sender-anonymous: there is
/// no reply path to carry a refusal, so the only way for a sender to know is to
/// apply the same rule.
const int kMailboxBlobMaxBytes = 1024 * 1024;
const int kMailboxPerBlobWireHeaderBytes = 32 + 32 + 8 + 4;

/// What one FETCH reply can carry, and therefore what a relay predating the
/// slice endpoint would accept at all.
///
/// Kept after the deposit ceiling moved past it, because it is still the line
/// between "every relay can deliver this" and "only an updated one can".
const int kMailboxLegacyReplyBudget = 6144 - 512;

/// Thrown by [VeilNetworkMailboxRelay.put] for a blob no relay would store.
///
/// This is not a transient failure and a retry will not help: the deposit is
/// refused for its SIZE, which does not change. It is raised anyway — rather
/// than logged and swallowed — because the alternative is what happened before:
/// the sender reported the deposit as done, the frame left the outbox, and the
/// recipient waited for something that had never been stored.
class MailboxBlobTooLarge implements Exception {
  MailboxBlobTooLarge(this.blobBytes, this.receiver);

  final int blobBytes;
  final NodeId receiver;

  @override
  String toString() =>
      'MailboxBlobTooLarge(${blobBytes}B + $kMailboxPerBlobWireHeaderBytes hdr '
      '> $kMailboxBlobMaxBytes for ${receiver.short} — the relay refuses a blob '
      'a FETCH reply cannot carry back; the frame has to be smaller, or the '
      'fan-out narrower)';
}

class VeilNetworkMailboxRelay implements VeilMailboxRelay, BatchedMailboxFetch {
  VeilNetworkMailboxRelay({
    required veil.VeilClient client,
    required veil.AppHandle fetchApp,
    // The PUT-source AppHandle — retained HERE for the relay's whole lifetime.
    // Passing only its app_id let the caller's local handle become garbage: the
    // AppHandle NativeFinalizer then fired veil_app_close on GC, the daemon
    // unbound the endpoint, and EVERY subsequent deposit was rejected as
    // SPOOFED_SRC (status 4) until app restart — killing the offline-mailbox
    // path minutes after startup (GC timing) on 2026-07-17's stand.
    required veil.AppHandle srcApp,
    required int replyEndpointId,
    int putHopCount = 1,
    int putReplicaFanout = 3,
    // 12s let a relay that never answers FETCH (e.g. one that doesn't serve the
    // mailbox path) stall a full 12s every drain — on a shared IPC that
    // periodically froze the UI. 5s fails fast; a relay that genuinely has mail
    // answers well inside it.
    Duration fetchTimeout = const Duration(seconds: 5),
    // Last-known-good relay KEM keys, keyed by relay node_id. When present, the
    // FETCH goes STRAIGHT to the relay with its known key (no flaky self-resolve
    // that returns NoRendezvous); absent → fall back to the self-resolving send.
    // Null on the loopback/dev path. The key is PUBLIC, so caching/passing it
    // leaks nothing.
    RelayKeyCache? relayKeyCache,
  }) : _client = client,
       _fetchApp = fetchApp,
       _srcApp = srcApp,
       _replyEndpointId = replyEndpointId,
       _putHopCount = putHopCount,
       _putReplicaFanout = putReplicaFanout,
       _fetchTimeout = fetchTimeout,
       _relayKeyCache = relayKeyCache {
    if (_srcAppId.length != 32) {
      throw ArgumentError(
        'srcApp.appId must be 32 bytes, got ${_srcAppId.length}',
      );
    }
  }

  final veil.VeilClient _client;
  final veil.AppHandle _fetchApp;
  final veil.AppHandle _srcApp;

  Uint8List get _srcAppId => _srcApp.appId;
  final int _replyEndpointId;
  final int _putHopCount;
  final int _putReplicaFanout;
  final Duration _fetchTimeout;

  /// How long the fetch window stays open for the remaining relays once one has
  /// already answered. Sized to cover ordinary spread between healthy relays
  /// (they answer within a few hundred ms of each other), not to outwait a sick
  /// one — that is what the next pass is for. See the note at the arming site.
  static const Duration _stragglerGrace = Duration(milliseconds: 700);

  /// How long one slice round trip may take before the pass gives up on it.
  /// An onion round trip, so seconds rather than milliseconds; a miss costs a
  /// retry on the next drain, never a lost blob.
  static const Duration _sliceTimeout = Duration(seconds: 20);

  /// Rounds one announced blob may take before the pass abandons it. Derived,
  /// not picked: the store caps a blob at [kMailboxBlobMaxBytes] and a window
  /// carries at least a kilobyte, so a blob that needs more rounds than this
  /// could not have been stored. It bounds a relay that answers forever with
  /// short windows.
  static const int _maxSliceRounds = kMailboxBlobMaxBytes ~/ 1024 + 8;
  final RelayKeyCache? _relayKeyCache;

  // False while resolving a key, true once the request is handed to Veil.
  final _fetchSubmissions = <String, bool>{};
  final _fetchStragglers = <String, Duration>{};
  final _ackSubmissions = <(NodeId, NodeId)>{};
  final _sliceClock = Stopwatch()..start();
  final _sliceRetryAt = <String, Duration>{};
  static const _sliceRetryDelay = Duration(seconds: 30);
  static const _maxDeferredSlices = 256;

  /// Last logged known-relay count — the steady-state drain plan is logged
  /// only when this changes, not on every pass (log-noise budget).
  int? _lastLoggedKnownRelayCount;

  /// Last drain pass's reply outcome (`replies/expected`), for change-only
  /// logging: one slow/dead relay makes EVERY pass time out with the same
  /// shortfall, and a line per pass is pure idle noise. Log when the outcome
  /// CHANGES — including the recovery back to a full window, which the
  /// per-pass timeout line never showed at all.
  String? _lastReplyOutcome;

  /// Deadline on each unbounded await inside [put]. The deposit path had two
  /// (replica lookup, per-chunk anonymous send), and a native future that
  /// never resolves — a circuit that never builds, a lookup the DHT never
  /// answers — hung the whole deposit with NO error. Measured live
  /// 2026-08-16: one such hang held the messaging layer's single background
  /// slot 10+ minutes; the caller-side stash deadline (45s) frees the slot,
  /// but only THIS one names the step that actually stalled.
  static const Duration _putStepTimeout = Duration(seconds: 20);

  /// A rendezvous key also belongs to transit-only relays. Require a valid
  /// signed FETCH response before announcing the node as a mailbox carrier.
  /// Probe the local identity's inbox, using the same authorization as drain.
  Future<bool> confirmMailboxRelay(NodeId relay, Uint8List kem) async {
    final confirmed = Completer<void>();
    final subscription = _fetchApp.messages().listen((message) {
      if (confirmed.isCompleted ||
          message.provenance != veil.SenderProvenance.signed ||
          NodeId(message.srcNodeId) != relay) {
        return;
      }
      try {
        decodeMailboxFetchResp(message.data);
        confirmed.complete();
      } on FormatException {
        // This relay has not returned a usable mailbox response.
      }
    }, onDone: () {
      if (!confirmed.isCompleted) confirmed.completeError(const LocalIpcClosed(LocalIpcLane.mailbox));
    }, onError: (Object error, StackTrace stack) {
      if (!confirmed.isCompleted) confirmed.completeError(error, stack);
    });
    try {
      final sent = _fetchApp.sendAnonymousAuthenticatedDirectWithReply(
        dstNodeId: relay.bytes,
        dstX25519Pk: kem,
        dstAppId: kMailboxAppId,
        dstEndpointId: kMailboxFetchEndpointId,
        replyEndpointId: _replyEndpointId,
        data: Uint8List(0),
      );
      await Future.any<void>([
        confirmed.future,
        sent.then((_) => confirmed.future),
      ]).timeout(_fetchTimeout);
      return true;
    } on TimeoutException {
      return false;
    } finally {
      await subscription.cancel();
    }
  }

  @override
  Future<void> put({
    required NodeId receiver,
    required Uint8List contentId,
    required NodeId sender,
    required Uint8List blob,
  }) async {
    // A deposit the relay CANNOT store must fail here, where the caller can see
    // it — not succeed here and be refused there.
    //
    // The PUT is sender-anonymous and therefore fire-and-forget: there is no
    // reply path, so the relay's refusal reaches nobody. It refuses for a good
    // reason — a blob larger than a FETCH reply can carry could be stored and
    // never fetched, so accepting it would wedge the receiver's queue — but the
    // sender then reported the deposit as done. Measured on a two-device stand:
    // `stash OK` at the source, `recovered=0` at the sibling, and the truth only
    // in a relay log on a server:
    //
    //   PUT rejected (recv=b11f7179 blob 6976B + hdr > fetch budget 5632B
    //                 — would be permanently unfetchable)
    //
    // We hold the sealed blob right here, so this is an exact check rather than
    // an estimate of one. Throwing puts the frame back in the outbox, where an
    // undeliverable frame belongs, instead of marking it delivered.
    if (blob.length + kMailboxPerBlobWireHeaderBytes > kMailboxBlobMaxBytes) {
      throw MailboxBlobTooLarge(blob.length, receiver);
    }
    // LOUD while the fleet is mixed. A relay that predates the slice endpoint
    // still refuses this deposit at its own door, and the refusal reaches
    // nobody — the PUT is sender-anonymous, so there is no reply path to carry
    // it. That is the exact shape of the defect this endpoint exists to close:
    // a message nobody could have made smaller, dropped without a word.
    //
    // Not an error, because against an updated relay it is the ordinary case.
    // The line goes away on its own as relays update.
    if (blob.length + kMailboxPerBlobWireHeaderBytes >
        kMailboxLegacyReplyBudget) {
      // The content id names WHICH frame class pays the slice tax (6 onion
      // round trips per window at the receiver) — without it this line says
      // only that somebody, somewhere, deposits oversized, which is exactly
      // enough to misattribute. Measured 2026-08-17: a backlog of ~30KB
      // blobs took a drain pass hours; the id is what lets the diet start
      // at the right table.
      devLog(
        () =>
            'xVeil[send]: deposit of ${blob.length}B to ${receiver.short} '
            '(cid=${NodeId(contentId).short}) needs a relay that serves '
            'slices — one predating the endpoint will drop it',
      );
    }
    // An ad that will not resolve is a ROUTING miss, not a verdict on the
    // peer, so a throw here would be the wrong shape: the fallback below is
    // exactly for the case where this returns nothing. A timeout counts as
    // nothing for the same reason — a DHT that did not answer inside the step
    // budget has told us as little as one that answered empty.
    var replicas = const <veil.RendezvousReplica>[];
    try {
      replicas = await _client.mailbox
          .lookupRendezvousReplicas(receiver.bytes)
          .timeout(_putStepTimeout);
    } catch (e) {
      devLog(
        () =>
            'xVeil[stash-put]: ad lookup FAILED dst=${receiver.short} '
            '— falling back to the last relays that held this peer\'s mailbox: $e',
      );
    }
    // KEM-bearing ads explicitly advertise a mailbox carrier. A keyless
    // rendezvous ad can represent a transit-only relay, whose directory key
    // says nothing about its PUT handler. A receiver that has not refreshed
    // its mailbox ads can still use the last remembered mailbox targets.
    //
    // NO CAPABILITY TOKEN IS INVOLVED, which is why the cached fallback is
    // sound at all. [encodeMailboxPut] writes the token trailer as ABSENT on
    // every deposit, and the relay's `put_with_capability` accepts a tokenless
    // PUT under the default `require_capability_token = false` (it lands in the
    // Anonymous eviction pool rather than being refused). So the ad carries
    // nothing a deposit needs beyond the relay's identity and key — it is a
    // DIRECTORY entry, not a credential, and a lapsed one costs us the address
    // and nothing else.
    final plan = await planMailboxDeposit(
      receiver: receiver,
      adReplicas: [
        for (final r in replicas)
          (
            relay: NodeId(Uint8List.fromList(r.relayNodeId)),
            kemPk: r.rendezvousKemPk.length == 32
                ? Uint8List.fromList(r.rendezvousKemPk)
                : null,
          ),
      ],
      resolveRelayKem: _resolveRelayKem,
      fanout: _putReplicaFanout,
      cache: _relayKeyCache,
    );
    final usable = plan.targets;
    devLog(
      () =>
          'xVeil[stash-put]: dst=${receiver.hex.substring(0, 8)} '
          'replicas_resolved=${replicas.length} usable(KEM)=${usable.length} '
          'via=${plan.source.name}',
    );
    if (usable.isEmpty) {
      // BOTH the ad and the cache came up empty, so this peer is genuinely
      // unaddressable and the caller's unresolved-peer backoff should hold —
      // that is what keeps a stranger from being hammered every flush tick.
      throw MailboxPeerUnresolved(
        'no rendezvous replica with a usable KEM key for ${receiver.hex}, and '
        'no remembered relay either — recipient has never advertised a mailbox '
        'relay to us (or the remembered one aged out)',
      );
    }
    final payload = encodeMailboxPut(
      receiverId: receiver.bytes,
      contentId: contentId,
      blob: blob,
    );
    // The PUT exceeds the single-cell anonymous-send budget, so split it into
    // chunks the relay reassembles by content_id. Each chunk is its own
    // sender-anonymous send (the onion transport is untouched).
    final chunks = chunkMailboxPut(contentId, payload);
    // Fan out to every usable replica; a replica "succeeds" only when ALL its
    // chunks were handed to circuits (a partial set is stale-evicted relay-side).
    // Succeed overall if AT LEAST ONE replica took the full set (K-replica
    // redundancy). Throw only if all fail, so the caller's outbox retries.
    Object? lastErr;
    final accepted = <MailboxDepositTarget>[];
    for (final r in usable) {
      try {
        for (final chunk in chunks) {
          await _client
              .sendAnonymousDirect(
                targetNodeId: r.relayNodeId,
                targetX25519Pk: r.kemPk,
                targetAppId: kMailboxAppId,
                targetEndpointId: kMailboxPutEndpointId,
                srcAppId: _srcAppId,
                data: chunk,
                hopCount: _putHopCount,
              )
              .timeout(_putStepTimeout);
        }
        accepted.add(r);
      } catch (e) {
        lastErr = e;
      }
    }
    if (accepted.isEmpty) {
      throw StateError(
        'all ${usable.length} mailbox deposits failed: $lastErr',
      );
    }
    // The deposit is DONE by here, so this bookkeeping may not be able to
    // undo it. A container write that hangs would otherwise hold the messaging
    // layer's single background deposit slot until its own 45s deadline and
    // report a delivered message as failed; the write completes on its own
    // afterwards either way.
    await recordMailboxDeposit(
      receiver: receiver,
      accepted: accepted,
      plan: plan,
      cache: _relayKeyCache,
    ).timeout(_putStepTimeout, onTimeout: () {});
  }

  /// Ask for the current key of a remembered mailbox relay. The key's signed
  /// expiry travels with it so the persisted fallback cannot outlive it.
  Future<ResolvedMailboxRelayKey?> _resolveRelayKem(NodeId relay) async {
    try {
      return await _client
          .lookupRelayX25519(relay.bytes)
          .timeout(_putStepTimeout);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<StoredMailboxBlob>> fetch({
    required NodeId me,
    required Uint8List authCookie, // ignored — verified identity is the auth
    List<NodeId> knownRelays = const [],
    List<Uint8List> skip = const [],
    Set<String> neverCollect = const {},
  }) async {
    return [
      await for (final batch in fetchBatches(
        me: me,
        knownRelays: knownRelays,
        skip: skip,
        neverCollect: neverCollect,
      ))
        ...batch.blobs,
    ];
  }

  @override
  Stream<MailboxFetchBatch> fetchBatches({
    required NodeId me,
    required List<NodeId> knownRelays,
    required List<Uint8List> skip,
    required Set<String> neverCollect,
    bool Function()? shouldContinue,
    Future<void>? cancelled,
    void Function(NodeId?)? onSliceCollection,
  }) async* {
    var stopped = false;
    if (cancelled != null) unawaited(cancelled.then((_) => stopped = true));
    bool active() => !stopped && shouldContinue?.call() != false;
    if (!active()) return;
    final elapsed = Stopwatch()..start();
    _sliceRetryAt.removeWhere((_, retryAt) => retryAt <= _sliceClock.elapsed);
    final requestBody = encodeFetchRequest([
      for (final id in _sliceRetryAt.keys.take(2 * _maxAnnouncedPerFetch))
        Uint8List.fromList(NodeId.fromHex(id).bytes),
      ...skip,
    ]);
    // Prefer the relay(s) we already REGISTERED with: we know them, so go
    // STRAIGHT to them instead of re-resolving our own rendezvous ad over the
    // DHT every poll. That DHT lookup transiently times out (especially on
    // mobile / right after a relay restart) and was silently stranding pending
    // mail — the deposit sits at the relay but the drain fetched nothing.
    List<Uint8List> relayIds;
    // relay node_id (hex) -> its rendezvous KEM pk, when we already hold it. The
    // KEM key lets the FETCH go STRAIGHT to the relay (key-given authenticated
    // send) instead of self-resolving the relay as a rendezvous recipient — which
    // ALWAYS fails (a relay publishes no RendezvousAd → NoRendezvous). Sourced
    // from our own resolved replicas (the SAME field the deposit uses) and/or the
    // relay-key cache. The key is a public, network-published value, so holding it
    // leaks nothing.
    final Map<String, Uint8List> kemByRelay = {};
    if (knownRelays.isNotEmpty) {
      relayIds = knownRelays.map((r) => r.bytes).toList();
      // Steady-state path — log only when the relay set SIZE changes, not on
      // every drain pass (this line alone was ~1K lines/hour of idle noise).
      if (relayIds.length != _lastLoggedKnownRelayCount) {
        _lastLoggedKnownRelayCount = relayIds.length;
        devLog(
          () =>
              'xVeil[drain]: fetch via ${relayIds.length} KNOWN '
              'relay(s) (skip DHT self-resolve)',
        );
      }
    } else {
      try {
        final lookup = _client.mailbox.lookupRendezvousReplicas(me.bytes);
        final replicas = await Future.any([
          lookup,
          if (cancelled != null) cancelled.then((_) => null),
        ]).timeout(_fetchTimeout);
        if (replicas == null || replicas.isEmpty || !active()) return;
        relayIds = replicas
            .map((replica) => Uint8List.fromList(replica.relayNodeId))
            .toList();
        for (final replica in replicas) {
          if (replica.rendezvousKemPk.length == 32) {
            kemByRelay[NodeId(replica.relayNodeId).hex] = Uint8List.fromList(
              replica.rendezvousKemPk,
            );
          }
        }
      } catch (error) {
        throw MailboxDrainUnreachable(0, error);
      }
    }
    final remaining = _fetchTimeout - elapsed.elapsed;
    if (remaining <= Duration.zero) {
      throw MailboxDrainUnreachable(
        relayIds.length,
        TimeoutException('mailbox lookup', _fetchTimeout),
      );
    }

    Object? lastErr;
    final seen = <String>{};
    final aggregated = <StoredMailboxBlob>[];
    final announcedBy = <String, String>{};
    final relayHex = relayIds.map((id) => NodeId(id).hex).toSet();
    // A FETCH reply is signed by the relay. The outstanding submission can
    // reply before the native send reports completion, including in this poll.
    final carried = relayHex
        .where((relay) => _fetchSubmissions[relay] == true)
        .toSet();
    final asked = {...carried};
    final answered = <String>{};
    final submitted = <String>{};
    final protectedRelays = {
      ...carried,
      ...relayHex.where(
        (relay) =>
            (_fetchStragglers[relay] ?? Duration.zero) > _sliceClock.elapsed,
      ),
    };
    var graceExpired = false;
    var validReplies = 0;
    var unresolvedSends = relayIds.length;
    final window = Completer<void>();
    Timer? grace;
    void finish() {
      if (!window.isCompleted) window.complete();
    }

    void finishIfSettled() {
      if (window.isCompleted) return;
      final awaitingProtected = protectedRelays.any(
        (relay) => !answered.contains(relay),
      );
      if (unresolvedSends == 0 && asked.every(answered.contains)) {
        finish();
      } else if (validReplies > 0 &&
          (aggregated.isNotEmpty || unresolvedSends == 0) &&
          submitted.every(answered.contains) &&
          !awaitingProtected) {
        // Keep listening for relays that accepted the request. Give relays
        // cut short by an earlier poll one full window on the next pass.
        grace ??= Timer(_stragglerGrace, () {
          graceExpired = true;
          finish();
        });
      } else {
        grace?.cancel();
        grace = null;
      }
    }

    final sub = _fetchApp.messages().listen(
      (message) {
        final from = NodeId(message.srcNodeId).hex;
        if (window.isCompleted ||
            message.provenance != veil.SenderProvenance.signed ||
            !asked.contains(from) ||
            answered.contains(from)) {
          return;
        }
        try {
          final blobs = decodeMailboxFetchResp(message.data);
          answered.add(from);
          validReplies++;
          for (final blob in blobs) {
            if (seen.add(mailboxVariantKey(blob.contentId, blob.blob))) {
              aggregated.add(blob);
              if (blob.blob.isEmpty) {
                announcedBy[NodeId(blob.contentId).hex] = from;
              }
            }
          }
        } on FormatException catch (error) {
          lastErr = error;
          devLog(
            () =>
                'xVeil[drain]: malformed fetch reply from relay ${NodeId(message.srcNodeId).short}',
          );
        }
        finishIfSettled();
      },
      onError: (Object error) {
        lastErr = error;
        finish();
      },
      onDone: finish,
    );
    final deadline = Timer(remaining, finish);
    Future<void> ask(Uint8List relayId) async {
      final relay = NodeId(relayId);
      final key = relay.hex;
      final acquired = !_fetchSubmissions.containsKey(key);
      try {
        if (!acquired) return;
        _fetchSubmissions[key] = false;
        Uint8List? kem = kemByRelay[key];
        if (kem == null) {
          try {
            kem = await _relayKeyCache?.get(relay).timeout(_fetchTimeout);
          } catch (_) {
            // A cache miss can still use the self-resolving path.
          }
        }
        if (window.isCompleted || !active()) return;
        asked.add(key);
        _fetchSubmissions[key] = true;
        if (kem != null && kem.length == 32) {
          await _fetchApp.sendAnonymousAuthenticatedDirectWithReply(
            dstNodeId: relayId,
            dstX25519Pk: kem,
            dstAppId: kMailboxAppId,
            dstEndpointId: kMailboxFetchEndpointId,
            replyEndpointId: _replyEndpointId,
            data: requestBody,
          );
        } else {
          await _fetchApp.sendAnonymousAuthenticatedWithReply(
            dstNodeId: relayId,
            dstAppId: kMailboxAppId,
            dstEndpointId: kMailboxFetchEndpointId,
            replyEndpointId: _replyEndpointId,
            data: requestBody,
          );
        }
        submitted.add(key);
      } catch (error) {
        if (!window.isCompleted) {
          if (!carried.contains(key)) {
            asked.remove(key);
            protectedRelays.remove(key);
          }
          lastErr = error;
        }
      } finally {
        if (acquired) _fetchSubmissions.remove(key);
        unresolvedSends--;
        finishIfSettled();
      }
    }

    if (cancelled != null) unawaited(cancelled.then((_) => finish()));
    try {
      for (final relayId in relayIds) {
        unawaited(ask(relayId));
      }
      await window.future;
    } finally {
      deadline.cancel();
      grace?.cancel();
      await sub.cancel();
    }
    _fetchStragglers.removeWhere(
      (relay, expires) =>
          relayHex.contains(relay) || expires <= _sliceClock.elapsed,
    );
    if (graceExpired) {
      final expires = _sliceClock.elapsed + _fetchTimeout + _sliceTimeout;
      for (final relay in asked.difference(answered)) {
        _fetchStragglers[relay] = expires;
      }
    }
    if (!active()) return;
    if (validReplies == 0) {
      throw MailboxDrainUnreachable(relayIds.length, lastErr);
    }
    final outcome = '$validReplies/${relayIds.length}';
    if (validReplies < relayIds.length && outcome != _lastReplyOutcome) {
      devLog(
        () => 'xVeil[drain]: reply window closed with $outcome valid replies',
      );
      _lastReplyOutcome = outcome;
    } else if (validReplies == relayIds.length) {
      _lastReplyOutcome = null;
    }
    final inline = aggregated.where((blob) => blob.blob.isNotEmpty).toList();
    if (inline.isNotEmpty) {
      yield MailboxFetchBatch(
        inline,
        pendingAnnouncedIds: announcedBy.keys.toSet(),
      );
    }

    final collect = announcedToCollect(
      [
        for (final blob in aggregated)
          if (blob.blob.isEmpty) blob.contentId,
      ],
      neverCollect: {...neverCollect, ..._sliceRetryAt.keys},
      budget: _maxAnnouncedPerFetch,
    );
    for (final blob in aggregated) {
      if (!active()) return;
      if (blob.blob.isNotEmpty) continue;
      final id = NodeId(blob.contentId).hex;
      if (!collect.contains(id)) continue;
      final why = <String>[];
      final Uint8List? bytes;
      try {
        bytes = await _collectAnnounced(
          contentId: blob.contentId,
          relayIds: relayIds,
          kemByRelay: kemByRelay,
          announcer: announcedBy[id],
          why: why,
          shouldContinue: active,
          cancelled: cancelled,
          onSliceCollection: onSliceCollection,
        );
      } finally {
        onSliceCollection?.call(null);
      }
      if (!active()) return;
      if (bytes == null) {
        if (_sliceRetryAt.length >= _maxDeferredSlices) {
          _sliceRetryAt.remove(_sliceRetryAt.keys.first);
        }
        _sliceRetryAt[id] = _sliceClock.elapsed + _sliceRetryDelay;
        devLog(
          () => 'xVeil[drain]: announced blob not collected: ${why.join("; ")}',
        );
        continue;
      }
      yield MailboxFetchBatch([
        StoredMailboxBlob(
          senderId: blob.senderId,
          contentId: blob.contentId,
          blob: bytes,
        ),
      ]);
    }
  }

  /// Collect one ANNOUNCED blob: ask a relay for window after window until we
  /// hold the length it stated.
  ///
  /// Each request is its own onion round trip with its own one-time reply path,
  /// so nothing has to be reused and a lost round only costs a retry. Returns
  /// null when the walk does not complete — a relay that predates the endpoint
  /// (nothing bound there, the deliver dropped), one that no longer holds the
  /// blob, or a pass that ran out of rounds. Null means "not this time", never
  /// "nothing was there": the caller leaves the blob unacked so the next drain
  /// asks again.
  ///
  /// Relays are tried in turn because the deposit fans out to several replicas
  /// and any one of them may have aged its copy out.
  /// [why] collects one sentence per relay tried when the walk does not
  /// assemble — see the caller, which prints them.
  ///
  /// EIGHT DIFFERENT THINGS USED TO BE ONE BARE `break`, and the caller said
  /// the same sentence for all of them: "announced blob X not collected this
  /// pass". A relay that never answered, one that says it holds nothing, one
  /// that changed its stated length mid-walk and one that ran out of rounds
  /// are answered by four different things and looked identical.
  ///
  /// Measured cost on the stand (2026-09-20): the ACCEPT of a contact request
  /// was announced at 15:17:54, not collected, and finally assembled at
  /// 15:31:15 — thirteen minutes in which the relationship was stranded, and
  /// the only line about it named no relay and no cause. The node's own
  /// `mailbox_seal` learned this lesson already (`CertUnresolved`); this is
  /// the drain's copy of it.
  /// Which of the announced [contentIds] this pass will actually walk.
  ///
  /// Two rules, and each was a measured failure:
  ///
  ///  * one this device already knows it cannot open is never walked. The
  ///    relay's skip hint is capped by the request body, so everything past
  ///    that cap was announced again and collected again on every pass — 626
  ///    collections of 464 blobs on the stand, one of them 66 times in an
  ///    hour.
  ///  * and at most [budget] of the rest, because a pass in flight holds the
  ///    next poll even after the inline messages have been delivered.
  ///
  /// Order is preserved, so the oldest announced blob is the one that gets the
  /// budget — the relay serves oldest-first and that is the one holding up the
  /// queue.
  @visibleForTesting
  static Set<String> announcedToCollect(
    List<Uint8List> contentIds, {
    required Set<String> neverCollect,
    required int budget,
  }) {
    final out = <String>{};
    for (final cid in contentIds) {
      if (out.length >= budget) break;
      final hex = NodeId(cid).hex;
      if (neverCollect.contains(hex)) continue;
      out.add(hex);
    }
    return out;
  }

  /// Limit slice work per fetch so a large backlog does not occupy the drain
  /// indefinitely. Inline blobs are emitted before this part of the pass.
  ///
  /// RAISING IT DOES NOT HELP, and that is measured rather than assumed. On
  /// the device-sync path every row is an announced blob — a blob carries one
  /// ML-KEM envelope PER RECIPIENT DEVICE, so a delta carrying one event of a
  /// few dozen bytes weighs about 9.9 KB, above the 5632-byte reply budget.
  /// Two devices on a cleaned stand (2026-09-21) put a mirror 169 s behind its
  /// message. Raised to 16 with an 8-second deadline on the collecting phase,
  /// the same measurement gave 191 s: no improvement, the deadline reached on
  /// every pass, and the announced count unchanged around 70.
  ///
  /// So the queue is not what this number governs, and the real lever is
  /// elsewhere — FEWER blobs, by batching several events into one delta,
  /// rather than a faster walk through one blob per event.
  static const int _maxAnnouncedPerFetch = 2;

  /// What this build actually ships, for a guard to hold to the measurement.
  /// A constant defended only by the comment above it is a constant nobody
  /// notices changing.
  @visibleForTesting
  static int get announcedBudgetPerPass => _maxAnnouncedPerFetch;

  Future<Uint8List?> _collectAnnounced({
    required Uint8List contentId,
    required List<Uint8List> relayIds,
    required Map<String, Uint8List> kemByRelay,
    String? announcer,
    List<String>? why,
    required bool Function() shouldContinue,
    Future<void>? cancelled,
    void Function(NodeId?)? onSliceCollection,
  }) async {
    for (final relayId in announcerFirst(relayIds, announcer)) {
      if (!shouldContinue()) return null;
      final relay = NodeId(relayId);
      onSliceCollection?.call(relay);
      void stopped(String reason) => why?.add('${relay.short} $reason');
      Uint8List? kem = kemByRelay[relay.hex];
      if (kem == null || kem.length != 32) {
        try {
          final reading = _relayKeyCache?.get(relay);
          if (reading != null) {
            kem = await Future.any([
              reading,
              if (cancelled != null) cancelled.then((_) => null),
            ]).timeout(_sliceTimeout);
          }
        } catch (_) {
          kem = null;
        }
      }
      final out = BytesBuilder(copy: false);
      var offset = 0;
      int? total;
      var rounds = 0;
      var ok = false;
      while (rounds < _maxSliceRounds && shouldContinue()) {
        rounds++;
        final slice = await _requestSlice(
          relayId: relayId,
          relayKemPk: kem != null && kem.length == 32 ? kem : null,
          contentId: contentId,
          offset: offset,
          cancelled: cancelled,
        );
        // No answer at all: this relay cannot serve it (or is older than the
        // endpoint). Move to the next replica rather than spending the pass.
        if (slice == null) {
          stopped('did not answer at offset $offset');
          break;
        }
        // A stated length of zero is the relay saying it holds nothing. Also
        // the answer for a blob acked from another device — stop, do not retry.
        if (slice.totalLen == 0) {
          stopped('holds nothing under this id');
          break;
        }
        if (slice.totalLen > kMailboxBlobMaxBytes) {
          stopped(
            'states ${slice.totalLen}B, past the $kMailboxBlobMaxBytes cap',
          );
          break;
        }
        total ??= slice.totalLen;
        // A relay that changes its story mid-walk is one we cannot assemble
        // from; the bytes would be a mixture of two blobs.
        if (slice.totalLen != total) {
          stopped(
            'changed its length mid-walk ($total then ${slice.totalLen})',
          );
          break;
        }
        if (slice.offset != offset) {
          stopped('answered offset ${slice.offset}, asked $offset');
          break;
        }
        if (slice.bytes.isEmpty) {
          stopped('sent an empty window at $offset of $total');
          break;
        }
        out.add(slice.bytes);
        offset += slice.bytes.length;
        if (offset >= total) {
          ok = true;
          break;
        }
        if (rounds >= _maxSliceRounds) {
          stopped('ran out of rounds at $offset of $total');
        }
      }
      if (!ok || total == null) continue;
      final bytes = out.toBytes();
      if (bytes.length != total) {
        stopped('assembled ${bytes.length}B of the $total it stated');
        continue;
      }
      devLog(
        () =>
            'xVeil[drain]: collected announced blob '
            '${NodeId(contentId).short} — ${bytes.length}B in $rounds slice(s) '
            'from ${relay.short}',
      );
      return bytes;
    }
    return null;
  }

  /// One slice round trip. Correlated by (content_id, offset) carried in the
  /// answer itself, because replies share one endpoint and a straggler from an
  /// earlier round would otherwise be read as this round's answer.
  Future<MailboxSlice?> _requestSlice({
    required Uint8List relayId,
    required Uint8List? relayKemPk,
    required Uint8List contentId,
    required int offset,
    Future<void>? cancelled,
  }) async {
    final want = Completer<MailboxSlice?>();
    final sub = _fetchApp.messages().listen(
      (m) {
        if (want.isCompleted) return;
        // FROM THE RELAY THIS SLICE WAS ASKED OF, and signed.
        //
        // The FETCH listener a few hundred lines up checks both; this one
        // checked neither. Every retry reuses the same reply endpoint and the
        // same content id, and cancelling a subscription does not recall an
        // answer already in flight — so a straggler from a relay asked EARLIER
        // satisfied the listener waiting on a LATER one, and its bytes went into
        // the body being assembled. No forged identity is needed for that; the
        // reply-block TTL is five minutes (report27 X35).
        if (m.provenance != veil.SenderProvenance.signed) return;
        if (NodeId(m.srcNodeId) != NodeId(relayId)) return;
        final MailboxSlice slice;
        try {
          slice = decodeMailboxSliceResp(m.data);
        } on FormatException {
          return; // not a slice reply (a straggler FETCH answer, say)
        }
        if (slice.offset != offset) return;
        for (var i = 0; i < 32; i++) {
          if (slice.contentId[i] != contentId[i]) return;
        }
        want.complete(slice);
      },
      onError: (Object _) {
        if (!want.isCompleted) want.complete(null);
      },
      onDone: () {
        if (!want.isCompleted) want.complete(null);
      },
    );
    try {
      final req = encodeMailboxSliceReq(contentId, offset);
      final send = relayKemPk != null
          ? _fetchApp.sendAnonymousAuthenticatedDirectWithReply(
              dstNodeId: relayId,
              dstX25519Pk: relayKemPk,
              dstAppId: kMailboxAppId,
              dstEndpointId: kMailboxSliceEndpointId,
              replyEndpointId: _replyEndpointId,
              data: req,
            )
          : _fetchApp.sendAnonymousAuthenticatedWithReply(
              dstNodeId: relayId,
              dstAppId: kMailboxAppId,
              dstEndpointId: kMailboxSliceEndpointId,
              replyEndpointId: _replyEndpointId,
              data: req,
            );
      return await Future.any<MailboxSlice?>([
        want.future,
        send.then((_) => want.future),
        if (cancelled != null) cancelled.then((_) => null),
      ]).timeout(_sliceTimeout, onTimeout: () => null);
    } catch (e) {
      devLog(() => 'xVeil[drain]: slice request failed: $e');
      return null;
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<void> ack({
    required NodeId me,
    required Uint8List contentId,
    required Uint8List authCookie,
    List<NodeId> knownRelays = const [],
  }) async {
    // Authenticated fire-and-forget ACK to every relay this drain fetched from
    // (a deposit fans out to several replicas — each holds its own copy). The
    // relay verifies the sender identity exactly like FETCH (the verified
    // src_node_id IS the receiver whose blob is dropped), so no cookie. A relay
    // predating the ack endpoint silently drops the deliver — the blob then
    // just ages out via its 7-day TTL as before; the receiver-side dedup /
    // poisoned-blob quarantine keeps the drain correct either way.
    if (contentId.length != 32) return;
    final content = NodeId(contentId);
    Future<void> sendAck(NodeId relay) async {
      final key = (relay, content);
      if (!_ackSubmissions.add(key)) return;
      var current = true;
      Future<void> submit() async {
        Uint8List? relayKemPk;
        try {
          relayKemPk = await _relayKeyCache?.get(relay);
        } catch (_) {}
        if (!current) return;
        if (relayKemPk != null && relayKemPk.length == 32) {
          // KEM-key-given (the same routing that makes FETCH reliable), with
          // replyEndpointId 0 = NO reply block. The ack handler never answers,
          // so the one-time reply circuit this used to build per relay carried
          // nothing back — and a drain round paid for three of them on top of
          // the three it needs for FETCH.
          await _fetchApp.sendAnonymousAuthenticatedDirectWithReply(
            dstNodeId: relay.bytes,
            dstX25519Pk: relayKemPk,
            dstAppId: kMailboxAppId,
            dstEndpointId: kMailboxAckEndpointId,
            replyEndpointId: kNoReplyEndpointId,
            data: contentId,
          );
        } else {
          await _fetchApp.sendAnonymousAuthenticated(
            dstNodeId: relay.bytes,
            dstAppId: kMailboxAppId,
            dstEndpointId: kMailboxAckEndpointId,
            data: contentId,
          );
        }
      }

      try {
        await submit().timeout(_fetchTimeout);
      } catch (e) {
        // Best-effort: a lost ack only delays the drop to the blob's TTL.
        devLog(
          () => 'xVeil[drain]: ack to ${relay.short} failed (non-fatal): $e',
        );
      } finally {
        current = false;
        _ackSubmissions.remove(key);
      }
    }

    await Future.wait<void>([
      for (final relay in knownRelays.toSet()) sendAck(relay),
    ]);
  }
}
