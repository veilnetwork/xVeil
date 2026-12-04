import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/ids.dart';
import '../core/log.dart';
import '../data/transport/veil_mailbox.dart';
import 'package:meta/meta.dart' show visibleForTesting;

/// A message recovered by [MailboxOrchestrator.drain]: the verified sender +
/// routing target + plaintext, plus the content id for storage-side dedup.
class DrainedMessage {
  const DrainedMessage({
    required this.sender,
    required this.contentId,
    required this.appId,
    required this.endpointId,
    required this.data,
  });

  /// Verified sender — recovered from the blob's sidecar and confirmed by the
  /// auth-deliver signature inside `open` (NOT the relay-supplied wire hint).
  /// Safe to attribute the message to this identity.
  final NodeId sender;

  /// Content id (= message uuid) of the delivered blob.
  final Uint8List contentId;

  /// Verified destination app id.
  final Uint8List appId;

  /// Verified destination endpoint id.
  final int endpointId;

  /// Verified plaintext.
  final Uint8List data;
}

/// Durable quarantine for mailbox blobs whose `open` failed PERMANENTLY
/// (AEAD/signature mismatch — e.g. sealed against a stale identity by an old
/// build). Decryption is deterministic, so such a blob will NEVER open; without
/// this registry the drain re-fetched + re-failed the same blob every tick for
/// the blob's whole 7-day relay TTL, and — because it looked like fresh mail —
/// kept the drain cadence at its fastest the entire time.
///
/// Persisted as one JSON list of cid-hex, FIFO-capped so a flood of junk
/// deposits cannot grow the container without bound.
///
/// IN A FILE, NOT A SETTINGS VALUE. The container refuses a settings value over
/// 2048 bytes, which is 30 hex ids with their quotes and commas — and a cap of
/// 30 is far below what one session meets. Measured on the stand (2026-09-21):
/// a device learned 272 unopenable ids in an afternoon and could carry 30 of
/// them across a restart, so it re-collected and re-failed the rest on every
/// launch, at seconds of network apiece. A file has no such ceiling, so the cap
/// is now about bounding a junk producer rather than about what one row holds.
class PoisonedBlobRegistry {
  /// The two `ignore`s below are the same constraint `mailbox_service.dart`
  /// carries at file scope: a named parameter cannot start with an underscore,
  /// so a private field cannot take an initializing formal and the analyzer's
  /// suggestion does not compile.
  PoisonedBlobRegistry({
    required Future<String?> Function(String key) getSetting,
    required Future<void> Function(String key, String value) putSetting,
    Future<Uint8List?> Function(String fileId)? loadFile,
    Future<void> Function(String fileId, Uint8List bytes)? storeFile,
  }) : _get = getSetting,
       _put = putSetting,
       // ignore: prefer_initializing_formals
       _loadFile = loadFile,
       // ignore: prefer_initializing_formals
       _storeFile = storeFile;

  static const String _key = 'mailbox.poisoned.v1';

  /// Where the list lives now. The settings key above is still READ once, so a
  /// device that has one carries its 30 forward instead of starting over.
  static const String _fileKey = 'mailbox.poisoned.v2';

  /// FIFO cap, now chosen by what is sane rather than by what one settings row
  /// holds: a junk producer still cannot grow this without bound, and an
  /// ordinary device will never reach it. At 64 hex per entry this is ~128 KB
  /// in a file the container already knows how to hold.
  static const int _cap = 2048;

  /// The cap that applied while the list lived in a settings value. Kept so
  /// the fallback path — a build with no file storage wired — writes something
  /// the container will still accept rather than throwing on every flush.
  static const int _settingsCap = 30;

  final Future<String?> Function(String) _get;
  final Future<void> Function(String, String) _put;
  final Future<Uint8List?> Function(String)? _loadFile;
  final Future<void> Function(String, Uint8List)? _storeFile;
  List<String>? _cache; // cid hex, FIFO order (oldest first)

  static List<String> _decode(String raw) {
    final out = <String>[];
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      for (final e in decoded) {
        if (e is String) out.add(e);
      }
    }
    return out;
  }

  Future<List<String>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    var out = <String>[];
    try {
      final file = _loadFile;
      final bytes = file == null ? null : await file(_fileKey);
      if (bytes != null && bytes.isNotEmpty) {
        out = _decode(utf8.decode(bytes));
      } else {
        // FIRST RUN AFTER THE MOVE, or a build with no file storage: the old
        // settings row is still the truth, and dropping it would make the very
        // restart this registry exists for pay for its 30 ids again.
        final raw = await _get(_key);
        if (raw != null && raw.isNotEmpty) out = _decode(raw);
      }
    } catch (_) {
      // Unreadable registry → start empty (failed opens re-quarantine).
    }
    return _cache = out;
  }

  Future<bool> contains(Uint8List contentId) async =>
      (await _load()).contains(_hex(contentId));

  /// Quarantined since the last [flush]. The registry is FIFO-capped, so a
  /// drain that meets ten junk blobs used to pay ten container commits for a
  /// list that ends up the same size either way — and every commit lands in
  /// the deniable container, which is the expensive kind of write. The
  /// entries are visible to [contains] the moment they are added; only the
  /// persistence waits for the end of the pass.
  bool _dirty = false;

  Future<void> add(Uint8List contentId) async {
    final list = await _load();
    final hex = _hex(contentId);
    if (list.contains(hex)) return;
    list.add(hex);
    while (list.length > _cap) {
      list.removeAt(0);
    }
    _dirty = true;
  }

  /// Persist what this pass quarantined, once.
  ///
  /// A crash before this costs nothing but a re-open of blobs that will fail
  /// again — the in-RAM set already shields the rest of the session, and the
  /// point of persisting at all is to stop a RESTART from re-paying the
  /// cert-resolve timeout per junk blob.
  Future<void> flush() async {
    if (!_dirty) return;
    try {
      final list = await _load();
      final file = _storeFile;
      if (file != null) {
        await file(_fileKey, Uint8List.fromList(utf8.encode(jsonEncode(list))));
      } else {
        // No file storage wired: keep the OLD behaviour exactly, including its
        // ceiling, rather than handing the container a value it refuses.
        final tail = list.length <= _settingsCap
            ? list
            : list.sublist(list.length - _settingsCap);
        await _put(_key, jsonEncode(tail));
      }
      // Cleared only once it LANDED. Clearing first meant a single failed
      // write cost every later flush in the session too: nothing was dirty
      // any more, so nothing was written (report27 X36).
      _dirty = false;
    } catch (_) {
      // Best-effort: the in-RAM cache still shields this session, and the
      // next flush tries again.
    }
  }

  /// Everything quarantined, as the relay must be told to skip it.
  ///
  /// The in-RAM tier alone used to fill the skip hint, and it is empty after a
  /// relaunch — so the first drain of every session let the relay serve a blob
  /// that provably will not open, and the branch that met it acked the id away
  /// (report27 X35, the half the first pass left). Told about it, the relay
  /// keeps its copies and serves the next blob instead.
  Future<List<String>> quarantinedCids() async =>
      List<String>.unmodifiable(await _load());

  static String _hex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }
}

/// Where one drain's wall-clock went. Passed down rather than kept on the
/// orchestrator so two passes can never mix their numbers.
class _DrainCost {
  int fetchMs = 0;
  int openMs = 0;
  int ackWaitMs = 0;
  int settleMs = 0;
  int rounds = 0;
  int settles = 0;
  int opens = 0;
  int acks = 0;
}

/// Offline-delivery orchestration: seal a message for an offline peer and stash
/// it at a relay, and on reconnect drain our mailbox (fetch → open → dedup →
/// ack), returning the recovered messages for the caller to store + signal.
///
/// LIVE. Constructed in production by `VeilFlutterTransport` (see
/// `lib/data/transport/veil_flutter_transport.dart`, `orchestrator:
/// MailboxOrchestrator(crypto, relay, poisoned: poisonedBlobs)`), which owns it
/// for the lifetime of the transport and drives both triggers: un-acked + peer
/// offline → [stash], node-connect → [drain].
///
/// This doc used to say "DORMANT: nothing invokes this yet", written when the
/// state machine was built and tested ([LoopbackMailboxCrypto] +
/// [InMemoryMailboxRelay]) ahead of the relay infrastructure. It stayed after
/// the transport started constructing it, which is worse than no comment: this
/// is the offline-delivery path, and a reader auditing it had a note at the top
/// telling them it was dead code.
class MailboxOrchestrator {
  // Named public API keeps `poisoned`; a private initializing formal would
  // expose `_poisoned` to callers, which Dart forbids across libraries.
  MailboxOrchestrator(
    this._crypto,
    this._relay, {
    PoisonedBlobRegistry? poisoned,
  })
    // ignore: prefer_initializing_formals
    : _poisoned = poisoned;

  final VeilMailboxCrypto _crypto;
  final VeilMailboxRelay _relay;
  final PoisonedBlobRegistry? _poisoned;

  /// cids whose open failed THIS session (in-RAM tier of the quarantine).
  ///
  /// The durable registry behind it is written on the FIRST permanent failure
  /// now. It used to wait for a second sighting, on the reasoning that an ack
  /// had probably removed the blob already and a one-shot junk deposit should
  /// cost no container write; nothing acks a failed open any more (report27
  /// X35), so every such blob is re-served until its relay TTL and the durable
  /// entry is what a relaunch needs. The cost is bounded by the flush being
  /// once per drain rather than once per blob, and by the registry's own FIFO
  /// cap — a live producer of fresh junk still cannot grow the container one
  /// commit per blob.
  /// Bounded for the same reason [_transientOpenFails] is: this is keyed by
  /// content id, and a producer of unique junk can otherwise grow it for the
  /// whole session. The durable registry behind it is FIFO-capped at 64, so
  /// nothing is lost that the restart path did not already have to rebuild.
  final Set<String> _openFailedOnce = {};
  static const _openFailedOnceMax = 512;

  /// Per-cid count of TRANSIENT open failures — the node's IPC did not answer
  /// ("timeout waiting for mailbox_open reply"), or the sender's identity
  /// document could not be resolved right now (`PeerUnresolved`). Neither
  /// says anything about the blob: the first is a busy node, the second a
  /// DHT that has not answered yet. Such a blob is retried on later drains
  /// WITHOUT acking, so the relay keeps its copy; only after
  /// [_transientOpenCap] consecutive failures is it treated as permanently
  /// poisoned. In-RAM only (a restart retries from zero — correct for a
  /// transient). Bounded so junk cannot grow it.
  final Map<String, int> _transientOpenFails = {};
  static const _transientOpenCap = 6;
  static const _transientOpenFailsMax = 512;

  /// cids this session has stopped OPENING on transient grounds.
  ///
  /// Reaching [_transientOpenCap] used to fall through to the permanent path,
  /// which quarantines durably and ACKS — and the ack drops the relay's only
  /// copy. Nothing in a timeout or a `PeerUnresolved` says the blob is bad, so
  /// six drains during a DHT outage destroyed a message that would have opened
  /// fine afterwards. The cap exists to stop PAYING for the blob (a failed open
  /// costs the full cert-resolve timeout, ~20 s observed live), not to justify
  /// destroying it.
  ///
  /// So the cap now stops the work and nothing else: the blob is skipped
  /// without an open and without an ack, the relay keeps its copy until its own
  /// TTL. Durable quarantine stays for blobs that failed open PERMANENTLY,
  /// where retrying is provably useless.
  ///
  /// A DEADLINE rather than a verdict. It used to be a plain set, so a blob
  /// that hit the cap was skipped for the rest of the session and only a
  /// RESTART would look at it again — for a cause that says nothing about the
  /// blob and usually clears in minutes (a cold routing table, a node still
  /// starting, a resolve racing our own registration). Worse, an unacked blob
  /// is re-served on every fetch and the relay fills its reply oldest-first, so
  /// a large enough one sits at the head of every batch: what stalls is not
  /// only that message but everything queued behind it (report14 X14-M4).
  ///
  /// Backing off instead costs one open attempt per blob per
  /// [_transientGiveUpCooldown] and gets the message — and the tail behind it —
  /// as soon as the network is back, without waiting for the app to restart.
  final Map<String, DateTime> _transientGaveUpUntil = {};
  static const _transientGaveUpMax = 512;

  /// cids this device REFUSED (opened fine, and the app declined to take the
  /// message on grounds local to this device). Deliberately in RAM and
  /// deliberately short: see [_deferRefused]. Bounded like its neighbours so a
  /// producer of unique blobs cannot grow it for the whole session.
  final Map<String, DateTime> _refusedUntil = {};
  static const _refusedMax = 512;

  /// Long enough that a refused blob is not re-fetched on every tick of the hot
  /// cadence, short enough that the consent it is waiting for — a contact
  /// accepted here, or a sibling's decision arriving over device sync — puts it
  /// back in reach within the same sitting rather than at the next restart.
  static const _refusedCooldown = Duration(minutes: 2);

  /// Content ids currently inside their back-off, as the relay wants them.
  ///
  /// Bounded by what the wire accepts — a relay truncates past its own cap, so
  /// sending more is only waste — and by the fact that the map itself is
  /// bounded. Oldest deadlines first: those are the ones most likely to still
  /// be in the way when the next fetch lands.
  Future<List<Uint8List>> _setAsideContentIds() async {
    final now = this.now();
    final live =
        _transientGaveUpUntil.entries
            .where((e) => now.isBefore(e.value))
            .toList()
          ..sort((a, b) => a.value.compareTo(b.value));
    final taken = <String>{};
    final out = <Uint8List>[];
    void offer(String hex) {
      if (out.length >= _maxSkipPerFetch) return;
      if (!taken.add(hex)) return; // an id earns one slot, not three
      out.add(_unhex(hex));
    }

    for (final e in live) {
      offer(e.key);
    }
    // AND THE ONES THIS DEVICE REFUSED, while their back-off lasts. Same
    // reasoning, different cause: the blob is fine, we are the problem, and
    // leaving it at the head of the relay's oldest-first reply would block
    // every message behind it. Expired entries are dropped rather than sent —
    // the hint is capped, and a deadline that has passed must not spend a slot
    // that a live one needs.
    final refusedLive =
        _refusedUntil.entries.where((e) => now.isBefore(e.value)).toList()
          ..sort((a, b) => a.value.compareTo(b.value));
    _refusedUntil.removeWhere((_, until) => !now.isBefore(until));
    for (final e in refusedLive) {
      offer(e.key);
    }
    // AND THE ONES THAT WILL NEVER OPEN.
    //
    // These used to be acked away, and the ack is what kept the queue moving:
    // the relay serves oldest-first inside a reply budget, so an id left at the
    // head is in every batch and everything behind it is never reached. The
    // ack had to go — it names a content id, so it deletes every replica under
    // that id including an honest copy nothing looked at (report27 X35) — and
    // the skip hint does the same job without destroying anything: the relay
    // keeps its copies and serves this device the NEXT blob instead.
    //
    // Newest first, because the head of the queue is what blocks it, and
    // bounded by the relay's own cap on the hint.
    for (final hex in _openFailedOnce.toList().reversed) {
      offer(hex);
    }
    // INCLUDING THE ONES THIS SESSION HAS NOT MET YET.
    //
    // [_openFailedOnce] is in RAM, so it is empty after a relaunch — and it
    // was the only thing feeding this hint. The durable registry is what
    // survives, and the relay was never told about it: every session's first
    // drain therefore had the relay serve a blob known not to open, met it in
    // the quarantine branch below, and acked the id away — which takes every
    // replica under that id, the honest copy included. That is the deletion
    // X35 removed, one restart later. The relay is told now.
    for (final hex
        in (await _poisoned?.quarantinedCids() ?? const <String>[])) {
      offer(hex);
    }
    return out;
  }

  /// Mirrors the relay's own cap on the hint.
  static const _maxSkipPerFetch = 64;

  /// Every content id this device already knows it cannot open, as hex.
  ///
  /// Uncapped on purpose: this governs LOCAL work, not the request body, and
  /// the whole point is that the capped hint leaves the rest to be collected
  /// again and again. Permanent quarantine only — a blob inside a TRANSIENT
  /// back-off is one we expect to open later, and refusing to collect it would
  /// turn a delay into a refusal.
  Future<Set<String>> _neverCollectContentIds() async => {
    ..._openFailedOnce,
    ...(await _poisoned?.quarantinedCids() ?? const <String>[]),
  };

  static Uint8List _unhex(String hex) => Uint8List.fromList([
    for (var i = 0; i + 1 < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);

  /// How long a blob that hit the cap is left alone before it is worth another
  /// try. Long against the ~20 s a failed open costs, short against the relay's
  /// seven-day TTL.
  static const _transientGiveUpCooldown = Duration(minutes: 10);

  /// The clock the cooldown is measured on. Injectable so a test does not have
  /// to wait ten minutes to prove the retry happens.
  @visibleForTesting
  DateTime Function() now = DateTime.now;

  /// Seal [data] for offline [recipient]'s ([appId], [endpointId]) and deposit
  /// it at the relay under [contentId] (the message uuid, so the recipient can
  /// dedup against a later live delivery of the same message).
  Future<void> stash({
    required NodeId me,
    required NodeId recipient,
    required Uint8List appId,
    required int endpointId,
    required Uint8List data,
    required Uint8List contentId,
  }) async {
    final blob = await _crypto.seal(
      recipient: recipient,
      appId: appId,
      endpointId: endpointId,
      data: data,
    );
    await _relay.put(
      receiver: recipient,
      contentId: contentId,
      sender: me,
      blob: blob,
    );
  }

  /// Cap on ack-then-refetch rounds within ONE drain (see [drain]). 16 rounds
  /// x ~4 KB/blob clears a decent backlog per drain while bounding the onion
  /// round-trips; the rest continues next tick.
  static const int _maxDrainRounds = 16;

  /// When a fetch re-serves only blobs already handled THIS drain (their ack
  /// removal is still in flight), wait this long before re-fetching so the
  /// relay has a chance to apply the removal and serve the NEXT oldest blob.
  /// The ack is an onion send: the relay applies the removal ~one round-trip
  /// AFTER we send it (~1-2 s observed on the prod relays), so the poll has to
  /// span that — a sub-second budget exited before the removal landed, which
  /// bounced the backlog to the next (3 s-interval) tick, the ~1-blob-per-tick
  /// recovery. 700 ms × the retry cap below ≈ 4 s covers the observed window.
  static const Duration _ackSettleDelay = Duration(milliseconds: 700);

  /// Bound on consecutive ack-settle waits before giving up the drain — so a
  /// relay that never removes (e.g. a pre-ack-endpoint build) cannot spin the
  /// loop. ~4 s total (× [_ackSettleDelay]) covers a prod relay's ack-removal
  /// latency so the whole backlog clears in ONE drain; a relay that still
  /// re-serves after that drops the remainder to the next tick (bounded, no
  /// spin). Only spent while actively draining — an empty relay breaks first.
  static const int _maxAckSettleRetries = 6;

  /// Fetch our pending blobs, open + verify each, skip (but still ack) ones we
  /// [alreadyHave] (dedup against live delivery), and return the newly-recovered
  /// messages. Every blob we RESOLVE is acked so the relay can drop it; a blob
  /// that fails to open + verify is quarantined and named in the skip hint
  /// instead, never acked — an ack names a content id, so it would take every
  /// replica under that id with it (report27 X35). That keeps one corrupt or
  /// forged blob from wedging the inbox without destroying the copy beside it.
  ///
  /// Drains until EMPTY (bounded): the relay's FETCH reply must fit one signed
  /// AuthDeliver (~6 KB), so a backlog is served roughly ONE ~4 KB blob per
  /// fetch — the protocol's documented contract is "the receiver re-fetches
  /// after acking to drain more", which this loop implements. Without it a
  /// receiver returning from days offline got its queued mail at one message
  /// per drain TICK, and an old junk-blob backlog surfaced one "fresh"
  /// undecryptable cid per drain, forever — indistinguishable from a live
  /// junk producer. A round that re-serves only already-handled blobs is an
  /// ack-in-flight window, not an empty relay: the loop waits [_ackSettleDelay]
  /// and re-fetches (bounded by [_maxAckSettleRetries]) so the whole backlog
  /// clears in ONE drain, instead of one blob per interval-delayed tick. It
  /// stops only when a fetch returns NOTHING (relays truly empty).
  Future<List<DrainedMessage>> drain({
    required NodeId me,
    required Uint8List authCookie,
    required int ourCertVersion,
    required Future<bool> Function(Uint8List contentId) alreadyHave,
    List<NodeId> knownRelays = const [],
    bool Function()? shouldContinue,
    Future<void>? cancelled,
    Future<void>? yieldAcknowledgements,
    void Function(NodeId?)? onSliceCollection,

    /// Invoked the moment a blob is opened and verified, BEFORE the loop goes
    /// looking for more. The returned list still carries everything, so a
    /// caller that only wants the batch can ignore this.
    ///
    /// Answers whether this device TOOK RESPONSIBILITY for the message. `false`
    /// means it was refused on grounds local to this device (see
    /// [InboundMessage.onDeclined]) — the blob is then left at the relay,
    /// unacked, because an ack takes every replica under that content id with
    /// it, including the ones our siblings have not fetched yet. A null
    /// [onMessage] reads as `true`: a caller that asks no question is not
    /// refusing anything.
    Future<bool> Function(DrainedMessage message)? onMessage,
  }) async {
    if (cancelled != null) {
      final original = shouldContinue;
      var stopped = false;
      unawaited(cancelled.then((_) => stopped = true));
      shouldContinue = () => !stopped && original?.call() != false;
    }
    final delivered = <DrainedMessage>[];
    final seenThisDrain = <String>{};
    // A relay's FETCH reply fits only ~1 blob (a ~4 KB blob overflows the
    // one-AuthDeliver budget), so a backlog drains one blob per round. The ACK
    // that removes a handled blob is a fire-and-forget onion send: for a short
    // window AFTER we ack, the relay STILL serves that same oldest blob, so the
    // next fetch returns only cids we've already handled this drain (`fresh`
    // empty) even though MORE blobs are queued behind it. Ending the drain there
    // deferred the rest of the backlog to the next (interval-delayed) tick — the
    // observed ~1-blob-per-7s recovery after churn. Distinguish the two cases:
    //   * `blobs` empty        → relays are truly drained; stop.
    //   * `blobs` non-empty but all-seen → ack removal hasn't landed yet; wait a
    //     beat for it and re-fetch so the NEXT oldest surfaces THIS drain.
    var ackSettleRetries = 0;
    // Where a drain's wall-clock actually goes. Without this the pass reports
    // one number ("in 9687ms") that could be any mix of fetches, settle waits
    // and open/ack work, and tuning it is guesswork — the split is what says
    // which of the three to touch.
    final cost = _DrainCost();
    final drainSw = Stopwatch()..start();
    final acknowledgements = <Future<void>>[];
    for (var round = 0; round < _maxDrainRounds; round++) {
      if (shouldContinue?.call() == false) break;
      cost.rounds++;
      final skip = await _setAsideContentIds();
      final neverCollect = await _neverCollectContentIds();
      final relay = _relay;
      final fetchSw = Stopwatch()..start();
      final batches = relay is BatchedMailboxFetch
          ? (relay as BatchedMailboxFetch).fetchBatches(
              me: me,
              knownRelays: knownRelays,
              skip: skip,
              neverCollect: neverCollect,
              shouldContinue: shouldContinue,
              cancelled: cancelled,
              onSliceCollection: onSliceCollection,
            )
          : Stream.fromFuture(
              relay
                  .fetch(
                    me: me,
                    authCookie: authCookie,
                    knownRelays: knownRelays,
                    skip: skip,
                    neverCollect: neverCollect,
                  )
                  .then(MailboxFetchBatch.new),
            );
      var gotBlobs = false;
      var gotFresh = false;
      await for (final batch in batches) {
        fetchSw.stop();
        if (shouldContinue?.call() == false) break;
        final blobs = batch.blobs;
        gotBlobs |= blobs.isNotEmpty;
        // Replicas may carry different bodies under one content id. Process
        // each distinct body and let verification decide which one to accept.
        final fresh = blobs
            .where(
              (blob) => seenThisDrain.add(
                mailboxVariantKey(blob.contentId, blob.blob),
              ),
            )
            .toList();
        if (fresh.isNotEmpty) {
          gotFresh = true;
          await _drainRound(
            fresh,
            me: me,
            authCookie: authCookie,
            ourCertVersion: ourCertVersion,
            alreadyHave: alreadyHave,
            knownRelays: knownRelays,
            delivered: delivered,
            shouldContinue: shouldContinue,
            onMessage: onMessage,
            cost: cost,
            acknowledgements: acknowledgements,
            pendingAnnouncedIds: batch.pendingAnnouncedIds,
          );
        }
        fetchSw.start();
      }
      cost.fetchMs += fetchSw.elapsedMilliseconds;
      if (shouldContinue?.call() == false || !gotBlobs) break;
      if (!gotFresh) {
        // Relays re-serving only blobs we've handled — their ack removal is
        // still in flight. Wait briefly and retry rather than deferring the
        // backlog to the next tick. Bounded so a relay that never removes
        // (pre-ack build) can't spin the loop: give up after a few settles.
        //
        // Unless there is no removal to wait for. The settle is for an ack WE
        // sent; a drain that acked nothing is looking at a blob it left on
        // purpose — one given up on transiently, which is not acked precisely
        // so the relay keeps it. Waiting cannot change that, and paying the
        // whole settle budget on every drain for it would put back, as latency,
        // the cost the cap exists to remove.
        if (acknowledgements.isEmpty) break;
        if (ackSettleRetries++ >= _maxAckSettleRetries) break;
        cost.settles++;
        final settleSw = Stopwatch()..start();
        await Future<void>.delayed(_ackSettleDelay);
        cost.settleMs += settleSw.elapsedMilliseconds;
        continue;
      }
      ackSettleRetries = 0;
    }
    // Let an ACK that is already accepted at one replica expose the next
    // record there. Join all admitted ACKs only after the fetch loop ends.
    final waitingForAcks = Stopwatch()..start();
    await Future.any<void>([
      Future.wait(acknowledgements).then<void>((_) {}),
      ?cancelled,
      ?yieldAcknowledgements,
    ]);
    cost.ackWaitMs += waitingForAcks.elapsedMilliseconds;
    // Only when something happened worth explaining: an idle single-round pass
    // is the steady state and its one number already says everything.
    // One container commit for whatever this pass quarantined, rather than
    // one per junk blob.
    await _poisoned?.flush();
    if (cost.rounds > 1 || delivered.isNotEmpty) {
      final total = drainSw.elapsedMilliseconds;
      final rest =
          total - cost.fetchMs - cost.settleMs - cost.openMs - cost.ackWaitMs;
      devLog(
        () =>
            'xVeil[drain]: rounds=${cost.rounds} settles=${cost.settles} '
            'fetch=${cost.fetchMs}ms settle=${cost.settleMs}ms '
            'open=${cost.openMs}ms/${cost.opens} ack_wait=${cost.ackWaitMs}ms/${cost.acks} '
            'rest=${rest}ms total=${total}ms recovered=${delivered.length}',
      );
    }
    return delivered;
  }

  Future<void> _drainRound(
    List<StoredMailboxBlob> blobs, {
    required NodeId me,
    required Uint8List authCookie,
    required int ourCertVersion,
    required Future<bool> Function(Uint8List contentId) alreadyHave,
    required List<NodeId> knownRelays,
    required List<DrainedMessage> delivered,
    bool Function()? shouldContinue,
    Future<bool> Function(DrainedMessage message)? onMessage,
    required _DrainCost cost,
    required List<Future<void>> acknowledgements,
    required Set<String> pendingAnnouncedIds,
  }) async {
    // How many blobs in THIS batch still carry each content id.
    //
    // A drain can now return several bodies under one id — the deposit fans
    // out to replicas, and one of those replicas may have answered with a
    // genuine id and substituted bytes. A body that will not open is evidence
    // about that body, not about the id: quarantining the id on the first
    // failure threw away every other copy, and because the quarantine is
    // durable it also skipped the honest blob when it arrived later (report22
    // XV-MBX1). So the id is only given up when nothing filed under it opened.
    final remainingForCid = <String, int>{};
    for (final b in blobs) {
      final cid = _cidHex(b.contentId);
      remainingForCid[cid] = (remainingForCid[cid] ?? 0) + 1;
    }
    // Publish accepted records in order, while ACKs can travel independently.
    void acknowledge(Uint8List contentId) {
      acknowledgements.add(
        _ack(cost, me, contentId, authCookie, knownRelays).catchError((
          Object error,
        ) {
          devLog(
            () => 'xVeil[drain]: acknowledgement failed: ${error.runtimeType}',
          );
        }),
      );
    }

    for (final b in blobs) {
      if (shouldContinue?.call() == false) break;
      final variantsLeft = () {
        final cid = _cidHex(b.contentId);
        final left = (remainingForCid[cid] ?? 1) - 1;
        remainingForCid[cid] = left;
        return left;
      }();
      // Quarantined: this cid already failed open PERMANENTLY (decryption is
      // deterministic). Skip the decrypt — and ack NOTHING.
      //
      // These two branches used to ack, on the reasoning that a relay
      // supporting the endpoint should finally drop a blob an earlier ack had
      // missed. There is no earlier ack any more: a failed open stopped acking
      // when X35 was fixed, because an ack names a CONTENT ID and nothing else
      // and so takes every replica under it — including an honest copy nothing
      // has looked at. Acking here said the same thing one drain later, and
      // after a relaunch it was not even later: the in-RAM tier is empty then,
      // so the very first drain of a session met the blob here and deleted the
      // id. What stops the re-open loop is the quarantine, and what keeps the
      // queue moving is the skip hint — which now carries the durable registry
      // too, so a relay new enough to read it does not serve this blob at all.
      final cidHex = _cidHex(b.contentId);
      if (_openFailedOnce.contains(cidHex)) {
        await _poisoned?.add(b.contentId);
        continue;
      }
      if (await (_poisoned?.contains(b.contentId) ?? Future.value(false))) {
        // Sighted again this session: remember it in RAM as well, so the hint
        // carries it even if the registry has since aged the id out.
        if (_openFailedOnce.length >= _openFailedOnceMax) {
          _openFailedOnce.remove(_openFailedOnce.first);
        }
        _openFailedOnce.add(cidHex);
        continue;
      }
      // Given up on THIS SESSION for transient reasons. Skip the expensive
      // open — that is what the cap is for — but do not ack: the relay holds
      // the only copy, and nothing that happened said the blob was bad.
      final gaveUpUntil = _transientGaveUpUntil[cidHex];
      if (gaveUpUntil != null) {
        if (now().isBefore(gaveUpUntil)) continue;
        // The back-off is spent. Try it once more from scratch — the cause was
        // transient, and by now it may simply be gone.
        _transientGaveUpUntil.remove(cidHex);
        _transientOpenFails.remove(cidHex);
      }
      if (await alreadyHave(b.contentId)) {
        acknowledge(b.contentId);
        continue;
      }
      OpenedMailboxMessage opened;
      try {
        final openSw = Stopwatch()..start();
        opened = await _crypto.open(
          blob: b.blob,
          ourCertVersion: ourCertVersion,
        );
        cost.openMs += openSw.elapsedMilliseconds;
        cost.opens++;
      } catch (e) {
        // TRANSIENT failure first: an IPC timeout ("timeout waiting for
        // mailbox_open reply" — the node was busy/starting and simply didn't
        // answer) says NOTHING about the blob. Quarantining + acking here
        // DESTROYS a legitimate message: the ack drops the relay's only copy,
        // observed as "blob fetched+ACKed yet the message never surfaced".
        // Skip WITHOUT acking so the relay keeps it and a later drain retries;
        // a bounded per-cid counter still terminates a blob whose opens time
        // out forever.
        //
        // AN UNRESOLVED SENDER IS THE SAME KIND OF NOTHING. `PeerUnresolved`
        // says the sender's identity document could not be fetched right
        // now, and that is a statement about the DHT rather than about the
        // blob: a cold routing table after a restart, a resolve racing the
        // node's own registration, an eclipse — or a relay pinning a stale
        // document, which cost this network hours of unresolvable identities
        // on 2026-08-17. Acking on it destroys the relay's only copy of a
        // message that would have opened fine minutes later. Bounded exactly
        // like the timeout: the blob is left for a later drain, and a sender
        // whose document never resolves still terminates at the cap.
        final transient =
            '$e'.contains('timeout') || '$e'.contains('PeerUnresolved');
        if (transient) {
          final n = (_transientOpenFails[cidHex] ?? 0) + 1;
          if (n < _transientOpenCap) {
            if (_transientOpenFails.length >= _transientOpenFailsMax) {
              _transientOpenFails.remove(_transientOpenFails.keys.first);
            }
            _transientOpenFails[cidHex] = n;
            devLog(
              () =>
                  'xVeil[drain]: open failed TRANSIENTLY contentId=${_shortHex(b.contentId)} '
                  '(attempt $n/$_transientOpenCap) — NOT acked, will retry: $e',
            );
            continue;
          }
          // Cap reached. Stop opening it, and stop there: acking would drop
          // the relay's only copy of a message nothing has found fault with.
          if (_transientGaveUpUntil.length >= _transientGaveUpMax) {
            _transientGaveUpUntil.remove(_transientGaveUpUntil.keys.first);
          }
          _transientGaveUpUntil[cidHex] = now().add(_transientGiveUpCooldown);
          _transientOpenFails.remove(cidHex);
          devLog(
            () =>
                'xVeil[drain]: open failed TRANSIENTLY contentId=${_shortHex(b.contentId)} '
                '$_transientOpenCap times — no longer opening it this session, '
                'NOT acked (the relay keeps it until its TTL): $e',
          );
          continue;
        }
        // Open failed PERMANENTLY — unverifiable / corrupt / forged /
        // stale-identity blob. The exception text carries the native status
        // discriminant (`PeerUnresolved` = sender/recipient identity document
        // unresolvable; `Failed` = AEAD / signature / decrypt mismatch;
        // decryption is deterministic, so retrying cannot help). A swallowed
        // open is an invisible "message never arrived" — so LOG it, QUARANTINE
        // the cid (before the registry it was re-fetched + re-failed every
        // drain tick for its whole relay TTL), then ack and move on.
        //
        // Quarantine DURABLY at once (not lazily on a same-session
        // re-sighting): a relay that never applies our ack re-serves the blob
        // forever, and each failed open costs the node's full cert-resolve
        // timeout (~20 s observed live). With the lazy promote every app
        // RESTART re-paid that per junk blob before the in-RAM tier saw a
        // second sighting — 2 junk blobs alone held a fresh call `answer`
        // behind ~40 s of dead opens, past the caller's dial window. The
        // registry's FIFO cap already bounds what a live junk producer can
        // make us persist.
        devLog(
          () =>
              'xVeil[drain]: OPEN FAILED contentId=${_shortHex(b.contentId)} '
              'senderHint=${b.senderId.short} — $e',
        );
        // Another body is still filed under this id in this batch. THAT one
        // may be the real message, so the id is not given up and nothing is
        // acked yet: an ack deletes the relay's copy, and the copy that
        // deserves deleting is the one that failed, which the relay cannot be
        // told apart from the other.
        if (variantsLeft > 0 || pendingAnnouncedIds.contains(cidHex)) {
          devLog(
            () =>
                'xVeil[drain]: OPEN FAILED contentId=${_shortHex(b.contentId)} '
                '— other replicas under that id still to try',
          );
          continue;
        }
        if (_openFailedOnce.length >= _openFailedOnceMax) {
          _openFailedOnce.remove(_openFailedOnce.first);
        }
        _openFailedOnce.add(cidHex);
        await _poisoned?.add(b.contentId);
        // NO ACK. A body that would not open is never a reason to delete
        // anything, anywhere.
        //
        // The ack names a CONTENT ID and nothing else: the relay cannot tell
        // the copy that failed from any other under the same id, so every
        // replica goes. For a message small enough to arrive whole that was
        // tolerable — the other bodies in this batch are tried first, which is
        // what the `variantsLeft` check above is for. For a message large
        // enough to be ANNOUNCED and fetched in slices it was not: the
        // collector returns the first body it can assemble and stops, so
        // `variantsLeft` is zero with an honest copy still sitting on another
        // relay that nothing has looked at. One compromised relay among those
        // actually in use could therefore delete a message that would have
        // opened (report27 X35).
        //
        // The cost of not acking is that a junk blob occupies its relay until
        // the TTL sweeps it. That is paid for locally instead: the cid is
        // quarantined above, durably, so this device stops re-fetching and
        // re-failing it — which is what the ack was mostly buying.
        devLog(
          () =>
              'xVeil[drain]: NOT acking contentId=${_shortHex(b.contentId)} — '
              'the open failed and an ack would take every replica with it',
        );
        continue;
      }
      _transientOpenFails.remove(cidHex); // opened fine — forget old timeouts
      final message = DrainedMessage(
        // The CRYPTO-VERIFIED sender, recovered from the blob's sidecar and
        // confirmed by the auth-deliver signature — NOT the relay-supplied wire
        // hint (which is 0 on the anonymous path). This is the trustworthy
        // attribution for the message.
        sender: opened.verifiedSender,
        contentId: b.contentId,
        appId: opened.appId,
        endpointId: opened.endpointId,
        data: opened.data,
      );
      // Hand it up NOW, not when the loop ends. The rounds after this one exist
      // to clear a BACKLOG: they re-fetch, find the relay still serving the blob
      // whose ack is in flight, and wait [_ackSettleDelay] for the removal to
      // land — up to [_maxAckSettleRetries] times. That is correct work, but it
      // is about messages we do NOT have yet, and batching the return until it
      // finished made every message wait out the search for its successors.
      // Measured on the stand: a drain that carried one message took ~6.8s while
      // the fetch that produced it took ~0.5s.
      //
      // The answer decides the ACK. An ack names a content id and nothing else,
      // so the relay deletes every replica under it — including the copies the
      // sender deposited for this identity's OTHER devices. A device that
      // DROPPED the message must therefore not ack it (F54, measured live: a
      // freshly linked device that did not yet know the contact fetched the
      // message, dropped it at its consent gate, acked it away, and the device
      // that HAD accepted the contact then found an empty mailbox — the message
      // reached neither).
      final accepted = await onMessage?.call(message) ?? true;
      if (!accepted) {
        _deferRefused(cidHex);
        devLog(
          () =>
              'xVeil[drain]: NOT acking contentId=${_shortHex(b.contentId)} — '
              'this device refused the message on local grounds; the copy stays '
              'for whichever of our devices can take it',
        );
        continue;
      }
      delivered.add(message);
      acknowledge(b.contentId);
    }
  }

  /// Stop re-fetching a blob this device just refused, for a bounded while.
  ///
  /// Not acking is the point of the refusal, but an unacked blob is re-served
  /// on every fetch, and a relay fills its reply oldest-first — so a refused
  /// message would otherwise sit at the head of every batch and starve
  /// everything queued behind it (the same failure [_transientGaveUpUntil]
  /// exists for). A DEADLINE, not a verdict: the reason for the refusal is this
  /// device's own state, and that state changes — the contact is accepted, a
  /// sibling's decision arrives — so the blob must come back into view on its
  /// own, without a restart.
  void _deferRefused(String cidHex) {
    if (_refusedUntil.length >= _refusedMax) {
      _refusedUntil.remove(_refusedUntil.keys.first);
    }
    _refusedUntil[cidHex] = now().add(_refusedCooldown);
  }

  Future<void> _ack(
    _DrainCost cost,
    NodeId me,
    Uint8List contentId,
    Uint8List authCookie,
    List<NodeId> knownRelays,
  ) async {
    await _relay.ack(
      me: me,
      contentId: contentId,
      authCookie: authCookie,
      knownRelays: knownRelays,
    );
    cost.acks++;
  }
}

/// Full hex of a content id — the in-RAM quarantine key.
String _cidHex(Uint8List bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

/// Compact hex of a content id's first bytes — enough to correlate a failed
/// open with its `fetched N blob(s)` line in the drain log without dumping the
/// whole id.
String _shortHex(Uint8List bytes) {
  final n = bytes.length < 6 ? bytes.length : 6;
  final sb = StringBuffer();
  for (var i = 0; i < n; i++) {
    sb.write(bytes[i].toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}
