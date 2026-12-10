import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/node/remembered_peers.dart';
import 'package:xveil/data/node/rendezvous_settings.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';

import 'support/fake_hv_container.dart';
import 'support/fake_setting_storage.dart';

/// The runtime directory holds the node's unix sockets and the public obfs4
/// PSK. Leaving it behind is a plaintext trace that identities RAN on this
/// machine, which is why removing it is a deniability control and not tidying
/// up — and why a teardown step that throws must not be able to skip it
/// (audit XV-12).
class _Controller implements NodeController {
  var stopped = 0;
  @override
  NodeStatus get current => const NodeStatus(phase: NodePhase.connected);
  @override
  Stream<NodeStatus> status() => const Stream.empty();
  @override
  Future<void> start() async {}
  @override
  Future<void> setEconomyMode(bool economy) async {}
  @override
  Future<void> stop() async => stopped++;
}

class _Transport implements VeilTransport {
  _Transport({this.failDispose = false});
  final bool failDispose;
  var disposed = 0;

  @override
  Future<NodeId> nodeId() async => NodeId(Uint8List(32));
  @override
  Stream<InboundMessage> messages() => const Stream.empty();
  @override
  Future<void> send(NodeId dst, Uint8List payload, {bool anonymous = false}) =>
      Future.value();
  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) => Future.value();
  @override
  Future<void> sendReply(int replyId, Uint8List payload) => Future.value();
  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async {
    disposed++;
    if (failDispose) throw StateError('ipc socket refused to close');
  }
}

BootstrapInvite _invite() =>
    BootstrapInvite(publicKey: Uint8List(32), nonce: Uint8List(8));

class _ReloadNode implements EmbeddedNode {
  _ReloadNode(this.reload);

  final Future<void> Function() reload;

  @override
  Future<void> reloadIdentity() => reload();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PausedReadStorage extends FakeSettingStorage {
  final reading = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    reading.complete();
    await resume.future;
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

Map<String, Uint8List> _material(int version) => {
  kIdentityDocumentFile: Uint8List.fromList([version]),
  kDeviceIdentitySkFile: Uint8List(32),
  kInstanceIdFile: Uint8List.fromList([1]),
};

class _HeldPeerTransport extends _Transport {
  final pending = <Completer<List<PeerInfo>>>[];
  @override
  Future<List<PeerInfo>> peers() {
    final c = Completer<List<PeerInfo>>();
    pending.add(c);
    return c.future;
  }
}

void main() {
  test(
    'remembered peer snapshots coalesce and cannot write after dispose',
    () async {
      final transport = _HeldPeerTransport();
      final storage = FakeSettingStorage();
      final stack = RealVeilStack.overParts(
        controller: _Controller(),
        transport: transport,
        myInvite: _invite(),
      );
      stack.startRememberingPeers(
        storage,
        scope: rememberedPeerScope(const RendezvousSettings())!,
        every: const Duration(milliseconds: 15),
      );
      try {
        for (var i = 0; i < 50 && transport.pending.length < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(transport.pending.length, 1);
        await stack.dispose();
        expect(transport.disposed, 1);
        expect(storage.settings, isEmpty);
      } finally {
        for (final pending in transport.pending) {
          if (!pending.isCompleted) {
            pending.complete([
              PeerInfo(
                nodeId: NodeId(Uint8List(32)),
                state: PeerState.active,
                direction: PeerDirection.outbound,
                transport: 'tcp://example.invalid:1',
              ),
            ]);
          }
        }
        await pumpEventQueue();
      }
      expect(storage.settings, isEmpty);
    },
  );

  test('remembered snapshots stay in the scope this stack booted with',
      () async {
    final transport = _HeldPeerTransport();
    final storage = FakeSettingStorage();
    final initial = rememberedPeerScope(
      const RendezvousSettings(name: 'lab-one', key: 'one'),
    )!;
    const next = RendezvousSettings(name: 'lab-two', key: 'two');
    final nextScope = rememberedPeerScope(next)!;
    final stack = RealVeilStack.overParts(
      controller: _Controller(),
      transport: transport,
      myInvite: _invite(),
    );
    stack.startRememberingPeers(storage, scope: initial);
    try {
      expect(transport.pending, hasLength(1));
      // Editing settings while the node is still running does not move the
      // pending snapshot into the configuration of the *next* boot.
      storage.settings[kRendezvousSettingKey] = next.encode();
      transport.pending.single.complete([
        PeerInfo(
          nodeId: NodeId(Uint8List(32)),
          state: PeerState.active,
          direction: PeerDirection.outbound,
          transport: 'tcp://example.invalid:1',
        ),
      ]);
      await pumpEventQueue();
      expect(
        (await readRememberedPeers(storage, scope: initial)).single.transport,
        'tcp://example.invalid:1',
      );
      expect(await readRememberedPeers(storage, scope: nextScope), isEmpty);
    } finally {
      await stack.dispose();
    }
  });

  late Directory base;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('xveil-teardown-test');
  });

  tearDown(() async {
    // Only ever the directory this test made. Nothing here is allowed to
    // reach outside it.
    if (base.existsSync()) await base.delete(recursive: true);
  });

  test('a teardown step that throws does not take the runtime directory with '
      'it', () async {
    final lease = await RuntimeDirLease.acquire(base.path);
    expect(Directory(lease.path).existsSync(), isTrue);
    final controller = _Controller();
    final transport = _Transport(failDispose: true);
    final stack = RealVeilStack.overParts(
      controller: controller,
      transport: transport,
      myInvite: _invite(),
      runtimeLease: lease,
    );

    // The first error is still reported — an unclean teardown must not be
    // silent. It just no longer costs the rest of the teardown.
    await expectLater(
      stack.dispose(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'ipc socket refused to close',
        ),
      ),
    );

    expect(transport.disposed, 1);
    expect(
      controller.stopped,
      1,
      reason: 'the node kept its ports because an earlier leg threw',
    );
    expect(
      Directory(lease.path).existsSync(),
      isFalse,
      reason:
          'the sockets and the obfs4 PSK were left on disk — the trace that '
          'identities ran here survived, because a socket would not close',
    );
    expect(base.listSync(), isEmpty);
  });

  test('a clean teardown removes it too', () async {
    // The sanity half: "gone" above cannot mean the directory was never there
    // or that dispose removes it unconditionally.
    final lease = await RuntimeDirLease.acquire(base.path);
    final controller = _Controller();
    final transport = _Transport();
    final stack = RealVeilStack.overParts(
      controller: controller,
      transport: transport,
      myInvite: _invite(),
      runtimeLease: lease,
    );
    await stack.dispose();
    expect(transport.disposed, 1);
    expect(controller.stopped, 1);
    expect(base.listSync(), isEmpty);
  });

  test(
    'a refresh waiting on storage cannot recreate a released directory',
    () async {
      final lease = await RuntimeDirLease.acquire(base.path);
      await materialiseSovereignIdentity(lease.path, _material(1));
      final storage = _PausedReadStorage();
      await writeSovereignMaterial(
        storage,
        encodeSovereignIdentity(_material(2)),
      );
      var reloads = 0;
      final stack = RealVeilStack.overParts(
        controller: _Controller(),
        transport: _Transport(),
        myInvite: _invite(),
        runtimeLease: lease,
        embeddedNode: _ReloadNode(() async => reloads++),
      );

      final refreshing = stack.refreshSovereignIdentity(storage);
      await storage.reading.future;
      try {
        await stack.dispose().timeout(const Duration(seconds: 3));
      } finally {
        storage.resume.complete();
      }

      expect(await refreshing, isFalse);
      expect(reloads, 0);
      expect(base.listSync(), isEmpty);
    },
  );

  test('disposal holds the lease until a running reload settles', () async {
    final lease = await RuntimeDirLease.acquire(base.path);
    await materialiseSovereignIdentity(lease.path, _material(1));
    final storage = FakeSettingStorage();
    await writeSovereignMaterial(
      storage,
      encodeSovereignIdentity(_material(2)),
    );
    final reloading = Completer<void>();
    final resume = Completer<void>();
    final controller = _Controller();
    final stack = RealVeilStack.overParts(
      controller: controller,
      transport: _Transport(),
      myInvite: _invite(),
      runtimeLease: lease,
      embeddedNode: _ReloadNode(() {
        reloading.complete();
        return resume.future;
      }),
    );

    final refreshing = stack.refreshSovereignIdentity(storage);
    await reloading.future;
    final disposing = stack.dispose();
    await Future<void>.delayed(Duration.zero);
    final stoppedWhileReloading = controller.stopped;
    final keptWhileReloading = Directory(lease.path).existsSync();
    resume.complete();

    expect(await refreshing, isFalse);
    await disposing;
    expect(stoppedWhileReloading, 1);
    expect(keptWhileReloading, isTrue);
    expect(base.listSync(), isEmpty);
  });

  test(
    'a queued refresh re-reads current material after a failed reload',
    () async {
      final lease = await RuntimeDirLease.acquire(base.path);
      await materialiseSovereignIdentity(lease.path, _material(1));
      final storage = FakeSettingStorage();
      await writeSovereignMaterial(
        storage,
        encodeSovereignIdentity(_material(2)),
      );
      final reloading = Completer<void>();
      final resume = Completer<void>();
      final versions = <int>[];
      final stack = RealVeilStack.overParts(
        controller: _Controller(),
        transport: _Transport(),
        myInvite: _invite(),
        runtimeLease: lease,
        embeddedNode: _ReloadNode(() async {
          versions.add(
            File(
              '${lease.path}/$kIdentityDocumentFile',
            ).readAsBytesSync().single,
          );
          if (versions.length == 1) {
            reloading.complete();
            await resume.future;
            throw StateError('admin request failed');
          }
        }),
      );
      addTearDown(stack.dispose);

      final first = expectLater(
        stack.refreshSovereignIdentity(storage),
        throwsStateError,
      );
      await reloading.future;
      final retry = stack.refreshSovereignIdentity(storage);
      await writeSovereignMaterial(
        storage,
        encodeSovereignIdentity(_material(3)),
      );
      resume.complete();
      await first;

      expect(await retry, isTrue);
      expect(versions, [2, 3]);
    },
  );

  test('a stored document still retries until the node acknowledges it', () async {
    final lease = await RuntimeDirLease.acquire(base.path);
    await materialiseSovereignIdentity(lease.path, _material(1));
    final storage = FakeSettingStorage();
    await writeSovereignMaterial(storage, encodeSovereignIdentity(_material(2)));
    var requests = 0;
    final stack = RealVeilStack.overParts(
      controller: _Controller(),
      transport: _Transport(),
      myInvite: _invite(),
      runtimeLease: lease,
      embeddedNode: _ReloadNode(() async {
        if (++requests == 1) throw StateError('admin response lost');
      }),
    );
    addTearDown(stack.dispose);

    await expectLater(stack.refreshSovereignDocument(storage), throwsStateError);
    expect(await RealVeilStack.storedSovereignDocument(storage), [2]);
    expect(await stack.refreshSovereignDocument(storage), [2]);
    expect(await stack.refreshSovereignDocument(storage), [2]);
    expect(requests, 2);
  });

  test(
    'expired refreshes leave the active request owned and skip queued work',
    () async {
      final lease = await RuntimeDirLease.acquire(base.path);
      await materialiseSovereignIdentity(lease.path, _material(1));
      final storage = FakeSettingStorage();
      await writeSovereignMaterial(storage, encodeSovereignIdentity(_material(2)));
      final queued = _PausedReadStorage()..resume.complete();
      await writeSovereignMaterial(queued, encodeSovereignIdentity(_material(3)));
      final started = Completer<void>();
      final resume = Completer<void>();
      var requests = 0;
      final stack = RealVeilStack.overParts(
        controller: _Controller(),
        transport: _Transport(),
        myInvite: _invite(),
        runtimeLease: lease,
        identityRefreshTimeout: const Duration(milliseconds: 250),
        embeddedNode: _ReloadNode(() async {
          if (++requests == 1) {
            started.complete();
            await resume.future;
          }
        }),
      );
      addTearDown(stack.dispose);

      final first = expectLater(
        stack.refreshSovereignDocument(storage),
        throwsA(isA<TimeoutException>()),
      );
      try {
        await started.future.timeout(const Duration(seconds: 3));
        final waiting = expectLater(
          stack.refreshSovereignDocument(queued),
          throwsA(isA<TimeoutException>()),
        );
        await Future.wait([first, waiting]);
        await expectLater(
          stack.refreshSovereignDocument(queued),
          throwsA(isA<TimeoutException>()),
        );
        expect(requests, 1);
        expect(queued.reading.isCompleted, isFalse);
      } finally {
        resume.complete();
      }

      await Future<void>.delayed(Duration.zero);
      expect(await stack.refreshSovereignDocument(storage), [2]);
      expect(queued.reading.isCompleted, isFalse);
      expect(requests, 1, reason: 'the late acknowledgement is valid');
      await writeSovereignMaterial(storage, encodeSovereignIdentity(_material(3)));
      expect(await stack.refreshSovereignDocument(storage), [3]);
      expect(requests, 2);
    },
  );

  test('a caller timeout does not release the runtime directory during stop', () async {
    final lease = await RuntimeDirLease.acquire(base.path);
    await materialiseSovereignIdentity(lease.path, _material(1));
    final storage = FakeSettingStorage();
    await writeSovereignMaterial(storage, encodeSovereignIdentity(_material(2)));
    final started = Completer<void>();
    final resume = Completer<void>();
    final controller = _Controller();
    final stack = RealVeilStack.overParts(
      controller: controller,
      transport: _Transport(),
      myInvite: _invite(),
      runtimeLease: lease,
      identityRefreshTimeout: const Duration(milliseconds: 250),
      embeddedNode: _ReloadNode(() {
        started.complete();
        return resume.future;
      }),
    );

    final waiting = expectLater(
      stack.refreshSovereignDocument(storage),
      throwsA(isA<TimeoutException>()),
    );
    Future<void>? disposing;
    try {
      await started.future.timeout(const Duration(seconds: 3));
      await waiting;
      disposing = stack.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(controller.stopped, 1);
      expect(Directory(lease.path).existsSync(), isTrue);
    } finally {
      resume.complete();
      await (disposing ?? stack.dispose());
    }

    expect(base.listSync(), isEmpty);
  });

  test('a start that fails after claiming the directory leaves nothing behind',
      () async {
    // Every failure inside the boot — the readiness check, the IPC connect,
    // the seed registration, the invite — unwinds through ONE catch in
    // `startDeniable`, which is what makes this a property of the boot rather
    // than of whichever step happened to throw. Here the boot dies at the
    // first FFI call; what matters is that the claimed directory is gone
    // afterwards whatever killed it.
    final box = FakeHvContainer();
    final storage = box.storage();
    await storage.open(password: 'p', createIfMissing: true);
    addTearDown(storage.close);
    // A stored config, so the boot gets PAST identity provisioning and as far
    // as claiming a runtime directory — the state this is about.
    await storage.saveNodeConfig('[identity]\nsecret_key = "00"\n');

    await expectLater(
      RealVeilStack.startDeniable(
        storage: storage,
        runtimeDirBase: base.path,
        // Not veil, and deliberately: the first symbol lookup throws, on any
        // platform, whether or not a real libveil is installed here.
        lib: DynamicLibrary.executable(),
        listenPort: 0,
        obfs4Psk: 'PSK',
      ),
      throwsA(anything),
    );

    expect(
      base.listSync(),
      isEmpty,
      reason:
          'a boot that never completed still made a directory holding its '
          'sockets and PSK, and nothing will ever come back for it',
    );
  });
}
