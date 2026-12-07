import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart' show BootstrapPeerCfg;
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/state/messaging.dart';

void main() {
  group('mailbox construction recovery', () {
    test('retries a temporary failure with bounded serialized backoff', () {
      fakeAsync((clock) {
        final stopped = Completer<void>();
        final failures = <int>[];
        var builds = 0;
        int? result;
        unawaited(
          buildMailboxWithRetry<int>(
            build: () async {
              builds++;
              if (builds < 3) throw StateError('temporary bind failure');
              return 42;
            },
            discard: (_) async => fail('active mailbox was discarded'),
            stopped: stopped,
            onFailure: (_, attempt) => failures.add(attempt),
          ).then((value) => result = value),
        );
        clock.flushMicrotasks();
        expect(builds, 1);
        clock.elapse(const Duration(seconds: 1));
        expect(builds, 2);
        clock.elapse(const Duration(seconds: 2));
        expect(result, 42);
        expect(failures, [1, 2]);
        clock.elapse(const Duration(minutes: 1));
        expect(builds, 3);
        stopped.complete();
        clock.flushMicrotasks();
        expect(clock.nonPeriodicTimerCount, 0);
      });
    });

    test('retirement cancels the retry timer', () {
      fakeAsync((clock) {
        final stopped = Completer<void>();
        var builds = 0;
        var done = false;
        unawaited(
          buildMailboxWithRetry<int>(
            build: () async {
              builds++;
              throw StateError('temporary bind failure');
            },
            discard: (_) async {},
            stopped: stopped,
            onFailure: (_, _) {},
          ).then((value) {
            expect(value, isNull);
            done = true;
          }),
        );
        clock.flushMicrotasks();
        expect(builds, 1);
        stopped.complete();
        clock.flushMicrotasks();
        expect(done, isTrue);
        expect(clock.nonPeriodicTimerCount, 0);
        clock.elapse(const Duration(minutes: 1));
        expect(builds, 1);
      });
    });

    test('a late successful build is discarded rather than attached', () async {
      final stopped = Completer<void>();
      final construction = Completer<int>();
      final discarded = <int>[];
      final result = buildMailboxWithRetry<int>(
        build: () => construction.future,
        discard: (value) async => discarded.add(value),
        stopped: stopped,
        onFailure: (_, _) => fail('unexpected build failure'),
      );
      stopped.complete();
      construction.complete(42);
      expect(await result, isNull);
      expect(discarded, [42]);
    });
  });

  test('mailbox relays deduplicate alternate transports for one seed', () {
    final publicKey = base64.encode(List<int>.generate(32, (i) => i));
    final relays = mailboxRelayCandidates([
      BootstrapPeerCfg(
        transport: 'obfs4-tcp://seed.example:5556',
        publicKey: publicKey,
        nonce: 'nonce',
      ),
      BootstrapPeerCfg(
        transport: 'quic://seed.example:39998',
        publicKey: publicKey,
        nonce: 'nonce',
      ),
      const BootstrapPeerCfg(
        transport: 'quic://bad.example:39998',
        publicKey: 'not-base64!',
        nonce: 'nonce',
      ),
    ]);

    expect(relays, hasLength(1));
  });

  // The production network ships NO seed list — not in the app's asset and not
  // in the native. Peers arrive through discovery instead, so a candidate list
  // built from the configured peers alone is empty on every stock install, the
  // mailbox is never built, and a contact request (the one send with no retry)
  // cannot be delivered while the node sits there reporting itself connected.
  group('a stock install has no configured peers, only discovered ones', () {
    NodeId id(int seed) => NodeId(Uint8List.fromList(
          List<int>.generate(32, (i) => (seed + i) & 0xff),
        ));

    PeerInfo peer(NodeId node, {bool active = true, bool? relay}) => PeerInfo(
          nodeId: node,
          state: active ? PeerState.active : PeerState.connecting,
          direction: PeerDirection.outbound,
          transport: 'quic://peer.example:9000',
          relayCapable: relay,
        );

    test('a discovered peer can carry when nothing was configured', () {
      final found = id(1);
      expect(
        mergeMailboxRelayCandidates(const <NodeId>[], [peer(found)]),
        [found],
        reason: 'with no candidate the mailbox is never built and every '
            'deposit fails, so first contact is impossible',
      );
    });

    test('a configured node is preferred over a discovered one', () {
      final mine = id(1);
      final found = id(2);
      expect(
        mergeMailboxRelayCandidates([mine], [peer(found)]),
        [mine, found],
        reason: 'an operator runs their own node deliberately and keeps it up; '
            'a discovered peer is the fallback, not the first choice',
      );
    });

    test('a peer that is not active is not offered as a carrier', () {
      expect(
        mergeMailboxRelayCandidates(const <NodeId>[], [
          peer(id(1), active: false),
        ]),
        isEmpty,
      );
    });

    // A peer that is no relay does not refuse the key lookup, it lets it run
    // to its timeout — measured at 3 s per such peer on the stand, paid ahead
    // of every drain while registration keeps retrying.
    test('a discovered peer that said it is no relay is not offered', () {
      final relay = id(1);
      final ordinary = id(2);
      expect(
        mergeMailboxRelayCandidates(const <NodeId>[], [
          peer(ordinary, relay: false),
          peer(relay, relay: true),
        ]),
        [relay],
      );
    });

    test('a discovered peer whose flags are unknown is still offered', () {
      final found = id(3);
      expect(
        mergeMailboxRelayCandidates(const <NodeId>[], [peer(found)]),
        [found],
        reason: 'unknown is what an older node reports; dropping on it empties '
            'the list on a network whose configured part is empty by design',
      );
    });

    test('a configured node is kept even if it said it is no relay', () {
      final mine = id(4);
      expect(
        mergeMailboxRelayCandidates([mine], [peer(mine, relay: false)]),
        [mine],
        reason: 'the operator named it; the key lookup is the check',
      );
    });

    test('the same node from both sources is offered once', () {
      final both = id(7);
      expect(mergeMailboxRelayCandidates([both], [peer(both)]), [both]);
    });
  });

  // The lookup, not just the merge: a stock install's whole answer comes from
  // asking the node, so what happens when that ask fails is part of the
  // behaviour and not an implementation detail.
  group('asking the node for carriers', () {
    NodeId id(int seed) => NodeId(Uint8List.fromList(
          List<int>.generate(32, (i) => (seed + i) & 0xff),
        ));

    test('a discovered peer becomes a carrier when nothing is configured',
        () async {
      final found = id(3);
      final relays = await liveMailboxRelayCandidates(
        peers: () async => [
          PeerInfo(
            nodeId: found,
            state: PeerState.active,
            direction: PeerDirection.outbound,
            transport: 'quic://peer.example:9000',
          ),
        ],
        configured: const <NodeId>[],
      );
      expect(relays, [found]);
    });

    test('a transport that cannot answer keeps the configured relays',
        () async {
      final mine = id(4);
      final relays = await liveMailboxRelayCandidates(
        peers: () async => throw StateError('node is down'),
        configured: [mine],
      );
      expect(
        relays,
        [mine],
        reason: 'a failed lookup must not cost an operator the relays they '
            'configured by hand',
      );
    });
  });

  // Asking once is asking too early, and that is the ordinary order of events
  // rather than a race: a node reports CONNECTED when it is up, and its peers
  // arrive after. Measured on a fresh daemon — three sessions established a
  // second after the mailbox had already been handed an empty list.
  group('waiting for somebody to carry', () {
    NodeId id(int seed) => NodeId(
      Uint8List.fromList(List<int>.generate(32, (i) => (seed + i) & 0xff)),
    );

    test('keeps asking until a carrier appears, then registers', () async {
      var asked = 0;
      final started = <List<NodeId>>[];
      await startMailboxWhenCarriersExist(
        // Empty twice, exactly like a node that is up before it has peers.
        candidates: () async => ++asked < 3 ? const <NodeId>[] : [id(1)],
        start: (relays) async => started.add(relays),
        stopped: Completer<void>(),
        interval: Duration.zero,
        attempts: 5,
      );
      expect(asked, 5, reason: 'it gave up while the node was still finding');
      // The CONTROL for the widening below: a carrier set that never grows is
      // handed over ONCE. Registering no longer ends the watch, so without this
      // the widening could be "start on every tick" and nothing would say so.
      expect(started, [
        [id(1)],
      ]);
    });

    // Measured on the phone: `candidates — 0 configured + 1 discovered`, one
    // REGISTERED, `start done`, and forty seconds later EIGHT active peers —
    // including the three relays the other side drains. The mailbox stayed
    // frozen on the one stale peer for the life of the process, so the sender
    // resolved an ad naming a relay it cannot reach and first contact could not
    // be delivered while both sides sat on the same three relays.
    test('hands over the carriers that arrive AFTER registration', () async {
      var asked = 0;
      final started = <List<NodeId>>[];
      await startMailboxWhenCarriersExist(
        // One peer at boot; the rest of the island a few ticks later.
        candidates: () async => ++asked < 2 ? [id(1)] : [id(1), id(2), id(3)],
        start: (relays) async => started.add(relays),
        stopped: Completer<void>(),
        interval: Duration.zero,
        attempts: 6,
      );
      expect(
        started,
        [
          [id(1)],
          [id(1), id(2), id(3)],
        ],
        reason:
            'the relays that appeared after the first success never '
            'reached the mailbox',
      );
    });

    test('does not start on an empty list', () async {
      var started = 0;
      await startMailboxWhenCarriersExist(
        candidates: () async => const <NodeId>[],
        start: (_) async => started++,
        stopped: Completer<void>(),
        interval: Duration.zero,
        attempts: 3,
      );
      expect(started, 0);
    });

    test('forwards removals and continues discovering later replacements', () {
      fakeAsync((clock) {
        final stopped = Completer<void>();
        final original = id(1);
        final replacement = id(2);
        var candidates = [original];
        final handed = <List<NodeId>>[];
        unawaited(
          startMailboxWhenCarriersExist(
            candidates: () async => candidates,
            start: (relays) async => handed.add(relays),
            stopped: stopped,
          ),
        );
        clock.flushMicrotasks();
        candidates = [];
        clock.elapse(const Duration(minutes: 6));
        candidates = [replacement];
        clock.elapse(const Duration(seconds: 10));
        expect(handed, [
          [original],
          <NodeId>[],
          [replacement],
        ]);
        stopped.complete();
        clock.flushMicrotasks();
        expect(clock.nonPeriodicTimerCount, 0);
      });
    });

    test(
      'leaves repeated registration of existing candidates to the mailbox',
      () async {
        var asked = 0;
        var started = 0;
        await startMailboxWhenCarriersExist(
          candidates: () async {
            asked++;
            return [id(2)];
          },
          start: (_) async => started++,
          stopped: Completer<void>(),
          interval: Duration.zero,
          attempts: 4,
        );
        expect(asked, 4);
        expect(started, 1);
      },
    );

    test(
      'does not register from a lookup completed after cancellation',
      () async {
        final lookup = Completer<List<NodeId>>();
        final stopped = Completer<void>();
        var starts = 0;
        var settled = false;
        final watch = startMailboxWhenCarriersExist(
          candidates: () => lookup.future,
          start: (_) async => starts++,
          stopped: stopped,
          interval: Duration.zero,
          attempts: 1,
        ).then((_) => settled = true);
        stopped.complete();
        await Future<void>.value();
        expect(
          settled,
          isFalse,
          reason: 'the active lookup still owns its work',
        );
        lookup.complete([id(1)]);
        await watch;
        expect(starts, 0);
      },
    );

    test('cancellation wakes the watch and removes its retry timer', () {
      fakeAsync((clock) {
        final stopped = Completer<void>();
        var asked = 0;
        var settled = false;
        unawaited(
          startMailboxWhenCarriersExist(
            candidates: () async {
              asked++;
              return [];
            },
            start: (_) async {},
            stopped: stopped,
          ).then<void>((_) => settled = true),
        );
        clock.flushMicrotasks();
        expect(asked, 1);
        expect(clock.nonPeriodicTimerCount, 1);
        stopped.complete();
        clock.flushMicrotasks();
        expect(settled, isTrue);
        expect(clock.nonPeriodicTimerCount, 0);
        clock.elapse(const Duration(minutes: 5));
        expect(asked, 1);
      });
    });

    test('asks nobody once the stack it belongs to is gone', () async {
      // The check has to come BEFORE the question, not after the answer: a
      // disposed stack's transport is a dead handle, and asking it is the
      // "handle already closed" spam this provider is careful about elsewhere.
      var asked = 0;
      await startMailboxWhenCarriersExist(
        candidates: () async {
          asked++;
          return [id(3)];
        },
        start: (_) async {},
        stopped: Completer<void>()..complete(),
        interval: Duration.zero,
        attempts: 50,
      );
      expect(asked, 0, reason: 'it questioned a stack that was already gone');
    });
  });
}
