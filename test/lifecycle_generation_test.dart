import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/multi_space_store.dart';
import 'package:xveil/data/storage/worker_death.dart';
import 'package:xveil/data/storage/worker_multi_space.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/roster.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/keep_all_online_controller.dart';
import 'package:xveil/state/messaging_providers.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/data/notifications/notification_service.dart';
import 'package:xveil/state/notifications.dart';
import 'package:xveil/state/providers.dart';

import 'support/expect_before.dart';
import 'support/fake_hv_container.dart';
import 'support/fake_multi_space.dart';

/// H-06 — the lifecycle generation.
///
/// Every boot in [AppController] publishes what it built into a provider AFTER
/// an await, and `lock()` sits squarely inside that window: it is reachable
/// from the tray and from the API, and the window is the whole node boot,
/// first-run mining included. A lock that landed there read the providers,
/// found them empty, tore down nothing and reported the app locked — and then
/// the boot it never saw finished and published a LIVE node and an OPEN
/// container behind the lock screen, with the phase walking back to `ready`.
///
/// Both directions are pinned, and every rollback test is paired with the
/// control that the SAME boot, left alone, still reaches `ready`: "the node
/// stays off" is trivially satisfiable by breaking the boot outright.

Uint8List _keys(int seed) => Uint8List.fromList(List.filled(64, seed));

class _NoopTransport implements VeilTransport {
  final _c = StreamController<InboundMessage>.broadcast();
  var disposed = 0;

  @override
  Future<NodeId> nodeId() async => NodeId(Uint8List(32));
  @override
  Stream<InboundMessage> messages() => _c.stream;
  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload, anonymous: true);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {}
  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async {
    disposed++;
    await _c.close();
  }
}

class _StubNode implements NodeController {
  var stopped = 0;
  bool refuseStop = false;

  /// When set, `stop` waits on it — a node whose FFI stop does not answer.
  Completer<void>? stopGate;
  @override
  NodeStatus get current => const NodeStatus(phase: NodePhase.connected);
  @override
  Stream<NodeStatus> status() => const Stream.empty();
  @override
  Future<void> start() async {}
  @override
  Future<void> setEconomyMode(bool economy) async {}
  @override
  Future<void> stop() async {
    stopped++;
    final gate = stopGate;
    if (gate != null) await gate.future;
    if (refuseStop) throw StateError('synthetic late node stop refusal');
  }
}

/// Records whether the shared container lock was released: `disposeAll` ends in
/// `_backing.close()`, and that flock is what the next unlock needs back.
class _RecordingBacking implements AsyncMultiSpaceBacking {
  @override
  Future<void> acknowledgeHardeningWarning(int id) async {}
  @override
  Future<String?> hardeningWarning(int id) async => null;
  _RecordingBacking(this._inner);
  final MultiSpaceBacking _inner;
  var closed = 0;
  Future<Uint8List?> Function()? nextProfileRead;

  @override
  Future<int> openSpace(Uint8List keys) async => _inner.openSpace(keys);
  @override
  Future<int> commit(int id, List<KvLogOp> ops) async => _inner.commit(id, ops);
  @override
  Future<Uint8List?> get(int id, int namespace, Uint8List key) async {
    final read = nextProfileRead;
    if (read != null &&
        namespace == Ns.settings &&
        String.fromCharCodes(key) == 'identity') {
      nextProfileRead = null;
      return read();
    }
    return _inner.get(id, namespace, key);
  }

  @override
  Future<Uint8List?> readLog(int id, int namespace, int logId) async =>
      _inner.readLog(id, namespace, logId);
  @override
  Future<List<KvLogEntry>> iterLogRange(
    int id, {
    required int namespace,
    int? start,
    int? end,
    required int limit,
  }) async => _inner.iterLogRange(
    id,
    namespace: namespace,
    start: start,
    end: end,
    limit: limit,
  );
  @override
  Future<int> count(int id, int namespace) async => _inner.count(id, namespace);
  @override
  Future<List<Uint8List>> kvKeys(int id, int namespace) async =>
      _inner.kvKeys(id, namespace);
  @override
  Future<Uint8List> exportKeys(int id) async => _inner.exportKeys(id);
  @override
  Future<void> scrub(int id) async => _inner.scrub(id);
  @override
  Future<SlotUtilization?> slotUtilization(int id) async =>
      _inner.slotUtilization(id);
  @override
  Future<void> vacuumOrphans(int id) async => _inner.vacuumOrphans(id);
  @override
  Future<void> close() async {
    closed++;
    _inner.close();
  }
}

BootstrapInvite _invite() =>
    BootstrapInvite(publicKey: Uint8List(32), nonce: Uint8List(8));

Future<void> _settle(ProviderContainer c) async {
  for (
    var i = 0;
    i < 30 && c.read(appControllerProvider).phase == AppPhase.bootstrapping;
    i++
  ) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  await Future<void>.delayed(const Duration(milliseconds: 20));
}

/// Wait until the boot under test has actually parked in its window.
Future<void> _pumpUntil(bool Function() ready, String what) async {
  for (var i = 0; i < 400 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue, reason: 'never reached: $what');
}

typedef _OneActive = ({
  ProviderContainer container,
  AppController controller,
  _NoopTransport transport,
  _StubNode node,
  Completer<void> gate,
  bool Function() booting,
});

_OneActive _oneActiveHarness() {
  SharedPreferences.setMockInitialValues({'onboarded': true});
  final fake = FakeHvContainer();
  final c = ProviderContainer(
    overrides: [
      singleSpaceStorageProvider.overrideWith((ref) => fake.storage()),
      deniableBootProvider.overrideWithValue(
        const DeniableBootConfig(
          runtimeDir: '/run',
          listenPort: 9000,
          storePath: '/x',
        ),
      ),
    ],
  );
  addTearDown(c.dispose);
  final ctrl = c.read(appControllerProvider.notifier);
  final transport = _NoopTransport();
  final node = _StubNode();
  final gate = Completer<void>();
  var entered = false;
  ctrl.debugDeniableStackStarter = (plan) async {
    entered = true;
    await gate.future;
    return RealVeilStack.overParts(
      controller: node,
      transport: transport,
      myInvite: _invite(),
    );
  };
  return (
    container: c,
    controller: ctrl,
    transport: transport,
    node: node,
    gate: gate,
    booting: () => entered,
  );
}

Future<void> _seedSingleIdentity(ProviderContainer c) async {
  final storage = c.read(singleSpaceStorageProvider);
  await storage.open(password: 'pw', createIfMissing: true);
  await storage.saveProfile(UserProfile(displayName: 'Solo'));
  await storage.close();
}

typedef _AllOnline = ({
  ProviderContainer container,
  AppController controller,
  _RecordingBacking backing,
  List<String> disposedNodes,
  List<String> startedNodes,
  Completer<void> gate,
  bool Function() booting,
  _GatedNotifications notifications,
});

Future<_AllOnline> _allOnlineHarness({
  bool rebuildable = false,
  Duration disposeBudget = const Duration(seconds: 10),
}) async {
  SharedPreferences.setMockInitialValues({
    'onboarded': true,
    'keep_all_online': true,
  });
  final raw = FakeMultiSpaceBacking();
  Future<void> seed(Uint8List keys, String name) async {
    final s = HiddenVolumeStorage.fromStore(
      MultiSpaceKvLogStore(raw, raw.openSpace(keys)),
    );
    await s.saveProfile(UserProfile(displayName: name));
  }

  await seed(_keys(1), 'Alice');
  await seed(_keys(2), 'Bob');

  final masterContainer = FakeHvContainer();
  final master = masterContainer.storage();
  await master.open(password: 'masterpw', createIfMissing: true);
  await master.saveRoster([
    RosterEntry(label: 'alice', spaceKeys: _keys(1)),
    RosterEntry(label: 'bob', spaceKeys: _keys(2)),
  ]);
  await master.close();

  final backing = _RecordingBacking(raw);
  final notifications = _GatedNotifications();
  final gate = Completer<void>();
  final disposedNodes = <String>[];
  final startedNodes = <String>[];
  var entered = false;
  MultiIdentitySession newSession() => MultiIdentitySession(
    backing,
    runtimeDirBase: '/run',
    listenPortBase: 9000,
    disposeBudget: disposeBudget,
    boot: (spec, storage) async {
      startedNodes.add(spec.label);
      entered = true;
      await gate.future;
      return IdentityNode(
        transport: _NoopTransport(),
        dispose: () async => disposedNodes.add(spec.label),
      );
    },
  );

  final session = newSession();

  final c = ProviderContainer(
    overrides: [
      notificationServiceProvider.overrideWithValue(notifications),
      singleSpaceStorageProvider.overrideWith(
        (ref) => masterContainer.storage(),
      ),
      deniableBootProvider.overrideWithValue(
        const DeniableBootConfig(
          runtimeDir: '/run',
          listenPort: 9000,
          storePath: '/x',
        ),
      ),
      sessionBuilderProvider.overrideWithValue(
        ({
          required storePath,
          required runtimeDir,
          required listenPort,
          required peersFor,
          obfs4Psk,
          required udpReflectors,
          required lazyMining,
          required proxy,
          required paddingPreset,
        }) => rebuildable ? newSession() : session,
      ),
    ],
  );
  addTearDown(c.dispose);
  final ctrl = c.read(appControllerProvider.notifier);
  c.read(keepAllOnlineProvider); // kick its async load
  await _settle(c);
  return (
    container: c,
    controller: ctrl,
    backing: backing,
    disposedNodes: disposedNodes,
    startedNodes: startedNodes,
    gate: gate,
    booting: () => entered,
    notifications: notifications,
  );
}

/// A notification service whose `cancelAll` can be parked.
///
/// `_activateOnline` drops the posted alerts of the identity being left before
/// it re-points anything, and that await is where a lock lands.
class _GatedNotifications extends NotificationService {
  Completer<void>? gate;
  int cancelCalls = 0;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> cancelAll() async {
    cancelCalls++;
    final g = gate;
    // ONE call is parked. `lock()` drops the posted alerts too, and it must
    // not queue behind the switch it is racing — that is a deadlock in the
    // test, not a property of the app.
    gate = null;
    if (g != null) await g.future;
  }

  @override
  Future<bool> show({
    required int id,
    required String title,
    required String body,
    String? payload,
    String? replyLabel,
    String? replyHint,
  }) async => true;
}

void main() {
  test(
    'one-active late rollback retains an unconfirmed node disposal',
    () async {
      final h = _oneActiveHarness();
      await _settle(h.container);
      await _seedSingleIdentity(h.container);
      final unlocking = h.controller.unlock('pw');
      await _pumpUntil(h.booting, 'one-active boot before rollback');
      await h.controller.lock();
      h.node.refuseStop = true;
      h.gate.complete();
      await unlocking;
      expect(h.container.read(realStackProvider), isNull);
      expect(h.node.stopped, 1);
      await expectLater(h.controller.lock(), throwsStateError);
      expect(h.controller.lastTeardown.complete, isFalse);
      expect(
        h.node.stopped,
        1,
        reason: 'do not replay a consumed failed rollback',
      );
    },
  );

  test('one-active: a lock during the node boot leaves the node OFF and the '
      'container closed — the boot refuses to publish itself', () async {
    final h = _oneActiveHarness();
    final c = h.container;
    await _settle(c);
    await _seedSingleIdentity(c);

    final unlocking = h.controller.unlock('pw');
    // Parked inside the boot: the stack exists nowhere yet, exactly as during a
    // real first-run mine.
    await _pumpUntil(h.booting, 'the deniable node boot');

    // The lock lands in the window. Before the fix it found `realStackProvider`
    // empty, tore nothing down, and returned "locked".
    await h.controller.lock();
    expect(c.read(appControllerProvider).phase, AppPhase.locked);

    // ...and NOW the node finishes coming up.
    h.gate.complete();
    await unlocking;

    expect(
      c.read(realStackProvider),
      isNull,
      reason: 'a live node was published into a session the user had ended',
    );
    expect(
      h.transport.disposed,
      1,
      reason: 'the node that came up after the lock was left on the network',
    );
    expect(h.node.stopped, 1, reason: 'the node was left running');
    expect(
      c.read(appControllerProvider).phase,
      AppPhase.locked,
      reason: 'the phase walked back off the lock screen after locking',
    );
    expect(
      c.read(singleSpaceStorageProvider).isOpen,
      isFalse,
      reason: 'the deniable container stayed open behind the lock screen',
    );
  });

  /// A node teardown that hangs must still free the provider for a reboot.
  ///
  /// `_ensureRealStack` returns early on a non-null `realStackProvider`, and the
  /// teardown used to null it only AFTER `dispose()` returned. A dispose that
  /// stops answering — the whole reason teardowns here are bounded — therefore
  /// left a dying stack in the provider, and the app ran with no node while
  /// believing it had one. The late completion then cleared the provider, by
  /// then possibly a new session's stack (report9 X-16).
  ///
  /// Asserted while the dispose is STILL hanging, which is the point: waiting
  /// for the bound to expire would test the bound, not the ordering.
  test(
    'one-active: a node teardown that hangs still frees the provider',
    () async {
      final h = _oneActiveHarness();
      await _seedSingleIdentity(h.container);
      h.gate.complete();
      await h.controller.unlock('pw');
      expect(
        h.container.read(realStackProvider),
        isNotNull,
        reason:
            'the harness never booted a stack, so nothing is being torn down',
      );

      h.node.stopGate = Completer<void>();
      final tearing = h.controller.lock();
      // Let the teardown reach its await on the hung stop.
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        h.container.read(realStackProvider),
        isNull,
        reason:
            'a hung dispose left the dying stack in the provider — the next '
            '_ensureRealStack returns early and the app runs with no node',
      );

      h.node.stopGate!.complete();
      await tearing;
    },
  );

  test('one-active CONTROL: with no lock the same boot reaches ready and the '
      'node IS published', () async {
    final h = _oneActiveHarness();
    final c = h.container;
    await _settle(c);
    await _seedSingleIdentity(c);

    h.gate.complete();
    await h.controller.unlock('pw');

    expect(c.read(appControllerProvider).phase, AppPhase.ready);
    expect(c.read(realStackProvider), isNotNull);
    expect(h.transport.disposed, 0);
    expect(h.node.stopped, 0);
  });

  test('all-online: a lock during bootAll disposes the session instead of '
      'publishing it — no node stays up, the shared lock goes back', () async {
    final h = await _allOnlineHarness(disposeBudget: Duration.zero);
    final c = h.container;

    final unlocking = h.controller.unlock('masterpw');
    await _pumpUntil(h.booting, 'the all-online node boot');
    expect(h.startedNodes, ['alice']);

    await h.controller.lock();
    expect(c.read(appControllerProvider).phase, AppPhase.locked);

    h.gate.complete();
    await unlocking;

    expect(
      c.read(sessionProvider),
      isNull,
      reason:
          'a session owning every identity\'s node was published after the '
          'lock that was supposed to reclaim it',
    );
    expect(
      h.disposedNodes.toSet(),
      h.startedNodes.toSet(),
      reason: 'always-online nodes stayed on the network after the lock',
    );
    expect(h.startedNodes, [
      'alice',
    ], reason: 'a cancelled boot must not start the next node');
    expect(
      h.backing.closed,
      greaterThan(0),
      reason: 'the container\'s shared lock was never released',
    );
    expect(c.read(appControllerProvider).phase, AppPhase.locked);
  });

  test('all-online: a lock DURING an identity switch is not overwritten by '
      'the ready the switch was about to publish', () async {
    final h = await _allOnlineHarness();
    final c = h.container;
    h.gate.complete();
    await h.controller.unlock('masterpw');
    expect(c.read(appControllerProvider).phase, AppPhase.ready);
    final first = c.read(appControllerProvider).activeIdentity;
    final other = first == 'alice' ? 'bob' : 'alice';

    // The switch parks where it drops the alerts of the identity being left.
    final parked = Completer<void>();
    h.notifications.gate = parked;
    final switching = h.controller.switchIdentity(other);
    await _pumpUntil(
      () => h.notifications.cancelCalls > 0,
      'the switch dropping posted alerts',
    );

    // The lock lands in that window. It ends the lifecycle at its FIRST line
    // and publishes `locked` at its last, so a token taken after this await
    // is the post-lock one and compares equal to itself.
    await h.controller.lock();
    expect(c.read(appControllerProvider).phase, AppPhase.locked);

    parked.complete();
    // NOT `await switching` bare: the switch used to read `sessionProvider!`
    // straight after this await, and the lock has already cleared it — so
    // what came back was an unhandled null-check exception thrown across a
    // user gesture. Failing here is the point.
    await expectLater(switching, completes);

    expect(
      c.read(appControllerProvider).phase,
      AppPhase.locked,
      reason:
          'the switch published ready over a lock screen the person had just '
          'raised',
    );
    expect(
      c.read(sessionProvider),
      isNull,
      reason: 'the lock did not actually reclaim the session — retarget this',
    );
  });

  test(
    'all-online latest choice of the original identity supersedes a parked switch',
    () async {
      final h = await _allOnlineHarness();
      h.gate.complete();
      await h.controller.unlock('masterpw');
      final first = h.container.read(appControllerProvider).activeIdentity!;
      final other = first == 'alice' ? 'bob' : 'alice';
      final parked = Completer<void>();
      addTearDown(() {
        if (!parked.isCompleted) parked.complete();
      });
      final before = h.notifications.cancelCalls;
      h.notifications.gate = parked;
      final earlier = h.controller.switchIdentity(other);
      await _pumpUntil(
        () => h.notifications.cancelCalls > before,
        'the earlier switch dropping alerts',
      );
      await h.controller.switchIdentity(first);
      final tokens = h.container.read(opaqueNotificationPayloadsProvider);
      final owners = h.container.read(notificationOwnersProvider);
      final identity = h.container.read(appControllerProvider).identity!;
      final token = tokens.mint('current-chat');
      owners.remember('current-chat', identity.nodeId.hex);
      parked.complete();
      await earlier;
      expect(h.container.read(appControllerProvider).activeIdentity, first);
      expect(tokens.resolve(token), 'current-chat');
      expect(owners.mayReplyAs('current-chat', identity.nodeId.hex), isTrue);
      expect(
        (await h.container.read(storageProvider).loadProfile())!.displayName,
        first == 'alice' ? 'Alice' : 'Bob',
      );
      await h.controller.lock();
    },
  );

  test(
    'all-online switches while the OS notification clear is pending',
    () async {
      final h = await _allOnlineHarness();
      final c = h.container;
      h.gate.complete();
      await h.controller.unlock('masterpw');
      final first = c.read(appControllerProvider).activeIdentity;
      final other = first == 'alice' ? 'bob' : 'alice';
      final parked = Completer<void>();
      addTearDown(() {
        if (!parked.isCompleted) parked.complete();
      });
      final before = h.notifications.cancelCalls;
      final tokens = c.read(opaqueNotificationPayloadsProvider);
      final token = tokens.mint('old-chat');
      h.notifications.gate = parked;
      final switching = h.controller.switchIdentity(other);
      await _pumpUntil(() => h.notifications.cancelCalls > before, 'the OS clear');
      try {
        await switching.timeout(const Duration(seconds: 5));
        expect(parked.isCompleted, isFalse);
        expect(c.read(appControllerProvider).activeIdentity, other);
        expect(tokens.resolve(token), isNull);
      } finally {
        parked.complete();
        await switching;
        await h.controller.lock();
      }
    },
  );

  test(
    'all-online selection at edit finalization keeps every identity hosted',
    () async {
      final h = await _allOnlineHarness(rebuildable: true);
      h.gate.complete();
      await h.controller.unlock('masterpw');
      final first = h.container.read(appControllerProvider).activeIdentity!;
      final other = first == 'alice' ? 'bob' : 'alice';
      final editing = h.controller.setIdentityAnonymous(first, false);
      await Future<void>.value();
      final selecting = h.controller.switchIdentity(other);
      await editing;
      await selecting;
      expect(h.container.read(sessionProvider), isNotNull);
      expect(h.container.read(sessionProvider)!.labels.toSet(), {
        'alice',
        'bob',
      });
      expect(h.container.read(appControllerProvider).activeIdentity, other);
      expect(
        (await h.container.read(storageProvider).loadProfile())!.displayName,
        other == 'alice' ? 'Alice' : 'Bob',
      );
      expect(
        h.controller.debugRoster!.every((e) => e.spaceKeys.any((b) => b != 0)),
        isTrue,
      );
      await h.controller.lock();
    },
  );
  test('all-online reboot retains the adopted roster keys', () async {
    final h = await _allOnlineHarness(rebuildable: true);
    h.gate.complete();
    await h.controller.unlock('masterpw');
    final previous = h.controller.debugRoster!.map((e) => e.spaceKeys).toList();
    await h.controller.rebootHostedNodes();
    expect(h.container.read(sessionProvider), isNotNull);
    expect(h.container.read(sessionProvider)!.labels.toSet(), {'alice', 'bob'});
    expect(
      h.controller.debugRoster!.every((e) => e.spaceKeys.any((b) => b != 0)),
      isTrue,
    );
    expect(previous.every((key) => key.every((b) => b == 0)), isTrue);
    await h.controller.switchIdentity('bob');
    expect(h.container.read(appControllerProvider).activeIdentity, 'bob');
    await h.controller.lock();
  });
  test('the switch takes its lifecycle token before it awaits anything', () {
    // The half the harness above cannot reach today. `lock()` clears the
    // session, so the stale switch stops at the null check before it can
    // publish `ready` — but the token it holds is still the post-lock one,
    // because it was taken after `_dropPostedNotifications`. Nothing between
    // here and a change to that teardown order would make it fail loudly, so
    // the ORDER is asserted directly.
    final src = File('lib/state/app_controller.dart').readAsStringSync();
    final start = src.indexOf('Future<void> _activateOnline(');
    expect(start, isNot(-1), reason: '_activateOnline was renamed');
    final body = src.substring(start, src.indexOf('\n  }\n', start));
    expectBefore(
      body,
      'final gen = _lifecycle;',
      'await ',
      reason:
          'the generation is taken after an await, so it is the generation of '
          'whatever happened during it — including the lock this is meant to '
          'notice',
    );
  });

  test(
    'all-online CONTROL: with no lock the switch does re-point the view',
    () async {
      // The other way round, so the test above cannot pass on a switch that
      // does nothing at all.
      final h = await _allOnlineHarness();
      final c = h.container;
      h.gate.complete();
      await h.controller.unlock('masterpw');
      final first = c.read(appControllerProvider).activeIdentity;
      final other = first == 'alice' ? 'bob' : 'alice';

      await h.controller.switchIdentity(other);

      expect(c.read(appControllerProvider).phase, AppPhase.ready);
      expect(c.read(appControllerProvider).activeIdentity, other);
    },
  );

  for (final outcome in [
    'ready',
    'obsolete damaged profile',
    'obsolete read error',
  ]) {
    test(
      'a held hosted profile cannot publish a split or obsolete view ($outcome)',
      () async {
        final superseded = outcome != 'ready';
        final h = await _allOnlineHarness();
        final c = h.container;
        h.gate.complete();
        await h.controller.unlock('masterpw');
        final first = c.read(appControllerProvider).activeIdentity!;
        final other = first == 'alice' ? 'bob' : 'alice';
        final firstStorage = c.read(storageProvider);
        final session = c.read(sessionProvider)!;
        final entered = Completer<void>();
        final read = Completer<Uint8List?>();
        h.backing.nextProfileRead = () {
          entered.complete();
          return read.future;
        };
        final switching = h.controller.switchIdentity(other);
        try {
          await entered.future;
          if (superseded) {
            await h.controller.switchIdentity(first);
            if (outcome == 'obsolete damaged profile') {
              read.complete(Uint8List.fromList('{'.codeUnits));
            } else {
              read.completeError(StateError('fixture storage read failed'));
            }
          } else {
            expect(c.read(appControllerProvider).activeIdentity, first);
            expect(c.read(activeIdentityProvider), first);
            expect(c.read(storageProvider), same(firstStorage));
            expect(
              c.read(messagingServiceProvider),
              same(session.messagingFor(first)),
            );
            read.complete(
              Uint8List.fromList('{"dn":"target profile"}'.codeUnits),
            );
          }
          await switching;
          final chosen = superseded ? first : other;
          expect(c.read(appControllerProvider).phase, AppPhase.ready);
          expect(c.read(appControllerProvider).activeIdentity, chosen);
          expect(c.read(storageProvider), same(session.storageFor(chosen)));
        } finally {
          if (!read.isCompleted) read.complete(null);
          try {
            await switching;
          } finally {
            await h.controller.lock();
          }
        }
      },
    );
  }

  test('all-online CONTROL: with no lock the same boot reaches ready and the '
      'session IS published', () async {
    final h = await _allOnlineHarness();
    final c = h.container;

    h.gate.complete();
    await h.controller.unlock('masterpw');

    expect(c.read(appControllerProvider).phase, AppPhase.ready);
    expect(c.read(sessionProvider), isNotNull);
    expect(h.disposedNodes, isEmpty);
    expect(h.backing.closed, 0);
  });

  for (final damaged in [false, true]) {
    test(
      'a refused hosted profile leaves the active identity usable (damaged=$damaged)',
      () async {
        final h = await _allOnlineHarness();
        final c = h.container;
        h.gate.complete();
        await h.controller.unlock('masterpw');
        final first = c.read(appControllerProvider).activeIdentity!;
        final other = first == 'alice' ? 'bob' : 'alice';
        final session = c.read(sessionProvider);
        final storage = c.read(storageProvider);
        h.backing.nextProfileRead = () async {
          if (damaged) return Uint8List.fromList('{'.codeUnits);
          throw StateError('fixture storage read failed');
        };

        await h.controller.switchIdentity(other);
        expect(c.read(appControllerProvider).phase, AppPhase.ready);
        expect(c.read(appControllerProvider).activeIdentity, first);
        expect(
          c.read(appControllerProvider).identitySelectionFailure,
          damaged
              ? IdentitySelectionFailure.damagedProfile
              : IdentitySelectionFailure.unreadableProfile,
        );
        expect(c.read(sessionProvider), same(session));
        expect(c.read(storageProvider), same(storage));
        expect(h.disposedNodes, isEmpty);

        await h.controller.switchIdentity(other);
        expect(c.read(appControllerProvider).activeIdentity, other);
        expect(c.read(appControllerProvider).identitySelectionFailure, isNull);
        await h.controller.lock();
      },
    );
  }

  // ── The twin the report did not connect: the worker's own spawn window ────

  test('twin: closing while the worker is still spawning shuts THAT worker '
      'down instead of orphaning it with the container open', () async {
    // The hidden-volume library cannot load in a test VM (a spawned worker dies
    // on `dlsym` before it opens anything), so the worker comes up through the
    // seam. What is under test is the DECISION in _spawn, not the spawn.
    final events = ReceivePort();
    final seen = <String>[];
    events.listen((dynamic m) => seen.add('$m'));
    addTearDown(events.close);

    WorkerMultiSpaceBacking.debugBringUpWorker = (path, tag) =>
        _spawnStubWorker(events.sendPort);
    addTearDown(() => WorkerMultiSpaceBacking.debugBringUpWorker = null);

    final backing = WorkerMultiSpaceBacking('/unused');
    // Starts the spawn and parks; nothing is published yet. The outcome handler
    // goes on immediately — the rollback rejects it, and an unwatched rejection
    // would be reported as an unhandled error rather than as this test's data.
    final outcome = backing
        .openSpace(_keys(1))
        .then<Object>((_) => 'published', onError: (Object e) => e);

    // close() lands INSIDE the spawn window — the shape that used to kill a
    // null isolate and return, leaving the real worker holding the container.
    await backing.close();

    expect(
      seen,
      contains('close-requested'),
      reason:
          'the worker was orphaned: it finished opening the container and kept '
          'its exclusive flock, with no reference to it left anywhere',
    );
    expect(await outcome, isA<StateError>());
  });

  test('twin CONTROL: a worker that finishes spawning with no close pending is '
      'published, and its close still reaches it', () async {
    final events = ReceivePort();
    final seen = <String>[];
    events.listen((dynamic m) => seen.add('$m'));
    addTearDown(events.close);
    WorkerMultiSpaceBacking.debugBringUpWorker = (path, tag) =>
        _spawnStubWorker(events.sendPort);
    addTearDown(() => WorkerMultiSpaceBacking.debugBringUpWorker = null);

    final backing = WorkerMultiSpaceBacking('/unused');
    // The stub's answer is not a real reply object, so this settles as an
    // error — irrelevant here, and consumed so it is not reported as unhandled.
    // What matters is that the request REACHED the worker at all.
    final settled = backing
        .openSpace(_keys(1))
        .then<Object>((_) => 'ok', onError: (Object e) => e);

    await _pumpUntil(
      () => seen.contains('call'),
      'the request reaching the worker (i.e. the spawn published)',
    );
    expect(seen, isNot(contains('close-requested')));

    await backing.close();
    expect(seen, contains('close-requested'));
    await settled;
  });
}

/// A worker isolate that speaks just enough of the protocol to be shut down: it
/// reports on [events] what was asked of it and answers a close. Needs no
/// native library, which is the whole point.
Future<LiveMultiSpaceWorker> _spawnStubWorker(SendPort events) async {
  final boot = ReceivePort();
  final death = WorkerDeath();
  final isolate = await Isolate.spawn<List<Object>>(
    _stubWorkerEntry,
    [boot.sendPort, events],
    errorsAreFatal: true,
    onExit: death.exitPort.sendPort,
    onError: death.errorPort.sendPort,
  );
  final port = await boot.first as SendPort;
  boot.close();
  return (isolate: isolate, port: port, watch: death);
}

void _stubWorkerEntry(List<Object> args) {
  final boot = args[0] as SendPort;
  final events = args[1] as SendPort;
  final rx = ReceivePort();
  boot.send(rx.sendPort);
  rx.listen((dynamic msg) {
    // `reply` is a public field on the (library-private) request classes, so it
    // is reachable dynamically without importing them.
    final reply = (msg as dynamic).reply as SendPort;
    if (msg.runtimeType.toString().contains('Close')) {
      events.send('close-requested');
      reply.send(WorkerMultiSpaceBacking.debugSuccessReply());
      rx.close();
      Isolate.current.kill(priority: Isolate.immediate);
      return;
    }
    // Ordinary request: report that it arrived and answer with something the
    // backing will reject on the cast. Proving the request REACHED the worker
    // is the whole job here.
    events.send('call');
    reply.send(true);
  });
}
