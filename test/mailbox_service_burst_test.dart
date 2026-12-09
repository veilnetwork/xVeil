import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
// veil_flutter now exports a `SenderProvenance` of its own (veil 78d57520).
// This test asserts on the APP's port type, so the SDK's name is hidden.
import 'package:veil_flutter/veil_flutter.dart' hide SenderProvenance;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/relay_key_cache.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/veil_mailbox_network.dart'
    show MailboxDrainUnreachable;
import 'package:xveil/state/mailbox_orchestrator.dart';
import 'package:xveil/state/mailbox_service.dart';

import 'support/clock_stand_cases.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

/// Only the two members MailboxService actually calls are answered; anything
/// else is a genuine noSuchMethod failure so an unexpected call surfaces.
class _FakeClient implements VeilClient {
  final events_ = StreamController<VeilEvent>.broadcast();
  final registeredRelays = <String>[];
  Completer<({Uint8List key, int validUntilUnix})?>? lookupBlock;
  ({Uint8List key, int validUntilUnix})? resolved = (
    key: Uint8List(32),
    validUntilUnix: 0,
  );
  final registeredKeyExpiries = <int>[];
  int lookups = 0;
  int eventAttempts = 0;
  int eventFailures = 0;
  @override
  dynamic noSuchMethod(Invocation i) {
    final name = i.memberName.toString();
    if (name.contains('lookupRelayX25519')) {
      lookups++;
      final block = lookupBlock;
      if (block != null) return block.future;
      // The resolve answers with the key AND when it stops being the
      // relay's, so the ad can be clipped to it (report17 V17-M1).
      return Future<({Uint8List key, int validUntilUnix})?>.value(resolved);
    }
    if (name.contains('registerRendezvousPublisher')) {
      final id = i.namedArguments[#rendezvousNodeId];
      if (id is Uint8List) {
        registeredKeyExpiries.add(
          i.namedArguments[#relayKemValidUntilUnix] as int,
        );
        registeredRelays.add(
          id.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        );
      }
      return Future<void>.value();
    }
    if (name.contains('events')) {
      if (++eventAttempts <= eventFailures) {
        throw StateError('event handler unavailable');
      }
      return events_.stream;
    }
    return super.noSuchMethod(i);
  }
}

/// Counts drain calls; each returns a scripted queue entry (or empty).
class _FakeOrchestrator implements MailboxOrchestrator {
  /// The real orchestrator times its transient back-off on this; nothing here
  /// opens a blob, so the real clock is fine.
  @override
  DateTime Function() now = DateTime.now;

  int drains = 0;
  final List<List<DrainedMessage>> queued = [];
  final relayPolls = <List<NodeId>>[];
  Object? nextDrainError;

  /// When set, a drain blocks here until the test releases it — so a wake can
  /// be delivered while a pass is genuinely in flight.
  Completer<void>? gate;

  @override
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
    Future<bool> Function(DrainedMessage message)? onMessage,
  }) async {
    drains++;
    relayPolls.add(knownRelays.toList());
    final held = gate;
    if (held != null) await held.future;
    final error = nextDrainError;
    nextDrainError = null;
    if (error != null) throw error;
    final out = queued.isEmpty ? const <DrainedMessage>[] : queued.removeAt(0);
    // The real orchestrator hands each message up as it opens, BEFORE the loop
    // ends, and the service now delivers from here rather than from the
    // returned batch. A fake that skipped this would deliver nothing and quietly
    // contradict the contract it stands in for. It also WAITS for the verdict,
    // as the real one does: the answer decides whether the blob is acked.
    for (final m in out) {
      verdicts.add(await onMessage?.call(m) ?? true);
    }
    return out;
  }

  /// What the service answered for each message handed up — `true` = the app
  /// took it (ack), `false` = refused on local grounds (leave it at the relay).
  final List<bool> verdicts = [];

  @override
  Future<void> stash({
    required NodeId me,
    required NodeId recipient,
    required Uint8List appId,
    required int endpointId,
    required Uint8List data,
    required Uint8List contentId,
  }) async {}
}

DrainedMessage _mail() => DrainedMessage(
  sender: _id(9),
  contentId: Uint8List(32),
  appId: Uint8List(16),
  endpointId: 1,
  data: Uint8List.fromList([1, 2, 3]),
);

void main() {
  late _FakeOrchestrator orch;
  late MailboxService svc;

  setUp(() {
    orch = _FakeOrchestrator();
    svc =
        MailboxService(
            client: _FakeClient(),
            me: _id(1),
            orchestrator: orch,
            deliver: (_) async {},
            drainInterval: const Duration(milliseconds: 100),
          )
          ..hotDrainInterval = const Duration(milliseconds: 10)
          ..hotWindow = const Duration(milliseconds: 250);
  });
  tearDown(() => svc.dispose());

  test('terminal mailbox IPC makes registration unavailable and stops drain retries', () async {
    final client = _FakeClient();
    final service = MailboxService(
      client: client, me: _id(1), orchestrator: orch, deliver: (_) async {},
      drainInterval: const Duration(milliseconds: 50),
    );
    addTearDown(service.dispose);
    await service.start(relays: [_id(7)]);
    expect(service.isRegistered, isTrue);
    await client.events_.close();
    await pumpEventQueue();
    expect(service.isRegistered, isFalse);
    final before = orch.drains;
    service.nudgeDrain();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(orch.drains, before);
  });

  test(
    'round13: expired mailbox verdict retains one pending delivery',
    () async {
      final gate = Completer<void>();
      var deliveries = 0;
      final service = MailboxService(
        client: _FakeClient(),
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {
          deliveries++;
          await gate.future;
        },
        drainInterval: const Duration(milliseconds: 100),
      );
      addTearDown(service.dispose);
      final message = _mail();
      orch.queued.add([message, message, message]);
      try {
        await runZoned(
          () async {
            await service.start(relays: [_id(7)]);
            for (var i = 0; i < 100 && orch.verdicts.length < 3; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(orch.verdicts, [false, false, false]);
            expect(deliveries, 1);
            expect(gate.isCompleted, false);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, p, z, d, c) => p.createTimer(
              z,
              d == const Duration(seconds: 3)
                  ? const Duration(milliseconds: 30)
                  : d,
              c,
            ),
          ),
        );
      } finally {
        gate.complete();
        await pumpEventQueue();
      }
    },
  );

  test('a removed mailbox relay stops counting toward reachability', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final oldRelay = _id(7);
      final replacement = _id(8);
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
      );
      try {
        unawaited(service.start(relays: [oldRelay]));
        time.flushMicrotasks();
        expect(service.isRegistered, isTrue);

        final key = client.resolved;
        client.resolved = null;
        unawaited(service.start(relays: [replacement]));
        time.flushMicrotasks();
        expect(service.isRegistered, isFalse);

        client.resolved = key;
        time.elapse(const Duration(seconds: 30));
        expect(service.isRegistered, isTrue);
        expect(client.registeredRelays, [oldRelay.hex, replacement.hex]);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('an unreachable configured relay must be confirmed again', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final relay = _id(7);
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        drainInterval: const Duration(seconds: 1),
      );
      try {
        unawaited(service.start(relays: [relay]));
        time.flushMicrotasks();
        expect(service.isRegistered, isTrue);

        orch.nextDrainError = MailboxDrainUnreachable(1, StateError('offline'));
        service.nudgeDrain();
        time.flushMicrotasks();
        expect(service.isRegistered, isFalse);

        time.elapse(const Duration(seconds: 2));
        expect(service.isRegistered, isTrue);
        expect(client.registeredRelays, [relay.hex, relay.hex]);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('mailbox starts polling while native wake registration retries', () {
    fakeAsync((time) {
      final client = _FakeClient()..eventFailures = 1;
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
      );
      final failures = <Object>[];
      try {
        unawaited(service.start(relays: [_id(7)]).catchError(failures.add));
        time.flushMicrotasks();
        expect(failures, isEmpty);
        expect(service.isRegistered, isTrue);
        expect(orch.drains, 1);

        time.elapse(const Duration(seconds: 1));
        expect(client.eventAttempts, 2);
        client.events_.add(VeilEvent(
          kind: VeilEventKind.mailboxWake,
          rawKind: VeilEventKind.mailboxWake.wireByte,
          payload: Uint8List(0),
        ));
        time.flushMicrotasks();
        expect(orch.drains, 2);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('idle drains back off exponentially, noteActivity opens a fast burst '
      'window, and expiry returns to the idle cadence', () async {
    await svc.start(relays: [_id(7)]);

    // Phase 1 — idle: empty drains escalate the back-off, so over 500ms at a
    // 100ms tick only the first drain or two actually run their body.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final idleDrains = orch.drains;
    expect(
      idleDrains,
      lessThanOrEqualTo(3),
      reason: 'idle back-off must suppress most ticks',
    );

    // Phase 2 — activity: the burst window polls every hot tick (10ms) and
    // empty results must NOT escalate while it is open.
    svc.noteActivity();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final burstDrains = orch.drains - idleDrains;
    expect(
      burstDrains,
      greaterThanOrEqualTo(5),
      reason: 'hot window must poll at the fast cadence',
    );

    // Phase 3 — the window expired: cadence falls back to idle + back-off.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final afterExpiry = orch.drains;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(
      orch.drains - afterExpiry,
      lessThanOrEqualTo(4),
      reason: 'after the window the idle back-off must resume',
    );
  });

  test(
    'drained mail is delivered as a PROVEN sender, not a claimed one',
    () async {
      // X/V-01. The drain is the one inbound path this app authenticates for
      // itself: `DrainedMessage.sender` is the orchestrator's crypto-verified
      // sender, recovered from the blob's sidecar and confirmed by the
      // auth-deliver signature, never the relay's wire hint. It must say so, or
      // the gates that ask cannot tell it from a frame that named anyone.
      final delivered = <InboundMessage>[];
      final service = MailboxService(
        client: _FakeClient(),
        me: _id(1),
        orchestrator: orch,
        deliver: (m) async => delivered.add(m),
        drainInterval: const Duration(milliseconds: 100),
      );
      addTearDown(service.dispose);
      orch.queued.add([_mail()]);
      await service.start(relays: [_id(7)]);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(delivered, isNotEmpty, reason: 'nothing was drained at all');
      expect(delivered.first.src, _id(9));
      expect(
        delivered.first.provenance,
        SenderProvenance.signed,
        reason: 'a verified sender reached the app as an unverified claim',
      );
      expect(delivered.first.provenance.isAuthenticated, isTrue);
    },
  );

  /// THE LINK BETWEEN THE CONSENT GATE AND THE ACK.
  ///
  /// The orchestrator holds the ack when the app answers `false`; this is where
  /// that answer is produced. The app says so by calling
  /// [InboundMessage.onDeclined] — which the inbound dispatch does at exactly
  /// the gates whose reason is local to this device (the sender is not accepted
  /// HERE). Without this hop the drain would ask a question nothing could ever
  /// answer, and the guard downstream would be vacuous.
  group('a drained message the app refuses is reported as refused', () {
    test('onDeclined → the drain is told NOT to ack', () async {
      final service = MailboxService(
        client: _FakeClient(),
        me: _id(1),
        orchestrator: orch,
        deliver: (m) async => m.onDeclined?.call('sender not accepted here'),
        drainInterval: const Duration(milliseconds: 100),
      );
      addTearDown(service.dispose);
      orch.queued.add([_mail()]);
      await service.start(relays: [_id(7)]);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(orch.verdicts, isNotEmpty, reason: 'nothing was drained at all');
      expect(
        orch.verdicts.first,
        isFalse,
        reason:
            'the app refused the message on local grounds and the drain was '
            'told to ack it anyway — that ack deletes every replica, including '
            'the ones our other devices still need',
      );
    });

    /// CONTROL. The same delivery that simply does not decline must still be
    /// acked, or the guard above would pass on a drain that never acks at all
    /// and every message would be re-served until its relay TTL.
    test('a delivery that says nothing is taken, and acked', () async {
      final service = MailboxService(
        client: _FakeClient(),
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        drainInterval: const Duration(milliseconds: 100),
      );
      addTearDown(service.dispose);
      orch.queued.add([_mail()]);
      await service.start(relays: [_id(7)]);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(orch.verdicts, isNotEmpty, reason: 'nothing was drained at all');
      expect(orch.verdicts.first, isTrue);
    });

    /// A local processing failure does not establish durable responsibility.
    /// Refused-copy backoff lets later mail progress without deleting this one.
    test('a delivery that throws retains its relay copy', () async {
      final service = MailboxService(
        client: _FakeClient(),
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async => throw StateError('disk full'),
        drainInterval: const Duration(milliseconds: 100),
      );
      addTearDown(service.dispose);
      orch.queued.add([_mail()]);
      await service.start(relays: [_id(7)]);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(orch.verdicts, isNotEmpty, reason: 'nothing was drained at all');
      expect(orch.verdicts.first, isFalse);
    });
  });

  test('a wake that lands mid-drain is spent, not dropped', () async {
    // A wake is a relay naming a deposit that just landed, and the pass under
    // way may already be past its fetch rounds — so it can miss exactly the
    // mail the wake announces. Dropping it (which is right for a TIMER tick,
    // wrong for a wake) cost the rest of that pass plus a whole poll interval:
    // the slow half of a bimodal delivery time on the stand, ~8-10s against
    // ~2.8s when the wake found the node idle.
    final service = MailboxService(
      client: _FakeClient(),
      me: _id(1),
      orchestrator: orch,
      deliver: (_) async {},
      // Long on purpose: if a drain follows the wake it cannot be the schedule
      // that produced it.
      drainInterval: const Duration(seconds: 30),
    )..hotDrainInterval = const Duration(seconds: 30);
    addTearDown(service.dispose);

    final gate = Completer<void>();
    orch.gate = gate;
    await service.start(relays: [_id(7)]); // start's immediate tick blocks
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final duringDrain = orch.drains;
    expect(duringDrain, 1, reason: 'the first pass must be in flight');

    service.onDepositWake(); // lands while that pass is still running
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(orch.drains, duringDrain, reason: 'it cannot run inside the pass');

    orch.gate = null;
    gate.complete(); // the pass ends
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(
      orch.drains,
      greaterThan(duringDrain),
      reason:
          'the queued wake must be spent the moment the pass ends — 30s of '
          'poll interval says this drain came from the wake, not the timer',
    );
  });

  test('drained mail re-arms the burst window by itself', () async {
    // First drain (start's immediate tick) returns mail → the service should
    // enter the hot cadence without any explicit activity call.
    orch.queued.add([_mail()]);
    await svc.start(relays: [_id(7)]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      orch.drains,
      greaterThanOrEqualTo(5),
      reason: 'gotMail must open the burst window',
    );
  });

  for (final offset in clockStandOffsets) {
    test('clock stand: mailbox hot window is elapsed under $offset seconds', () {
      fakeAsync((time) {
        final origin = DateTime.utc(2026, 1, 1);
        var correction = Duration.zero;
        final client = _FakeClient();
        final service = MailboxService(
          client: client,
          me: _id(1),
          orchestrator: orch,
          deliver: (_) async {},
          now: () => origin.add(time.elapsed + correction),
          elapsedNow: () => origin.add(time.elapsed),
          drainInterval: const Duration(seconds: 60),
        )..hotWindow = const Duration(seconds: 12);
        try {
          unawaited(service.start(relays: [_id(7)]));
          time.flushMicrotasks();
          final initial = orch.drains;
          service.noteActivity();
          correction = Duration(seconds: offset);
          time.elapse(const Duration(seconds: 9));
          expect(orch.drains, initial + 3);
          time.elapse(const Duration(seconds: 3));
          final expired = orch.drains;
          time.elapse(const Duration(seconds: 30));
          expect(orch.drains, expired);
        } finally {
          unawaited(service.dispose());
          unawaited(client.events_.close());
          time.flushMicrotasks();
        }
      });
    });
  }

  test('clock stand: local publisher retry gap survives correction', () {
    fakeAsync((time) {
      final origin = DateTime.utc(2026, 1, 1);
      var correction = Duration.zero;
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        now: () => origin.add(time.elapsed + correction),
        elapsedNow: () => origin.add(time.elapsed),
      );
      try {
        unawaited(service.start(relays: [_id(7)]));
        time.flushMicrotasks();
        final initial = client.lookups;
        correction = const Duration(days: 3650);
        time.elapse(const Duration(minutes: 14));
        expect(client.lookups, initial);
        correction = const Duration(days: -3650);
        time.elapse(const Duration(minutes: 1));
        expect(client.lookups, initial + 1);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('a reconnect nudge survives an in-flight empty drain', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
      );
      final held = Completer<void>();
      orch.gate = held;
      try {
        unawaited(service.start(relays: [_id(7)]));
        time.flushMicrotasks();
        expect(orch.drains, 1);
        service.nudgeDrain();
        service.nudgeDrain();
        time.flushMicrotasks();
        expect(orch.drains, 1);

        orch.gate = null;
        held.complete();
        time.flushMicrotasks();
        expect(orch.drains, 2, reason: 'run one pending full drain immediately');

        time.elapse(const Duration(seconds: 10));
        expect(orch.drains, 2, reason: 'an empty drain does not open a burst');
      } finally {
        if (!held.isCompleted) held.complete();
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('a live frame drains once and does NOT open the burst window', () async {
    // The frames that arrive without anyone doing anything — acks, and the
    // sync beacons another device of this identity emits every few seconds —
    // all land here. Measured on a paired phone they came every ~20 s, so a
    // window armed by them would never close and an idle pair would poll at
    // the burst cadence for as long as both devices were online.
    await svc.start(relays: [_id(7)]);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final before = orch.drains;
    svc.nudgeDrain();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final nudged = orch.drains - before;
    expect(
      nudged,
      greaterThanOrEqualTo(1),
      reason:
          'the frame still earns one prompt drain — that is the latency '
          'lever for a dropped live introduce',
    );
    expect(
      nudged,
      lessThan(5),
      reason: 'but not the fast cadence: 20 hot ticks fit in this window',
    );
    // A nudge also leaves the empty-drain streak alone, so the escalation
    // keeps escalating across beacons. Not asserted here: the 2 s nudge
    // debounce puts the several escalation steps it would take to see the
    // difference out of reach of a fast test, and an assertion that passes
    // with the behaviour removed is worse than none. Verified on a device
    // instead — the streak climbs there where it used to be pinned at 1.
  });

  test('a live frame that reveals mail DOES open the window', () async {
    // The evidence-based half of the same rule: heat follows actual mail.
    await svc.start(relays: [_id(7)]);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final before = orch.drains;
    orch.queued.add([_mail()]);
    svc.nudgeDrain();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(orch.drains - before, greaterThanOrEqualTo(5));
  });

  test('a KEM publisher is registered at EVERY resolvable relay candidate '
      '(not just the first) so every ad slot is deposit-capable', () async {
    final client = _FakeClient();
    final svc2 = MailboxService(
      client: client,
      me: _id(1),
      orchestrator: orch,
      deliver: (_) async {},
      drainInterval: const Duration(seconds: 30),
    );
    addTearDown(() async {
      await svc2.dispose();
      await client.events_.close();
    });
    await svc2.start(relays: [_id(7), _id(8), _id(9)]);
    expect(client.registeredRelays.toSet(), {
      _id(7).hex,
      _id(8).hex,
      _id(9).hex,
    });
    // Idempotent within the session: no duplicate registrations per relay.
    expect(client.registeredRelays.length, 3);
  });

  test('retries the same candidate after the startup attempts end', () {
    fakeAsync((time) {
      final client = _FakeClient()..resolved = null;
      const pollInterval = Duration(minutes: 1);
      final relay = _id(7);
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        drainInterval: pollInterval,
      );
      try {
        unawaited(service.start(relays: [relay]));
        time.elapse(const Duration(seconds: 29));
        expect(client.lookups, greaterThanOrEqualTo(4));
        expect(service.isRegistered, isFalse);

        client.resolved = (key: Uint8List(32), validUntilUnix: 0);
        time.elapse(pollInterval);
        expect(service.isRegistered, isTrue);
        expect(client.registeredRelays, [relay.hex]);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  for (final readyOnAdmission in [true, false]) {
    test(
      'session admission advances the final startup retry '
      '(relay ready: $readyOnAdmission)',
      () {
        fakeAsync((time) {
          final client = _FakeClient();
          var proofs = 0;
          final service = MailboxService(
            client: client,
            me: _id(1),
            orchestrator: orch,
            deliver: (_) async {},
            confirmRelay: (_, _) async {
              final ready = ++proofs >= (readyOnAdmission ? 4 : 5);
              if (!ready) throw StateError('no anonymous reply path');
              return true;
            },
          );
          try {
            unawaited(service.start(relays: [_id(7)]));
            time.elapse(const Duration(seconds: 15));
            expect(proofs, 3);
            expect(service.isRegistered, isFalse);

            final admission = VeilEvent(
              kind: VeilEventKind.sessionAdmitted,
              rawKind: VeilEventKind.sessionAdmitted.wireByte,
              payload: Uint8List(0),
            );
            client.events_.add(admission);
            time.flushMicrotasks();
            expect(proofs, 4);
            expect(service.isRegistered, readyOnAdmission);

            client.events_.add(admission);
            time.elapse(const Duration(seconds: 12));
            expect(proofs, 4);
            time.elapse(const Duration(seconds: 1));
            expect(proofs, readyOnAdmission ? 4 : 5);
            expect(service.isRegistered, isTrue);
          } finally {
            unawaited(service.dispose());
            unawaited(client.events_.close());
            time.flushMicrotasks();
          }
        });
      },
    );
  }

  test(
    'refreshing the same registered relays does not spend idle drain ticks',
    () {
      fakeAsync((time) {
        final client = _FakeClient();
        final service = MailboxService(
          client: client,
          me: _id(1),
          orchestrator: orch,
          deliver: (_) async {},
          relayKeyCache: InMemoryRelayKeyCache(),
        );
        final first = _id(7);
        final second = _id(8);
        try {
          unawaited(service.start(relays: [first, second]));
          time.elapse(const Duration(milliseconds: 500));
          expect(orch.drains, 1);
          expect(client.lookups, 2, reason: 'reuse both confirmed cached keys');
          expect(orch.relayPolls.single.toSet(), {first, second});

          // Discovery can report the same carriers repeatedly without an idle
          // timer tick. A reconnect has its own explicit drain signal.
          for (var retry = 0; retry < 3; retry++) {
            unawaited(service.start(relays: [second, first]));
            time.flushMicrotasks();
          }
          expect(orch.drains, 1);

          service.nudgeDrain();
          time.flushMicrotasks();
          expect(orch.drains, 2);
          expect(orch.relayPolls.last.toSet(), {first, second});
        } finally {
          unawaited(service.dispose());
          unawaited(client.events_.close());
          time.flushMicrotasks();
        }
      });
    },
  );

  test(
    'idle mailbox renews a verified key before its advertisement expires',
    () {
      fakeAsync((time) {
        final origin = DateTime.utc(2026, 1, 1);
        int at(int minutes) =>
            origin.add(Duration(minutes: minutes)).millisecondsSinceEpoch ~/
            1000;
        final client = _FakeClient()
          ..resolved = (key: Uint8List(32), validUntilUnix: at(20));
        var proofs = 0;
        final service = MailboxService(
          client: client,
          me: _id(1),
          orchestrator: orch,
          deliver: (_) async {},
          now: () => origin.add(time.elapsed),
          elapsedNow: () => origin.add(time.elapsed),
          confirmRelay: (_, _) async {
            proofs++;
            return true;
          },
        );
        try {
          unawaited(service.start(relays: [_id(7), _id(8)]));
          time.flushMicrotasks();
          expect(client.registeredKeyExpiries, [at(20), at(20)]);
          final initialLookups = client.lookups;
          time.elapse(const Duration(minutes: 9));
          expect(client.lookups, initialLookups);

          client.resolved = (key: Uint8List(32), validUntilUnix: at(80));
          time.elapse(const Duration(minutes: 1));
          expect(client.registeredKeyExpiries, [at(20), at(20), at(80)]);
          time.elapse(const Duration(minutes: 1));
          expect(client.registeredKeyExpiries, [
            at(20),
            at(20),
            at(80),
            at(80),
          ]);
          expect(proofs, 4, reason: 'each renewal needs its own FETCH proof');
        } finally {
          unawaited(service.dispose());
          unawaited(client.events_.close());
          time.flushMicrotasks();
        }
      });
    },
  );

  test('a replacement relay drains immediately without polling the old ones', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        relayKeyCache: InMemoryRelayKeyCache(),
      );
      final first = _id(7), second = _id(8), replacement = _id(9);
      try {
        unawaited(service.start(relays: [first, second]));
        time.elapse(const Duration(milliseconds: 500));
        expect(orch.relayPolls.single.toSet(), {first, second});
        orch.queued.add([_mail()]);
        unawaited(service.start(relays: [second, replacement]));
        time.elapse(const Duration(milliseconds: 500));
        expect(orch.relayPolls, hasLength(2));
        expect(orch.relayPolls.last, [replacement]);
        expect(orch.verdicts, [true]);
        expect(client.lookups, 3);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('an empty discovery poll preserves the wider polling schedule', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        relayKeyCache: InMemoryRelayKeyCache(),
      );
      final first = _id(7), second = _id(8), third = _id(9);
      try {
        unawaited(service.start(relays: [first]));
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 10));
        unawaited(service.start(relays: [first, second]));
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 10));
        unawaited(service.start(relays: [first, second, third]));
        time.flushMicrotasks();
        expect(orch.relayPolls, [[first], [second], [third]]);

        time.elapse(const Duration(seconds: 149));
        expect(orch.relayPolls, hasLength(3));
        time.elapse(const Duration(seconds: 12));
        expect(orch.relayPolls, hasLength(4));
        expect(orch.relayPolls.last.toSet(), {first, second, third});
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('brief relay disappearance does not restart empty inbox polling', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        relayKeyCache: InMemoryRelayKeyCache(),
      );
      final first = _id(7), second = _id(8);
      try {
        unawaited(service.start(relays: [first, second]));
        time.elapse(const Duration(milliseconds: 500));
        expect(orch.relayPolls.single.toSet(), {first, second});

        unawaited(service.start(relays: [first]));
        time.flushMicrotasks();
        unawaited(service.start(relays: [first, second]));
        time.flushMicrotasks();
        expect(orch.relayPolls, hasLength(1));
        expect(client.lookups, 2);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test(
    'an expired registration recovers without republishing a cached key',
    () {
      fakeAsync((time) {
        final origin = DateTime.utc(2026, 1, 1);
        final startUnix = origin.millisecondsSinceEpoch ~/ 1000;
        final client = _FakeClient()
          ..resolved = (key: Uint8List(32), validUntilUnix: startUnix + 90);
        final cache = InMemoryRelayKeyCache(
          now: () => origin.add(time.elapsed),
        );
        final service = MailboxService(
          client: client,
          me: _id(1),
          orchestrator: orch,
          deliver: (_) async {},
          relayKeyCache: cache,
          now: () => origin.add(time.elapsed),
          elapsedNow: () => origin.add(time.elapsed),
        );
        try {
          unawaited(service.start(relays: [_id(7)]));
          time.flushMicrotasks();
          expect(client.registeredKeyExpiries, [startUnix + 90]);
          var cached = false;
          unawaited(cache.get(_id(7)).then((key) => cached = key != null));
          time.flushMicrotasks();
          expect(cached, isTrue);

          client.resolved = null;
          time.elapse(const Duration(seconds: 95));
          expect(client.registeredKeyExpiries, [startUnix + 90]);
          expect(service.isRegistered, isFalse);

          client.resolved = (
            key: Uint8List(32),
            validUntilUnix: startUnix + 3600,
          );
          time.elapse(const Duration(seconds: 25));
          expect(client.registeredKeyExpiries, [
            startUnix + 90,
            startUnix + 3600,
          ]);
          expect(service.isRegistered, isTrue);
        } finally {
          unawaited(service.dispose());
          unawaited(client.events_.close());
          time.flushMicrotasks();
        }
      });
    },
  );

  test(
    'concurrent starts coalesce and disposal retires the native lookup',
    () async {
      final client = _FakeClient();
      final lookup = Completer<({Uint8List key, int validUntilUnix})?>();
      client.lookupBlock = lookup;
      final svc2 = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        drainInterval: const Duration(seconds: 30),
      );
      addTearDown(() async {
        await svc2.dispose();
        await client.events_.close();
      });

      final first = svc2.start(relays: [_id(7)]);
      final repeated = svc2.start(relays: [_id(7)]);
      expect(identical(first, repeated), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(client.lookups, 1);

      var disposed = false;
      final closing = svc2.dispose().then((_) => disposed = true);
      await closing.timeout(const Duration(seconds: 2));
      expect(disposed, isTrue);
      expect(lookup.isCompleted, isFalse);
      lookup.complete((key: Uint8List(32), validUntilUnix: 0));
      await first;
      await pumpEventQueue();
      expect(
        client.registeredRelays,
        isEmpty,
        reason: 'dispose must prevent a late native registration',
      );
    },
  );

  test('a MAILBOX_WAKE event drains immediately (no debounce) and opens the '
      'burst window', () async {
    final client = _FakeClient();
    final svc2 =
        MailboxService(
            client: client,
            me: _id(1),
            orchestrator: orch,
            deliver: (_) async {},
            drainInterval: const Duration(
              seconds: 30,
            ), // idle tick out of the way
          )
          ..hotDrainInterval = const Duration(milliseconds: 10)
          ..hotWindow = const Duration(milliseconds: 300);
    addTearDown(() async {
      await svc2.dispose();
      await client.events_.close();
    });
    await svc2.start(relays: [_id(7)]);
    // Let start()'s immediate drain settle into idle back-off.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final before = orch.drains;

    client.events_.add(
      VeilEvent(
        kind: VeilEventKind.mailboxWake,
        rawKind: 5,
        payload: Uint8List(0),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // One immediate drain + the hot cadence that follows.
    expect(
      orch.drains - before,
      greaterThanOrEqualTo(3),
      reason: 'wake must drain now and keep the burst cadence',
    );
  });

  test('known deposit wakes fetch only from their own relays', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        relayKeyCache: InMemoryRelayKeyCache(),
      )..hotDrainInterval = const Duration(milliseconds: 10);
      final first = _id(7);
      final second = _id(8);
      void wake(NodeId relay) {
        client.events_.add(
          VeilEvent(
            kind: VeilEventKind.mailboxWake,
            rawKind: 5,
            payload: relay.bytes,
          ),
        );
        time.flushMicrotasks();
      }

      unawaited(service.start(relays: [first, second]));
      time.elapse(const Duration(seconds: 1));
      expect(orch.relayPolls.single, unorderedEquals([first, second]));
      orch.relayPolls.clear();

      wake(_id(9));
      expect(orch.relayPolls, isEmpty);

      final gate = Completer<void>();
      orch.gate = gate;
      wake(first);
      expect(orch.relayPolls, [
        [first],
      ]);
      wake(second);
      wake(second);
      expect(orch.relayPolls, [
        [first],
      ]);
      orch.gate = null;
      gate.complete();
      time.elapse(const Duration(milliseconds: 300));
      expect(orch.relayPolls, [
        [first],
        [second],
      ]);

      time.elapse(const Duration(seconds: 3));
      expect(
        orch.relayPolls.skip(2).map((poll) => poll.single),
        unorderedEquals([first, second]),
        reason: 'one follow-up per relay covers coalesced wake notifications',
      );
      time.elapse(const Duration(seconds: 3));
      expect(orch.relayPolls, hasLength(4));
      orch.relayPolls.clear();

      // A relay can drop its session just after sending a wake. Fall back to
      // the existing full poll promptly when the targeted fetch cannot run.
      orch.nextDrainError = StateError('named relay unavailable');
      wake(second);
      expect(orch.relayPolls[0], [second]);
      expect(orch.relayPolls[1], unorderedEquals([first, second]));

      unawaited(service.dispose());
      unawaited(client.events_.close());
      time.flushMicrotasks();
    });
  });

  test('mailbox applies replacement relays queued during startup', () {
    fakeAsync((time) {
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        drainInterval: const Duration(minutes: 5),
      );
      final first = _id(7), next = _id(8);
      final lookup = Completer<({Uint8List key, int validUntilUnix})?>();
      client.lookupBlock = lookup;
      try {
        var oldFinished = false, newFinished = false;
        unawaited(
          service.start(relays: [first]).then((_) => oldFinished = true),
        );
        time.flushMicrotasks();
        expect(client.lookups, 1);
        unawaited(
          service.start(relays: [next]).then((_) => newFinished = true),
        );
        time.flushMicrotasks();
        expect(newFinished, isFalse);
        client.lookupBlock = null;
        lookup.complete(client.resolved);
        time.elapse(const Duration(milliseconds: 100));
        expect(oldFinished && newFinished, isTrue);
        expect(client.registeredRelays, [first.hex, next.hex]);
      } finally {
        if (!lookup.isCompleted) lookup.complete(client.resolved);
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  test('a wake during publisher renewal precedes the scheduled sweep', () {
    fakeAsync((time) {
      var now = DateTime.utc(2026, 1, 1);
      final origin = now;
      var elapsed = Duration.zero;
      final client = _FakeClient();
      final service = MailboxService(
        client: client,
        me: _id(1),
        orchestrator: orch,
        deliver: (_) async {},
        relayKeyCache: InMemoryRelayKeyCache(now: () => now),
        now: () => now,
        elapsedNow: () => origin.add(elapsed),
      );
      final first = _id(7);
      final second = _id(8);
      try {
        unawaited(service.start(relays: [first, second]));
        time.elapse(const Duration(milliseconds: 500));
        expect(orch.relayPolls.single, unorderedEquals([first, second]));
        orch.relayPolls.clear();
        expect(client.lookups, 2);

        now = now.add(const Duration(minutes: 16));
        elapsed += const Duration(minutes: 16);
        final renewal = Completer<({Uint8List key, int validUntilUnix})?>();
        client.lookupBlock = renewal;
        service.nudgeDrain();
        time.flushMicrotasks();
        expect(client.lookups, 3);
        service.onDepositWake(relay: second);
        time.flushMicrotasks();
        expect(renewal.isCompleted, isFalse);
        expect(orch.relayPolls, [
          [second],
        ]);
        renewal.complete(client.resolved);
        time.flushMicrotasks();
        expect(orch.relayPolls, [
          [second],
        ]);
      } finally {
        unawaited(service.dispose());
        unawaited(client.events_.close());
        time.flushMicrotasks();
      }
    });
  });

  group('the idle cadence and its ceiling', () {
    test('an idle client polls a minute apart, not ten seconds', () {
      // The wake ping delivers; the poll is the net under it. Measured on a
      // live pair: 16 of 16 deposits arrived by ping, and idling cost 4.2
      // drains a minute.
      expect(kIdleDrainInterval, const Duration(seconds: 60));
    });

    test('the back-off ceiling is a TIME, so the interval cannot blow it up', () {
      // It used to be a tick count. Raising the interval then multiplied the
      // worst case with it — at 60s a 32-tick back-off is half an hour of
      // undelivered mail, and this poll exists to catch the deposit whose ping
      // was lost.
      //
      // Asserted against the function the service actually calls. The first
      // version of this test recomputed the formula from the two constants and
      // never touched the code — reverting the cap to a tick count failed
      // nothing, which is how that was noticed.
      for (var streak = 1; streak <= 8; streak++) {
        final skips = idleDrainSkips(streak, kIdleDrainInterval);
        expect(
          kIdleDrainInterval * (skips + 1),
          lessThanOrEqualTo(kMaxIdleDrainGap),
          reason: 'streak $streak must not outrun the ceiling',
        );
      }
      expect(
        idleDrainSkips(8, kIdleDrainInterval),
        greaterThan(1),
        reason: 'and it must still back off, not collapse to one tick',
      );
      // The escalation itself survives where the ceiling is not binding.
      expect(
        idleDrainSkips(1, const Duration(seconds: 1)),
        lessThan(idleDrainSkips(4, const Duration(seconds: 1))),
      );
    });

    test('the hot cadence is untouched — a conversation must stay fast', () {
      final service = MailboxService(
        client: _FakeClient(),
        me: _id(1),
        orchestrator: _FakeOrchestrator(),
        deliver: (_) async {},
      );
      addTearDown(service.dispose);
      expect(service.hotDrainInterval, const Duration(seconds: 3));
      expect(service.hotWindow, const Duration(minutes: 2));
    });
  });
}
