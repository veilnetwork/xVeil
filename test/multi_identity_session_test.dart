import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xveil/data/storage/file_store.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart'
    show BootstrapPeerCfg, EmbeddedNodeController;
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/storage/multi_space_store.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart'
    show MailboxTransport;
import 'package:xveil/data/transport/relay_key_cache.dart';
import 'package:xveil/state/mailbox_orchestrator.dart';
import 'package:xveil/state/mailbox_service.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/p2p_policy.dart';
import 'package:xveil/domain/roster.dart';
import 'package:xveil/domain/storage_locator.dart';
import 'package:xveil/domain/storage_protection.dart';
import 'package:xveil/state/multi_identity_session.dart';

import 'support/fake_multi_space.dart';

Uint8List _keys(int seed) => Uint8List.fromList(List.filled(64, seed));

/// One identity's storage view over an already-open space — what the session
/// hands the planner so it can read that identity's own shared-seed answer
/// before the node boots.
Storage _viewOf(AsyncMultiSpaceBacking backing, int spaceId) =>
    HiddenVolumeStorage.fromAsyncStore(
      AsyncMultiSpaceKvLogStore(backing, spaceId),
    );
NodeId _nid(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));
RosterEntry _e(String label, int seed, {bool anonymous = false}) =>
    RosterEntry(label: label, spaceKeys: _keys(seed), anonymous: anonymous);
Future<void> _pump() => Future<void>.delayed(const Duration(milliseconds: 20));

class _InterruptedClearBacking extends FakeMultiSpaceBacking {
  bool interrupt = false;

  @override
  int commit(int id, List<KvLogOp> ops) {
    if (interrupt &&
        ops.whereType<AppendLogOp>().any((op) {
          final row = jsonDecode(utf8.decode(op.payload)) as Map;
          return row['op'] == 'del';
        })) {
      interrupt = false;
      throw StateError('fixture interrupted the clear');
    }
    return super.commit(id, ops);
  }
}

/// Fake transport with a manual inbound feed, so a test can deliver a message
/// to one identity's pipeline.
class _FakeTransport implements VeilTransport {
  _FakeTransport(this._me);
  final NodeId _me;
  final _inbound = StreamController<InboundMessage>.broadcast();

  void deliver(NodeId src, Uint8List payload) => _inbound.add(
    InboundMessage(
      src: src,
      payload: payload,
      provenance: SenderProvenance.sessionPeer,
    ),
  );

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _inbound.stream;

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
  Future<void> dispose() async => _inbound.close();
}

class _Box extends Fake implements MailboxService {
  List<NodeId> carriers = [];
  int closes = 0;
  @override
  set backgroundDrainPaused(bool value) {}
  @override
  bool get isRegistered => carriers.isNotEmpty && closes == 0;
  @override
  Future<void> start({required List<NodeId> relays}) async {
    carriers = relays;
  }

  @override
  Future<void> dispose() async {
    closes++;
  }
}

class _Carrier extends _FakeTransport implements MailboxTransport {
  _Carrier(super.me);
  final ready = Completer<MailboxService>();
  late Future<void> Function(InboundMessage) receive;
  @override
  Future<MailboxService> buildMailboxService({
    required Future<void> Function(InboundMessage) deliver,
    RelayKeyCache? relayKeyCache,
    PoisonedBlobRegistry? poisonedBlobs,
  }) {
    receive = deliver;
    return ready.future;
  }

  @override
  Future<List<PeerInfo>> peers() async => [
    PeerInfo(
      nodeId: _me,
      state: PeerState.active,
      direction: PeerDirection.outbound,
      transport: 'test',
      relayCapable: true,
    ),
  ];
}

void main() {
  test('a second identity recovers only after its late node stops', () async {
    final late = Completer<IdentityNode>();
    final stopping = Completer<void>();
    final recovered = Completer<String>();
    final attempts = <String, int>{};
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      bootTimeout: const Duration(milliseconds: 25),
      boot: (spec, storage) async {
        final n = attempts.update(spec.label, (v) => v + 1, ifAbsent: () => 1);
        if (spec.label == 'bob') {
          if (n == 1) return late.future;
          if (n == 2) throw TimeoutException('still offline');
        }
        final t = _FakeTransport(_nid(spec.spaceId + 100));
        return IdentityNode(transport: t, dispose: t.dispose);
      },
    );
    addTearDown(session.disposeAll);
    await session.bootAll([_e('alice', 1), _e('bob', 2)]);
    final first = session.messagingFor('alice');
    final storage = session.storageFor('bob');
    expect(first, isNotNull);
    expect(session.bootFailureFor('bob'), isA<TimeoutException>());
    session.startRecovery(recovered.complete, initialDelay: const Duration(milliseconds: 5));
    late.complete(IdentityNode(
      transport: _FakeTransport(_nid(100)),
      dispose: () => stopping.future,
    ));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(attempts['bob'], 1);
    stopping.complete();
    expect(await recovered.future.timeout(const Duration(seconds: 2)), 'bob');
    expect(attempts, {'alice': 1, 'bob': 3});
    expect(session.messagingFor('alice'), same(first));
    expect(session.storageFor('bob'), same(storage));
    expect(session.bootFailureFor('bob'), isNull);
    expect(session.messagingFor('bob'), isNotNull);
  });

  test('closing a session cancels pending automatic reconnects', () async {
    var attempts = 0;
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      boot: (_, _) async {
        attempts++;
        throw TimeoutException('offline');
      },
    );
    await session.bootAll([_e('alice', 1)]);
    session.startRecovery((_) => fail('reopened after lock'),
        initialDelay: const Duration(milliseconds: 20));
    await session.disposeAll();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(attempts, 1);
  });

  test(
    'each unlocked identity registers independently and drops late mailboxes',
    () async {
      final nodes = <String, _Carrier>{};
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
        runtimeDirBase: '/run',
        listenPortBase: 9000,
        boot: (spec, storage) async {
          final node = _Carrier(_nid(100 + spec.spaceId));
          nodes[spec.label] = node;
          return IdentityNode(transport: node, dispose: node.dispose);
        },
      );
      await session.bootAll([_e('alice', 1), _e('bob', 2), _e('late', 3)]);
      final a = _Box(), b = _Box(), late = _Box();
      nodes['alice']!.ready.complete(a);
      await _pump();
      expect(session.messagingFor('alice')!.canBeReachedFirst, isTrue);
      expect(session.messagingFor('bob')!.canBeReachedFirst, isFalse);
      nodes['bob']!.ready.complete(b);
      await _pump();
      expect(session.messagingFor('bob')!.canBeReachedFirst, isTrue);
      expect(a.carriers, [nodes['alice']!._me]);
      expect(b.carriers, [nodes['bob']!._me]);
      final sender = _nid(7);
      await session
          .storageFor('bob')!
          .upsertContact(
            Contact(nodeId: sender, status: ContactStatus.accepted),
          );
      await nodes['bob']!.receive(
        InboundMessage(
          src: sender,
          payload: WireEnvelope.message('only bob', id: 'm1').encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      expect(
        (await session.storageFor('bob')!.loadMessages(sender.hex)).single.body,
        'only bob',
      );
      expect(
        await session.storageFor('alice')!.loadMessages(sender.hex),
        isEmpty,
      );
      final stop = session.disposeAll();
      await _pump();
      nodes['late']!.ready.complete(late);
      await stop;
      expect(late.carriers, isEmpty);
      expect([a.closes, b.closes, late.closes], [1, 1, 1]);
    },
  );

  final managed = ManagedStorageLocator(
    id: ManagedIdentityId('c' * 32),
    protection: StorageProtection.encrypted,
  );
  RosterEntry managedEntry() =>
      _e('managed', 3).copyWith(storageLocator: managed);

  test('a managed locator cannot fall through to the legacy planner', () async {
    final raw = FakeMultiSpaceBacking();
    final backing = SyncWrappedAsyncMultiSpaceBacking(raw);
    await expectLater(
      planIdentityBoots(
        [_e('legacy', 1), managedEntry()],
        backing,
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        storageFor: (id) => _viewOf(backing, id),
        peersFor: (_) => const [],
      ),
      throwsStateError,
    );
    final session = MultiIdentitySession(
      backing,
      runtimeDirBase: '/synthetic',
      listenPortBase: 9000,
    );
    addTearDown(session.disposeAll);
    await expectLater(
      session.bootAll([_e('legacy', 1), managedEntry()]),
      throwsStateError,
    );
    expect(raw.opened, isEmpty);
  });

  test(
    'duplicate managed IDs cannot acquire two owners in different modes',
    () async {
      final raw = FakeMultiSpaceBacking();
      final backing = SyncWrappedAsyncMultiSpaceBacking(raw);
      var factories = 0;
      final session = MultiIdentitySession(
        backing,
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        managedStorageFactory: (_) {
          factories++;
          throw StateError('unexpected factory');
        },
      );
      addTearDown(session.disposeAll);
      await expectLater(
        session.bootAll([
          managedEntry(),
          _e('other', 4).copyWith(
            storageLocator: ManagedStorageLocator(
              id: managed.id,
              protection: StorageProtection.unencrypted,
            ),
          ),
        ]),
        throwsStateError,
      );
      expect(factories, 0);
      expect(raw.opened, isEmpty);
    },
  );

  test('planning snapshots all borrowed keys before any async open', () async {
    final raw = FakeMultiSpaceBacking();
    final backing = SyncWrappedAsyncMultiSpaceBacking(raw);
    final entered = Completer<void>(), release = Completer<void>();
    final original = [_e('first', 1), _e('second', 2)];
    final originalKeys = [for (final entry in original) entry.spaceKeys];
    final borrowed = <Uint8List>[];
    final seen = <Uint8List>[];
    final plan = planIdentityBoots(
      original,
      backing,
      runtimeDirBase: '/synthetic',
      listenPortBase: 9000,
      storageFor: (id) => _viewOf(backing, id),
      peersFor: (_) => const [],
      openEntry: (entry) async {
        borrowed.add(entry.spaceKeys);
        if (borrowed.length == 1) {
          entered.complete();
          await release.future;
        }
        seen.add(Uint8List.fromList(entry.spaceKeys));
        return backing.openSpace(entry.spaceKeys);
      },
    );
    await entered.future;
    for (final key in originalKeys) {
      key.fillRange(0, key.length, 0);
    }
    original.clear();
    release.complete();
    final specs = await plan;
    expect(specs.map((s) => s.label), ['first', 'second']);
    expect(seen, [_keys(1), _keys(2)]);
    expect(borrowed.every((key) => key.every((byte) => byte == 0)), isTrue);
    expect(await backing.exportKeys(specs[1].spaceId), _keys(2));
  });

  test('an incomplete managed roster member never reaches node boot', () async {
    final owned = _ManagedStorage(FakeKvLogStore());
    final raw = FakeMultiSpaceBacking();
    var boots = 0;
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(raw),
      runtimeDirBase: '/synthetic',
      listenPortBase: 9000,
      managedStorageFactory: (_) => (storage: owned, vacuum: () async {}),
      boot: (_, _) async {
        boots++;
        throw StateError('unexpected boot');
      },
    );
    addTearDown(session.disposeAll);
    await expectLater(session.bootAll([managedEntry()]), throwsStateError);
    expect(boots, 0);
    expect(raw.opened, isEmpty);
    expect(await owned.loadNodeConfig(), isNull);
    await session.disposeAll();
    expect(owned.isOpen, isFalse);
    expect(session.containerLockReleased, isTrue);
  });

  test(
    'failed managed close retains the exact owner for disposal retry',
    () async {
      final raw = FakeMultiSpaceBacking();
      final owned = _ManagedStorage(FakeKvLogStore());
      await owned.open(password: 'synthetic');
      await owned.saveProfile(const UserProfile(displayName: 'synthetic'));
      await owned.close();
      owned.closes = 0;
      owned.refuseClose = true;
      var vacuumed = 0;
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(raw),
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        managedStorageFactory: (_) => (
          storage: owned,
          vacuum: () async {
            vacuumed++;
          },
        ),
        boot: (spec, storage) async => IdentityNode(
          transport: _FakeTransport(_nid(10)),
          dispose: () async {},
        ),
      );
      addTearDown(() async {
        owned.refuseClose = false;
        await session.disposeAll();
      });
      await session.bootAll([managedEntry()]);
      expect(vacuumed, 1);
      expect(raw.opened, isEmpty);
      await session.disposeAll();
      expect(session.containerLockReleased, isFalse);
      expect(owned.closes, 1);
      owned.refuseClose = false;
      await session.disposeAll();
      expect(owned.closes, 2);
      expect(session.containerLockReleased, isTrue);
      expect(owned.isOpen, isFalse);
    },
  );

  test(
    'disposal never forgets an opener that can adopt a late managed handle',
    () async {
      final raw = FakeMultiSpaceBacking();
      final owned = _ManagedStorage(FakeKvLogStore())
        ..holdOpen = Completer<void>();
      var boots = 0;
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(raw),
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        disposeBudget: Duration.zero,
        managedStorageFactory: (_) => (storage: owned, vacuum: () async {}),
        boot: (_, _) async {
          boots++;
          throw StateError('unexpected boot');
        },
      );
      addTearDown(session.disposeAll);
      final boot = session.bootAll([managedEntry()]);
      final refused = expectLater(boot, throwsStateError);
      await owned.openEntered.future;
      await session.disposeAll();
      expect(session.containerLockReleased, isFalse);
      expect(owned.closes, 0);
      owned.holdOpen!.complete();
      await refused;
      await session.disposeAll();
      expect(boots, 0);
      expect(raw.opened, isEmpty);
      expect(owned.closes, 1);
      expect(session.containerLockReleased, isTrue);
      expect(owned.isOpen, isFalse);
    },
  );

  test(
    'duplicate labels are refused before opening any roster space',
    () async {
      final raw = FakeMultiSpaceBacking();
      final backing = SyncWrappedAsyncMultiSpaceBacking(raw);
      await expectLater(
        planIdentityBoots(
          [_e('same', 1), _e('same', 2)],
          backing,
          runtimeDirBase: '/synthetic',
          listenPortBase: 9000,
          storageFor: (id) => _viewOf(backing, id),
          peersFor: (_) => const [],
        ),
        throwsStateError,
      );
      expect(raw.opened, isEmpty);
    },
  );

  test('every always-online node is told whether it may bind the LAN', () async {
    // `RealVeilStack.startDeniable` takes `lanListen` and defaults it to false.
    // The one-active boot resolves it from the P2P policy; this plan did not
    // pass it AT ALL, so every node in an all-online session bound loopback.
    // The direct-route ladder then ran in full — shared nothing, dialled,
    // punched — against a listener nobody could reach, in either direction,
    // for as long as the session lasted.
    final backing = SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking());
    final roster = [_e('allows', 11), _e('denies', 12)];

    // Two identities in ONE container with OPPOSITE answers: the case a single
    // session-wide answer gets wrong whichever way it is resolved.
    for (final entry in roster) {
      final id = await backing.openSpace(entry.spaceKeys);
      await _viewOf(backing, id).putSetting(
        kP2PGlobalPolicySettingKey,
        entry.label == 'allows'
            ? P2PGlobalPolicy.allowAll.name
            : P2PGlobalPolicy.denied.name,
      );
    }

    final specs = await planIdentityBoots(
      roster,
      backing,
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      storageFor: (id) => _viewOf(backing, id),
      peersFor: (_) => const [],
    );

    final byLabel = {for (final s in specs) s.label: s};
    expect(
      byLabel['allows']!.lanListen,
      isTrue,
      reason:
          'the node binds loopback, so it shares no dialable endpoint and no '
          'peer can reach it — the direct route cannot come up at all',
    );
    expect(
      byLabel['denies']!.lanListen,
      isFalse,
      reason:
          'an identity whose owner denied P2P got a LAN listener because a '
          'neighbour in the same container allows it',
    );
  });

  test('and the boot actually hands it to the stack', () {
    // The plan resolving it and the boot passing it are two links, and the
    // second is the one that was missing. `_realBoot` needs a real stack, so
    // the link is asserted over the source: a spec field nobody forwards is a
    // field that reads correct and does nothing.
    final src = File(
      'lib/state/multi_identity_session.dart',
    ).readAsStringSync();
    final at = src.indexOf('Future<IdentityNode> _realBoot(');
    expect(at, isNot(-1), reason: '_realBoot was renamed');
    final body = src.substring(at, src.indexOf('\n}', at));
    expect(
      body,
      contains('lanListen: spec.lanListen'),
      reason:
          'the boot drops the answer the plan resolved, so every node binds '
          'loopback again and nobody can dial it',
    );
  });

  test('an unreadable P2P setting does not open a LAN port on a guess', () {
    // The two ways the setting can be missing pull in opposite directions:
    // denying an absent one breaks every fresh install, allowing an unreadable
    // one binds a port for somebody who said no.
    expect(lanListenAllowed(storedPolicy: null, readFailed: false), isTrue);
    expect(lanListenAllowed(storedPolicy: null, readFailed: true), isFalse);
    expect(
      lanListenAllowed(
        storedPolicy: P2PGlobalPolicy.denied.name,
        readFailed: false,
      ),
      isFalse,
    );
  });

  test(
    'planIdentityBoots assigns a distinct space/port per identity',
    () async {
      final backing = SyncWrappedAsyncMultiSpaceBacking(
        FakeMultiSpaceBacking(),
      );
      final specs = await planIdentityBoots(
        [_e('alice', 1), _e('work', 2, anonymous: true), _e('relatives', 3)],
        backing,
        runtimeDirBase: '/run',
        listenPortBase: 9000,
        storageFor: (id) => _viewOf(backing, id),
        peersFor: (_) => const [],
      );

      expect(specs.map((s) => s.label), ['alice', 'work', 'relatives']);
      expect(specs.map((s) => s.spaceId).toSet().length, 3);
      expect(specs.map((s) => s.listenPort), [9001, 9002, 9003]);
      expect(specs.map((s) => s.anonymous), [false, true, false]);

      // DENIABILITY: the plan carries a runtime BASE, and nothing derived from
      // the human-readable label — a device seized while running would
      // otherwise read identity names off the filesystem. Each node then
      // creates its own randomly named directory under it
      // ([RuntimeDirLease]), so the names are opaque AND differ between runs;
      // the label hash this used to interpose was opaque but identical every
      // time, which correlated one run's leftovers with the next one's.
      for (final s in specs) {
        expect(s.runtimeBase, '/run');
        expect(s.runtimeBase, isNot(contains(s.label)));
      }
      final again = await planIdentityBoots(
        [_e('work', 2)],
        backing,
        runtimeDirBase: '/run',
        listenPortBase: 9000,
        storageFor: (id) => _viewOf(backing, id),
        peersFor: (_) => const [],
      );
      expect(again.single.runtimeBase, specs[1].runtimeBase);
    },
  );

  test('planIdentityBoots stamps the session network/routing config onto '
      'every spec (ALLONLINE)', () async {
    final backing = SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking());
    final specs = await planIdentityBoots(
      [_e('alice', 1), _e('work', 2)],
      backing,
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      storageFor: (id) => _viewOf(backing, id),
      peersFor: (useBundledSeeds) => useBundledSeeds
          ? const [
              BootstrapPeerCfg(
                publicKey: 'seed-key',
                transport: 'quic://seed.example:443',
                nonce: '7',
                algo: 'sha256',
              ),
            ]
          : const [],
      obfs4Psk: 'PSKVALUE',
      udpReflectors: const ['127.0.0.1:39999'],
      lazyMining: true,
    );
    // Without this the all-online nodes booted with no obfs4 PSK (could not join
    // the network), no lazy-mining, and no routing — out of step with the
    // single-identity path.
    expect(specs.every((s) => s.obfs4Psk == 'PSKVALUE'), isTrue);
    expect(
      specs.every((s) => s.udpReflectors.single == '127.0.0.1:39999'),
      isTrue,
    );
    expect(specs.every((s) => s.lazyMining), isTrue);
    expect(specs.every((s) => s.bootstrapPeers.single.nonce == '7'), isTrue);
  });

  test(
    'bootAll hosts every identity storage even when a node boot fails',
    () async {
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
        runtimeDirBase: '/run',
        listenPortBase: 9000,
        boot: (spec, storage) async => throw StateError('no node in test'),
      );

      await session.bootAll([_e('alice', 1), _e('bob', 2)]);

      expect(session.labels.toSet(), {'alice', 'bob'});
      final alice = session.storageFor('alice')!;
      await alice.putSetting('k', 'alice-val');
      expect(await alice.getSetting('k'), 'alice-val');
      expect(session.stackFor('alice'), isNull); // boot failed → no node
      expect(session.messagingFor('alice'), isNull);
    },
  );

  test('bootAll scrubs every space it opened, after the boots', () async {
    // The constant-time open no longer vacuums inline — doing so made a real
    // space measurably slower to open than a decoy and undid the equalized
    // scan (audit HV-02). The erase still has to happen: without this call,
    // values a previous session deleted stay decryptable to anyone who later
    // obtains the password and an old snapshot of the file.
    final fake = FakeMultiSpaceBacking();
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(fake),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      // Every boot fails on purpose: the identity's storage stays hosted, so
      // its unlinked data is just as readable and must be scrubbed anyway.
      boot: (spec, storage) async => throw StateError('no node in test'),
    );

    await session.bootAll([_e('alice', 1), _e('bob', 2)]);

    expect(fake.opened, hasLength(2));
    expect(
      fake.vacuumed.toSet(),
      fake.opened.toSet(),
      reason: 'a space that opened but was never scrubbed keeps deleted data',
    );
  });

  test('bootAll resumes an interrupted clear only in its own space', () async {
    final raw = _InterruptedClearBacking();
    final backing = SyncWrappedAsyncMultiSpaceBacking(raw);
    final peer = _nid(9);
    final first = _viewOf(backing, await backing.openSpace(_keys(1)));
    final second = _viewOf(backing, await backing.openSpace(_keys(2)));
    for (final storage in [first, second]) {
      await storage.appendMessage(
        Message(
          id: 'post',
          conversationId: peer.hex,
          direction: MessageDirection.incoming,
          body: 'synthetic message',
          timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
          author: peer.hex,
          seq: 1,
        ),
      );
    }
    raw.interrupt = true;
    await expectLater(
      first.applyRemoteClear(peer, peer.hex, 2, {
        peer.hex: 1,
      }, selfHex: _nid(1).hex),
      throwsStateError,
    );
    await first.close();
    await second.close();
    final session = MultiIdentitySession(
      backing,
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      boot: (_, _) async => throw StateError('no node in fixture'),
    );
    addTearDown(session.disposeAll);
    await session.bootAll([_e('alice', 1), _e('bob', 2)]);
    final firstRecovered = session.storageFor('alice')!;
    final secondRecovered = session.storageFor('bob')!;
    expect(await firstRecovered.isMessageDeleted(peer.hex, 'post'), isTrue);
    expect(await firstRecovered.loadMessages(peer.hex), isEmpty);
    expect(
      (await secondRecovered.loadMessages(peer.hex)).single.body,
      'synthetic message',
    );
    expect(raw.vacuumed, raw.opened.skip(2));
  });

  test(
    'each identity receives into its OWN storage (concurrent pipelines)',
    () async {
      final transports = <String, _FakeTransport>{};
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
        runtimeDirBase: '/run',
        listenPortBase: 9000,
        boot: (spec, storage) async {
          final t = _FakeTransport(_nid(spec.spaceId + 100));
          transports[spec.label] = t;
          return IdentityNode(transport: t, dispose: () => t.dispose());
        },
      );
      await session.bootAll([_e('alice', 1), _e('bob', 2)]);

      // A sender accepted by alice; deliver a message to ALICE's transport.
      final sender = _nid(7);
      await session
          .storageFor('alice')!
          .upsertContact(
            Contact(nodeId: sender, status: ContactStatus.accepted),
          );
      transports['alice']!.deliver(
        sender,
        WireEnvelope.message('hi alice', id: 'm1').encode(),
      );
      await _pump();

      // It lands in alice's storage — and NOT in bob's (isolated pipelines).
      expect(
        (await session.storageFor('alice')!.loadMessages(sender.hex)).any(
          (m) => m.body == 'hi alice',
        ),
        isTrue,
      );
      expect(
        await session.storageFor('bob')!.loadMessages(sender.hex),
        isEmpty,
      );

      await session.disposeAll();
    },
  );

  test('a node that boots AFTER the timeout is stopped, not stranded', () async {
    // Audit XV-05. `Future.timeout` abandons the WAIT, not the WORK: the boot
    // kept running, and a node that finished late landed nowhere — not in
    // `_nodes`, so `disposeAll` never stopped it. It kept its port, its sockets
    // and its network presence for the life of the process, invisible to the
    // only code that could shut it down.
    var disposed = 0;
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      bootTimeout: const Duration(milliseconds: 50),
      boot: (spec, storage) async {
        // Finishes well after the session gave up on it.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        final t = _FakeTransport(_nid(spec.spaceId + 100));
        return IdentityNode(transport: t, dispose: () async => disposed++);
      },
    );

    await session.bootAll([_e('alice', 1)]);
    // Gave up: no live node is registered for it.
    expect(session.labels, ['alice'], reason: 'storage view is still hosted');

    // Let the late boot land.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(
      disposed,
      1,
      reason: 'the late node must be stopped — nobody else can reach it',
    );
  });

  test('all-online storages get the large-file tier', () async {
    // Audit XV-02. Only the single-space boot ever called `useOnDiskTier`, so
    // in all-online mode a large file already on disk read back as MISSING and
    // a new one fell into the volume index — whose ceiling the code itself
    // warns about. Switching modes silently changed what the same identity
    // could see.
    final blobs = await Directory.systemTemp.createTemp('xveil-mis-tier');
    addTearDown(() async {
      if (await blobs.exists()) await blobs.delete(recursive: true);
    });

    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      blobRoot: blobs,
      boot: (spec, storage) async => throw StateError('no node in test'),
    );
    await session.bootAll([_e('alice', 1)]);

    // A file above the tier threshold must land on disk, not in the volume —
    // observable as ciphertext appearing under the shared blob root.
    final alice = session.storageFor('alice')! as HiddenVolumeStorage;
    // Above `kMaxStoredFileBytes` (3.8 MB) so the routing picks the tier — the
    // real threshold, not one lowered for the test.
    final bytes = Uint8List(kMaxStoredFileBytes + 1024);
    await alice.storeFilePiece(
      'big',
      0,
      1,
      bytes.length,
      bytes.length,
      bytes,
      name: 'big.bin',
    );

    expect(
      blobs.listSync(recursive: true).whereType<File>(),
      isNotEmpty,
      reason: 'without the tier this would have gone into the volume index',
    );
    expect(await alice.loadFile('big'), isNotNull);
  });

  test('a teardown that never returns still releases the container', () async {
    // Reported from a real device: storage compaction sat on "opening the
    // store" for half an hour with the repack not begun — no temp file beside
    // the container, the container still open, the node still running. The
    // chain guarded every dispose against THROWING and nothing against
    // hanging, and messaging teardown waits on the node over IPC. One wedged
    // element held the LOCK_EX for the life of the process; lock and wipe take
    // this same path.
    var closed = false;
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() => closed = true)),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      disposeBudget: const Duration(milliseconds: 50),
      boot: (spec, storage) async => IdentityNode(
        transport: _FakeTransport(_nid(spec.spaceId + 100)),
        // Never completes — the shape of an FFI stop waiting on a node that
        // will not answer.
        dispose: () => Completer<void>().future,
      ),
    );
    await session.bootAll([_e('alice', 1), _e('bob', 2)]);

    await session.disposeAll().timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('disposeAll never returned'),
    );
    expect(
      closed,
      isTrue,
      reason: 'the lock must be released even when a dispose hangs',
    );
    // Abandoning is the right trade and it is not free: both nodes are still
    // RUNNING — sockets open, network identity live. Their original disposal
    // is now retained; dropping it would make the next check lie. The caller
    // is about to tell the person they are locked, which is a claim about
    // exactly that, so it must not learn this from a debug log alone.
    expect(
      session.abandonedTeardowns,
      hasLength(2),
      reason:
          'two node disposes were abandoned and the session reported none — '
          '"locked" would then be said with two nodes still on the network',
    );
    expect(
      session.abandonedTeardowns.every((step) => step.startsWith('node')),
      isTrue,
      reason: 'the report must name which step was abandoned, not just count',
    );
  });

  test(
    'repeated disposal joins the original pending node stop until it completes',
    () async {
      final gate = Completer<void>();
      var stopped = 0, closed = 0;
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() => closed++)),
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        disposeBudget: Duration.zero,
        boot: (spec, storage) async => IdentityNode(
          transport: _FakeTransport(_nid(spec.spaceId + 100)),
          dispose: () {
            stopped++;
            return gate.future;
          },
        ),
      );
      await session.bootAll([_e('alice', 1)]);
      try {
        await session.disposeAll();
        expect(session.abandonedTeardowns, isNotEmpty);
        expect(session.containerLockReleased, isTrue);
        await session.disposeAll();
        expect(
          session.abandonedTeardowns,
          isNotEmpty,
          reason: 'a repeated check cannot forget a still-running stop',
        );
        expect(stopped, 1, reason: 'retry must join, never start another stop');
        expect(
          closed,
          2,
          reason: 'pending network work must not retain the shared lock',
        );
      } finally {
        gate.complete();
      }
      await gate.future;
      await session.disposeAll();
      expect(session.abandonedTeardowns, isEmpty);
      expect(stopped, 1);
    },
  );

  test(
    'a failed node stop cannot become clean merely by checking again',
    () async {
      var stopped = 0;
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() {})),
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        boot: (spec, storage) async => IdentityNode(
          transport: _FakeTransport(_nid(spec.spaceId + 100)),
          dispose: () async {
            stopped++;
            throw StateError('synthetic refusal');
          },
        ),
      );
      await session.bootAll([_e('alice', 1)]);
      await session.disposeAll();
      await session.disposeAll();
      expect(session.abandonedTeardowns, isNotEmpty);
      expect(
        stopped,
        1,
        reason: 'a partially consumed stop is not safe to replay',
      );
      expect(session.containerLockReleased, isTrue);
    },
  );

  test(
    'a timed-out late boot and its reaper remain owned through disposal',
    () async {
      final arriving = Completer<IdentityNode>(), stopping = Completer<void>();
      var stops = 0;
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() {})),
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        bootTimeout: Duration.zero,
        disposeBudget: Duration.zero,
        boot: (spec, storage) => arriving.future,
      );
      await session.bootAll([_e('alice', 1)]);
      await session.disposeAll();
      expect(
        session.abandonedTeardowns,
        isNotEmpty,
        reason: 'a late boot can still acquire a node after disposal returns',
      );
      arriving.complete(
        IdentityNode(
          transport: _FakeTransport(_nid(10)),
          dispose: () {
            stops++;
            return stopping.future;
          },
        ),
      );
      await arriving.future;
      await session.disposeAll();
      expect(stops, 1);
      expect(session.abandonedTeardowns, isNotEmpty);
      stopping.complete();
      await stopping.future;
      await session.disposeAll();
      expect(session.abandonedTeardowns, isEmpty);
      expect(stops, 1);
    },
  );

  test(
    'a consumed native stop still cannot authorize a clean all-online teardown',
    () async {
      final controller = _AbandonedNode();
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() {})),
        runtimeDirBase: '/synthetic',
        listenPortBase: 9000,
        boot: (spec, storage) async {
          final transport = _FakeTransport(_nid(spec.spaceId + 100));
          final stack = RealVeilStack.overParts(
            controller: controller,
            transport: transport,
            myInvite: BootstrapInvite(
              publicKey: Uint8List(32),
              nonce: Uint8List(8),
            ),
          );
          return IdentityNode(
            transport: transport,
            stack: stack,
            dispose: stack.dispose,
          );
        },
      );
      await session.bootAll([_e('alice', 1)]);
      await session.disposeAll();
      expect(session.abandonedTeardowns, isNotEmpty);
      controller.abandoned = false;
      await session.disposeAll();
      expect(session.abandonedTeardowns, isNotEmpty);
      expect(controller.stops, 1);
      expect(session.containerLockReleased, isTrue);
    },
  );

  test('a teardown that finishes reports nothing abandoned', () async {
    // The other half, and the reason it is here: a report that is never empty
    // is a report nobody can act on. Same shape as above with a dispose that
    // returns.
    var stopped = 0;
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() {})),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      disposeBudget: const Duration(milliseconds: 50),
      boot: (spec, storage) async => IdentityNode(
        transport: _FakeTransport(_nid(spec.spaceId + 100)),
        dispose: () async => stopped++,
      ),
    );
    await session.bootAll([_e('alice', 1), _e('bob', 2)]);
    await session.disposeAll();
    expect(stopped, 2);
    expect(session.abandonedTeardowns, isEmpty);
    expect(
      session.containerLockReleased,
      isTrue,
      reason: 'a clean close must say so, or the flag says nothing',
    );
  });

  test('a dispose that THREW is reported like one that hung', () async {
    // The timeout was carried out of this class and the exception was not: a
    // node dispose that threw left the same thing running — sockets open,
    // network identity live, handle already dropped from the maps here — and
    // the caller went on to say "locked" (report17 XV17-M14).
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(_ClosingFake(() {})),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      disposeBudget: const Duration(milliseconds: 50),
      boot: (spec, storage) async => IdentityNode(
        transport: _FakeTransport(_nid(spec.spaceId + 100)),
        dispose: () async => throw StateError('the node refused to stop'),
      ),
    );
    await session.bootAll([_e('alice', 1)]);

    await session.disposeAll();

    expect(
      session.abandonedTeardowns,
      hasLength(1),
      reason: 'a dispose that threw was survived silently',
    );
    expect(
      session.abandonedTeardowns.single,
      allOf(contains('node'), contains('refused to stop')),
      reason: 'which step, and why, is the part a caller can act on',
    );
  });

  test('a container lock that was NOT released is reported', () async {
    // The close is best-effort by design; what it must not be is invisible.
    // A lock still held is the fact behind every later "correct password but
    // won't unlock", and it was only ever written to a debug log.
    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(
        _ClosingFake(() => throw StateError('worker would not close')),
      ),
      runtimeDirBase: '/run',
      listenPortBase: 9000,
      disposeBudget: const Duration(milliseconds: 50),
      boot: (spec, storage) async => IdentityNode(
        transport: _FakeTransport(_nid(spec.spaceId + 100)),
        dispose: () async {},
      ),
    );
    await session.bootAll([_e('alice', 1)]);

    await session.disposeAll();

    expect(
      session.containerLockReleased,
      isFalse,
      reason: 'the container is still locked and the caller was not told',
    );
  });
}

/// Records that the shared container was closed — the fake is a no-op there,
/// and closing IS the property under test.
class _ClosingFake extends FakeMultiSpaceBacking {
  _ClosingFake(this.onClose);
  final void Function() onClose;

  @override
  void close() => onClose();
}

class _ManagedStorage extends HiddenVolumeStorage {
  _ManagedStorage(FakeKvLogStore raw)
    : super(({required password, required create}) => raw);
  bool refuseClose = false;
  int closes = 0;
  Completer<void>? holdOpen;
  final openEntered = Completer<void>();
  @override
  Future<bool> openWithKeys(Uint8List keys) async {
    openEntered.complete();
    await holdOpen?.future;
    return open(password: 'synthetic');
  }

  @override
  Future<void> close() async {
    closes++;
    if (refuseClose) throw StateError('synthetic retained owner');
    await super.close();
  }
}

class _AbandonedNode extends EmbeddedNodeController {
  _AbandonedNode()
    : super(configPath: '/synthetic', appSocketPath: '/synthetic');
  int stops = 0;
  bool abandoned = true;
  @override
  bool get lastStopWasAbandoned => abandoned;
  @override
  Future<void> stop() async {
    stops++;
  }
}
