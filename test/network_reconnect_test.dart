import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:xveil/core/diagnostic_background.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/network_reconnect.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/providers.dart';

class _Connectivity implements Connectivity {
  _Connectivity({bool broadcast = false})
    : changes = broadcast
          ? StreamController<List<ConnectivityResult>>.broadcast(sync: true)
          : StreamController<List<ConnectivityResult>>(sync: true);
  final StreamController<List<ConnectivityResult>> changes;
  int currentReads = 0;
  Completer<List<ConnectivityResult>>? currentGate;
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async {
    currentReads++;
    return currentGate?.future ?? [ConnectivityResult.wifi];
  }

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => changes.stream;
}

class _Transport extends LoopbackTransport implements NetworkChangeTransport {
  final observed = <NetworkAttachment>[];
  final attachments = <NetworkAttachment>[];
  int failures = 0;
  Completer<void>? notificationGate;
  @override
  void observeNetworkAttachment(NetworkAttachment attachment) {
    attachments.add(attachment);
  }

  @override
  Future<void> networkChanged(NetworkAttachment attachment) async {
    observed.add(attachment);
    final gate = notificationGate;
    if (gate != null) await gate.future;
    if (failures > 0) {
      failures--;
      throw StateError('transient IPC outage');
    }
  }
}

class _Session implements MultiIdentitySession {
  _Session(this.stacks);
  final Map<String, RealVeilStack> stacks;
  @override
  List<String> get labels => stacks.keys.toList();
  @override
  RealVeilStack? stackFor(String label) => stacks[label];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RealVeilStack _stack(_Transport transport) => RealVeilStack.overParts(
  controller: StaticNodeController(NodeStatus.stopped),
  transport: transport,
  myInvite: BootstrapInvite(publicKey: Uint8List(32), nonce: Uint8List(8)),
);

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('internet validation alone does not reset Veil sessions', () {
    fakeAsync((time) {
      final events = StreamController<NetworkObservation>(sync: true);
      final changes = <NetworkAttachment>[];
      NetworkObservation wifi(bool validated) => NetworkObservation(
        NetworkAttachment.wifi,
        revision: 1,
        validated: validated,
      );
      final observer = NetworkReconnect.observations(
        current: () async => wifi(false),
        changes: events.stream,
        notify: (kind, _) async => changes.add(kind),
      );
      unawaited(observer.start());
      time.flushMicrotasks();
      for (final signal in [true, false, true]) {
        events.add(wifi(signal));
        time.flushMicrotasks();
      }
      expect(changes, [NetworkAttachment.wifi]);
      unawaited(observer.dispose());
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });

  test('stalled discovery update cannot block latest cost', () {
    fakeAsync((time) {
      final events = StreamController<NetworkObservation>(sync: true);
      final gate = Completer<void>();
      final updates = <bool>[];
      final attachments = <NetworkAttachment>[];
      final observer = NetworkReconnect.observations(
        current: () async =>
            const NetworkObservation(NetworkAttachment.wifi, metered: false),
        changes: events.stream,
        resolveDiscoveryEconomy: (state) => state.metered,
        setDiscoveryEconomy: (enabled) async {
          updates.add(enabled);
          if (!enabled) await gate.future;
        },
        notify: (kind, _) async => attachments.add(kind),
      );
      unawaited(observer.start());
      time.flushMicrotasks();
      events.add(
        const NetworkObservation(NetworkAttachment.cellular, metered: true),
      );
      time.elapse(const Duration(minutes: 5));
      expect(attachments, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(updates, [false, true]);
      gate.complete();
      time.flushMicrotasks();
      expect(updates, [false, true, true]);
      unawaited(observer.dispose());
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });

  test('latest network attachment survives a stalled notification', () {
    fakeAsync((time) {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final gate = Completer<void>();
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        notify: (kind, _) async {
          observed.add(kind);
          if (observed.length == 1) await gate.future;
        },
      );
      unawaited(observer.start());
      time.flushMicrotasks();
      changes.add([ConnectivityResult.mobile]);
      time.elapse(const Duration(seconds: 40));
      expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(gate.isCompleted, isFalse);
      gate.complete();
      time.flushMicrotasks();
      expect(observed, [
        NetworkAttachment.wifi,
        NetworkAttachment.cellular,
        NetworkAttachment.cellular,
      ]);
      unawaited(observer.dispose());
      unawaited(changes.close());
      time.flushMicrotasks();
    });
  });

  test('a retired notification lane cannot block its replacement', () {
    fakeAsync((time) {
      final changes = StreamController<NetworkObservation>(sync: true);
      final old = Completer<void>();
      Future<void>? pending = old.future;
      final notified = <NetworkAttachment>[];
      final observer = NetworkReconnect.observations(
        current: () async =>
            const NetworkObservation(NetworkAttachment.cellular, revision: 1),
        changes: changes.stream,
        pendingNotification: () => pending,
        notify: (kind, _) async {
          notified.add(kind);
        },
      );
      unawaited(observer.start());
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 21));
      expect(notified, [NetworkAttachment.cellular]);
      pending = null;
      old.complete();
      time.flushMicrotasks();
      expect(notified, [NetworkAttachment.cellular, NetworkAttachment.cellular]);
      unawaited(observer.dispose());
      unawaited(changes.close());
      time.flushMicrotasks();
      expect(time.pendingTimers, isEmpty);
    });
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'discovery economy follows cost and preference without extra reconnects',
    () async {
      final events = StreamController<NetworkObservation>(sync: true);
      final actions = <Object>[];
      var reduceOnMetered = true;
      final observer = NetworkReconnect.observations(
        current: () async => const NetworkObservation(
          NetworkAttachment.wifi,
          revision: 1,
          metered: false,
        ),
        changes: events.stream,
        resolveDiscoveryEconomy: (state) =>
            reduceOnMetered && state.metered != false,
        setDiscoveryEconomy: (enabled) async => actions.add(enabled),
        notify: (attachment, _) async => actions.add(attachment),
      );
      try {
        await observer.start();
        await _flush();
        events.add(
          const NetworkObservation(
            NetworkAttachment.cellular,
            revision: 2,
            metered: true,
          ),
        );
        await _flush();
        reduceOnMetered = false;
        observer.refreshDiscoveryEconomy();
        await _flush();
        events.add(
          const NetworkObservation(
            NetworkAttachment.cellular,
            revision: 2,
            metered: false,
          ),
        );
        await _flush();
        reduceOnMetered = true;
        observer.refreshDiscoveryEconomy();
        events.add(
          const NetworkObservation(
            NetworkAttachment.cellular,
            revision: 2,
            metered: true,
          ),
        );
        await _flush();
        expect(actions, [
          false,
          NetworkAttachment.wifi,
          true,
          NetworkAttachment.cellular,
          false,
          true,
        ]);
      } finally {
        await observer.dispose();
        await events.close();
      }
    },
  );

  test('fallback Wi-Fi events trigger a new attachment notification', () async {
    final connectivity = _Connectivity();
    final source = NetworkObservationSource(connectivity, isAndroid: false);
    final attempts = <NetworkAttachment>[];
    final observer = NetworkReconnect.observations(
      current: source.current,
      changes: source.changes,
      notify: (attachment, _) async {
        attempts.add(attachment);
      },
    );
    try {
      await observer.start();
      connectivity.changes.add([ConnectivityResult.wifi]);
      await _flush();
      expect(attempts, [NetworkAttachment.wifi, NetworkAttachment.wifi]);
      connectivity.changes.add([ConnectivityResult.none]);
      await _flush();
      expect(attempts, [
        NetworkAttachment.wifi,
        NetworkAttachment.wifi,
        NetworkAttachment.offline,
      ]);
    } finally {
      await observer.dispose();
      await source.dispose();
      await connectivity.changes.close();
    }
  });

  test('desktop same-path events do not reconnect healthy sessions', () async {
    final connectivity = _Connectivity();
    int? signature = 10;
    final source = NetworkObservationSource(
      connectivity,
      isAndroid: false,
      legacyPathSignature: () async => signature,
    );
    final attempts = <NetworkAttachment>[];
    final observer = NetworkReconnect.observations(
      current: source.current,
      changes: source.changes,
      notify: (attachment, _) async => attempts.add(attachment),
    );
    try {
      await observer.start();
      for (var i = 0; i < 10; i++) {
        connectivity.changes.add([ConnectivityResult.wifi]);
      }
      await _flush();
      expect(attempts, [NetworkAttachment.wifi]);
      signature = null;
      connectivity.changes.add([ConnectivityResult.wifi]);
      await _flush();
      expect(attempts, [NetworkAttachment.wifi]);
      signature = 11;
      connectivity.changes.add([ConnectivityResult.wifi]);
      await _flush();
      expect(attempts, [NetworkAttachment.wifi, NetworkAttachment.wifi]);
      connectivity.changes.add([ConnectivityResult.none]);
      await _flush();
      connectivity.changes.add([ConnectivityResult.wifi]);
      await _flush();
      expect(attempts, [
        NetworkAttachment.wifi,
        NetworkAttachment.wifi,
        NetworkAttachment.offline,
        NetworkAttachment.wifi,
      ]);
    } finally {
      await observer.dispose();
      await source.dispose();
      await connectivity.changes.close();
    }
  });

  test('new desktop path event replaces a parked signature read', () async {
    final connectivity = _Connectivity();
    final stale = Completer<int?>();
    var reads = 0;
    final source = NetworkObservationSource(
      connectivity,
      isAndroid: false,
      legacyPathSignature: () async {
        reads++;
        if (reads == 2) return stale.future;
        return 10;
      },
    );
    final attempts = <NetworkAttachment>[];
    final observer = NetworkReconnect.observations(
      current: source.current,
      changes: source.changes,
      notify: (attachment, _) async => attempts.add(attachment),
    );
    try {
      await observer.start();
      connectivity.changes.add([ConnectivityResult.wifi]);
      await _flush();
      expect(reads, 2);
      for (var i = 0; i < 10; i++) {
        connectivity.changes.add([ConnectivityResult.wifi]);
      }
      stale.complete(11);
      await _flush();
      expect(reads, 3);
      expect(attempts, [NetworkAttachment.wifi]);
    } finally {
      await observer.dispose();
      await source.dispose();
      await connectivity.changes.close();
    }
  });

  test('a discovery economy error does not prevent the handover', () {
    fakeAsync((clock) {
      final actions = <Object>[];
      final observer = NetworkReconnect.observations(
        current: () async => const NetworkObservation(
          NetworkAttachment.cellular,
          revision: 1,
          metered: true,
        ),
        changes: const Stream.empty(),
        resolveDiscoveryEconomy: (state) => state.metered,
        setDiscoveryEconomy: (enabled) async {
          actions.add(enabled);
          if (actions.length == 1) throw StateError('node busy');
        },
        notify: (attachment, _) async => actions.add(attachment),
      );
      unawaited(observer.start());
      clock.flushMicrotasks();
      expect(actions, [true, NetworkAttachment.cellular]);
      clock.elapse(const Duration(seconds: 1));
      expect(actions, [true, NetworkAttachment.cellular, true]);
      unawaited(observer.dispose());
      clock.flushMicrotasks();
    });
  });

  test(
    'a lost policy reply cannot leave a reverted preference unapplied',
    () async {
      final reply = Completer<void>();
      final actions = <Object>[];
      var reduceOnMetered = false;
      var nodeEconomy = false;
      final observer = NetworkReconnect.observations(
        current: () async => const NetworkObservation(
          NetworkAttachment.cellular,
          revision: 1,
          metered: true,
        ),
        changes: const Stream.empty(),
        resolveDiscoveryEconomy: (_) => reduceOnMetered,
        setDiscoveryEconomy: (enabled) async {
          nodeEconomy = enabled;
          actions.add(enabled);
          if (enabled) await reply.future;
        },
        notify: (attachment, _) async => actions.add(attachment),
      );
      try {
        await observer.start();
        await _flush();
        reduceOnMetered = true;
        observer.refreshDiscoveryEconomy();
        expect(nodeEconomy, isTrue);
        reduceOnMetered = false;
        observer.refreshDiscoveryEconomy();
        reply.completeError(TimeoutException('discovery policy reply lost'));
        await _flush();

        expect(nodeEconomy, isFalse);
        expect(actions, [false, NetworkAttachment.cellular, true, false]);
      } finally {
        await observer.dispose();
      }
    },
  );

  test(
    'a pending discovery policy leaves network handovers available',
    () async {
      final events = StreamController<NetworkObservation>(sync: true);
      final firstPolicy = Completer<void>();
      final actions = <Object>[];
      final observer = NetworkReconnect.observations(
        current: () async =>
            const NetworkObservation(NetworkAttachment.wifi, metered: false),
        changes: events.stream,
        resolveDiscoveryEconomy: (state) => state.metered,
        setDiscoveryEconomy: (enabled) async {
          actions.add(enabled);
          if (!enabled) await firstPolicy.future;
        },
        notify: (attachment, _) async => actions.add(attachment),
      );
      try {
        await observer.start();
        await _flush();
        expect(actions, [false, NetworkAttachment.wifi]);
        events.add(
          const NetworkObservation(NetworkAttachment.cellular, metered: true),
        );
        await _flush();
        expect(actions, [
          false,
          NetworkAttachment.wifi,
          NetworkAttachment.cellular,
        ]);
        firstPolicy.complete();
        await _flush();
        expect(actions, [
          false,
          NetworkAttachment.wifi,
          NetworkAttachment.cellular,
          true,
        ]);
      } finally {
        if (!firstPolicy.isCompleted) firstPolicy.complete();
        await observer.dispose();
        await events.close();
      }
    },
  );

  test(
    'a pending handover leaves discovery policy updates available',
    () async {
      final events = StreamController<NetworkObservation>(sync: true);
      final firstNotification = Completer<void>();
      final actions = <Object>[];
      final observer = NetworkReconnect.observations(
        current: () async =>
            const NetworkObservation(NetworkAttachment.wifi, metered: false),
        changes: events.stream,
        resolveDiscoveryEconomy: (state) => state.metered,
        setDiscoveryEconomy: (enabled) async => actions.add(enabled),
        notify: (attachment, _) async {
          actions.add(attachment);
          if (attachment == NetworkAttachment.wifi) {
            await firstNotification.future;
          }
        },
      );
      try {
        await observer.start();
        await _flush();
        expect(actions, [false, NetworkAttachment.wifi]);
        events.add(
          const NetworkObservation(NetworkAttachment.cellular, metered: true),
        );
        await _flush();
        expect(actions, [false, NetworkAttachment.wifi, true]);
        firstNotification.complete();
        await _flush();
        expect(actions, [
          false,
          NetworkAttachment.wifi,
          true,
          NetworkAttachment.cellular,
        ]);
      } finally {
        if (!firstNotification.isCompleted) firstNotification.complete();
        await observer.dispose();
        await events.close();
      }
    },
  );

  test(
    'a returning observer waits only for its retired policy update',
    () async {
      final events = StreamController<NetworkObservation>(sync: true);
      final retiredPolicy = Completer<void>();
      final actions = <Object>[];
      final observer = NetworkReconnect.observations(
        current: () async =>
            const NetworkObservation(NetworkAttachment.wifi, metered: false),
        changes: events.stream,
        pendingDiscoveryEconomy: () =>
            retiredPolicy.isCompleted ? null : retiredPolicy.future,
        resolveDiscoveryEconomy: (state) => state.metered,
        setDiscoveryEconomy: (enabled) async => actions.add(enabled),
        notify: (attachment, _) async => actions.add(attachment),
      );
      try {
        await observer.start();
        events.add(
          const NetworkObservation(NetworkAttachment.cellular, metered: true),
        );
        await _flush();
        expect(actions, [NetworkAttachment.wifi, NetworkAttachment.cellular]);

        retiredPolicy.complete();
        await _flush();
        expect(actions, [
          NetworkAttachment.wifi,
          NetworkAttachment.cellular,
          true,
        ]);
      } finally {
        if (!retiredPolicy.isCompleted) retiredPolicy.complete();
        await observer.dispose();
        await events.close();
      }
    },
  );

  test(
    'Android replaces a default Wi-Fi network even when its type is unchanged',
    () async {
      const channel = 'xveil/default_network';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel(channel), (
        call,
      ) async {
        return {'kind': 'wifi', 'revision': 1};
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('$channel/events'),
        (_) async => null,
      );
      final connectivity = _Connectivity(broadcast: true);
      final transport = _Transport();
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          networkObservationSourceProvider.overrideWith((ref) {
            final source = NetworkObservationSource(
              connectivity,
              isAndroid: true,
            );
            ref.onDispose(() => unawaited(source.dispose()));
            return source;
          }),
          realStackProvider.overrideWith((_) => _stack(transport)),
        ],
      );
      Future<void> event(int revision) async {
        await messenger.handlePlatformMessage(
          '$channel/events',
          const StandardMethodCodec().encodeSuccessEnvelope({
            'kind': 'wifi',
            'revision': revision,
          }),
          (_) {},
        );
        await _flush();
      }

      try {
        container.read(networkReconnectProvider);
        await _flush();
        await event(1);
        expect(transport.observed, [NetworkAttachment.wifi]);
        await event(2);
        expect(
          transport.observed,
          [NetworkAttachment.wifi, NetworkAttachment.wifi],
          reason: 'new Android Network must invalidate the old sessions',
        );
        await event(2);
        expect(
          transport.observed,
          hasLength(2),
          reason: 'capability repeats are not handovers',
        );
      } finally {
        container.dispose();
        await _flush();
        await connectivity.changes.close();
        messenger.setMockMethodCallHandler(const MethodChannel(channel), null);
        messenger.setMockMethodCallHandler(
          const MethodChannel('$channel/events'),
          null,
        );
      }
    },
  );

  test(
    'pending diagnostic read never holds handover or its next generation',
    () async {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final gate = Completer<Map<Object?, Object?>?>();
      var reads = 0;
      final sampler = DiagnosticBackgroundSampler(
        journal: DiagnosticJournal(enabled: true),
        readState: () {
          reads++;
          return gate.future;
        },
      );
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        onAttachmentChanged: (_) => sampler.request(),
        notify: (kind, _) async => observed.add(kind),
      );
      await observer.start();
      changes.add([ConnectivityResult.mobile]);
      await _flush();
      changes.add([ConnectivityResult.mobile]);
      await _flush();
      expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(reads, 1, reason: 'OS query still pending, repair has completed');
      sampler.dispose();
      await observer.dispose();
      gate.complete(null);
      await _flush();
      expect(reads, 1, reason: 'dispose discards queued diagnostic sample');
      await changes.close();
    },
  );

  test('a refused diagnostic observer cannot break repair', () async {
    final changes = StreamController<List<ConnectivityResult>>(sync: true);
    final observed = <NetworkAttachment>[];
    final observer = NetworkReconnect(
      current: () async => [ConnectivityResult.wifi],
      changes: changes.stream,
      onAttachmentChanged: (_) => throw StateError('private-canary'),
      notify: (kind, _) async => observed.add(kind),
    );
    await observer.start();
    changes.add([ConnectivityResult.mobile]);
    await _flush();
    expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
    await observer.dispose();
    await changes.close();
  });

  test('handover retries a transient failure without another OS event', () {
    fakeAsync((clock) {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      var attempts = 0;
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        notify: (_, _) async {
          if (++attempts == 1) throw StateError('transient IPC outage');
        },
      );
      unawaited(observer.start());
      clock.flushMicrotasks();
      expect(attempts, 1);
      clock.elapse(const Duration(seconds: 1));
      clock.flushMicrotasks();
      expect(attempts, 2);
      clock.elapse(const Duration(minutes: 1));
      expect(attempts, 2, reason: 'successful notification must stop retries');
      unawaited(observer.dispose());
      unawaited(changes.close());
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('initial network query retries while the OS sends no events', () {
    fakeAsync((clock) {
      final changes = StreamController<NetworkObservation>(sync: true);
      final reads = <int>[];
      final attachments = <NetworkAttachment>[];
      final policy = <bool>[];
      final observer = NetworkReconnect.observations(
        current: () async {
          reads.add(clock.elapsed.inSeconds);
          if (reads.length < 3) throw StateError('network service unavailable');
          return const NetworkObservation(
            NetworkAttachment.cellular,
            revision: 1,
            metered: true,
          );
        },
        changes: changes.stream,
        notify: (attachment, _) async => attachments.add(attachment),
        resolveDiscoveryEconomy: (observation) => observation.metered,
        setDiscoveryEconomy: (enabled) async => policy.add(enabled),
      );
      unawaited(observer.start());
      clock.flushMicrotasks();
      expect(reads, [0]);
      clock.elapse(const Duration(minutes: 1));
      expect(reads, [0, 1, 3]);
      expect(attachments, [NetworkAttachment.cellular]);
      expect(policy, [true]);
      unawaited(observer.dispose());
      unawaited(changes.close());
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('an OS observation or disposal cancels the startup query retry', () {
    fakeAsync((clock) {
      for (final receiveEvent in [true, false]) {
        final changes = StreamController<List<ConnectivityResult>>(sync: true);
        final attachments = <NetworkAttachment>[];
        var reads = 0;
        final observer = NetworkReconnect(
          current: () async {
            reads++;
            throw StateError('network service unavailable');
          },
          changes: changes.stream,
          notify: (attachment, _) async => attachments.add(attachment),
        );
        unawaited(observer.start());
        clock.flushMicrotasks();
        expect(clock.pendingTimers, hasLength(1));
        if (receiveEvent) {
          changes.add([ConnectivityResult.wifi]);
        } else {
          unawaited(observer.dispose());
        }
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);
        clock.elapse(const Duration(minutes: 1));
        expect(reads, 1);
        expect(attachments, [if (receiveEvent) NetworkAttachment.wifi]);
        unawaited(observer.dispose());
        unawaited(changes.close());
        clock.flushMicrotasks();
      }
    });
  });

  test('failed handover backs off, and disposal cancels its retry', () {
    fakeAsync((clock) {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final attempts = <int>[];
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        notify: (_, _) async {
          attempts.add(clock.elapsed.inSeconds);
          throw StateError('node unavailable');
        },
      );
      unawaited(observer.start());
      clock.flushMicrotasks();
      clock.elapse(const Duration(seconds: 91));
      expect(attempts, [0, 1, 3, 7, 15, 31, 61, 91]);
      expect(clock.pendingTimers, hasLength(1));
      unawaited(observer.dispose());
      unawaited(changes.close());
      clock.flushMicrotasks();
      clock.elapse(const Duration(minutes: 2));
      expect(attempts, hasLength(8));
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('a newer attachment supersedes a pending retry generation', () {
    fakeAsync((clock) {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final kinds = <NetworkAttachment>[];
      final generations = <int>[];
      final gate = Completer<void>();
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        notify: (kind, generation) async {
          kinds.add(kind);
          generations.add(generation);
          if (kinds.length == 1) throw StateError('node unavailable');
          await gate.future;
        },
      );
      unawaited(observer.start());
      clock.flushMicrotasks();
      changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      clock.elapse(const Duration(seconds: 2));
      expect(kinds, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(generations, [1, 2]);
      // Only the active notification deadline remains, not the old retry.
      expect(clock.pendingTimers, hasLength(1));
      gate.complete();
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
      clock.elapse(const Duration(minutes: 1));
      expect(kinds, hasLength(2));
      unawaited(observer.dispose());
      unawaited(changes.close());
      clock.flushMicrotasks();
    });
  });

  test('duplicate network events preserve the pending IPC retry delay', () {
    fakeAsync((clock) {
      final changes = StreamController<NetworkObservation>(sync: true);
      const wifi = NetworkObservation(NetworkAttachment.wifi, revision: 1);
      final attempts = <(int, int)>[];
      final observer = NetworkReconnect.observations(
        current: () async => wifi,
        changes: changes.stream,
        notify: (_, generation) async {
          attempts.add((clock.elapsed.inMilliseconds, generation));
          throw StateError('node unavailable');
        },
      );
      unawaited(observer.start());
      clock.flushMicrotasks();
      for (var i = 0; i < 9; i++) {
        clock.elapse(const Duration(milliseconds: 100));
        changes.add(wifi);
        clock.flushMicrotasks();
      }
      expect(attempts, [(0, 1)]);
      clock.elapse(const Duration(milliseconds: 100));
      expect(attempts, [(0, 1), (1000, 1)]);
      changes.add(
        const NetworkObservation(NetworkAttachment.wifi, revision: 2),
      );
      clock.flushMicrotasks();
      expect(attempts, [(0, 1), (1000, 1), (1000, 2)]);
      clock.elapse(const Duration(seconds: 1));
      expect(attempts.last, (2000, 2));
      unawaited(observer.dispose());
      unawaited(changes.close());
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
    });
  });

  for (final blockedActive in [false, true]) {
    test('a blocked identity cannot delay another handover '
        '(active=$blockedActive)', () {
      fakeAsync((clock) {
        final connectivity = _Connectivity();
        final a = _Transport();
        final b = _Transport();
        final gate = Completer<void>();
        final blocked = blockedActive ? a : b;
        final healthy = blockedActive ? b : a;
        blocked.notificationGate = gate;
        final stackA = _stack(a), stackB = _stack(b);
        final container = ProviderContainer(
          overrides: [
            networkConnectivityProvider.overrideWithValue(connectivity),
            realStackProvider.overrideWith((_) => stackA),
            sessionProvider.overrideWith(
              (_) => _Session({'a': stackA, 'b': stackB}),
            ),
          ],
        );
        container.read(networkReconnectProvider);
        clock.flushMicrotasks();
        expect(blocked.observed, [NetworkAttachment.wifi]);
        expect(healthy.observed, [NetworkAttachment.wifi]);

        connectivity.changes.add([ConnectivityResult.mobile]);
        clock.flushMicrotasks();
        expect(
          healthy.observed,
          [NetworkAttachment.wifi, NetworkAttachment.cellular],
          reason: 'another node still owns its previous IPC operation',
        );
        expect(blocked.observed, [NetworkAttachment.wifi]);

        connectivity.changes.add([ConnectivityResult.wifi]);
        clock.flushMicrotasks();
        expect(healthy.observed, [
          NetworkAttachment.wifi,
          NetworkAttachment.cellular,
          NetworkAttachment.wifi,
        ]);
        expect(blocked.observed, [NetworkAttachment.wifi]);
        gate.complete();
        clock.flushMicrotasks();
        expect(
          blocked.observed,
          [NetworkAttachment.wifi, NetworkAttachment.wifi],
          reason: 'the occupied lane coalesces to the latest generation',
        );

        container.dispose();
        unawaited(connectivity.changes.close());
        unawaited(a.dispose());
        unawaited(b.dispose());
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);
      });
    });
  }

  test('local attachments arrive while an earlier IPC notification is pending', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final gate = Completer<void>();
      final transport = _Transport()..notificationGate = gate;
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => _stack(transport)),
        ],
      );
      try {
        container.read(networkReconnectProvider);
        clock.flushMicrotasks();
        expect(transport.observed, [NetworkAttachment.wifi]);

        connectivity.changes.add([ConnectivityResult.none]);
        connectivity.changes.add([ConnectivityResult.none]);
        clock.flushMicrotasks();
        expect(transport.attachments, [
          NetworkAttachment.wifi,
          NetworkAttachment.offline,
        ]);
        expect(transport.observed, [NetworkAttachment.wifi]);

        connectivity.changes.add([ConnectivityResult.mobile]);
        clock.flushMicrotasks();
        expect(transport.attachments.last, NetworkAttachment.cellular);
        expect(transport.observed, [NetworkAttachment.wifi]);

        gate.complete();
        clock.flushMicrotasks();
        expect(transport.observed, [
          NetworkAttachment.wifi,
          NetworkAttachment.cellular,
        ]);
      } finally {
        if (!gate.isCompleted) gate.complete();
        container.dispose();
        unawaited(connectivity.changes.close());
        unawaited(transport.dispose());
        clock.flushMicrotasks();
      }
    });
  });

  test('fanout retries only failed identities in the same generation', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final a = _Transport();
      final b = _Transport()..failures = 1;
      final stackA = _stack(a), stackB = _stack(b);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith(
            (_) => _Session({'a': stackA, 'b': stackB}),
          ),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      expect(a.observed, [NetworkAttachment.wifi]);
      expect(b.observed, [NetworkAttachment.wifi]);
      clock.elapse(const Duration(seconds: 1));
      expect(a.observed, [NetworkAttachment.wifi]);
      expect(b.observed, [NetworkAttachment.wifi, NetworkAttachment.wifi]);
      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      connectivity.changes.add([ConnectivityResult.wifi]);
      clock.flushMicrotasks();
      expect(a.observed, [
        NetworkAttachment.wifi,
        NetworkAttachment.cellular,
        NetworkAttachment.wifi,
      ]);
      expect(b.observed, [
        NetworkAttachment.wifi,
        NetworkAttachment.wifi,
        NetworkAttachment.cellular,
        NetworkAttachment.wifi,
      ]);
      container.dispose();
      unawaited(connectivity.changes.close());
      unawaited(a.dispose());
      unawaited(b.dispose());
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('returning identity waits for its retired notification', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final a = _Transport();
      final gate = Completer<void>();
      final b = _Transport()..notificationGate = gate;
      final stackA = _stack(a), stackB = _stack(b);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith(
            (_) => _Session({'a': stackA, 'b': stackB}),
          ),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.wifi]);
      container.read(sessionProvider.notifier).state = _Session({'a': stackA});
      clock.flushMicrotasks();
      connectivity.changes.add([ConnectivityResult.none]);
      clock.flushMicrotasks();
      expect(b.attachments, [NetworkAttachment.wifi]);
      container.read(sessionProvider.notifier).state = _Session({
        'a': stackA,
        'b': stackB,
      });
      clock.flushMicrotasks();
      expect(b.attachments, [NetworkAttachment.wifi, NetworkAttachment.offline]);
      expect(
        b.observed,
        [NetworkAttachment.wifi],
        reason: 'the returning node still owns its original native operation',
      );
      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      expect(b.attachments.last, NetworkAttachment.cellular);
      container.read(sessionProvider.notifier).state = _Session({'a': stackA});
      clock.flushMicrotasks();
      connectivity.changes.add([ConnectivityResult.ethernet]);
      clock.flushMicrotasks();
      expect(b.attachments.last, NetworkAttachment.cellular);
      container.read(sessionProvider.notifier).state = _Session({
        'a': stackA,
        'b': stackB,
      });
      clock.flushMicrotasks();
      expect(b.attachments.last, NetworkAttachment.ethernet);
      expect(b.observed, [NetworkAttachment.wifi]);

      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      expect(b.attachments.last, NetworkAttachment.cellular);
      expect(b.observed, [NetworkAttachment.wifi]);

      b.failures = 1;
      gate.complete();
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(a.observed, [
        NetworkAttachment.wifi,
        NetworkAttachment.offline,
        NetworkAttachment.cellular,
        NetworkAttachment.ethernet,
        NetworkAttachment.cellular,
      ]);
      container.dispose();
      unawaited(connectivity.changes.close());
      unawaited(a.dispose());
      unawaited(b.dispose());
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('new node uses the latest shared observation without replay', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final a = _Transport(), b = _Transport();
      final stackA = _stack(a), stackB = _stack(b);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith((_) => _Session({'a': stackA})),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      container.read(sessionProvider.notifier).state = _Session({
        'a': stackA,
        'b': stackB,
      });
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.cellular]);
      container.read(realStackProvider.notifier).state = stackB;
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.cellular]);
      expect(a.observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(connectivity.currentReads, 1);
      container.dispose();
      unawaited(connectivity.changes.close());
      unawaited(a.dispose());
      unawaited(b.dispose());
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('network events refresh a session whose node set changed in place', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final a = _Transport(), b = _Transport();
      final stackA = _stack(a), stackB = _stack(b);
      final stacks = {'a': stackA};
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith((_) => _Session(stacks)),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      stacks['b'] = stackB;
      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.cellular]);
      stacks.remove('b');
      connectivity.changes.add([ConnectivityResult.wifi]);
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.cellular]);
      expect(a.observed, [
        NetworkAttachment.wifi,
        NetworkAttachment.cellular,
        NetworkAttachment.wifi,
      ]);
      container.dispose();
      unawaited(connectivity.changes.close());
      unawaited(a.dispose());
      unawaited(b.dispose());
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('removed node cancels retries and does not block new identities', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final a = _Transport(), b = _Transport()..failures = 1;
      final stackA = _stack(a), stackB = _stack(b);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith(
            (_) => _Session({'a': stackA, 'b': stackB}),
          ),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      expect(clock.pendingTimers, hasLength(1));
      container.read(sessionProvider.notifier).state = _Session({'a': stackA});
      clock.flushMicrotasks();
      clock.elapse(const Duration(minutes: 1));
      expect(b.observed, [NetworkAttachment.wifi]);
      expect(clock.pendingTimers, isEmpty);
      container.read(sessionProvider.notifier).state = _Session({
        'a': stackA,
        'b': stackB,
      });
      clock.flushMicrotasks();
      expect(b.observed, [NetworkAttachment.wifi, NetworkAttachment.wifi]);
      expect(a.observed, [NetworkAttachment.wifi]);
      container.dispose();
      unawaited(connectivity.changes.close());
      unawaited(a.dispose());
      unawaited(b.dispose());
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('a late shared query cannot regress existing or newly added nodes', () {
    fakeAsync((clock) {
      final query = Completer<List<ConnectivityResult>>();
      final connectivity = _Connectivity()..currentGate = query;
      final a = _Transport(), b = _Transport(), c = _Transport();
      final stackA = _stack(a), stackB = _stack(b), stackC = _stack(c);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith(
            (_) => _Session({'a': stackA, 'b': stackB}),
          ),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      expect(a.observed, isEmpty);
      expect(b.observed, isEmpty);
      expect(connectivity.currentReads, 1);
      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      container.read(sessionProvider.notifier).state = _Session({
        'a': stackA,
        'b': stackB,
        'c': stackC,
      });
      clock.flushMicrotasks();
      query.complete([ConnectivityResult.wifi]);
      clock.flushMicrotasks();
      for (final transport in [a, b, c]) {
        expect(transport.observed, [NetworkAttachment.cellular]);
      }
      expect(connectivity.currentReads, 1);
      container.dispose();
      unawaited(connectivity.changes.close());
      for (final transport in [a, b, c]) {
        unawaited(transport.dispose());
      }
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('first node uses an event observed while no identities were online', () {
    fakeAsync((clock) {
      final connectivity = _Connectivity();
      final transport = _Transport();
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => null),
          sessionProvider.overrideWith((_) => null),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      connectivity.changes.add([ConnectivityResult.mobile]);
      container.read(realStackProvider.notifier).state = _stack(transport);
      clock.flushMicrotasks();
      expect(transport.observed, [NetworkAttachment.cellular]);
      expect(connectivity.currentReads, 0);
      container.dispose();
      unawaited(connectivity.changes.close());
      unawaited(transport.dispose());
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('provider disposal discards pending initial observations', () {
    fakeAsync((clock) {
      final query = Completer<List<ConnectivityResult>>();
      final connectivity = _Connectivity()..currentGate = query;
      final a = _Transport(), b = _Transport();
      final stackA = _stack(a), stackB = _stack(b);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith(
            (_) => _Session({'a': stackA, 'b': stackB}),
          ),
        ],
      );
      container.read(networkReconnectProvider);
      clock.flushMicrotasks();
      expect(connectivity.currentReads, 1);
      container.dispose();
      query.complete([ConnectivityResult.wifi]);
      connectivity.changes.add([ConnectivityResult.mobile]);
      clock.flushMicrotasks();
      expect(a.observed, isEmpty);
      expect(b.observed, isEmpty);
      unawaited(connectivity.changes.close());
      unawaited(a.dispose());
      unawaited(b.dispose());
      clock.flushMicrotasks();
      expect(connectivity.changes.hasListener, isFalse);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test(
    'attachment categories match the SDK priority without network details',
    () {
      expect(networkAttachmentOf([]), NetworkAttachment.offline);
      expect(
        networkAttachmentOf([ConnectivityResult.none]),
        NetworkAttachment.offline,
      );
      expect(
        networkAttachmentOf([ConnectivityResult.mobile]),
        NetworkAttachment.cellular,
      );
      expect(
        networkAttachmentOf([ConnectivityResult.ethernet]),
        NetworkAttachment.ethernet,
      );
      expect(
        networkAttachmentOf([ConnectivityResult.vpn]),
        NetworkAttachment.unknown,
      );
      expect(
        networkAttachmentOf([
          ConnectivityResult.wifi,
          ConnectivityResult.mobile,
        ]),
        NetworkAttachment.wifi,
      );
    },
  );

  test(
    'open UI receives wifi to cellular without a lifecycle resume',
    () async {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        notify: (kind, _) async => observed.add(kind),
      );
      await observer.start();
      changes.add([ConnectivityResult.mobile]);
      await _flush();
      expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      await observer.dispose();
      expect(changes.hasListener, isFalse);
      await changes.close();
    },
  );

  test(
    'a late initial query cannot overwrite a newer platform event',
    () async {
      final initial = Completer<List<ConnectivityResult>>();
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect(
        current: () => initial.future,
        changes: changes.stream,
        notify: (kind, _) async => observed.add(kind),
      );
      final starting = observer.start();
      changes.add([ConnectivityResult.mobile]);
      initial.complete([ConnectivityResult.wifi]);
      await starting;
      await _flush();
      expect(observed, [NetworkAttachment.cellular]);
      await observer.dispose();
      await changes.close();
    },
  );

  test('duplicate events do not tear down sessions twice', () async {
    final changes = StreamController<List<ConnectivityResult>>(sync: true);
    final gate = Completer<void>();
    final observed = <NetworkAttachment>[];
    final observer = NetworkReconnect(
      current: () async => [ConnectivityResult.wifi],
      changes: changes.stream,
      notify: (kind, _) async {
        observed.add(kind);
        await gate.future;
      },
    );
    await observer.start();
    changes.add([ConnectivityResult.wifi, ConnectivityResult.mobile]);
    changes.add([ConnectivityResult.wifi]);
    expect(observed, [NetworkAttachment.wifi]);
    gate.complete();
    await _flush();
    changes.add([ConnectivityResult.wifi]);
    await _flush();
    expect(observed, [NetworkAttachment.wifi]);
    await observer.dispose();
    await changes.close();
  });

  test(
    'handover during notification retains only the newest attachment',
    () async {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final gate = Completer<void>();
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect(
        current: () async => [ConnectivityResult.wifi],
        changes: changes.stream,
        notify: (kind, _) async {
          observed.add(kind);
          if (observed.length == 1) await gate.future;
        },
      );
      await observer.start();
      changes.add([ConnectivityResult.none]);
      changes.add([ConnectivityResult.mobile]);
      expect(observed, [NetworkAttachment.wifi]);
      gate.complete();
      await _flush();
      expect(observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      await observer.dispose();
      await changes.close();
    },
  );

  test('wifi mobile wifi during IPC still reconnects the final wifi', () async {
    final changes = StreamController<List<ConnectivityResult>>(sync: true);
    final gate = Completer<void>();
    final observed = <NetworkAttachment>[];
    final observer = NetworkReconnect(
      current: () async => [ConnectivityResult.wifi],
      changes: changes.stream,
      notify: (kind, _) async {
        observed.add(kind);
        if (observed.length == 1) await gate.future;
      },
    );
    await observer.start();
    changes.add([ConnectivityResult.mobile]);
    changes.add([ConnectivityResult.wifi]);
    gate.complete();
    await _flush();
    expect(observed, [NetworkAttachment.wifi, NetworkAttachment.wifi]);
    await observer.dispose();
    await changes.close();
  });

  test(
    'a successful retry stops attempts even if the same observation recurs',
    () {
      fakeAsync((clock) {
        final changes = StreamController<List<ConnectivityResult>>(sync: true);
        var attempts = 0;
        final observer = NetworkReconnect(
          current: () async => [ConnectivityResult.wifi],
          changes: changes.stream,
          notify: (_, _) async {
            if (++attempts == 1) throw StateError('synthetic');
          },
        );
        unawaited(observer.start());
        clock.flushMicrotasks();
        clock.elapse(const Duration(seconds: 1));
        expect(attempts, 2);
        changes.add([ConnectivityResult.wifi]);
        clock.elapse(const Duration(seconds: 30));
        expect(attempts, 2);
        unawaited(observer.dispose());
        unawaited(changes.close());
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);
      });
    },
  );

  test(
    'dispose discards a queued handover and a pending initial query',
    () async {
      final changes = StreamController<List<ConnectivityResult>>(sync: true);
      final initial = Completer<List<ConnectivityResult>>();
      final gate = Completer<void>();
      final observed = <NetworkAttachment>[];
      final observer = NetworkReconnect(
        current: () => initial.future,
        changes: changes.stream,
        notify: (kind, _) async {
          observed.add(kind);
          await gate.future;
        },
      );
      final starting = observer.start();
      changes.add([ConnectivityResult.wifi]);
      changes.add([ConnectivityResult.mobile]);
      await observer.dispose();
      gate.complete();
      initial.complete([ConnectivityResult.mobile]);
      await starting;
      await _flush();
      expect(observed, [NetworkAttachment.wifi]);
      expect(changes.hasListener, isFalse);
      await changes.close();
    },
  );

  test(
    'provider notifies all online identities and deduplicates active stack',
    () async {
      final connectivity = _Connectivity();
      final a = _Transport();
      final b = _Transport();
      final stackA = _stack(a);
      final stackB = _stack(b);
      final container = ProviderContainer(
        overrides: [
          networkConnectivityProvider.overrideWithValue(connectivity),
          realStackProvider.overrideWith((_) => stackA),
          sessionProvider.overrideWith(
            (_) => _Session({'a': stackA, 'b': stackB}),
          ),
        ],
      );
      container.read(networkReconnectProvider);
      await _flush();
      connectivity.changes.add([ConnectivityResult.mobile]);
      await _flush();
      expect(a.observed, [NetworkAttachment.wifi, NetworkAttachment.cellular]);
      expect(b.observed, a.observed);
      container.dispose();
      await _flush();
      expect(connectivity.changes.hasListener, isFalse);
      await connectivity.changes.close();
      await a.dispose();
      await b.dispose();
    },
  );
}
