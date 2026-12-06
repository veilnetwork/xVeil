import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/posix_file_facts.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/folder_sync.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/folder_sync_controller.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/data/storage/folder_sync_store.dart';
import 'package:xveil/state/folder_sync_engine.dart';
import 'package:xveil/state/providers.dart';

/// The folder sync belongs to ONE identity, and to no other.
///
/// `_store` and `_engine` were read at the moment they were used, so after an
/// all-online switch the pairs in `state` still belonged to A while those
/// answered with B's store and B's cloud. A watcher event or the five-minute
/// sweep then uploaded A's local files into B's cloud, where they are new —
/// a confidentiality and deniability break with nobody attacking anything
/// (report17 XV17-H2).
///
/// The switch itself is real: `AppController._activateOnline` says "no
/// teardown" and only points the providers at another identity, so anything
/// that captured by `read` keeps A's.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<HiddenVolumeStorage> opened(String password) async {
    final backing = FakeKvLogStore();
    final storage = HiddenVolumeStorage(
      ({required password, required bool create}) => backing,
    );
    await storage.open(password: password, createIfMissing: true);
    return storage;
  }

  /// The picker's await is OUTSIDE addPair, which is where the guard was.
  ///
  /// The native directory picker is the long await here, and the notifier is
  /// reused across a switch: a path chosen from A's screen became a pair of
  /// B's, and B's scheduler then uploaded those local files into B's cloud.
  /// So the identity that opened the picker has to travel with the answer.
  test('a folder picked under another identity is refused', () async {
    final a = await opened('a');
    final dir = await Directory.systemTemp.createTemp('xveil-fs1');
    addTearDown(() => dir.delete(recursive: true));
    if (posixFactsAvailable) {
      expect(posixChmod(dir.path, 0x1c0), 0);
    }

    final container = ProviderContainer(
      overrides: [
        folderSyncAdmissionProvider.overrideWithValue(true),
        storageProvider.overrideWith((ref) => a),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(folderSyncControllerProvider.notifier);
    final app = container.read(appControllerProvider.notifier);

    // Vacuity first: the lease that IS current must be accepted, or the
    // refusal below proves only that the guard refuses everything.
    expect(
      await controller.addPair(
        localPath: dir.path,
        id: 'ok',
        owner: app.leaseIdentity(),
      ),
      isNull,
      reason: 'the guard refused the identity that is actually active',
    );

    // And one from an identity that is not the active one. A lease is a
    // label plus the activation it was taken in, so this is exactly what a
    // pre-switch lease looks like afterwards.
    expect(
      (await controller.addPair(
        localPath: '${dir.path}/elsewhere',
        id: 'stale',
        owner: const IdentityLease('someone-else', 41, 0),
      ))?.code,
      FolderSyncRefusalCode.identityChanged,
      reason:
          "a folder chosen on another identity's screen became a pair of "
          'this one',
    );

    expect(
      (await FolderSyncStore(a).pairs()).map((p) => p.id),
      ['ok'],
      reason: 'the refused pair was stored anyway',
    );
  });

  test('automation restores configured watchers and retires on admission close', () async {
    final storage = await opened('fixture');
    await FolderSyncStore(storage).savePairs(const [
      FolderSyncPair(id: 'p1', localPath: '/fixture'),
    ]);
    var admitted = true;
    var attached = 0;
    var cancelled = 0;
    final events = StreamController<void>.broadcast(
      onListen: () => attached++,
      onCancel: () => cancelled++,
    );
    final container = ProviderContainer(overrides: [
      storageProvider.overrideWithValue(storage),
      folderSyncAdmissionProvider.overrideWith((_) => admitted),
      folderSyncAutomationProvider.overrideWithValue(true),
      cloudServiceProvider.overrideWithValue(null),
      folderSyncWatchProvider.overrideWithValue((_) => events.stream),
    ]);
    addTearDown(() async {
      container.dispose();
      await events.close();
      await storage.close();
    });
    final controller = container.read(folderSyncControllerProvider.notifier);
    await controller.reload();
    expect(attached, 1);
    await controller.reload();
    expect(attached, 1, reason: 'ordinary reload does not restart watching');
    admitted = false;
    container.invalidate(folderSyncAdmissionProvider);
    expect(container.read(folderSyncControllerProvider), isEmpty);
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, 1);
    admitted = true;
    container.invalidate(folderSyncAdmissionProvider);
    await container.read(folderSyncControllerProvider.notifier).reload();
    expect(attached, 2);
  });

  test('automatic sync retries a failed initial registry without navigation', () async {
    final storage = await opened('fixture');
    addTearDown(storage.close);
    fakeAsync((async) {
      final store = _FlakyRegistry(storage);
      var attached = 0;
      final events = StreamController<void>.broadcast(
        onListen: () => attached++,
      );
      final c = ProviderContainer(overrides: [
        folderSyncAdmissionProvider.overrideWithValue(true),
        folderSyncAutomationProvider.overrideWithValue(true),
        folderSyncStoreProvider.overrideWithValue(store),
        cloudServiceProvider.overrideWithValue(null),
        folderSyncWatchProvider.overrideWithValue((_) => events.stream),
      ]);
      try {
        final controller = c.read(folderSyncControllerProvider.notifier);
        async.flushMicrotasks();
        expect(controller.registryStatus, FolderSyncRegistryStatus.unavailable);
        expect(attached, 0);
        store.refuse = false;
        async.elapse(const Duration(seconds: 30));
        expect(controller.registryStatus, FolderSyncRegistryStatus.ready);
        expect(c.read(folderSyncControllerProvider).single.pair.id, 'fixture');
        expect(attached, 1);
      } finally {
        c.dispose();
        unawaited(events.close());
        async.flushMicrotasks();
      }
    });
  });

  test('configuration edits cannot race a running pair', () async {
    final storage = await opened('fixture');
    final store = FolderSyncStore(storage);
    const pair = FolderSyncPair(id: 'p', localPath: '/fixture', rootIdentity: 'root');
    await store.savePairs([pair]);
    final entered = Completer<void>();
    final release = Completer<void>();
    final engine = _CountingEngine();
    Future<FolderSyncRootInspection> inspect(String path, {
      FolderSyncRootApproval? approval, String? expectedIdentity,
    }) async {
      if (!entered.isCompleted) entered.complete();
      await release.future;
      return (refusal: null, identity: 'root', approval: approval);
    }
    final c = ProviderContainer(overrides: [
      folderSyncAdmissionProvider.overrideWithValue(true),
      folderSyncStoreProvider.overrideWithValue(store),
      folderSyncEngineProvider.overrideWithValue(engine),
      folderSyncRootInspectorProvider.overrideWithValue(inspect),
    ]);
    addTearDown(() async {
      c.dispose();
      await storage.close();
    });
    final controller = c.read(folderSyncControllerProvider.notifier);
    await controller.reload();
    final owner = c.read(appControllerProvider.notifier).leaseIdentity();
    final pass = controller.runOnce(pair);
    await entered.future;
    try {
      final busy = throwsA(isA<FolderSyncPairBusy>());
      await expectLater(controller.removePair('p'), busy);
      await expectLater(controller.setDeletePropagation('p', false, owner: owner), busy);
      await expectLater(controller.confirmPairRoot('p', 'root', owner: owner), busy);
      expect((await store.pairs()).single.deletePropagates, isTrue);
    } finally {
      release.complete();
      await pass;
    }
    expect(engine.runs, 1);
    await controller.removePair('p');
    expect(await store.pairs(), isEmpty);
  });

  test('failed history cleanup cannot be reused by a later mapping', () async {
    final storage = await opened('fixture');
    final store = _ResetGateStore(storage);
    const pair = FolderSyncPair(id: 'p', localPath: '/old', rootIdentity: 'root');
    await store.savePairs([pair]);
    const prior = FolderSyncState(base: [
      SyncedFile(path: 'old.txt', contentId: 'fixture', size: 1, localModifiedAtMs: 1),
    ], pendingConflicts: {});
    await store.saveState('p', prior);
    final engine = _CountingEngine();
    FolderSyncRootInspection inspect(String path, {
      FolderSyncRootApproval? approval, String? expectedIdentity,
    }) => (refusal: null, identity: 'root', approval: approval);
    final c = ProviderContainer(overrides: [
      folderSyncAdmissionProvider.overrideWithValue(true),
      folderSyncStoreProvider.overrideWithValue(store),
      folderSyncEngineProvider.overrideWithValue(engine),
      folderSyncRootInspectorProvider.overrideWithValue(inspect),
    ]);
    addTearDown(() async {
      c.dispose();
      await storage.close();
    });
    final controller = c.read(folderSyncControllerProvider.notifier);
    await controller.reload();
    final removing = controller.removePair('p');
    await store.entered.future;
    try {
      expect(await store.pairs(), isEmpty);
      expect(await controller.runOnce(pair), isNull);
      await expectLater(controller.addPair(id: 'p', localPath: '/new'),
          throwsA(isA<FolderSyncPairBusy>()));
      expect(engine.runs, 0);
    } finally {
      store.release.complete();
      await removing;
    }
    expect((await store.state('p')).base, hasLength(1));
    expect(c.read(folderSyncControllerProvider), isEmpty);
    expect(await controller.addPair(id: 'p', localPath: '/new'), isNull);
    expect((await store.pairs()).single.localPath, '/new');
    expect((await store.state('p')).base, isEmpty);
    await store.saveState('p', prior);
    await expectLater(controller.addPair(id: 'p', localPath: '/other'),
        throwsArgumentError);
    expect((await store.state('p')).base, hasLength(1));
    expect((await store.pairs()).single.localPath, '/new');
  });

  test('a switch rebuilds the controller against the new identity', () async {
    final a = await opened('a');
    final b = await opened('b');
    var active = a;

    final container = ProviderContainer(
      overrides: [
        folderSyncAdmissionProvider.overrideWithValue(true),
        storageProvider.overrideWith((ref) => active),
      ],
    );
    addTearDown(container.dispose);

    // A pair that belongs to A and to nobody else.
    await FolderSyncStore(
      a,
    ).savePairs(const [FolderSyncPair(id: 'p1', localPath: '/tmp/a-only')]);

    final controller = container.read(folderSyncControllerProvider.notifier);
    await controller.reload();
    expect(
      container.read(folderSyncControllerProvider).map((v) => v.pair.id),
      ['p1'],
      reason: 'premise: the controller holds A\'s pair',
    );

    // The switch: same container, another storage. No teardown, exactly as
    // `_activateOnline` does it.
    active = b;
    container.invalidate(storageProvider);
    await container.read(folderSyncControllerProvider.notifier).reload();

    expect(
      container.read(folderSyncControllerProvider),
      isEmpty,
      reason:
          "A's pair survived into B: the next sweep would upload A's folder "
          "into B's cloud",
    );
  });

  test('and B\'s own pairs are what it then holds', () async {
    // Vacuity guard: an empty list is also what a controller that stopped
    // working returns.
    final a = await opened('a');
    final b = await opened('b');
    var active = a;

    final container = ProviderContainer(
      overrides: [
        folderSyncAdmissionProvider.overrideWithValue(true),
        storageProvider.overrideWith((ref) => active),
      ],
    );
    addTearDown(container.dispose);

    await FolderSyncStore(
      a,
    ).savePairs(const [FolderSyncPair(id: 'p1', localPath: '/tmp/a')]);
    await FolderSyncStore(
      b,
    ).savePairs(const [FolderSyncPair(id: 'p2', localPath: '/tmp/b')]);

    await container.read(folderSyncControllerProvider.notifier).reload();
    expect(container.read(folderSyncControllerProvider).map((v) => v.pair.id), [
      'p1',
    ]);

    active = b;
    container.invalidate(storageProvider);
    await container.read(folderSyncControllerProvider.notifier).reload();

    expect(
      container.read(folderSyncControllerProvider).map((v) => v.pair.id),
      ['p2'],
      reason: 'the controller must hold the pairs of the identity now shown',
    );
  });

  test(
    'a pass already running does not finish against the new identity',
    () async {
      // The rebuild stops NEW passes. This is the one already inside `runOnce`
      // when the switch lands: its engine is A's cloud, its folder is A's, and
      // finishing it after the switch is the upload this whole file is about.
      final a = await opened('a');
      final b = await opened('b');
      var active = a;
      final engine = _CountingEngine();
      final gate = Completer<void>();

      final container = ProviderContainer(
        overrides: [
          folderSyncAdmissionProvider.overrideWithValue(true),
          storageProvider.overrideWith((ref) => active),
          folderSyncEngineProvider.overrideWith((ref) => engine),
          // Holds the pass open exactly where `runOnce` awaits its reload.
          folderSyncStoreProvider.overrideWith(
            (ref) => _GatedStore(ref.watch(storageProvider), gate.future),
          ),
        ],
      );
      addTearDown(container.dispose);

      final dir = Directory.systemTemp.createTempSync('xveil-sync-identity');
      addTearDown(() => dir.deleteSync(recursive: true));
      if (!Platform.isWindows) Process.runSync('chmod', ['0700', dir.path]);
      final pair = FolderSyncPair(id: 'p1', localPath: dir.path);
      await FolderSyncStore(a).savePairs([pair]);

      final controller = container.read(folderSyncControllerProvider.notifier);
      final pass = controller.runOnce(pair);

      // The identity moves while the pass is held at its reload.
      active = b;
      container.invalidate(storageProvider);
      container.read(folderSyncControllerProvider);
      gate.complete();
      await pass;

      expect(
        engine.runs,
        0,
        reason: "a pass that started under A ran against B's cloud",
      );
    },
  );
  test('a reload already in flight does not publish A\'s pairs into B', () {
    // `runOnce` has captured its store since report17. `reload` had not, and
    // read `_store` on both sides of its awaits — so a reload started under A
    // and finishing after the switch published A's pairs into B's state and
    // handed the same list to `_rewatch`, pointing B's scheduler at A's
    // folders (report18 XV18-H6). From there a watcher event or the sweep
    // uploads A's local files into B's cloud.
    return () async {
      final a = await opened('a');
      final b = await opened('b');
      var active = a;
      final gate = Completer<void>();

      final container = ProviderContainer(
        overrides: [
          folderSyncAdmissionProvider.overrideWithValue(true),
          storageProvider.overrideWith((ref) => active),
          folderSyncStoreProvider.overrideWith(
            (ref) => _GatedStore(ref.watch(storageProvider), gate.future),
          ),
        ],
      );
      addTearDown(container.dispose);

      await FolderSyncStore(
        a,
      ).savePairs(const [FolderSyncPair(id: 'p1', localPath: '/tmp/a-only')]);

      final controller = container.read(folderSyncControllerProvider.notifier);
      final reloading = controller.reload();

      // The identity moves while the reload is held at its first read.
      active = b;
      container.invalidate(storageProvider);
      container.read(folderSyncControllerProvider);
      gate.complete();
      await reloading;

      expect(
        container.read(folderSyncControllerProvider).map((v) => v.pair.id),
        isEmpty,
        reason:
            "A's folder pair reached B's live state, and with it the "
            "scheduler that watches B's cloud",
      );
    }();
  });
}

/// Counts passes and does nothing else.
class _CountingEngine implements FolderSyncEngine {
  int runs = 0;

  @override
  Future<FolderSyncReport> runOnce(
    FolderSyncPair pair, {
    FutureOr<void> Function()? verifyRoot,
  }) async {
    runs++;
    return const FolderSyncReport(
      applied: [],
      failed: [],
      conflicts: <String>{},
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A store whose first `pairs()` finishes when the test says so — the await
/// inside `runOnce` that the switch has to land in. Everything else is the
/// real store over the real container.
class _GatedStore extends FolderSyncStore {
  _GatedStore(super.storage, this._gate);
  final Future<void> _gate;
  var _gated = false;

  @override
  Future<List<FolderSyncPair>> pairs() async {
    if (!_gated) {
      _gated = true;
      await _gate;
    }
    return super.pairs();
  }
}

class _FlakyRegistry extends FolderSyncStore {
  _FlakyRegistry(super.storage);
  bool refuse = true;
  @override
  Future<List<FolderSyncPair>> pairs() async {
    if (refuse) throw const FolderSyncMetadataUnreadable();
    return const [FolderSyncPair(id: 'fixture', localPath: '/fixture')];
  }
  @override
  Future<FolderSyncState> state(String pairId) async => FolderSyncState.empty;
}

class _ResetGateStore extends FolderSyncStore {
  _ResetGateStore(super.storage);
  final entered = Completer<void>();
  final release = Completer<void>();
  bool failFirst = true;
  @override
  Future<void> resetReadableHistory(String pairId, {bool Function()? canCommit}) async {
    if (failFirst) {
      failFirst = false;
      entered.complete();
      await release.future;
      throw StateError('fixture history cleanup refused');
    }
    return super.resetReadableHistory(pairId, canCommit: canCommit);
  }
}
