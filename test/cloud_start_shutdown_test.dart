import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart' show sharedContentWriteEpoch, tryPurgeSharedContent;
import 'package:xveil/state/cloud_capability_service.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/cloud.dart' show CloudFolder;
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/device_sync.dart';

class _ReadGate extends HiddenVolumeStorage {
  _ReadGate()
    : super(({required password, required create}) => FakeKvLogStore());
  final entered = Completer<void>(), release = Completer<void>();
  int reads = 0;
  Future<void> _gate() async {
    reads++;
    if (!entered.isCompleted) {
      entered.complete();
      await release.future;
    }
  }

  @override
  Future<String?> getSetting(String key) async {
    await _gate();
    return super.getSetting(key);
  }

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    await _gate();
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

class _Sync extends Fake implements CloudSyncPort {
  int closes = 0;
  @override
  Future<void> close() async => closes++;
}

class _WriteGate extends HiddenVolumeStorage {
  _WriteGate({this.armed = true})
    : super(({required password, required create}) => FakeKvLogStore());
  final entered = Completer<void>(), release = Completer<void>();
  bool armed;
  @override
  Future<void> putSetting(String key, String value) async {
    if (armed && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    await super.putSetting(key, value);
  }
}

class _LocalSync extends _Sync {
  @override
  NodeId get selfId => NodeId(Uint8List(32)..fillRange(0, 32, 1));
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  Future<List<DeviceSyncRecord>> records() async => [];
  @override
  Future<List<NodeId>> members() async => [];
  @override
  void vouchForContent(Future<Set<String>> Function() ids) {}
}

class _Network extends Fake implements CloudCapabilityNetworkPort {}

class _StartFailureStorage extends HiddenVolumeStorage {
  _StartFailureStorage({required this.failOnRead})
    : super(({required password, required create}) => FakeKvLogStore());

  final bool failOnRead;
  final refusal = StateError('temporary storage failure');
  bool unavailable = true;
  int attempts = 0;

  @override
  Future<String?> getSetting(String key) async {
    if (key == 'cloud.profile.v1') {
      attempts++;
      if (failOnRead && unavailable) throw refusal;
    }
    return super.getSetting(key);
  }

  @override
  Future<void> putSetting(String key, String value) async {
    if (!failOnRead && unavailable && key == 'cloud.index.v1.active') {
      throw refusal;
    }
    await super.putSetting(key, value);
  }
}

void main() {
  for (final failOnRead in [true, false]) {
    test(
      'cloud startup retries a failed ${failOnRead ? 'read' : 'write'}',
      () async {
        final storage = _StartFailureStorage(failOnRead: failOnRead);
        await storage.open(password: 'synthetic', createIfMissing: true);
        addTearDown(storage.close);
        var listeners = 0;
        final received = StreamController<String>.broadcast(
          onListen: () => listeners++,
        );
        addTearDown(received.close);
        final cloud = CloudService(
          storage,
          _LocalSync(),
          contentReceived: received.stream,
          integrityChecks: false,
        );
        addTearDown(cloud.close);

        final initial = cloud.start();
        expect(cloud.start(), same(initial));
        await expectLater(initial, throwsA(same(storage.refusal)));
        expect(listeners, 0);

        storage.unavailable = false;
        final retry = cloud.start();
        expect(cloud.start(), same(retry));
        await retry;
        expect(cloud.start(), same(retry));
        expect(storage.attempts, 2);
        expect(listeners, 1);
        expect((await cloud.createFolder('Recovered')).name, 'Recovered');
      },
    );
  }

  test(
    'cloud close joins initial reconciliation writes after local load',
    () async {
      final storage = _WriteGate();
      await storage.open(password: 'synthetic', createIfMissing: true);
      final sync = _LocalSync();
      final cloud = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      final starting = cloud.start();
      await storage.entered.future;
      final closing = cloud.close();
      var closed = false;
      unawaited(closing.then((_) => closed = true));
      try {
        await Future<void>.delayed(Duration.zero);
        expect(
          closed,
          isFalse,
          reason: 'initial view publication still owns storage',
        );
        expect(sync.closes, 0);
      } finally {
        storage.release.complete();
        await starting;
        await closing;
        await storage.close();
      }
    },
  );

  test(
    'cloud close joins an in-flight write and rejects queued work',
    () async {
      final storage = _WriteGate(armed: false);
      await storage.open(password: 'synthetic', createIfMissing: true);
      final sync = _LocalSync();
      final cloud = CloudService(
        storage,
        sync,
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      addTearDown(() async {
        if (!storage.release.isCompleted) storage.release.complete();
        await cloud.close();
        await storage.close();
      });
      await cloud.start();

      storage.armed = true;
      final saving = cloud.createFolder('Already writing');
      await storage.entered.future;
      final queued = expectLater(
        cloud.createFolder('Still queued'),
        throwsA(isA<CloudServiceClosed>()),
      );
      await Future<void>.delayed(Duration.zero);
      final closing = cloud.close();
      var closed = false;
      unawaited(closing.then((_) => closed = true));

      try {
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(sync.closes, 0);
      } finally {
        storage.release.complete();
        await saving;
        await queued;
        await closing;
      }

      expect(sync.closes, 1);
      expect(cloud.listFolders().map((folder) => folder.name), [
        'Already writing',
      ]);
    },
  );

  test('a stalled import lets an independent cloud folder commit', () async {
    final storage = _WriteGate(armed: false);
    await storage.open(password: 'synthetic', createIfMissing: true);
    final cloud = CloudService(
      storage,
      _LocalSync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final source = Completer<Uint8List>();
    final reading = Completer<void>();
    final bytes = Uint8List(4);
    final contentId = ContentManifest.fromBytes('slow.bin', bytes).contentId;
    var reads = 0;
    final importing = cloud.importContent(
      name: 'slow.bin',
      size: 4,
      readRange: (offset, length) async {
        if (reads++ == 0) return bytes;
        if (!reading.isCompleted) reading.complete();
        return source.future;
      },
    );
    Future<CloudFolder>? creating;
    try {
      await reading.future.timeout(const Duration(seconds: 2));
      creating = cloud.createFolder('Independent folder');
      expect(
        (await creating.timeout(const Duration(seconds: 2))).name,
        'Independent folder',
      );
      expect(source.isCompleted, isFalse);
      final observedEpoch = sharedContentWriteEpoch(storage);
      expect(
        await tryPurgeSharedContent(storage, contentId, observedEpoch, () async {
          fail('collection must leave an import being staged in place');
        }),
        isFalse,
      );
      source.complete(bytes);
      expect((await importing).name, 'slow.bin');
      expect(
        await tryPurgeSharedContent(storage, contentId, observedEpoch, () async {
          fail('collection must recheck after the cloud item was published');
        }),
        isFalse,
      );
      expect(await storage.hasFile(contentId), isTrue);
    } finally {
      if (!source.isCompleted) source.complete(Uint8List(4));
      await importing;
      await creating;
      await cloud.close();
      await storage.close();
    }
  });

  test('cloud close interrupts a stalled import source', () async {
    final storage = _WriteGate(armed: false);
    await storage.open(password: 'synthetic', createIfMissing: true);
    final cloud = CloudService(
      storage,
      _LocalSync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final entered = Completer<void>();
    final source = Completer<Uint8List>();
    addTearDown(() async {
      if (!source.isCompleted) source.complete(Uint8List(4));
      await cloud.close();
      await storage.close();
    });
    Object? result;
    final importing = cloud
        .importContent(
          name: 'stalled.bin',
          size: 4,
          readRange: (offset, length) {
            entered.complete();
            return source.future;
          },
        )
        .then<void>(
          (item) {
            result = item;
          },
          onError: (Object error, StackTrace _) {
            result = error;
          },
        );
    await entered.future;
    var closed = false;
    final closing = cloud.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isTrue);
    expect(result, isA<CloudServiceClosed>());
    await closing;
    await storage.close();
    source.completeError(StateError('late source failure'));
    await importing;
    await Future<void>.delayed(Duration.zero);
  });

  for (final capability in [false, true]) {
    test(
      '${capability ? 'capability' : 'cloud'} close joins accepted startup reads',
      () async {
        final storage = _ReadGate();
        await storage.open(password: 'synthetic', createIfMissing: true);
        final sync = _Sync();
        final received = StreamController<String>.broadcast();
        final cloud = capability
            ? null
            : CloudService(
                storage,
                sync,
                contentReceived: received.stream,
                integrityChecks: false,
              );
        final caps = capability
            ? CloudCapabilityService(storage, _Network())
            : null;
        Future<void> start() => cloud?.start() ?? caps!.start();
        Future<void> close() => cloud?.close() ?? caps!.close();
        addTearDown(() async {
          if (!storage.release.isCompleted) storage.release.complete();
          await close();
          await received.close();
          await storage.close();
        });
        final starting = start();
        await storage.entered.future;
        final closing = close();
        var settled = false;
        unawaited(closing.then((_) => settled = true));
        try {
          expect(
            close(),
            same(closing),
            reason: 'a second closer must join, not report early success',
          );
          // Drain these adapters' microtasks; there is no millisecond bound.
          await Future<void>.delayed(Duration.zero);
          expect(settled, isFalse);
          if (!capability) expect(sync.closes, 0);
        } finally {
          storage.release.complete();
        }
        await starting;
        await closing;
        expect(settled, isTrue);
        final reads = storage.reads;
        await storage.close();
        await expectLater(
          start(),
          capability ? throwsStateError : throwsA(isA<CloudServiceClosed>()),
        );
        expect(
          storage.reads,
          reads,
          reason: 'a closed service cannot start another read',
        );
        await received.close();
      },
    );
  }
}
