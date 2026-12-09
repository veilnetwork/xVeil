// `prefer_initializing_formals` suppressed: external NAMED params with private
// fields can't use `this._x` formals (Dart forbids private named args across
// libraries), so an explicit initializer list is required.
// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;
import 'package:veil_flutter/veil_ffi.dart'
    show VeilClient, VeilEvent, VeilEventKind, VeilException;

import '../core/diagnostic_journal.dart';
import '../core/elapsed_clock.dart';
import '../core/ids.dart';
import '../data/transport/native_stream.dart';
import '../data/transport/relay_key_cache.dart';
import '../data/transport/veil_addressing.dart';
import '../data/transport/veil_mailbox_network.dart'
    show MailboxDrainUnreachable;
import '../data/transport/veil_transport.dart';
import 'mailbox_orchestrator.dart';
import 'package:xveil/core/log.dart';

/// How often an IDLE client polls its relays.
///
/// Raised from 10s after measuring the mechanism it backs up: over 16 deposits
/// on a live pair — awake and dozing — the relay's wake ping arrived every
/// time, faster than the clock skew between the two devices, so the poll never
/// delivered any of them. What it costs when nothing is happening was 4.2
/// drains a minute; this makes that roughly one.
///
/// The poll is NOT redundant, which is why it is lengthened rather than
/// removed: a deposit made while the recipient has no live session cannot be
/// pinged at all, and a ping can be lost. That case was not reproducible on
/// the stand, so its value is unmeasured — not disproved.
const kIdleDrainInterval = Duration(seconds: 60);

/// The longest an idle client may go between drains, back-off included.
const kMaxIdleDrainGap = Duration(minutes: 5);

/// How many drain ticks to skip after [streak] consecutive empty drains, at a
/// poll cadence of [interval].
///
/// The escalation is exponential, and the ceiling is a TIME rather than a tick
/// count. It used to be a tick count, which meant raising the poll interval
/// silently multiplied the worst case with it — at a 60s cadence a 32-tick
/// back-off is half an hour of undelivered mail, and this poll exists to catch
/// the deposit whose wake ping was lost. A net with a half-hour hole is not a
/// net.
int idleDrainSkips(int streak, Duration interval) {
  final exponential = 1 << streak.clamp(1, 5);
  if (interval.inMilliseconds <= 0) return exponential;
  final ceiling =
      (kMaxIdleDrainGap.inMilliseconds ~/ interval.inMilliseconds) - 1;
  return exponential.clamp(1, ceiling < 1 ? 1 : ceiling);
}

/// The deposit surface [MessagingService] uses for offline delivery — sealing a
/// message for an offline [recipient] at their advertised relay. Extracted as an
/// interface so the messaging layer can be tested without a live [VeilClient].
abstract interface class MailboxSink {
  Future<void> stash({
    required NodeId recipient,
    required Uint8List payload,
    required Uint8List contentId,
  });

  /// Hint that a peer is live-reachable right now (an inbound frame just
  /// arrived), so any mail it stashed should be drained promptly rather than on
  /// the idle back-off. Best-effort + debounced; see [MailboxService.nudgeDrain].
  void nudgeDrain();

  /// Hint that a conversation is ACTIVE right now (the user just sent
  /// something, or mail just arrived), so a reply is likely to land at the
  /// relay within seconds — poll at the fast burst cadence for a bounded
  /// window instead of the idle interval. See [MailboxService.noteActivity].
  void noteActivity();

  /// Suspend periodic/immediate FETCH work while latency-critical media owns
  /// the device. Deposits and recovered-message delivery are unaffected.
  bool get backgroundDrainPaused;
  set backgroundDrainPaused(bool value);

  /// Whether a relay is hosting this device's mailbox right now.
  ///
  /// False means nobody can deposit for this identity: it can start
  /// conversations and cannot be reached first, and a contact request sent to
  /// it is dropped with nothing to see at either end. The daemon has warned its
  /// operator about that state since the day it existed; this getter is how the
  /// app finally says it too.
  bool get isRegistered;
}

/// Runs the offline-delivery side of messaging alongside [MessagingService]:
///
///  * **register** — advertise an always-on relay as THIS node's mailbox host
///    (resolve the relay's KEM key by node_id via [VeilClient.lookupRelayX25519],
///    then [VeilClient.registerRendezvousPublisher]) so senders can deposit for
///    us while we're offline.
///  * **drain** — periodically fetch + open our pending blobs ([MailboxOrchestrator.drain])
///    and hand each recovered message to [deliver] as if it had arrived live;
///    the messaging layer dedups by content id (= message uuid), so a blob that
///    was ALSO delivered live is a no-op.
///  * **stash** — seal + deposit a message for an offline recipient at THEIR
///    advertised relay ([MailboxOrchestrator.stash]).
///
/// The mailbox-relay [node_id] this node advertises is injected (`start`) — the
/// POLICY for choosing an always-on [mailbox]-capable relay (a connected relay
/// peer, a configured set, or a daemon auto-selection) is a separate decision;
/// resolving its KEM key by node_id is the part veil now provides.
class MailboxService implements MailboxSink {
  MailboxService({
    required VeilClient client,
    required NodeId me,
    required MailboxOrchestrator orchestrator,
    required Future<void> Function(InboundMessage) deliver,
    RelayKeyCache? relayKeyCache,
    Future<bool> Function(NodeId, Uint8List)? confirmRelay,
    int ourCertVersion = 0,
    Duration drainInterval = kIdleDrainInterval,
    DateTime Function()? now,
    DateTime Function()? elapsedNow,
  }) : _client = client,
       _me = me,
       _orchestrator = orchestrator,
       _deliver = deliver,
       _relayKeyCache = relayKeyCache,
       _confirmRelay = confirmRelay,
       _ourCertVersion = ourCertVersion,
       _drainInterval = drainInterval,
       _now = now ?? DateTime.now,
       _elapsedNow = elapsedNow ?? startElapsedClock();

  final VeilClient _client;
  final NodeId _me;
  final MailboxOrchestrator _orchestrator;
  final Future<void> Function(InboundMessage) _deliver;
  // Persisted last-known-good relay KEM keys. A fresh resolve is always
  // preferred; this only rescues registration through a transient resolve
  // failure so we don't go unreachable. Null on the loopback/dev path.
  final RelayKeyCache? _relayKeyCache;
  final Future<bool> Function(NodeId, Uint8List)? _confirmRelay;
  final int _ourCertVersion;
  final Duration _drainInterval;
  final DateTime Function() _now;
  final DateTime Function() _elapsedNow;

  /// 16-byte rendezvous auth-cookie for our published mailbox ad. The NETWORK
  /// FETCH path authorizes by our cryptographic identity (NOT this cookie — see
  /// the no-cookie finding), so this is just the rendezvous-registration token.
  ///
  /// DETERMINISTIC per identity (was random per instance). A random cookie made
  /// every rebuilt MailboxService register a NEW (relay, cookie) rendezvous
  /// publisher, so the node accumulated several publisher entries at DISTINCT ad
  /// slots, each with a different cookie. A sender resolving slot 0 then used a
  /// cookie that no longer matched our *current* session-backed subscriber
  /// registration, so the relay dropped its introduce (`cookie_unknown`) and
  /// reverse-direction (incoming) delivery silently failed. Deriving the cookie
  /// from our node_id makes it stable across instances + restarts → exactly one
  /// publisher entry, one slot, one cookie everywhere. The node_id is public
  /// (it IS the ad's key), so this leaks nothing.
  late final Uint8List _cookie = _deriveCookie(_me);

  Timer? _drainTimer;
  bool _draining = false;
  // ---- Conversation burst window ("hot" mode) ----------------------------
  // Dialogs are bursty: after one message, the next usually follows within
  // seconds. While hot, the drain polls at [hotDrainInterval] and empty drains
  // do NOT escalate the idle back-off; the window is (re)armed by mail that
  // actually arrived or by the user sending something (noteActivity), and
  // expires on its own, so a genuinely idle client never pays the fast
  // cadence. This is the battery guard: cost is strictly proportional to
  // user-visible activity.
  //
  // A live inbound frame deliberately does NOT arm it — see [nudgeDrain].
  // It used to, on the reasoning that a frame means a conversation; measured
  // on a phone paired with a desktop, the identity's own sync beacons arrive
  // every ~20 s and held the window open indefinitely, so an idle pair polled
  // at the burst cadence forever.
  DateTime? _hotUntil;

  /// Fast poll cadence while a conversation is active. Mutable for tests.
  Duration hotDrainInterval = const Duration(seconds: 3);

  /// How long one activity signal keeps the fast cadence armed. Each new
  /// signal re-arms the full window, so an ongoing dialog stays hot; two
  /// minutes of silence returns to the idle interval + exponential back-off.
  Duration hotWindow = const Duration(minutes: 2);

  bool get _isHot {
    final until = _hotUntil;
    return until != null && _elapsedNow().isBefore(until);
  }

  void _heat() => _hotUntil = _elapsedNow().add(hotWindow);
  // Back off draining a relay that keeps returning nothing (e.g. one that never
  // answers FETCH): its per-drain timeout periodically stalled the shared IPC
  // and froze the UI. After an empty/failed drain we skip the next 2^streak
  // ticks, bounded so the total gap never exceeds [kMaxIdleDrainGap].
  int _emptyDrainStreak = 0;
  int _drainSkips = 0;
  // Fixed, low back-off after an UNREACHABLE drain (no relay answered). Unlike a
  // confirmed-empty inbox this does not escalate: we don't know whether mail is
  // waiting, so we keep polling within seconds (here: skip one tick ≈ one extra
  // drain interval between attempts) rather than the exponential idle back-off.
  static const int _failureBackoffSkips = 1;
  // Set once the underlying veil handle is permanently closed (the node rebooted
  // out from under this service). Retrying is futile on a dead handle, so we stop
  // the timer instead of busy-looping; a fresh stack rebuild starts a NEW mailbox
  // on the live transport (see messagingServiceProvider).
  bool _handleDead = false;
  bool _disposed = false;
  final Completer<void> _disposeSignal = Completer<void>();
  Future<void>? _startInFlight;
  List<NodeId>? _pendingStartRelays;
  Completer<void>? _startChanged;
  Completer<void>? _wakeMaintenance;
  Future<void>? _maintenanceInFlight;
  final _controlWaiters = <void Function()>{};

  Future<T> _awaitControl<T>(Future<T> operation) async {
    final stopped = Completer<T>();
    void retire() {
      if (!stopped.isCompleted) {
        stopped.completeError(StateError('mailbox retired'));
      }
    }

    _controlWaiters.add(retire);
    try {
      return await Future.any([
        operation,
        stopped.future,
      ]).timeout(const Duration(seconds: 8));
    } finally {
      _controlWaiters.remove(retire);
    }
  }

  Future<void> _scheduledMaintenance(Future<void> Function() work) async {
    if (_maintenanceInFlight != null || _shouldYieldScheduledDrain) return;
    final wake = _wakeMaintenance = Completer<void>();
    late final Future<void> pending;
    pending = Future<void>.sync(work).whenComplete(() {
      if (identical(_maintenanceInFlight, pending)) _maintenanceInFlight = null;
    });
    _maintenanceInFlight = pending;
    try {
      await Future.any([pending, wake.future]);
    } finally {
      if (identical(_wakeMaintenance, wake)) _wakeMaintenance = null;
    }
  }

  Completer<void>? _registrationAdmission;
  Completer<void>? _drainCompletion;
  Completer<void>? _drainCancellation;
  Completer<void>? _yieldAcknowledgements;
  // Relay candidates kept so the periodic tick can KEEP retrying registration
  // until one resolves (a relay's published key can appear minutes after we
  // first look — e.g. a just-restarted relay), not just during start()'s window.
  List<NodeId> _relays = const [];
  final Stopwatch _relayProbeClock = Stopwatch()..start();
  final Map<String, Duration> _relayProbeRetryAfter = {};
  static const _relayProbeRetryDelay = Duration(seconds: 30);

  // The relay we actually REGISTERED a mailbox publisher with. The drain fetches
  // straight from here instead of re-resolving our own rendezvous ad over the
  // DHT each poll (that lookup times out on mobile and stranded pending mail).
  NodeId? _registeredRelay;

  // Candidate relays whose KEM key we have successfully resolved + cached, so the
  // drain can fetch them DIRECT. A SENDER may deposit offline mail at ANY relay
  // the recipient published, including a still-valid slot from a previous
  // session. Draining every warmed candidate collects a
  // deposit even when it landed on a relay other than [_registeredRelay]. Only
  // warmed candidates are drained — one without a known key would burn a 5s fetch
  // timeout on the (always-failing) relay self-resolve fallback.
  final Set<String> _warmedRelays = {};
  final Set<NodeId> _unpolledRelays = {};
  bool _discoveryDrainRequested = false;
  // Bounds the eager warm-retry loop so a permanently-unresolvable candidate (a
  // down seed) doesn't trigger a resolve every tick forever. ~2 min at 10s.
  int _warmAttempts = 0;
  static const int _maxWarmAttempts = 12;
  // Bounds the "cover the REMAINING candidates with a KEM publisher" retries
  // after the first registration stuck — same rationale as the warm bound.
  int _registerAttempts = 0;
  static const int _maxRegisterAttempts = 12;
  // Rotates through the unwarmed candidates so a down one doesn't starve warming
  // of the others (we warm only ONE per tick to keep the UI isolate responsive).
  int _warmCursor = 0;

  /// Whether a successfully registered publisher still has a usable key.
  @override
  bool get isRegistered {
    if (_disposed || _handleDead) return false;
    return _relays.any(_hasCurrentPublisher);
  }

  bool _hasCurrentPublisher(NodeId relay) {
    final nowUnix = _now().millisecondsSinceEpoch ~/ 1000;
    final expiry = _publisherRegistrations[relay]?.validUntilUnix;
    return expiry != null && (expiry == 0 || expiry > nowUnix);
  }

  void _updateRegisteredRelay() {
    final current = _registeredRelay;
    if (current != null &&
        _relays.contains(current) &&
        _hasCurrentPublisher(current)) {
      return;
    }
    _registeredRelay = _relays.where(_hasCurrentPublisher).firstOrNull;
  }

  /// Advertise mailbox hosts from [relays] and begin draining. The network
  /// transport checks for a signed FETCH response before registration.
  /// Refreshing a fully registered set keeps the existing drain schedule.
  /// Use [nudgeDrain] to check mail immediately when connectivity returns.
  Future<void> start({required List<NodeId> relays}) {
    if (_handleDead || _disposed) return Future<void>.value();
    final running = _startInFlight;
    if (running != null) {
      final requested = (_pendingStartRelays ?? _relays)
          .map((r) => r.hex)
          .toSet();
      final next = relays.map((r) => r.hex).toSet();
      if (requested.length != next.length || !requested.containsAll(next)) {
        _pendingStartRelays = List.of(relays);
        final changed = _startChanged;
        if (changed != null && !changed.isCompleted) changed.complete();
      }
      return running;
    }
    _pendingStartRelays = List.of(relays);
    final completion = Completer<void>();
    _startInFlight = completion.future;
    unawaited(_applyPendingStarts(completion));
    return completion.future;
  }

  Future<void> _applyPendingStarts(Completer<void> completion) async {
    try {
      while (!_disposed && !_handleDead && _pendingStartRelays != null) {
        final relays = _pendingStartRelays!;
        _pendingStartRelays = null;
        await _start(relays);
      }
      completion.complete();
    } catch (error, stack) {
      completion.completeError(error, stack);
    } finally {
      _startInFlight = null;
    }
  }

  Future<void> _start(List<NodeId> relays) async {
    final candidateIds = relays.map((relay) => relay.hex).toSet();
    final candidatesChanged =
        candidateIds.length != _relays.length ||
        _relays.any((relay) => !candidateIds.contains(relay.hex));
    if (_drainTimer != null && candidateIds.isNotEmpty && !candidatesChanged) {
      final nowUnix = _now().millisecondsSinceEpoch ~/ 1000;
      if (_relays.every((relay) {
        final expiry = _publisherRegistrations[relay]?.validUntilUnix;
        return expiry != null && (expiry == 0 || expiry > nowUnix);
      })) {
        // Rediscovery of the same registered relays does not advance the
        // idle polling schedule. Reconnects and deposit wakes have their
        // own explicit drain signals.
        return;
      }
    }
    // Give a changed candidate set its own retry budget. Retain already
    // warmed keys so a relay moving briefly out of view does not turn every
    // discovery change into an extra inbox poll.
    if (candidatesChanged) {
      _warmAttempts = 0;
      _registerAttempts = 0;
    }
    // Keep the mailbox candidates in a stable order across restarts.
    _relays = relaysByXorDistance(_me, relays);
    _relayProbeRetryAfter.removeWhere((id, _) => !candidateIds.contains(id));
    _updateRegisteredRelay();
    // Prefer the relay we registered at LAST session (persisted) so we re-pick
    // the SAME relay first instead of drifting to another resolvable candidate —
    // drift leaves a stale ad slot at the old relay that a sender can still
    // deposit to. It still has to resolve; if the relay is gone we fall straight
    // through to the XOR order. No-op when there's no cache (loopback/dev).
    NodeId? cachedPreferred;
    try {
      if (_relayKeyCache != null) {
        cachedPreferred = await _awaitControl(
          _relayKeyCache.getPreferredRelay(),
        );
      }
    } catch (_) {}
    if (_disposed || _handleDead) return;
    final preferred = cachedPreferred;
    if (preferred != null && _relays.any((r) => r.hex == preferred.hex)) {
      _relays = [preferred, ..._relays.where((r) => r.hex != preferred.hex)];
    }
    _eventSub ??=
        observeNativeStream<VeilEvent>(
          () => _disposed || _handleDead
              ? const Stream.empty()
              : _client.events(),
          onRegistrationFailure: () =>
              diagnosticJournal.recordTransportEventRegistrationFailure(
                TransportEventSource.mailbox,
              ),
          onUnexpectedSourceClosed: _markHandleDead,
        ).listen(
          (event) {
            final status = event.sdkReceiveStatus;
            if (status != null && status.endReason != 0) {
              _markHandleDead();
              return;
            }
            if (event.kind == VeilEventKind.eventsLagged &&
                event.payload.isEmpty) {
              if (!_handleDead) nudgeDrain();
              return;
            }
            if (event.kind == VeilEventKind.sessionAdmitted &&
                event.payload.isEmpty) {
              final admission = _registrationAdmission;
              if (admission != null && !admission.isCompleted) {
                admission.complete();
              }
            } else if (event.kind == VeilEventKind.mailboxWake) {
              if (event.payload.isEmpty) {
                onDepositWake();
              } else if (event.payload.length == 32) {
                onDepositWake(relay: NodeId(event.payload));
              }
            }
          },
          onError: (Object error) {
            devLog(
              () =>
                  'xVeil[mailbox]: event stream failed (${error.runtimeType})',
            );
          },
        );
    devLog(
      () =>
          'xVeil[mailbox]: start — ${relays.length} relay candidate(s), '
          'me=${_me.short}, alreadyRegistered=$isRegistered',
    );
    if (candidatesChanged &&
        _registeredRelay != null &&
        !backgroundDrainPaused) {
      // Resolve and confirm new publishers before the drain warms their
      // keys. The same authenticated key can serve both operations.
      await _tryRegister();
    }
    // Resolving a relay's KEM key is a DHT FIND_VALUE; right after the node
    // connects its routing table is barely warm, so the first attempt often
    // returns null even though the relay DOES advertise an entry. A quick
    // backoff (≈0,4,8,16s) catches the warm-up case fast; thereafter the
    // periodic drain tick KEEPS retrying registration (see [_drainTick]) until a
    // relay resolves — so a relay whose key only appears later (e.g. a restarted
    // seed) is still picked up. Idempotent; stops as soon as one sticks.
    const backoffSecs = [0, 4, 8, 16];
    for (
      var attempt = 0;
      attempt < backoffSecs.length &&
          _registeredRelay == null &&
          _relays.isNotEmpty;
      attempt++
    ) {
      if (backoffSecs[attempt] > 0) {
        await _waitForRegistrationRetry(
          Duration(seconds: backoffSecs[attempt]),
          listenForAdmission: attempt == backoffSecs.length - 1,
        );
      }
      if (_disposed || _handleDead || _pendingStartRelays != null) return;
      if (_registeredRelay != null) break;
      await _tryRegister();
    }
    if (_disposed || _handleDead) return;
    devLog(() => 'xVeil[mailbox]: start done — registered=$isRegistered');
    final firstDrain = _drainTimer == null;
    if (firstDrain) _armDrainLoop();
    if (firstDrain) {
      unawaited(_drainTick());
    } else if (candidatesChanged || _unpolledRelays.isNotEmpty) {
      _discoveryDrainRequested = true;
      unawaited(_drainTick(discoveryOnly: true));
    }
  }

  Future<void> _waitForRegistrationRetry(
    Duration delay, {
    required bool listenForAdmission,
  }) async {
    final scheduled = Completer<void>();
    final timer = Timer(delay, scheduled.complete);
    if (_pendingStartRelays != null) {
      timer.cancel();
      return;
    }
    final admission = listenForAdmission ? Completer<void>() : null;
    final changed = _startChanged = Completer<void>();
    _registrationAdmission = admission;
    try {
      await Future.any<void>([
        scheduled.future,
        _disposeSignal.future,
        changed.future,
        if (admission != null) admission.future,
      ]);
      if (admission?.isCompleted == true &&
          !scheduled.isCompleted &&
          !_disposed &&
          !_handleDead &&
          _pendingStartRelays == null) {
        // A just-admitted session can supply the missing anonymous reply
        // path. Try once early and keep the original retry if it fails.
        await _tryRegister();
        if (_registeredRelay == null && !_handleDead) {
          await Future.any<void>([
            scheduled.future,
            _disposeSignal.future,
            changed.future,
          ]);
        }
      }
    } finally {
      timer.cancel();
      _registrationAdmission = null;
      _startChanged = null;
    }
  }

  StreamSubscription<VeilEvent>? _eventSub;

  // Wakes received during a fetch need another pass. Null represents a full
  // poll for a legacy wake or an unreachable named relay.
  final _pendingWakeRelays = <NodeId?>{};
  final _interruptedWakeRelays = <NodeId>{};
  final _wakeFollowups = <NodeId, Timer>{};
  // Relays coalesce wakes for two seconds. One fetch after that window covers
  // a second deposit that landed after the immediate fetch had finished.
  static const _wakeFollowupDelay = Duration(seconds: 2);

  /// A relay told us a deposit just landed ([VeilEventKind.mailboxWake]) —
  /// Fetch from that relay immediately. An older local daemon supplies no
  /// relay ID, so keep the full drain and burst window for that event.
  void onDepositWake({NodeId? relay}) {
    if (backgroundDrainPaused ||
        _disposed ||
        _handleDead ||
        _drainTimer == null) {
      return;
    }
    if (relay == null) {
      _heat();
      _drainSkips = 0;
      _emptyDrainStreak = 0;
      _armDrainLoop();
    } else if (!_relays.contains(relay) &&
        !_publisherRegistrations.containsKey(relay)) {
      return;
    } else {
      _wakeFollowups.remove(relay)?.cancel();
      _wakeFollowups[relay] = Timer(_wakeFollowupDelay, () {
        _wakeFollowups.remove(relay);
        if (!backgroundDrainPaused && !_disposed && !_handleDead) {
          _queueWakeDrain(relay);
        }
      });
    }
    _queueWakeDrain(relay);
  }

  void _queueWakeDrain(NodeId? relay) {
    _pendingWakeRelays.add(relay);
    final maintenance = _wakeMaintenance;
    if (maintenance != null && !maintenance.isCompleted) maintenance.complete();
    final ackWait = _yieldAcknowledgements;
    if (relay != null && ackWait != null && !ackWait.isCompleted) {
      ackWait.complete();
    }
    _yieldSliceCollection();
    unawaited(_drainTick());
  }

  void _yieldSliceCollection() {
    if (_collectingFromRelay != null &&
        _pendingWakeRelays.whereType<NodeId>().isNotEmpty) {
      _cancelDrain();
    }
  }

  /// (Re)arm the self-scheduling drain loop at the CURRENT cadence — the hot
  /// burst interval while a conversation window is open, the idle interval
  /// otherwise. Self-scheduling (vs a fixed [Timer.periodic]) is what lets the
  /// cadence follow the hot window without stacking timers; the loop stops
  /// whenever [_drainTimer] is cleared (dispose / dead handle).
  void _armDrainLoop() {
    if (_disposed || _handleDead) return;
    _drainTimer?.cancel();
    _drainTimer = Timer(_isHot ? hotDrainInterval : _drainInterval, () {
      unawaited(
        _drainTick().whenComplete(() {
          if (_drainTimer != null && !_disposed && !_handleDead) {
            _armDrainLoop();
          }
        }),
      );
    });
  }

  // Veil stops renewing an advertisement when its relay key expires.
  // Start checking ten minutes early, one candidate per idle timer tick.
  static const _publisherRefreshLead = Duration(minutes: 10);
  static const _publisherRefreshGap = Duration(minutes: 1);
  static const _unstampedPublisherRefreshGap = Duration(minutes: 15);
  final _publisherRegistrations =
      <NodeId, ({
        Uint8List key,
        int validUntilUnix,
        DateTime refreshAfter,
        DateTime retryAfter,
      })>{};
  final _registeringRelays = <NodeId>{};

  /// Try unregistered candidates. Lease renewal has its own schedule and
  /// keeps running even after the bounded initial registration attempts.
  Future<void> _tryRegister() async {
    for (final relay in _relays) {
      if (_disposed || _handleDead || _pendingWakeRelays.isNotEmpty) return;
      if (!_hasCurrentPublisher(relay)) await _register(relay);
    }
  }

  Future<void> _renewDuePublisher() async {
    final now = _elapsedNow();
    final wall = _now();
    NodeId? due;
    DateTime? earliest;
    for (final relay in _relays) {
      final registration = _publisherRegistrations[relay];
      if (registration == null || now.isBefore(registration.retryAfter)) {
        continue;
      }
      final refreshAfter = registration.refreshAfter;
      // A correction forward may bring the signed expiry closer than the
      // original projection. Re-resolve early, but keep the elapsed retry gap.
      final expiryNear = registration.validUntilUnix > 0 &&
          DateTime.fromMillisecondsSinceEpoch(
            registration.validUntilUnix * 1000,
          ).difference(wall) <= _publisherRefreshLead;
      if ((!now.isBefore(refreshAfter) || expiryNear) &&
          (earliest == null || refreshAfter.isBefore(earliest))) {
        due = relay;
        earliest = refreshAfter;
      }
    }
    if (due != null) await _register(due);
  }

  Future<void> _register(NodeId relay) async {
    if (_disposed || _handleDead || _registeringRelays.contains(relay)) return;
    final previous = _publisherRegistrations[relay];
    final now = _elapsedNow();
    if (previous != null) {
      final gap = previous.validUntilUnix == 0
          ? _unstampedPublisherRefreshGap
          : _publisherRefreshGap;
      // Space failures as well as successes. The next timer tick can service
      // another due relay even if this one is unreachable.
      _publisherRegistrations[relay] = (
        key: previous.key,
        validUntilUnix: previous.validUntilUnix,
        refreshAfter: now.add(gap),
        retryAfter: now.add(gap),
      );
    } else {
      final retryAfter = _relayProbeRetryAfter[relay.hex];
      if (retryAfter != null && _relayProbeClock.elapsed < retryAfter) return;
    }

    _registeringRelays.add(relay);
    var fromFresh = false;
    try {
      final resolved = await _awaitControl(
        _client.lookupRelayX25519(relay.bytes),
      );
      fromFresh = resolved != null;
      final kemValidUntil = resolved?.validUntilUnix ?? 0;
      if (previous != null) {
        // A cached key may bootstrap a new registration. It cannot extend a
        // lease; a previously verified expiry must never become unknown.
        if (resolved == null ||
            (previous.validUntilUnix > 0 && kemValidUntil == 0) ||
            (constantTimeBytesEquality.equals(previous.key, resolved.key) &&
                kemValidUntil <= previous.validUntilUnix)) {
          return;
        }
      }
      if (_disposed || _handleDead) return;
      final kem =
          resolved?.key ??
          (_relayKeyCache == null
              ? null
              : await _awaitControl(_relayKeyCache.get(relay)));
      if (kem == null || _disposed || _handleDead) {
        // No fresh resolve and no usable cached key — a later start()/reconnect
        // retries.
        if (kem == null) {
          devLog(
            () =>
                'xVeil[mailbox]: relay ${relay.short} — KEM key NOT resolved '
                '(no relay-dir entry, no cached key); skipping',
          );
        }
        return;
      }
      final confirm = _confirmRelay;
      if (previous != null && backgroundDrainPaused) return;
      if (kemValidUntil > 0 &&
          kemValidUntil <= _now().millisecondsSinceEpoch ~/ 1000) {
        return;
      }
      if (confirm != null && !await _awaitControl(confirm(relay, kem))) {
        if (previous == null) {
          _relayProbeRetryAfter[relay.hex] =
              _relayProbeClock.elapsed + _relayProbeRetryDelay;
        }
        devLog(
          () => 'xVeil[mailbox]: relay ${relay.short} did not answer FETCH',
        );
        return;
      }
      if (_disposed ||
          _handleDead ||
          (previous != null && backgroundDrainPaused) ||
          !_relays.contains(relay) ||
          (kemValidUntil > 0 &&
              kemValidUntil <= _now().millisecondsSinceEpoch ~/ 1000)) {
        return;
      }
      _relayProbeRetryAfter.remove(relay.hex);
      await _awaitControl(
        _client.registerRendezvousPublisher(
          rendezvousNodeId: relay.bytes,
          authCookie: _cookie,
          // 1h, matching veil's built-in receiver task (RENDEZVOUS_AD_VALIDITY_SECS
          // =3600). The maintenance tick republishes our live entry well within the
          // window, so reachability is unaffected — but a relay we STOP advertising
          // (failover/relay change) now has its stale ad expire in ≤1h instead of
          // lingering 24h, shrinking the window in which a sender can deposit to a
          // relay we no longer drain. (Union-drain already collects such deposits;
          // this just bounds how long the drift set stays large.)
          validityWindowSecs: 3600,
          relayKemAlgo: 0,
          relayKemPk: kem,
          // Clipped by the daemon: an ad must not go on advertising a key past
          // the point that key stops being the relay's.
          relayKemValidUntilUnix: kemValidUntil,
        ),
      );
      if (_disposed || _handleDead || !_relays.contains(relay)) return;
      final elapsed = _elapsedNow();
      final retryGap = kemValidUntil == 0
          ? _unstampedPublisherRefreshGap
          : _publisherRefreshGap;
      var refreshDelay = retryGap;
      if (kemValidUntil > 0) {
        final beforeExpiry =
            DateTime.fromMillisecondsSinceEpoch(
              kemValidUntil * 1000,
            ).difference(_now()) -
            _publisherRefreshLead;
        if (beforeExpiry > refreshDelay) refreshDelay = beforeExpiry;
      }
      final refreshAfter = elapsed.add(refreshDelay);
      _publisherRegistrations[relay] = (
        key: Uint8List.fromList(kem),
        validUntilUnix: kemValidUntil,
        refreshAfter: refreshAfter,
        retryAfter: elapsed.add(retryGap),
      );
      if (_registeredRelay == null) {
        _registeredRelay = relay; // drain anchor (no DHT re-resolve per poll)
        _unpolledRelays.add(relay);
        // Remember this relay so the next session re-picks it first (Fix 4).
        unawaited(_relayKeyCache?.setPreferredRelay(relay) ?? Future.value());
      }
      if (fromFresh) {
        // Persist the freshly-verified key for a future cold start.
        final write = _relayKeyCache?.put(
          relay,
          kem,
          validUntilUnix: kemValidUntil,
        );
        if (previous == null) {
          unawaited(write);
        } else {
          if (write != null) await _awaitControl(write);
        }
      }
      devLog(
        () =>
            'xVeil[mailbox]: REGISTERED rendezvous publisher @ relay '
            '${relay.short} (me=${_me.short} reachable by node_id now; '
            'key=${fromFresh ? "fresh" : "cached"})',
      );
    } catch (e) {
      devLog(() => 'xVeil[mailbox]: register @ ${relay.short} FAILED: $e');
      if (previous == null && !fromFresh && !_disposed) {
        // We registered with a cached key and it failed — it may be stale; drop
        // it so the next tick resolves fresh instead of reusing a bad key.
        unawaited(_relayKeyCache?.evict(relay) ?? Future.value());
      }
      // A closed handle never recovers on this transport — stop the retry loop
      // so we don't spam every drain tick. The provider rebuilds a fresh mailbox
      // when the stack comes back up.
      if (e is LocalIpcClosed ||
          (e is VeilException && e.isClosed) ||
          e.toString().contains('handle already closed')) {
        _markHandleDead();
      }
    } finally {
      _registeringRelays.remove(relay);
    }
  }

  void _markHandleDead() {
    if (_disposed || _handleDead) return;
    _handleDead = true;
    _cancelDrain();
    _drainTimer?.cancel();
    _drainTimer = null;
    for (final timer in _wakeFollowups.values) {
      timer.cancel();
    }
    _wakeFollowups.clear();
    _pendingWakeRelays.clear();
    _interruptedWakeRelays.clear();
    _pendingDrainNudge = false;
    _pendingStartRelays = null;
    final start = _startChanged;
    if (start != null && !start.isCompleted) start.complete();
    final wake = _wakeMaintenance;
    if (wake != null && !wake.isCompleted) wake.complete();
    for (final retire in _controlWaiters.toList()) {
      retire();
    }
    devLog(
      () => 'xVeil[mailbox]: local channel closed; wait for a fresh owner',
    );
  }

  /// Seal [payload] (the same `WireEnvelope` bytes we'd send live) for offline
  /// [recipient] under [contentId] (the message uuid) and deposit it at the
  /// recipient's advertised relay. Best-effort: throws on no-route / no relay so
  /// the caller's outbox retries.
  @override
  Future<void> stash({
    required NodeId recipient,
    required Uint8List payload,
    required Uint8List contentId,
  }) {
    return _orchestrator.stash(
      me: _me,
      recipient: recipient,
      appId: chatAppIdFor(recipient),
      endpointId: veilChatEndpointId,
      data: payload,
      contentId: contentId,
    );
  }

  /// Resolve + cache the KEM key of ONE not-yet-warmed candidate relay so the
  /// drain can fetch it DIRECT (key-given). [lookupRelayX25519] is a one-hop
  /// relay-dir query to a connected relay (NOT a recursive DHT walk), but we still
  /// do at most ONE per drain tick to keep the UI isolate responsive (warming all
  /// candidates + the 8s own-ad self-resolve in a single tick caused ANRs). Over a
  /// few ticks every candidate gets warmed; the registered relay drains meanwhile.
  Future<void> _warmNextCandidate() async {
    final cache = _relayKeyCache;
    if (cache == null) return;
    final unwarmed = _relays
        .where((r) => !_warmedRelays.contains(r.hex))
        .toList();
    if (unwarmed.isEmpty) return;
    final relay = unwarmed[_warmCursor++ % unwarmed.length];
    try {
      // Registering a publisher already resolved and confirmed this key. A
      // matching, unexpired cache entry can carry the drain without a second
      // network lookup on the same connection.
      final registered = _publisherRegistrations[relay];
      if (registered != null) {
        Uint8List? cached;
        try {
          cached = await _awaitControl(cache.get(relay));
        } catch (_) {
          // A cache read failure still permits the ordinary network lookup.
        }
        if (_disposed || _handleDead) return;
        if (cached != null &&
            constantTimeBytesEquality.equals(registered.key, cached)) {
          _recordWarmedRelay(relay);
          return;
        }
      }
      final resolved = await _awaitControl(
        _client.lookupRelayX25519(relay.bytes),
      );
      final kem = resolved?.key;
      if (kem != null && kem.length == 32) {
        if (_disposed || _handleDead) return;
        await _awaitControl(
          cache.put(relay, kem, validUntilUnix: resolved!.validUntilUnix),
        );
        if (!_disposed && !_handleDead) _recordWarmedRelay(relay);
      }
    } catch (_) {
      // best-effort — fetch() skips a relay without a known key
    }
  }

  void _recordWarmedRelay(NodeId relay) {
    if (_warmedRelays.add(relay.hex)) _unpolledRelays.add(relay);
  }

  // Debounce so a burst of inbound frames triggers at most one extra drain per
  // window (a live chat exchange is many small frames a second).
  DateTime? _lastNudge;
  bool _pendingDrainNudge = false;
  static const Duration _nudgeDebounce = Duration(seconds: 2);

  /// Hand one drained message to the app.
  ///
  /// The one attribution in this app that is already proven rather than
  /// claimed: `m.sender` is the orchestrator's `verifiedSender`, recovered from
  /// the blob's sidecar and confirmed by the auth-deliver signature — never the
  /// relay's wire hint. So this path states [SenderProvenance.signed] and means
  /// it (audit X/V-01).
  /// Hand a drained blob to the app and answer whether the app TOOK it.
  ///
  /// `false` only for a refusal that is this device's own (see
  /// [InboundMessage.onDeclined]); the drain then leaves the blob at the relay
  /// instead of acking it away from our other devices.
  ///
  /// Completion without a local refusal transfers responsibility. A pending,
  /// failed or retired delivery cannot authorize deletion of every relay copy.
  /// The deadline bounds the drain; it does not cancel the application future
  /// or turn its eventual completion into a retroactive ACK.
  final _drainedDeliveries = <Object>{};

  Future<bool> _deliverDrained(DrainedMessage m) async {
    final key = (
      m.sender.hex,
      crypto.sha256.convert(m.contentId).toString(),
      crypto.sha256.convert(m.appId).toString(),
      m.endpointId,
      crypto.sha256.convert(m.data).toString(),
    );
    if (_drainedDeliveries.contains(key) || _drainedDeliveries.length >= 64) {
      return false; // Leave the relay copy alive while its owner is pending.
    }
    _drainedDeliveries.add(key);
    final verdict = Completer<bool>();
    void settle(bool taken) {
      if (!verdict.isCompleted) verdict.complete(taken);
    }

    unawaited(
      Future<void>.sync(
            () => _deliver(
              InboundMessage(
                src: m.sender,
                payload: m.data,
                provenance: SenderProvenance.signed,
                onDeclined: (reason) {
                  devLog(
                    () =>
                        'xVeil[mailbox]: declined a drained message from '
                        '${m.sender.short} — $reason',
                  );
                  settle(false);
                },
              ),
            ),
          )
          .then(
            (_) => settle(!_disposed),
            onError: (Object e) {
              devLog(
                () =>
                    'xVeil[mailbox]: delivery of a drained message from '
                    '${m.sender.short} FAILED (${e.runtimeType}); retaining relay copy',
              );
              settle(false);
            },
          )
          .whenComplete(() => _drainedDeliveries.remove(key)),
    );
    return verdict.future.timeout(_verdictWindow, onTimeout: () => false);
  }

  /// Bound time spent waiting for local durable processing. A timeout leaves
  /// the blob at its relay; the orchestrator's existing refused-copy backoff
  /// prevents that copy from starving the remaining inbox.
  static const _verdictWindow = Duration(seconds: 3);

  /// A peer is provably LIVE-reachable right now (we just received a frame from
  /// it), so a message it stashed for us is likely already sitting at the relay
  /// — drain NOW instead of waiting out the idle exponential back-off.
  ///
  /// This is the latency lever for the desktop→phone case where the live
  /// rendezvous introduce is being dropped (`cookie_unknown`) but the sender's
  /// other live frames (acks, sync beacons) still arrive: without it the stashed
  /// message surfaces only on the next idle drain (~30 s on the stand); with it,
  /// within the debounce window (~seconds). Cheap + self-limiting: one fetch
  /// round, debounced, after any fetch that was already in flight.
  @override
  void nudgeDrain() {
    if (backgroundDrainPaused ||
        _disposed ||
        _handleDead ||
        _drainTimer == null) {
      return;
    }
    // Deliberately does NOT open the burst window. A live frame proves the
    // peer is reachable; it does not prove a person is talking. The frames
    // that arrive on their own — acks, and the sync beacons another device of
    // this same identity emits every few seconds — would otherwise re-arm the
    // window forever, and a phone paired with a desktop would pay the fast
    // cadence for as long as both are online, with nobody using either. If
    // there really was mail behind this frame, the drain below finds it and
    // the gotMail branch opens the window on evidence instead of on a guess.
    _armDrainLoop();
    final now = _elapsedNow();
    final last = _lastNudge;
    if (last != null && now.difference(last) < _nudgeDebounce) return;
    _lastNudge = now;
    // The current fetch can still apply its empty-result backoff. Skip it
    // when the next full fetch starts, retaining the learned empty streak.
    _pendingDrainNudge = true;
    unawaited(_drainTick());
  }

  /// The user just SENT something (message / file / request): a reply tends to
  /// follow within seconds, but it almost always arrives as mailbox mail here
  /// (the live introduce toward us may be down — that's the whole point), so
  /// poll fast for [hotWindow]. No immediate drain: the reply physically can't
  /// be at the relay yet; the first hot tick a few seconds out is the earliest
  /// useful probe. Bounded battery cost: the window only exists around real
  /// user actions and expires on silence.
  @override
  void noteActivity() {
    if (backgroundDrainPaused ||
        _disposed ||
        _handleDead ||
        _drainTimer == null) {
      return;
    }
    _heat();
    _drainSkips = 0;
    _emptyDrainStreak = 0;
    _armDrainLoop(); // re-arm NOW at the hot cadence (a pending idle-interval
    // timer would otherwise delay the first fast poll by up to _drainInterval)
  }

  bool _backgroundDrainPaused = false;

  @override
  bool get backgroundDrainPaused => _backgroundDrainPaused;

  @override
  set backgroundDrainPaused(bool value) {
    if (_backgroundDrainPaused == value) return;
    _backgroundDrainPaused = value;
    if (value) _cancelDrain();
    if (!value && !_disposed && !_handleDead && _drainTimer != null) {
      // A call can last longer than the idle backoff. Once media releases the
      // gate, look for mail promptly instead of waiting several more minutes.
      _drainSkips = 0;
      _emptyDrainStreak = 0;
      if (_draining) _pendingDrainNudge = true;
      unawaited(_drainTick());
    }
  }

  void _cancelDrain() {
    final cancellation = _drainCancellation;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
  }

  Future<void> _drainTick({bool discoveryOnly = false}) {
    if (backgroundDrainPaused) return Future<void>.value();
    if (_draining || _disposed || _handleDead) return Future<void>.value();
    _draining = true;
    final completion = Completer<void>();
    _drainCompletion = completion;
    _drainCancellation = Completer<void>();
    _yieldAcknowledgements = Completer<void>();
    final wakeRelays = _pendingWakeRelays.whereType<NodeId>().toList();
    final hasWake = _pendingWakeRelays.isNotEmpty;
    final targetedWake =
        wakeRelays.isNotEmpty && !_pendingWakeRelays.contains(null);
    _pendingWakeRelays.clear();
    final nudged = _pendingDrainNudge && !targetedWake;
    if (!targetedWake) {
      _discoveryDrainRequested = false;
      _pendingDrainNudge = false;
      if (nudged) _drainSkips = 0;
    }
    final drain = targetedWake
        ? _runWakeDrain(wakeRelays)
        : _runDrainTick(discoveryOnly: discoveryOnly && !hasWake && !nudged);
    return drain.whenComplete(() {
      _cancelDrain();
      _drainCancellation = null;
      _yieldAcknowledgements = null;
      _draining = false;
      if (identical(_drainCompletion, completion)) _drainCompletion = null;
      if (!completion.isCompleted) completion.complete();
      // A wake that landed mid-pass names mail this pass may never have looked
      // for. Spend it before discovery work queued during this pass.
      if (_pendingWakeRelays.isEmpty && _interruptedWakeRelays.isNotEmpty) {
        _pendingWakeRelays.addAll(_interruptedWakeRelays);
        _interruptedWakeRelays.clear();
      }
      if (_pendingWakeRelays.isNotEmpty || _pendingDrainNudge) {
        if (discoveryOnly && !hasWake) _discoveryDrainRequested = true;
        unawaited(_drainTick());
      } else if (_discoveryDrainRequested) {
        unawaited(_drainTick(discoveryOnly: true));
      }
    });
  }

  Future<void> _runWakeDrain(List<NodeId> relays) async {
    // The named relay can serve the deposit without waiting for publisher
    // renewal or lookups for unrelated relays. Keep the scheduled wider poll
    // in place for any missed wake and keep its idle back-off independent.
    try {
      await _drainRelays(relays);
      if (_drainCancellation?.isCompleted == true) {
        if (!_disposed && !_handleDead) {
          _interruptedWakeRelays.addAll(
            relays.where((relay) => !_pendingWakeRelays.contains(relay)),
          );
        }
        return;
      }
      _unpolledRelays.removeAll(relays);
    } catch (_) {
      for (final relay in relays) {
        _wakeFollowups.remove(relay)?.cancel();
      }
      onDepositWake();
    }
  }

  NodeId? _collectingFromRelay;

  Future<List<DrainedMessage>> _drainRelays(List<NodeId> relays) =>
      _orchestrator.drain(
        me: _me,
        authCookie: Uint8List(0), // ignored on the network path
        ourCertVersion: _ourCertVersion,
        knownRelays: relays,
        cancelled: _drainCancellation?.future,
        yieldAcknowledgements: _yieldAcknowledgements?.future,
        onSliceCollection: (relay) {
          _collectingFromRelay = relay;
          if (relay != null) _yieldSliceCollection();
        },
        shouldContinue: () =>
            !backgroundDrainPaused &&
            !_disposed &&
            !_handleDead &&
            _drainCancellation?.isCompleted != true,
        // The messaging layer deduplicates by content ID. Deliver each blob
        // as soon as it opens, while the orchestrator drains the backlog.
        alreadyHave: (_) async => false,
        onMessage: _deliverDrained,
      );

  // Let the drain completion hand off to a queued deposit wake before doing
  // more maintenance or starting an unrelated inbox sweep.
  bool get _shouldYieldScheduledDrain =>
      _disposed ||
      _handleDead ||
      backgroundDrainPaused ||
      _pendingWakeRelays.isNotEmpty;

  Future<void> _runDrainTick({required bool discoveryOnly}) async {
    // Expiry is independent of whether recent inbox polls found mail.
    await _scheduledMaintenance(_renewDuePublisher);
    if (_shouldYieldScheduledDrain) return;
    _updateRegisteredRelay();
    final hadPublisher = _registeredRelay != null;
    if (!hadPublisher && _startInFlight == null) {
      // A missed inbox poll and an unpublished inbox have separate schedules.
      // Try to establish the first publisher even during inbox backoff.
      await _scheduledMaintenance(_tryRegister);
      if (_shouldYieldScheduledDrain) return;
      if (_registeredRelay != null) {
        _drainSkips = 0;
        _emptyDrainStreak = 0;
      }
    }
    // Warm candidate relay KEM keys BEFORE the back-off gate. The registered
    // relay keeps returning our un-openable dead blobs (recovered=empty), which
    // escalates the empty-drain back-off and would SKIP the body below — so if we
    // warmed there, we'd never discover the relay the deposit actually landed on
    // once back-off kicks in. One-hop resolves, bounded, and self-limiting once
    // every candidate is warmed.
    final unwarmed = _relays
        .where((relay) => !_warmedRelays.contains(relay.hex))
        .length;
    if (_registeredRelay != null &&
        unwarmed > 0 &&
        _warmAttempts < _maxWarmAttempts) {
      _warmAttempts++;
      // EVERY unwarmed candidate this pass, not one. One-per-tick stretched
      // full coverage across minutes of drain intervals — and a deposit
      // sitting at a not-yet-warmed relay is invisible for all of them
      // (measured: the sibling endpoint exchange took ~5 min of its
      // recovery exactly here, "drain start relays=<one>" while the frame
      // sat at the third relay). Each warm is one one-hop resolve; the ANR
      // this loop's predecessor caused came from stacking the lookups AND
      // the 8s own-ad self-resolve into one tick — a short breather between
      // lookups keeps the isolate responsive without giving up coverage.
      for (var left = unwarmed; left > 0; left--) {
        if (_shouldYieldScheduledDrain) return;
        final before = _warmedRelays.length;
        await _scheduledMaintenance(_warmNextCandidate);
        if (_shouldYieldScheduledDrain) return;
        if (_relays.every((relay) => _warmedRelays.contains(relay.hex))) break;
        if (_warmedRelays.length == before) {
          // No progress — the candidate did not resolve. Stop the pass here
          // (the next tick retries) instead of burning the remaining lookups
          // and breathers against relays that are down right now.
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    final fullSweep = !discoveryOnly && _drainSkips == 0;
    if (!discoveryOnly && _drainSkips > 0) _drainSkips--;
    // Once reachable, use the inbox cadence to fill the remaining ad slots.
    if (fullSweep &&
        hadPublisher &&
        _registerAttempts < _maxRegisterAttempts &&
        _relays.any((relay) => !_hasCurrentPublisher(relay))) {
      _registerAttempts++;
      await _scheduledMaintenance(_tryRegister);
      if (_shouldYieldScheduledDrain) return;
    }
    final drainSet = <NodeId>{
      ?_registeredRelay,
      ..._relays.where((relay) => _warmedRelays.contains(relay.hex)),
    };
    // Discovery can reveal a backlog on a new relay at any time. Check it
    // immediately while keeping the periodic schedule for already read inboxes.
    final drainRelays = fullSweep
        ? drainSet.toList()
        : drainSet.where(_unpolledRelays.contains).toList();
    if (!fullSweep && drainRelays.isEmpty) return;

    var gotMail = false;
    var unreachable = false;
    final publisherKeys = {
      for (final relay in drainRelays)
        relay: _publisherRegistrations[relay]?.key,
    };
    try {
      // Deduped union: the relay we registered at + the candidate relays whose
      // KEM key we have warmed. The deposit lands on whichever relay our freshest
      // KEM ad named, and on this network that is ALWAYS one of the bundled
      // candidates (the node's built-in receiver task and any stale prior-session
      // slot also pick from the same connected-relay pool). Draining them all
      // collects it — this closes the deposit-relay != drain-relay black hole
      // WITHOUT the own-ad DHT self-resolve (which returns 0 on mobile anyway and
      // blocked the UI isolate ~8s per refresh -> ANR). Empty only before
      // registration, where fetch() falls back to its own-ad self-resolve.
      final sw = Stopwatch()..start();
      devLog(
        () =>
            'xVeil[mailbox]: drain start relays='
            '${drainRelays.map((r) => r.short).join(",")} hot=$_isHot',
      );
      final recovered = await _drainRelays(drainRelays);
      if (_drainCancellation?.isCompleted == true) {
        if (_pendingWakeRelays.isNotEmpty) {
          if (fullSweep) {
            _pendingDrainNudge = true;
          } else {
            _discoveryDrainRequested = true;
          }
        }
        return;
      }
      _unpolledRelays.removeAll(drainRelays);
      devLog(
        () =>
            'xVeil[mailbox]: drain done recovered=${recovered.length} '
            'in ${sw.elapsedMilliseconds}ms',
      );
      // Already handed up one-by-one via `onMessage` above; the list is kept
      // only to decide heat and back-off below.
      gotMail = recovered.isNotEmpty;
    } on MailboxDrainUnreachable {
      // Every known relay failed to ANSWER (vs. a relay answering "empty"). We
      // do NOT know the mailbox is empty, so this must NOT inflate the idle
      // back-off — that conflation let a single transient (DHT self-resolve /
      // reply-circuit hiccup) suppress draining for minutes while a sender kept
      // depositing. Retry at a bounded, near-cadence interval instead.
      unreachable = true;
      for (final MapEntry(key: relay, value: key) in publisherKeys.entries) {
        if (key != null &&
            identical(_publisherRegistrations[relay]?.key, key)) {
          _publisherRegistrations.remove(relay);
        }
      }
      _updateRegisteredRelay();
    } catch (_) {
      // Other unexpected drain fault — treat like an unreachable transient (keep
      // polling), never like a confirmed-empty inbox.
      unreachable = true;
    } finally {
      // A preempted fetch never established that the mailbox was empty.
      if (_drainCancellation?.isCompleted != true) {
        if (gotMail) {
          // Mail delivered — clear all back-off and re-poll promptly (more may be
          // queued at the relay), and open the burst window: an incoming message
          // is the strongest predictor that another follows within seconds.
          _heat();
          _emptyDrainStreak = 0;
          _drainSkips = 0;
          if (_drainTimer != null) {
            _armDrainLoop(); // switch to the hot cadence NOW
          }
        } else if (unreachable) {
          // Transient: bounded retry. Don't touch the idle streak (a relay never
          // confirmed empty), and cap the skip low so pending mail is stranded for
          // seconds, not minutes — while still spacing the (up to fetch-timeout)
          // IPC sends enough not to stall the UI every tick.
          if (fullSweep || _drainSkips > _failureBackoffSkips) {
            _drainSkips = _failureBackoffSkips;
          }
        } else if (fullSweep && _isHot) {
          // Empty, but a conversation window is open: keep polling every hot
          // tick — "empty right now" is expected while we WAIT for the reply,
          // so it must not count toward the idle back-off. The window's own
          // expiry is the bound (then the branch below resumes escalating).
          _emptyDrainStreak = 0;
          _drainSkips = 0;
        } else if (fullSweep) {
          // A relay authoritatively answered with an empty mailbox — genuinely
          // idle, so the exponential back-off is appropriate here.
          _emptyDrainStreak++;
          _drainSkips = idleDrainSkips(_emptyDrainStreak, _drainInterval);
        }
        devLog(
          () =>
              'xVeil[mailbox]: drain verdict gotMail=$gotMail '
              'unreachable=$unreachable skips=$_drainSkips '
              'emptyStreak=$_emptyDrainStreak hot=$_isHot',
        );
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _handleDead = true;
    _cancelDrain();
    if (!_disposeSignal.isCompleted) _disposeSignal.complete();
    _drainTimer?.cancel();
    _drainTimer = null;
    for (final timer in _wakeFollowups.values) {
      timer.cancel();
    }
    _wakeFollowups.clear();
    _pendingWakeRelays.clear();
    _interruptedWakeRelays.clear();
    _pendingDrainNudge = false;
    _pendingStartRelays = null;
    for (final retire in _controlWaiters.toList()) {
      retire();
    }
    await _eventSub?.cancel();
    _eventSub = null;
    await _startInFlight;
    await _drainCompletion?.future;
    await _maintenanceInFlight;
  }

  /// Stable per-identity rendezvous cookie: the two halves of the 32-byte
  /// node_id XOR-folded to 16 bytes. Deterministic (same across instances /
  /// restarts), uniformly distributed (node_id is a BLAKE3 hash), and reveals
  /// nothing the public ad doesn't already (the ad is keyed by node_id).
  static Uint8List _deriveCookie(NodeId me) {
    final id = me.bytes;
    final c = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      c[i] = id[i] ^ id[i + 16];
    }
    return c;
  }
}

/// Sort [relays] by Kademlia XOR distance to [me]'s node_id (closest first).
/// Returns a new list. Ties resolve to stable input order.
List<NodeId> relaysByXorDistance(NodeId me, List<NodeId> relays) {
  final anchor = me.bytes;
  final sorted = [...relays];
  sorted.sort((a, b) {
    final ab = a.bytes;
    final bb = b.bytes;
    for (var i = 0; i < 32; i++) {
      final da = ab[i] ^ anchor[i];
      final db = bb[i] ^ anchor[i];
      if (da != db) return da - db;
    }
    return 0;
  });
  return sorted;
}
