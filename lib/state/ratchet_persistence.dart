import 'dart:async';
import 'dart:typed_data';

import '../core/elapsed_clock.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/node/ratchet_ffi.dart';
import '../data/storage/rollback_anchor.dart';
import '../data/storage/storage.dart';
import '../data/storage/storage_write_census.dart';
import '../data/veil_stack.dart' show RealVeilStack;
import 'peer_authorization_persistence.dart';

part 'ratchet_publication_persistence.dart';

/// Marker recording which of OUR devices the stored conversations belong to.
///
/// The first 16 bytes of every conversation key are the local device, and they
/// change when this identity's active subkey is re-issued. Nothing else on the
/// Dart side knows that value — veil derives it from the sovereign document —
/// so it is LEARNED from a key veil itself produced, never guessed.
const kRatchetLocalInstanceSetting = 'ratchet.local_instance.v1';

/// Bind one identity's node to one identity's container.
///
/// Null when the stack has no ratchet door — a subprocess or dev-path node, a
/// dylib built without `node-embedded`, or the loopback fake. Those builds run
/// unratcheted one-to-one messaging, and a build with no ratchet has no ratchet
/// state to lose.
///
/// Takes the pair together on purpose. The one way this goes wrong silently is
/// a node paired with somebody else's storage, and a call that has to name both
/// is a call where that mistake is visible at the call site.
RatchetPersistence? ratchetPersistenceFor(
  RealVeilStack? stack,
  Storage storage,
) {
  final native = stack?.ratchetState;
  if (native == null) return null;
  return RatchetPersistence(
    native: native,
    storage: storage,
    coalesce: kRatchetFlushCoalesce,
    peerAuthorization: stack?.peerAuthorization,
  );
}

/// How long after one ratchet write the next may wait, gathering whatever
/// changed meanwhile into one.
///
/// Every send and every receive flushed, one container commit each: measured
/// on the stand under load, 190–310 s of flush work per node in fifteen
/// minutes, a third of the node's time, while the state written was 1.5–3.7
/// KB per conversation — the cost is the commit, not the bytes. The owner's
/// decision (2026-09-27): batch it, with this window. A send is not what it
/// risks: [RatchetPersistence.reserveBeforePublish] already makes the sending
/// position durable ahead of time. What it risks is a crash inside the window
/// taking back up to this much of the ratchet's progress, which the session
/// repair already handles.
const kRatchetFlushCoalesce = Duration(milliseconds: 200);

/// Durable half of the hybrid ratchet: what veil holds in memory, kept in the
/// deniable container so it survives a restart.
///
/// veil agrees the keys and advances the chains; it persists none of it, and
/// the runtime directory it does own is recreated from scratch every session.
/// Without this the ratchet gives no forward secrecy worth the name — it gives
/// a fresh session every launch, which is the thing it was chosen to avoid.
///
/// Three obligations, and each has a silent failure mode:
///
///  1. [restore] runs at startup, BEFORE traffic. A frame for a conversation
///     that was not restored cannot be opened, and unlike a dropped packet the
///     sender has already advanced its chain — nothing will re-send it in a
///     readable form.
///  2. [flush] is called after every send and receive. Calls inside the
///     coalescing window share one later write; [saveAll] absorbs that pending
///     write before a clean shutdown. A skipped write is a message key that
///     exists nowhere after a restart.
///  3. The bytes are stored encrypted, because every one of them is key
///     material. That is what the hidden volume is.
class RatchetPersistence {
  RatchetPersistence({
    required RatchetStateHandle native,
    required Storage storage,
    int dirtyBatch = 32,
    Duration coalesce = Duration.zero,
    PeerAuthorizationPersistence? peerAuthorization,
    DateTime Function()? elapsedNow,
  }) : this._(
         native,
         storage,
         dirtyBatch,
         coalesce,
         peerAuthorization,
         elapsedNow ?? startElapsedClock(),
       );

  RatchetPersistence._(
    this._native,
    this._storage,
    this._dirtyBatch,
    this._coalesce,
    this._peerAuthorization,
    this._elapsedNow,
  ) {
    if (_dirtyBatch <= 0) {
      throw ArgumentError.value(_dirtyBatch, 'dirtyBatch', 'must be positive');
    }
    // The same Storage object may have been closed/reopened or restored.
    // A fresh binder starts from durable marks, never an earlier open's cache.
    _reservations[_storage]?.clear();
    _beginHostPublication();
  }

  final RatchetStateHandle _native;
  final Storage _storage;
  final PeerAuthorizationPersistence? _peerAuthorization;
  late final RatchetPublicationGuard? _publicationGuard =
      _native is RatchetPublicationGuard
      ? _native as RatchetPublicationGuard
      : null;
  int? _publicationEpoch;
  Timer? _publicationTimer;
  Future<void>? _publicationPump;
  Future<int>? _publicationShutdown;
  bool _publicationClosing = false, _publicationRetired = false;
  int _publicationFailures = 0;

  /// See [kRatchetFlushCoalesce]. Zero: every flush writes before it returns.
  final Duration _coalesce;
  final DateTime Function() _elapsedNow;

  /// When a flush last entered the coalescing schedule. The per-container
  /// transaction gate may delay the actual snapshot beyond that window.
  DateTime? _lastFlushAt;

  /// A coalesced snapshot still at the tail of the container transaction gate.
  /// Requests made before it starts can share its fresh export only if no
  /// intervening transaction (including another binder's) was queued after it.
  /// Clear this at gate entry, never at completion, so a later state change
  /// cannot join an export that has already read older key material.
  Future<int>? _queuedCoalescedFlush;
  Future<void>? _queuedCoalescedTail;

  /// The one flush scheduled for the end of the window, if any. Cancelled by
  /// [saveAll] before shutdown so it cannot touch a closed node or container.
  Timer? _trailingTimer;

  /// Conversation keys read per `take_dirty` call.
  ///
  /// Bounded rather than "ask for everything": veil leaves whatever does not
  /// fit MARKED, so the correct shape is a loop that drains until nothing
  /// remains. A caller that asked for more than it could hold and dropped the
  /// rest would have lost the only notice those conversations ever get.
  final int _dirtyBatch;

  /// The local-device prefix seen in keys veil produced this session.
  Uint8List? _localInstance;

  /// One ratchet transaction at a time per container.
  ///
  /// Every operation here is several awaited steps — read the marks, export,
  /// read the prior record length, commit — and none of them is atomic against
  /// the others. Two of them in flight reach this order without anything going
  /// wrong anywhere: the first exports a conversation, awaits its reads, and
  /// has not committed; the conversation changes; the second exports the NEW
  /// bytes and commits; then the first's commit lands and puts the old session
  /// back on top of it. The worker queue does not help — it serialises single
  /// RPCs, and the transaction is several.
  ///
  /// Keyed to the STORAGE rather than to this object, because the thing that
  /// must not be written twice at once is the CONTAINER: an identity switch
  /// whose old [RatchetPersistence] has not finished tearing down is two
  /// writers over one set of records. Weak, so a container that goes away takes
  /// its gate with it.
  static final Expando<Future<void>> _gates = Expando('ratchet write gate');

  /// Run [op] with no other ratchet transaction on this container in flight.
  ///
  /// Nothing inside [op] may call back into a gated method — that is a
  /// self-deadlock, not a re-entrant lock — which is why the gate sits on the
  /// four public entry points and nowhere below them.
  Future<T> _exclusive<T>(Future<T> Function() op) {
    final previous = _gates[_storage] ?? Future<void>.value();
    final released = Completer<void>();
    _gates[_storage] = released.future;
    return previous
        .then((_) => op())
        // Released whatever happened: a failed write must not wedge the door
        // for every send after it.
        .whenComplete(released.complete);
  }

  /// Hand every stored conversation back to veil.
  ///
  /// Returns how many were restored. A blob veil refuses is DROPPED from the
  /// container rather than retried forever: it can never open a frame again,
  /// and keeping unusable key material is the opposite of what this store is
  /// for.
  Future<int> restore() => _exclusive(() {
    _reserved.clear();
    return restoreRatchetStates(_native, _storage);
  });

  /// True when the last flush did not reach the container.
  ///
  /// The send or receive that produced it was still completed — taking that
  /// down would lose the message AND the key — but "the state is safe" is a
  /// claim this object stops making until a flush succeeds. The marks are still
  /// standing, so the next one retries the same work.
  bool get degraded => _degraded;
  bool _degraded = false;

  /// How far ahead a reservation runs.
  ///
  /// One durable write covers this many messages, so the cost of the
  /// guarantee is amortised instead of paid per send. The other end of the
  /// trade is what a crash costs: up to this many unused keys are burned on
  /// recovery, and the peer's skipped-key window absorbs a gap that size
  /// without noticing. Well under `MAX_SEND_SKIP`, which is what bounds a
  /// corrupted mark.
  static const int reserveAhead = 32;

  /// Reservations this process has already written, so the ordinary send pays
  /// a map lookup rather than a container write.
  static final Expando<Map<String, List<RatchetSendPosition>>> _reservations =
      Expando('ratchet durable reservations');
  Map<String, List<RatchetSendPosition>> get _reserved =>
      _reservations[_storage] ??= {};

  /// Record, durably, where this conversation's sending chain is ALLOWED to
  /// get to — before anything sealed from it is published.
  ///
  /// The state behind a published ciphertext is written after the frame goes
  /// out, and that write can fail. A restart then brings back the state from
  /// before the send, and the next message re-derives the key and nonce that
  /// frame already used, for different plaintext (report12 X-H5). The state is
  /// far too big to write before publishing; the POSITION is 36 bytes, and
  /// [recoverReservedPositions] is what turns it back into the guarantee.
  ///
  /// Cheap by design: only when a reservation runs out, or the chain moves
  /// under it, does anything reach the container.
  Future<void> reserveBeforePublish(NodeId peer) async {
    final guard = _publicationGuard;
    final epoch = _publicationEpoch;
    if (guard != null &&
        epoch != null &&
        !_publicationClosing &&
        !_publicationRetired &&
        !_degraded) {
      final state = guard.hostPublicationState(epoch);
      if ((state == RatchetPublicationState.idle ||
              state == RatchetPublicationState.needsReservation) &&
          _keysFor(peer).every((key) {
            final live = _native.sendPositions(key);
            if (live.isEmpty) return true;
            final marks = _reserved[_hex(key)];
            return marks != null &&
                live.every(
                  (at) => marks.any(
                    (m) => _sameKey(m.chain, at.chain) && at.next < m.next,
                  ),
                );
          })) {
        // Read-only reuse of marks already committed by this owner. Waiting
        // behind an unrelated snapshot/reservation cannot make them safer.
        // Native checks the current chain, position and attachment again at
        // key consumption; a concurrent rotation still holds the ciphertext.
        // A first conversation has no keys yet and uses that same native gate.
        return;
      }
    }
    await _exclusive(() => _reserveBeforePublish(peer));
  }

  /// This peer's conversation keys, read fresh.
  ///
  /// A conversation key names `local instance || peer node || peer instance`,
  /// so one peer has one per DEVICE, and which of them a send uses is chosen
  /// by veil, not here. That is what killed the cache this used to have: keyed
  /// by the peer and answered once, it covered the first device forever and
  /// left a second phone — or a reinstall — publishing with no reservation at
  /// all (report14 X14-H3).
  ///
  /// Version-stamping it does not help either: every send commits a ratchet
  /// operation, so the stamp moves every time and the cache never hits.
  ///
  /// So it reads every time, and the cost is worth naming rather than
  /// assuming. `list` copies 64 bytes per conversation held, bounded at
  /// `MAX_CONVERSATIONS` — 64 KB at the ceiling, a couple of KB for anybody
  /// real. The send path this sits on already waits on a container flush
  /// measured at 8 ms. What the reservation actually amortises is the durable
  /// WRITE, which still happens once per run of indices and not once per
  /// message.
  List<Uint8List> _keysFor(NodeId peer) {
    return [
      for (final key in _liveKeys())
        if (_peerNodeMatches(key, peer.bytes)) key,
    ];
  }

  List<Uint8List> _liveKeys() {
    final keys = _native.list();
    final live = {for (final key in keys) _hex(key)};
    _reserved.removeWhere((key, _) => !live.contains(key));
    return keys;
  }

  Future<void> _reserveBeforePublish(NodeId peer) async {
    if (_publicationClosing ||
        _publicationRetired ||
        _isSupersededPublication()) {
      throw StateError('ratchet publication owner closed');
    }
    await _reserveForKeys(_keysFor(peer));
  }

  Future<void> _reserveForKeys(List<Uint8List> keys) async {
    var needsAnchorAttempt = false;
    final permits =
        <(Uint8List, List<RatchetSendPosition>, List<RatchetSendPosition>)>[];
    for (final key in keys) {
      final live = _native.sendPositions(key);
      if (live.isEmpty) continue;
      final held = _reserved[_hex(key)];
      bool covers(List<RatchetSendPosition> marks) => live.every(
        (at) =>
            marks.any((m) => _sameKey(m.chain, at.chain) && at.next < m.next),
      );
      if (held != null && covers(held)) {
        permits.add((key, held, live));
        continue;
      }

      // Read fresh at a write boundary: another persistence object over this
      // container may have reserved a different chain since our last write.
      final marks = decodeRatchetReservations(
        await _storage.getSetting(ratchetReservationKey(key)),
      );
      final blob = await _storage.loadRatchetState(key);
      List<RatchetSendPosition> durable;
      if (blob == null) {
        // A first conversation may publish and receive its peer's ACK inside
        // the snapshot-coalescing window. A durable position without a root
        // restores nothing after a crash. Retain that root before granting
        // any permit, including when a previous attempt saved only its mark.
        // Existing roots still use the amortized position-only path.
        final initial = _native.export(key);
        if (initial == null) continue; // Retired while the storage read waited.
        try {
          durable = _native.storedSendPositions(key, initial);
          await _storage.saveRatchetStates([RatchetStateEntry(key, initial)]);
        } finally {
          initial.fillRange(0, initial.length, 0);
        }
      } else {
        try {
          durable = _native.storedSendPositions(key, blob);
        } finally {
          blob.fillRange(0, blob.length, 0);
        }
      }
      if (covers(marks)) {
        // A fresh read can be the successful side of a lost commit reply.
        // There is no process witness that its anchor was attempted; do that
        // before installing a native floor, just as after a new write.
        needsAnchorAttempt = true;
        _reserved[_hex(key)] = marks;
        permits.add((key, marks, live));
        continue;
      }
      // A chain absent from RAM can still be restored after a crash. Retire
      // its mark only after the stored snapshot has also stopped holding it.
      marks.removeWhere(
        (m) => ![...live, ...durable].any((p) => _sameKey(p.chain, m.chain)),
      );
      for (final at in live) {
        final i = marks.indexWhere((m) => _sameKey(m.chain, at.chain));
        if (i >= 0 && at.next < marks[i].next) continue;
        final mark = RatchetSendPosition(at.chain, at.next + reserveAhead);
        if (i < 0) {
          marks.add(mark);
        } else {
          marks[i] = mark;
        }
      }
      await _storage.putSetting(
        ratchetReservationKey(key),
        encodeRatchetReservations(marks),
      );
      _reserved[_hex(key)] = marks;
      permits.add((key, marks, live));
      needsAnchorAttempt = true;
    }
    // The anchor moves with the reservation, and this is the only place it
    // can honestly move.
    //
    // Written once at boot, it named a commit the device then ran past: every
    // reservation after it was durable, every message published under those
    // reservations was on the wire, and restoring any snapshot from in
    // between still compared equal-or-ahead against that first commit and
    // read as a clean continuation. The positions those snapshots did not
    // carry were then derived a second time (report22 XV-RA1).
    //
    // AFTER the reservation, so the recorded commit is one the reservation is
    // already part of. Before would name a commit that does not yet permit
    // the ciphertext this reservation is about to allow.
    if (needsAnchorAttempt) {
      await _attemptReservationAnchor();
    }
    // Authorize only after the committed marks and anchor attempt. In-flight
    // IPC tasks can resume as soon as the native floor is installed.
    for (final (key, marks, live) in permits) {
      _permitCommittedPositions(key, marks, live);
    }
  }

  Future<void> _attemptReservationAnchor() async {
    final storage = _storage;
    if (storage is RollbackAnchorReader &&
        !await (storage as RollbackAnchorReader).advanceRollbackAnchor()) {
      // A durable reservation remains valid; the external rollback witness
      // is best effort, and a failed attempt must remain visible.
      devLog(
        () =>
            'xVeil[ratchet]: reservation durable but the rollback anchor '
            'did not move — a restore after this point may not be noticed',
      );
    }
  }

  Future<void> _saveRatchetSnapshots(List<RatchetStateEntry> entries) async {
    final guard = _publicationGuard;
    final epoch = _publicationEpoch;
    bool currentOwner() {
      if (guard == null ||
          epoch == null ||
          _publicationClosing ||
          _publicationRetired ||
          _publicationEpoch != epoch) {
        return false;
      }
      final state = guard.hostPublicationState(epoch);
      return state == RatchetPublicationState.idle ||
          state == RatchetPublicationState.needsReservation;
    }

    if (_storage is! AtomicRatchetSnapshotReservations || !currentOwner()) {
      await _storage.saveRatchetStates(entries);
      return;
    }
    final paired = <RatchetStateEntry>[];
    final plans = <(Uint8List, List<RatchetSendPosition>)>[];
    for (final entry in entries) {
      // Interpret opaque exported state only through native's validated ABI.
      final positions = _native.storedSendPositions(
        entry.conversationKey,
        entry.blob,
      );
      final held = _reserved[_hex(entry.conversationKey)];
      if (positions.isEmpty ||
          held != null &&
              positions.every(
                (at) => held.any(
                  (m) => _sameKey(m.chain, at.chain) && at.next < m.next,
                ),
              )) {
        paired.add(entry);
        continue;
      }
      final marks = decodeRatchetReservations(
        await _storage.getSetting(ratchetReservationKey(entry.conversationKey)),
      );
      final live = _native.sendPositions(entry.conversationKey);
      // Old marks disappear only in the same commit that replaces their
      // stored snapshot, and only if the live native store has retired them.
      marks.removeWhere(
        (m) =>
            ![...positions, ...live].any((at) => _sameKey(m.chain, at.chain)),
      );
      for (final at in positions) {
        final i = marks.indexWhere((m) => _sameKey(m.chain, at.chain));
        if (i >= 0 && at.next < marks[i].next) continue;
        final mark = RatchetSendPosition(at.chain, at.next + reserveAhead);
        if (i < 0) {
          marks.add(mark);
        } else {
          marks[i] = mark;
        }
      }
      paired.add(
        RatchetStateEntry(
          entry.conversationKey,
          entry.blob,
          sendReservation: encodeRatchetReservations(marks),
        ),
      );
      plans.add((entry.conversationKey, marks));
    }
    if (!currentOwner()) {
      await _storage.saveRatchetStates(entries);
      return;
    }
    try {
      await _storage.saveRatchetStates(paired);
    } on RatchetSnapshotReservationTooLarge {
      // Only this known budget refusal permits a fallback. An I/O error may
      // have committed a prefix and must keep every new permit/dirty ACK held.
      await _storage.saveRatchetStates(entries);
      if (currentOwner()) {
        await _reserveForKeys([for (final plan in plans) plan.$1]);
      }
      return;
    }
    if (plans.isEmpty || !currentOwner()) return;
    await _attemptReservationAnchor();
    if (!currentOwner()) return;
    for (final (key, marks) in plans) {
      final live = _native.sendPositions(key);
      if (live.isEmpty) continue;
      _reserved[_hex(key)] = marks;
      _permitCommittedPositions(key, marks, live);
    }
  }

  /// Step every restored conversation past the indices its last reservation
  /// allowed, and report how many keys were burned in total.
  ///
  /// A STARTUP step, run after the states are restored and before anything is
  /// sealed. A conversation whose state reached disk is already at or past its
  /// reservation and moves nothing; one whose last write never landed is
  /// fast-forwarded over every index it might already have spent.
  Future<int> recoverReservedPositions() =>
      _exclusive(() => recoverReservedSendPositions(_native, _storage));

  /// Persist every conversation veil has named as changed.
  ///
  /// Peek, persist, THEN acknowledge — and the acknowledgement carries the
  /// generation the peek reported. A disk error, a closed worker or a crash
  /// between the export and the commit leaves the marks standing, so the next
  /// flush does the work again; under a destructive read the notice was gone
  /// the moment it was read, taking the rest of the batch with it. A
  /// conversation that changed since the peek keeps its mark, because the bytes
  /// on their way down do not contain that change.
  ///
  /// Loops until `remaining` reads zero: the buffer is bounded and the leftover
  /// stays marked, so a single pass with a small batch would silently strand
  /// the rest until they changed again — by which time the keys they were
  /// holding are gone.
  ///
  /// Returns how many conversations were written.
  ///
  /// [now] skips the coalescing window: for a caller that must know the state
  /// is on disk before it goes on.
  Future<int> flush({String why = 'unknown', bool now = false}) async {
    if (_publicationClosing || _publicationRetired) return 0;
    await _peerAuthorization?.flush();
    if (now || _coalesce == Duration.zero) {
      _trailingTimer?.cancel();
      _trailingTimer = null;
      _lastFlushAt = _elapsedNow();
      return _flushNow(why);
    }
    final at = _elapsedNow();
    final last = _lastFlushAt;
    // Nothing written for a window: write now and wait, as always. Inside the
    // window: one flush at its end writes everything that changed meanwhile,
    // and the caller does not wait for it — a receive lane that awaited it
    // would pay the window on every frame.
    if (last == null || at.difference(last) >= _coalesce) {
      _trailingTimer?.cancel();
      _trailingTimer = null;
      _lastFlushAt = at;
      return _flushNow(why, coalesceQueued: true);
    }
    _trailingTimer ??= Timer(_coalesce - at.difference(last), () {
      _trailingTimer = null;
      _lastFlushAt = _elapsedNow();
      unawaited(
        _flushNow(
          '$why (batched)',
          coalesceQueued: true,
        ).catchError((Object _) => 0),
      );
    });
    return Future.value(0);
  }

  Future<int> _flushNow(String why, {bool coalesceQueued = false}) {
    if (coalesceQueued) {
      final pending = _queuedCoalescedFlush;
      if (pending != null &&
          identical(_queuedCoalescedTail, _gates[_storage])) {
        return pending;
      }
    }
    // Debug-only, and tagged at the ENTRY rather than at the three call sites
    // that are easy to find: a caller nobody grepped for shows up as 'unknown'
    // instead of not showing up at all, which is the whole reason the idle
    // churn had no owner.
    StorageWriteCensus.noteRatchetFlush(why);
    // A send waits for this before it reports success, and it was measured
    // STALLING for five seconds at a time during a file serve while the write
    // itself takes 8 ms. Waiting behind another transaction and doing the work
    // are different defects with different fixes, so time them apart.
    final waited = Stopwatch()..start();
    late final Future<int> scheduled;
    scheduled = _exclusive(() async {
      if (coalesceQueued && identical(_queuedCoalescedFlush, scheduled)) {
        _queuedCoalescedFlush = null;
        _queuedCoalescedTail = null;
      }
      final gateMs = waited.elapsedMilliseconds;
      final work = Stopwatch()..start();
      try {
        final written = await _flush();
        StorageWriteCensus.noteRatchetWritten(why, written);
        _degraded = false;
        if (gateMs + work.elapsedMilliseconds >= 50) {
          devLog(
            () =>
                'xVeil[ratchet]: flush SLOW gate ${gateMs}ms work '
                '${work.elapsedMilliseconds}ms wrote $written',
          );
        }
        return written;
      } catch (_) {
        _degraded = true;
        rethrow;
      }
    });
    if (coalesceQueued) {
      _queuedCoalescedFlush = scheduled;
      _queuedCoalescedTail = _gates[_storage];
    }
    return scheduled;
  }

  Future<int> _flush() async {
    if (_publicationRetired || _isSupersededPublication()) return 0;
    var written = 0;
    // A pass count, not a while(true): a store that somehow kept re-marking
    // would spin here forever, on the send path, holding a message.
    for (var pass = 0; pass < _maxDrainPasses; pass++) {
      final step = Stopwatch()..start();
      final batch = _native.peekDirty(_dirtyBatch);
      final peekMs = step.elapsedMilliseconds;
      if (batch.keys.isEmpty) return written;
      // BEFORE the save. The prune it may do is "drop what belongs to a
      // device we are not", and running it after would have to be careful not
      // to delete the entry this very pass just wrote.
      final noteAt = step.elapsedMilliseconds;
      await _noteLocalInstance(batch.keys.first);
      final noteMs = step.elapsedMilliseconds - noteAt;
      final exportAt = step.elapsedMilliseconds;
      final entries = exportRatchetStates(_native, batch.keys);
      final exportMs = step.elapsedMilliseconds - exportAt;
      if (entries.isNotEmpty) {
        final saveAt = Stopwatch()..start();
        await _saveRatchetSnapshots(entries);
        // Every send flushes before it reports success, so this write sits on
        // the critical path of a file serve — 50 chunks, 50 flushes. Measured
        // at ~8 ms each, which is what ruled the container OUT as the reason a
        // 200 KB file takes 21 s.
        // Only a pass that really was slow: a flush's write is 8 ms, yet the
        // transaction around it was measured stalling for seconds. Say which
        // step held it — a peek and an export cross into veil, and the note
        // reads a setting out of the same container the write goes to.
        if (step.elapsedMilliseconds >= 200) {
          devLog(
            () =>
                'xVeil[ratchet]: flush STEP peek ${peekMs}ms note ${noteMs}ms '
                'export ${exportMs}ms save ${saveAt.elapsedMilliseconds}ms '
                'wrote ${entries.length}',
          );
        }
        written += entries.length;
      }
      // veil marks a conversation changed when it DROPS one too — aged out
      // past its time-to-live, evicted to make room, or forgotten — and the
      // only sign of that here is an export that comes back empty. Deleting
      // the stored bytes is therefore part of discharging the mark, not a
      // separate errand: skip it and the blob outlives the decision, and the
      // next launch's restore imports back exactly what veil just got rid of.
      final dropped = _missingFrom(batch.keys, entries);
      if (dropped.isNotEmpty) {
        await _storage.forgetRatchetStates(dropped);
      }
      // Only now. Anything above that threw skipped this line, which is the
      // whole point: the marks outlive a failed write.
      final cleared = _native.ackDirty(batch.keys, batch.generation);
      // Nothing left waiting, or this pass discharged nothing. The second is
      // what a non-destructive read has to answer for that a drain did not:
      // conversations that moved while we were writing keep their marks and
      // come back on the NEXT peek, so a loop that only watched `remaining`
      // would re-export the same batch for as long as the peer keeps talking —
      // on the send path, holding a message. The work is not lost by stopping:
      // it is still marked, and the operation that moved it flushes too.
      if (batch.remaining == 0 || cleared == 0) return written;
    }
    devLog(
      () =>
          'xVeil[ratchet]: dirty list still not drained after '
          '$_maxDrainPasses passes — wrote $written',
    );
    return written;
  }

  /// Stop native publication before the final snapshot. A superseded binder
  /// cannot retire the successor's native attachment.
  Future<int> close() => _publicationShutdown ??= _closeHostPublication();

  /// Save everything held, consuming no marks — for a clean shutdown.
  ///
  /// `list` rather than `take_dirty` on purpose: the marks are the record of
  /// what still needs writing, and a shutdown save that consumed them would
  /// leave a crash between here and process exit with nothing to notice.
  Future<int> saveAll() {
    // The final snapshot subsumes a scheduled coalesced flush. An already
    // started flush is still joined by [_exclusive]'s per-container gate.
    _trailingTimer?.cancel();
    _trailingTimer = null;
    return _exclusive(_saveAll);
  }

  Future<int> _saveAll() async {
    if (_isSupersededPublication()) return 0;
    await _peerAuthorization?.flush();
    final entries = exportRatchetStates(_native, _native.list());
    if (entries.isEmpty) return 0;
    await _storage.saveRatchetStates(entries);
    return entries.length;
  }

  /// Drop every conversation held with [peer] — both its live session and its
  /// stored bytes.
  ///
  /// The peer's node id is the 32 bytes in the middle of a conversation key, so
  /// "everything belonging to this contact" is answerable by READING the keys.
  /// That is why the key is flat and reversible instead of a digest.
  ///
  /// Irreversible, so it belongs to a deleted chat or a removed contact — never
  /// to eviction, which would cost every message that peer sends afterwards.
  Future<int> forgetPeer(NodeId peer) => _exclusive(() => _forgetPeer(peer));

  Future<int> _forgetPeer(NodeId peer) async {
    final doomed = <Uint8List>[];
    for (final key in await _storage.ratchetConversationKeys()) {
      if (_peerNodeMatches(key, peer.bytes)) doomed.add(key);
    }
    // veil holds conversations the container does not yet know about — one
    // opened this session and not flushed, or one whose peer we are removing
    // before it ever sent anything. Ask it too, or the session survives the
    // deletion in memory and re-persists itself on the next flush.
    for (final key in _native.list()) {
      if (_peerNodeMatches(key, peer.bytes) &&
          !doomed.any((k) => _sameKey(k, key))) {
        doomed.add(key);
      }
    }
    // STORED bytes first, live session second, and the order is the point.
    //
    // It used to forget natively and then delete, with the delete's failure
    // swallowed a level up (`_forgetRatchetWith` never throws, so that a
    // failure to forget cannot leave the chat half-deleted). The result of
    // that pair was the worst arrangement available: the live session gone,
    // the blob still on disk, and the next start importing the secret back
    // into a chat the person had deleted. The comment below this one worried
    // about a session surviving in MEMORY and re-persisting itself; the disk
    // surviving into memory is the same mistake facing the other way.
    //
    // Now a throw here leaves both sides untouched and the deletion
    // retryable, and the native session is released only once the durable
    // copy is provably gone.
    final forgotten = await _storage.forgetRatchetStates(doomed);
    for (final key in doomed) {
      _native.forget(key);
    }
    devLog(
      () =>
          'xVeil[ratchet]: forgot ${doomed.length} conversation(s) '
          'with ${peer.short} ($forgotten stored)',
    );
    return doomed.length;
  }

  /// Drop stored conversations belonging to a device that is no longer us.
  ///
  /// Called with a key veil produced, so the "current" device is the one veil
  /// is actually keying conversations for, not one this side inferred. Only the
  /// STORED bytes go: what veil holds under an old local instance it will drop
  /// itself when the process ends, and forgetting live state on a guess is not
  /// a trade this store gets to make.
  Future<void> _noteLocalInstance(Uint8List sample) async {
    final current = Uint8List.fromList(
      sample.sublist(0, kRatchetKeyPeerNodeOffset),
    );
    final known = _localInstance;
    if (known != null && _sameKey(known, current)) return;
    // The RAM mark goes LAST, after everything durable has actually happened.
    //
    // It used to be set here, before the read, the enumeration, the delete and
    // the marker write. A throw from any of them left this process believing
    // the migration was done: the next call took the early return above, the
    // stale device's stored conversations were never dropped, and the marker
    // was never written — so nothing retried until a restart. Secrets for a
    // device we no longer are is the one thing this function removes.
    final stored = await _storage.getSetting(kRatchetLocalInstanceSetting);
    final currentHex = _hex(current);
    if (stored == currentHex) {
      // Durable state already agrees; there is nothing to redo.
      _localInstance = current;
      return;
    }
    if (stored != null) {
      final doomed = [
        for (final key in await _storage.ratchetConversationKeys())
          if (!_sameKey(
            Uint8List.sublistView(key, 0, kRatchetKeyPeerNodeOffset),
            current,
          ))
            key,
      ];
      if (doomed.isNotEmpty) {
        final dropped = await _storage.forgetRatchetStates(doomed);
        devLog(
          () =>
              'xVeil[ratchet]: this device was re-issued — dropped $dropped '
              'conversation(s) keyed to the device we no longer are',
        );
      }
    }
    await _storage.putSetting(kRatchetLocalInstanceSetting, currentHex);
    // Durable now, so the shortcut above is finally entitled to skip the work.
    _localInstance = current;
  }

  /// The keys of [named] that [exported] does not account for — the ones veil
  /// marked and then turned out not to hold.
  static List<Uint8List> _missingFrom(
    List<Uint8List> named,
    List<RatchetStateEntry> exported,
  ) => [
    for (final key in named)
      if (!exported.any((e) => _sameKey(e.conversationKey, key))) key,
  ];

  static bool _peerNodeMatches(Uint8List conversationKey, Uint8List nodeId) {
    if (conversationKey.length != kRatchetKeyLen || nodeId.length != 32) {
      return false;
    }
    for (var i = 0; i < 32; i++) {
      if (conversationKey[kRatchetKeyPeerNodeOffset + i] != nodeId[i]) {
        return false;
      }
    }
    return true;
  }

  static bool _sameKey(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _hex(Uint8List bytes) =>
      [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();

  /// Enough passes to drain any plausible dirty list at [_dirtyBatch] a time,
  /// and few enough that a pathological one cannot hang a send.
  static const int _maxDrainPasses = 4096;
}
