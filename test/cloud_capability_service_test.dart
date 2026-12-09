import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/cloud_capability.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/cloud_capability_service.dart';

import 'support/fake_hv_container.dart';

class _ArchiveShareReadGateStorage extends HiddenVolumeStorage {
  _ArchiveShareReadGateStorage() : super(FakeHvContainer().passwordOpener);
  final entered = Completer<void>();
  final release = Completer<void>();
  bool gateArchive = false;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    if (gateArchive && fileId == 'cloud.capability.events.v2') {
      entered.complete();
      await release.future;
      return null;
    }
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

class _ShareMetadataReadFails extends HiddenVolumeStorage {
  _ShareMetadataReadFails() : super(FakeHvContainer().passwordOpener);

  String? unreadable;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    if (fileId == unreadable) return null;
    return super.loadFile(fileId, maxBytes: maxBytes);
  }

  @override
  Future<bool> hasFile(String fileId) async {
    if (fileId == unreadable) return false;
    return super.hasFile(fileId);
  }
}

/// Fails the capability EVENT-log write on demand. The registry and every
/// other file keep working, which is the shape that matters: the two are
/// separate writes and only one of them is what a restart trusts.
class _EventsWriteFails extends HiddenVolumeStorage {
  _EventsWriteFails(super.opener, {super.keysOpener});

  static const eventsFile = 'cloud.capability.events.v2';
  static const registryFile = 'cloud.capabilities.registry.v2';

  bool fail = false;

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) {
    if (fail && fileId == eventsFile) {
      throw StateError('no space left on device');
    }
    return super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
  }
}

class _DownloadWriteFails extends HiddenVolumeStorage {
  _DownloadWriteFails(super.opener);

  final failure = StateError('no space left on device');
  final writtenPieces = <int>[];
  int? rejectedPiece;
  String? rejectedFile;
  String? rejectedReadFile;
  bool rejectScrub = false;
  int scrubCalls = 0;
  Future<void> Function(String fileId)? beforeWrite;
  Future<void> Function(String fileId)? afterWrite;
  Future<void> Function(String fileId)? beforeRead;

  @override
  Future<void> scrubDeleted() async {
    scrubCalls++;
    if (rejectScrub) throw failure;
    await super.scrubDeleted();
  }

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    if (rejectedReadFile == fileId) throw failure;
    return super.loadFile(fileId, maxBytes: maxBytes);
  }

  @override
  Future<Uint8List?> readFileRange(
    String fileId,
    int offset,
    int length,
  ) async {
    await beforeRead?.call(fileId);
    return super.readFileRange(fileId, offset, length);
  }

  @override
  Future<void> storeFilePiece(
    String fileId,
    int pieceIndex,
    int pieceCount,
    int pieceSize,
    int totalSize,
    Uint8List bytes, {
    String? name,
  }) async {
    writtenPieces.add(pieceIndex);
    if (rejectedPiece == pieceIndex) throw failure;
    await super.storeFilePiece(
      fileId,
      pieceIndex,
      pieceCount,
      pieceSize,
      totalSize,
      bytes,
      name: name,
    );
  }

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    await beforeWrite?.call(fileId);
    if (rejectedFile == fileId) throw failure;
    await super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
    await afterWrite?.call(fileId);
  }
}

class _Random implements Random {
  int value = 1;
  @override
  bool nextBool() => nextInt(2) == 1;
  @override
  double nextDouble() => nextInt(1 << 24) / (1 << 24);
  @override
  int nextInt(int max) {
    value = (value * 1664525 + 1013904223) & 0x7fffffff;
    return value % max;
  }
}

class _Endpoint implements CloudCapabilityEndpointPort {
  _Endpoint(
    this.servicePublicKey,
    this.appId,
    this.endpointId, {
    required this.providerSlot,
    this.closeGate,
    required this.send,
  });
  @override
  final Uint8List servicePublicKey;
  @override
  final Uint8List appId;
  @override
  final int endpointId;
  final int providerSlot;
  final Completer<void>? closeGate;
  final Future<void> Function({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  })
  send;
  final controller = StreamController<Uint8List>.broadcast();
  bool closed = false;
  Object? closeError;
  int sentCount = 0;
  Future<void> Function()? beforeSend;
  @override
  Stream<Uint8List> get messages => controller.stream;
  @override
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) async {
    sentCount++;
    if (beforeSend case final wait?) await wait();
    await send(
      servicePublicKey: servicePublicKey,
      targetAppId: targetAppId,
      targetEndpointId: targetEndpointId,
      data: data,
    );
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await closeGate?.future;
    await controller.close();
    if (closeError case final error?) throw error;
  }
}

class _Network implements CloudCapabilityNetworkPort {
  final endpoints = <_Endpoint>[];
  final sent = <Uint8List>[];
  Completer<void>? nextCloseGate;
  Completer<void>? enteredSend;
  Completer<void>? sendGate;

  /// Holds `host` open, standing in for the seconds a real onion registration
  /// takes — the window in which a close can land.
  Completer<void>? hostGate;

  /// Completes when `host` is first entered while [hostGate] is set, so a test
  /// can wait for the call to be INSIDE rather than guess with a delay.
  Completer<void>? enteredHost;

  @override
  Future<CloudCapabilityEndpointPort> host({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
    bool transient = false,
    int extraProviderSlots = 0,
  }) async {
    final serviceKey = Uint8List.fromList(
      crypto.sha256.convert(identitySeed).bytes,
    );
    final appId = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode(alias)).bytes,
    );
    identitySeed.fillRange(0, identitySeed.length, 0);
    final gate = hostGate;
    if (gate != null) {
      final entered = enteredHost;
      if (entered != null && !entered.isCompleted) entered.complete();
      await gate.future;
    }
    final endpoint = _Endpoint(
      serviceKey,
      appId,
      endpointId,
      providerSlot: providerSlot,
      closeGate: nextCloseGate,
      send: _sendAnonymous,
    );
    nextCloseGate = null;
    endpoints.add(endpoint);
    return endpoint;
  }

  @override
  Future<Uint8List> capabilityAppId({
    required String alias,
    required int endpointId,
  }) async =>
      Uint8List.fromList(crypto.sha256.convert(utf8.encode(alias)).bytes);

  Future<void> _sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) async {
    sent.add(Uint8List.fromList(data));
    if (enteredSend case final entered? when !entered.isCompleted) {
      entered.complete();
    }
    if (sendGate case final gate?) await gate.future;
    final target = endpoints.where(
      (endpoint) =>
          !endpoint.closed &&
          _same(endpoint.servicePublicKey, servicePublicKey) &&
          _same(endpoint.appId, targetAppId) &&
          endpoint.endpointId == targetEndpointId,
    );
    if (target.isNotEmpty) {
      scheduleMicrotask(
        () => target.first.controller.add(Uint8List.fromList(data)),
      );
    }
  }
}

class _SyncBackend {
  final rows = <DeviceSyncRecord>[];
  final members = <String, NodeId>{};
  final changes = StreamController<void>.broadcast();
}

class _SyncPort implements CloudCapabilitySyncPort {
  _SyncPort(this.backend, int author)
    : _author = NodeId.fromHex(author.toRadixString(16).padLeft(64, '0')) {
    backend.members[_author.hex] = _author;
  }
  final _SyncBackend backend;
  final NodeId _author;
  @override
  NodeId get selfId => _author;
  @override
  Stream<void> get changes => backend.changes.stream;
  @override
  Future<List<NodeId>> members() async {
    if(memberGate case final gate?){
      if(!(memberEntered?.isCompleted??true))memberEntered!.complete();
      await gate.future;
    }
    return backend.members.values.toList();
  }
  Completer<void>? memberGate,memberEntered;
  Completer<void>? postGate, enteredPost;
  Completer<void>? recordsGate;
  Completer<void>? enteredRecords;
  @override
  Future<List<DeviceSyncRecord>> records() async {
    if (recordsGate case final gate?) {
      if (!(enteredRecords?.isCompleted ?? true)) enteredRecords!.complete();
      await gate.future;
    }
    return [...backend.rows];
  }

  @override
  Future<bool> post(DeviceSyncEvent event) async {
    if (postGate case final gate?) {
      if (!(enteredPost?.isCompleted ?? true)) enteredPost!.complete();
      await gate.future;
    }
    backend.rows.add((event: event, author: _author));
    backend.changes.add(null);
    return true;
  }

  @override
  Future<void> close() async {}
}

bool _same(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

Uint8List _request(
  CloudCapability capability, {
  required Uint8List returnService,
  required Uint8List returnApp,
  int piece = 0,
  int chunk = 0,
}) {
  final nonce = Uint8List.fromList(List.generate(16, (i) => i + 1));
  final mac = CloudCapabilityCodec.requestMac(
    capability: capability,
    returnServicePublicKey: returnService,
    returnAppId: returnApp,
    returnEndpointId: 41,
    pieceIndex: piece,
    chunkIndex: chunk,
    requestNonce: nonce,
  );
  final wire = Uint8List(158)..setAll(0, utf8.encode('XCR1'));
  wire.setAll(4, capability.shareId);
  wire.setAll(36, returnService);
  wire.setAll(68, returnApp);
  final data = ByteData.sublistView(wire);
  data.setUint16(100, 41, Endian.big);
  data.setUint32(102, piece, Endian.big);
  data.setUint32(106, chunk, Endian.big);
  wire.setAll(110, nonce);
  wire.setAll(126, mac);
  return wire;
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

Future<
  ({
    _DownloadWriteFails recipientStorage,
    CloudCapabilityService recipient,
    CloudCapabilityService owner,
    _DownloadWriteFails ownerStorage,
    _Network network,
    Uint8List bytes,
    ContentManifest manifest,
    String link,
    String shareId,
    Future<CloudCapability> Function() download,
  })
>
_publicDownloadFixture(
  bool folder, {
  _Network? recipientNetwork,
  Duration? requestTimeout,
  DateTime Function()? ownerNow,
  Duration Function()? ownerElapsed,
  Duration lifetime = CloudCapabilityService.defaultLifetime,
}) async {
  final network = _Network();
  final ownerStorage = _DownloadWriteFails(FakeHvContainer().passwordOpener);
  await ownerStorage.open(password: 'owner', createIfMissing: true);
  addTearDown(ownerStorage.close);
  final owner = CloudCapabilityService(
    ownerStorage,
    network,
    now: ownerNow ?? () => DateTime(2030),
    elapsed: ownerElapsed,
    random: _Random(),
  );
  addTearDown(owner.close);
  final bytes = Uint8List.fromList(List.generate(500, (i) => i % 251));
  final manifest = ContentManifest.fromBytes(
    'shared.bin',
    bytes,
    pieceSize: 256,
  );
  final cid = manifest.contentId;
  final manifestId = 'mf:$cid';
  final manifestBytes = Uint8List.fromList(
    utf8.encode(jsonEncode(manifest.toJson())),
  );
  await ownerStorage.storeFile(cid, bytes);
  await ownerStorage.storeFile(manifestId, manifestBytes);
  final entry = CloudFolderListingEntry.file(
    name: manifest.name,
    manifest: manifest,
  );
  final String link, shareId;
  if (folder) {
    final share = await owner.createFolderShare(
      folderId: 'folder-1',
      folderName: 'Shared',
      entries: [entry],
      lifetime: lifetime,
    );
    link = share.link;
    shareId = share.shareId;
  } else {
    final share = await owner.createShare(
      CloudItem(
        id: 'item-1',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: cid,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
      lifetime: lifetime,
    );
    link = share.link;
    shareId = share.shareId;
  }

  final recipientBox = FakeHvContainer();
  final recipientStorage = _DownloadWriteFails(recipientBox.passwordOpener);
  await recipientStorage.open(password: 'recipient', createIfMissing: true);
  addTearDown(recipientStorage.close);
  final recipient = CloudCapabilityService(
    recipientStorage,
    recipientNetwork ?? network,
    now: () => DateTime(2030),
    random: _Random()..value = 99,
    folderClientTimeout: requestTimeout ?? const Duration(seconds: 2),
    fileClientTimeout: requestTimeout ?? const Duration(seconds: 30),
  );
  addTearDown(recipient.close);
  Future<CloudCapability> download() => folder
      ? recipient.downloadFolderFile(link, entry)
      : recipient.download(link);
  return (
    recipientStorage: recipientStorage,
    recipient: recipient,
    owner: owner,
    ownerStorage: ownerStorage,
    network: network,
    bytes: bytes,
    manifest: manifest,
    link: link,
    shareId: shareId,
    download: download,
  );
}

void main() {
  group('cloud share metadata recovery', () {
    const fileRegistry = 'cloud.capabilities.registry.v2';
    const folderRegistry = 'cloud.folder.capabilities.registry.v1';
    const eventsFile = 'cloud.capability.events.v2';
    const ids = [fileRegistry, folderRegistry, eventsFile];

    Future<_ShareMetadataReadFails> savedShares() async {
      final storage = _ShareMetadataReadFails();
      await storage.open(password: 'fixture', createIfMissing: true);
      addTearDown(storage.close);
      final service = CloudCapabilityService(
        storage,
        _Network(),
        now: () => DateTime(2030),
        random: _Random(),
      );
      addTearDown(service.close);
      final data = Uint8List.fromList([1, 2, 3]);
      final manifest = ContentManifest.fromBytes('fixture.txt', data);
      await storage.storeFile(manifest.contentId, data);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      await service.createShare(
        CloudItem(
          id: 'fixture',
          kind: CloudItemKind.file,
          name: manifest.name,
          contentId: manifest.contentId,
          size: data.length,
          createdAtMs: 1,
          modifiedAtMs: 1,
          revision: 1,
          deleted: false,
        ),
      );
      await service.createFolderShare(
        folderId: 'folder',
        folderName: 'Fixture',
        entries: [
          CloudFolderListingEntry.file(name: manifest.name, manifest: manifest),
        ],
      );
      await service.close();
      return storage;
    }

    Uint8List jsonBytes(Object? value) =>
        Uint8List.fromList(utf8.encode(jsonEncode(value)));

    for (final id in ids) {
      for (final issue in [
        'invalid UTF-8',
        'invalid JSON',
        'non-list JSON',
        'partial list',
        'unreadable file',
      ]) {
        test(
          '$id: $issue leaves every saved metadata file untouched',
          () async {
            final storage = await savedShares();
            final original = (await storage.loadFile(id))!;
            if (issue == 'invalid UTF-8') {
              await storage.storeFile(id, Uint8List.fromList([0xff]));
            } else if (issue == 'invalid JSON') {
              await storage.storeFile(id, Uint8List.fromList(utf8.encode('[')));
            } else if (issue == 'non-list JSON') {
              await storage.storeFile(id, jsonBytes({'records': []}));
            } else if (issue == 'partial list') {
              final rows = jsonDecode(utf8.decode(original)) as List;
              await storage.storeFile(id, jsonBytes([...rows, null]));
            }
            final snapshot = {
              for (final file in ids) file: (await storage.loadFile(file))!,
            };
            if (issue == 'unreadable file') {
              final legacy = switch (id) {
                fileRegistry => 'cloud.capabilities.v1',
                folderRegistry => 'cloud.folder.capabilities.v1',
                _ => 'cloud.capability.events.v1',
              };
              await storage.putSetting(legacy, '[]');
              expect(await storage.fileSize(id), isNotNull);
              storage.unreadable = id;
            }

            final net = _Network();
            final failing = CloudCapabilityService(
              storage,
              net,
              now: () => DateTime(2030),
              random: _Random(),
            );
            addTearDown(failing.close);
            final error = issue == 'unreadable file'
                ? throwsStateError
                : throwsFormatException;
            await expectLater(failing.start(), error);
            await expectLater(failing.listShares(), error);
            if (id == eventsFile) {
              await expectLater(failing.archivableCloudEvents(), error);
            }
            await expectLater(
              failing.adoptArchivedCloudEvents([
                const DeviceSyncEvent(
                  kind: DeviceSyncKind.cloudCapability,
                  key: 'archive-fixture',
                  tsMs: 42,
                  payload: {'deleted': true},
                ),
              ]),
              error,
            );
            expect(net.endpoints, isEmpty);
            expect(failing.listFolderShares(), isEmpty);
            storage.unreadable = null;
            for (final entry in snapshot.entries) {
              expect(await storage.loadFile(entry.key), entry.value);
            }

            // The same service can retry after a preflight failure; no
            // partially restored in-memory state has to be rolled back.
            await storage.storeFile(id, original);
            expect(await failing.listShares(), hasLength(1));
            expect(failing.listFolderShares(), hasLength(1));
            expect(net.endpoints, hasLength(2));
          },
        );
      }
    }

    test(
      'a previously saved history above the creation limit is preserved',
      () async {
        final storage = await savedShares();
        final rows =
            jsonDecode(utf8.decode((await storage.loadFile(eventsFile))!))
                as List;
        final events = [
          ...rows,
          for (var i = 0; i < CloudCapabilityService.maxShareHistory; i++)
            DeviceSyncEvent(
              kind: DeviceSyncKind.cloudCapability,
              key: 'previous-folder-$i',
              tsMs: i,
              payload: const {'deleted': true},
            ).toBody(),
        ];
        await storage.storeFile(eventsFile, jsonBytes(events));
        final service = CloudCapabilityService(
          storage,
          _Network(),
          now: () => DateTime(2030),
        );
        addTearDown(service.close);
        expect(await service.listShares(), hasLength(1));
        expect(service.listFolderShares(), hasLength(1));
        expect(await service.archivableCloudEvents(), hasLength(events.length));
        expect(
          jsonDecode(utf8.decode((await storage.loadFile(eventsFile))!)),
          unorderedEquals(events),
        );
      },
    );

    test('expired readable rows are still retired normally', () async {
      final storage = await savedShares();
      final net = _Network();
      final service = CloudCapabilityService(
        storage,
        net,
        now: () => DateTime(2030).add(const Duration(days: 8)),
      );
      addTearDown(service.close);
      expect(await service.listShares(), isEmpty);
      expect(service.listFolderShares(), isEmpty);
      expect(net.endpoints, isEmpty);
      for (final id in [fileRegistry, folderRegistry]) {
        expect(jsonDecode(utf8.decode((await storage.loadFile(id))!)), isEmpty);
      }
    });

    test(
      'missing primary files still accept legacy registry settings',
      () async {
        final storage = await savedShares();
        for (final (file, setting) in [
          (fileRegistry, 'cloud.capabilities.v1'),
          (folderRegistry, 'cloud.folder.capabilities.v1'),
          (eventsFile, 'cloud.capability.events.v1'),
        ]) {
          await storage.putSetting(
            setting,
            utf8.decode((await storage.loadFile(file))!),
          );
          await storage.deleteStoredFile(file);
        }
        final service = CloudCapabilityService(
          storage,
          _Network(),
          now: () => DateTime(2030),
        );
        addTearDown(service.close);
        expect(await service.listShares(), hasLength(1));
        expect(service.listFolderShares(), hasLength(1));
      },
    );
  });

  test('archive reads committed share events without starting endpoints and releases on close', () async {
    final storage = _ArchiveShareReadGateStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final network = _Network();
    final service = CloudCapabilityService(storage, network);
    addTearDown(service.close);
    final event = DeviceSyncEvent(
      kind: DeviceSyncKind.cloudCapability,
      key: 'local-share',
      tsMs: 42,
      payload: const {'deleted': true},
    );
    await storage.storeFile('cloud.capability.events.v2', Uint8List.fromList(
      utf8.encode(jsonEncode([event.toBody()])),
    ));
    expect((await service.archivableCloudEvents()).single.toBody(), event.toBody());
    expect(network.endpoints, isEmpty);
    storage.gateArchive = true;
    final pending = expectLater(service.archivableCloudEvents(), throwsStateError);
    try {
      await storage.entered.future.timeout(const Duration(seconds: 1));
      await service.close().timeout(const Duration(seconds: 1));
      await pending.timeout(const Duration(seconds: 1));
    } finally {
      storage.release.complete();
      await pumpEventQueue();
    }
  });

  test('round13: peer retirement does not hold unrelated metadata', () async {
    final storage = FakeHvContainer().storage(),
        otherStorage = FakeHvContainer().storage();
    await storage.open(password: 'owner', createIfMissing: true);
    await otherStorage.open(password: 'other', createIfMissing: true);
    final backend = _SyncBackend(),
        net = _Network(),
        otherNet = _Network(),
        gate = Completer<void>();
    final service = CloudCapabilityService(
      storage,
      net,
      sync: _SyncPort(backend, 10),
      now: () => DateTime(2030),
      random: _Random(),
    );
    addTearDown(storage.close);
    addTearDown(otherStorage.close);
    addTearDown(backend.changes.close);
    addTearDown(service.close);
    await service.start();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('first.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    net.nextCloseGate = gate;
    final share = await service.createShare(
      CloudItem(
        id: 'first',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    final sibling = CloudCapabilityService(
      otherStorage,
      otherNet,
      sync: _SyncPort(backend, 11),
      now: () => DateTime(2030),
      random: _Random(),
    );
    addTearDown(sibling.close);
    await sibling.start();
    try {
      expect(await sibling.revoke(share.shareId), true);
      for (var i = 0; i < 200 && !net.endpoints.first.closed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(net.endpoints.first.closed, true);
      final creating = service.createFolderShare(
        folderId: 'other',
        folderName: 'Other',
        entries: [],
      );
      try {
        await creating.timeout(const Duration(seconds: 1));
        expect(service.listFolderShares(), hasLength(1));
        expect(gate.isCompleted, false);
      } finally {
        gate.complete();
        await creating;
      }
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });

  test('round13: cold hosting releases unrelated listing', () async {
    final fixture = await _publicDownloadFixture(true);
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'local', createIfMissing: true);
    addTearDown(storage.close);
    final first = CloudCapabilityService(
      storage,
      fixture.network,
      now: () => DateTime(2030),
      random: _Random()..value = 77,
    );
    await first.start();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('first.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    await first.createShare(
      CloudItem(
        id: 'first',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    await first.close();
    final gate = fixture.network.hostGate = Completer<void>(),
        entered = fixture.network.enteredHost = Completer<void>();
    final service = CloudCapabilityService(
      storage,
      fixture.network,
      now: () => DateTime(2030),
      random: _Random()..value = 99,
    );
    addTearDown(service.close);
    final request = service.fetchFolderListing(fixture.link);
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      fixture.network.hostGate = null;
      expect(
        (await request.timeout(const Duration(seconds: 4))).entries,
        isNotEmpty,
      );
      expect(gate.isCompleted, false);
    } finally {
      fixture.network.hostGate = null;
      gate.complete();
      expect((await request).entries, isNotEmpty);
    }
  });

  test('round13: provider preflight does not hold metadata lane', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'owner', createIfMissing: true);
    final backend = _SyncBackend(),
        net = _Network(),
        sync = _SyncPort(_SyncBackend(), 10);
    final service = CloudCapabilityService(
      storage,
      net,
      sync: sync,
      now: () => DateTime(2030),
      random: _Random(),
    );
    addTearDown(storage.close);
    addTearDown(sync.backend.changes.close);
    addTearDown(backend.changes.close);
    addTearDown(service.close);
    await service.start();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('first.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    await service.createShare(
      CloudItem(
        id: 'first',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final gate = sync.memberGate = Completer<void>(),
        entered = sync.memberEntered = Completer<void>();
    sync.backend.changes.add(null);
    await entered.future.timeout(const Duration(seconds: 2));
    // Revoke already-created share: no new provider slot lookup is required.
    final revoking = service.revoke(
      (await service.listShares()).single.shareId,
    );
    try {
      expect(await revoking.timeout(const Duration(seconds: 1)), true);
      expect(gate.isCompleted, false);
    } finally {
      sync.memberGate = null;
      gate.complete();
      await revoking;
    }
  });

  test('capability bootstrap bounds pending inventory', () async {
    final f = await _publicDownloadFixture(true);
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'new', createIfMissing: true);
    final backend = _SyncBackend();
    final gate = Completer<void>(), entered = Completer<void>();
    final sync = _SyncPort(backend, 10)
      ..recordsGate = gate
      ..enteredRecords = entered;
    final service = CloudCapabilityService(
      storage,
      f.network,
      sync: sync,
      now: () => DateTime(2030),
      random: _Random(),
    );
    addTearDown(storage.close);
    addTearDown(backend.changes.close);
    addTearDown(service.close);
    final listing = service.fetchFolderListing(f.link);
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      expect(
        (await listing.timeout(const Duration(seconds: 4))).entries,
        isNotEmpty,
      );
      expect(gate.isCompleted, false);
    } finally {
      gate.complete();
      expect((await listing).entries, isNotEmpty);
    }
  });
  test('capability republish does not hold metadata lane', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'owner', createIfMissing: true);
    final backend = _SyncBackend(), network = _Network();
    final sync = _SyncPort(backend, 10);
    final service = CloudCapabilityService(
      storage,
      network,
      sync: sync,
      now: () => DateTime(2030),
      random: _Random(),
    );
    addTearDown(storage.close);
    addTearDown(backend.changes.close);
    addTearDown(service.close);
    await service.start();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('first.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    await service.createShare(
      CloudItem(
        id: 'first',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    await pumpEventQueue();
    final gate = sync.postGate = Completer<void>(),
        entered = sync.enteredPost = Completer<void>();
    backend.rows.clear();
    backend.changes.add(null);
    await entered.future.timeout(const Duration(seconds: 2));
    final creating = service.createFolderShare(
      folderId: 'other',
      folderName: 'Other',
      entries: [],
    );
    try {
      await creating.timeout(const Duration(seconds: 1));
      expect(service.listFolderShares(), hasLength(1));
      expect(gate.isCompleted, false);
    } finally {
      sync.postGate = null;
      gate.complete();
      await creating;
    }
    expect(service.listFolderShares(), hasLength(1));
  });
  test(
    'capability runtime inventory does not hold unrelated share creation',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'owner', createIfMissing: true);
      final backend = _SyncBackend(), network = _Network();
      final sync = _SyncPort(backend, 10);
      final service = CloudCapabilityService(
        storage,
        network,
        sync: sync,
        now: () => DateTime(2030),
        random: _Random(),
      );
      addTearDown(storage.close);
      addTearDown(backend.changes.close);
      addTearDown(service.close);
      await service.start();
      final gate = sync.recordsGate = Completer<void>(),
          entered = sync.enteredRecords = Completer<void>();
      backend.changes.add(null);
      await entered.future.timeout(const Duration(seconds: 2));
      final creating = service.createFolderShare(
        folderId: 'other',
        folderName: 'Other',
        entries: [],
      );
      try {
        await creating.timeout(const Duration(seconds: 1));
        expect(service.listFolderShares(), hasLength(1));
        expect(gate.isCompleted, false);
      } finally {
        sync.recordsGate = null;
        gate.complete();
        await creating;
      }
      expect(service.listFolderShares(), hasLength(1));
    },
  );
  test('simultaneous folder listings share one return endpoint', () async {
    final f = await _publicDownloadFixture(true);
    final gate = Completer<void>();
    f.network.sendGate = gate;
    final first = f.recipient.fetchFolderListing(f.link),
        second = f.recipient.fetchFolderListing(f.link);
    try {
      for (var i = 0; i < 200 && f.network.sent.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await pumpEventQueue();
      expect(f.network.endpoints, hasLength(2));
      expect(f.network.sent, hasLength(1));
    } finally {
      gate.complete();
      await Future.wait([first, second]);
    }
  });

  test(
    'return registration deadline retires late host without leaking it',
    () async {
      final gate = Completer<void>(), entered = Completer<void>();
      final network = _Network()
        ..hostGate = gate
        ..enteredHost = entered;
      final f = await _publicDownloadFixture(false, recipientNetwork: network);
      try {
        await runZoned(
          () async {
            final reading = f.download();
            final failed = expectLater(
              reading,
              throwsA(isA<TimeoutException>()),
            );
            await entered.future.timeout(const Duration(seconds: 2));
            await failed;
            expect(network.endpoints, isEmpty);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) =>
                parent.createTimer(
                  zone,
                  delay == CloudCapabilityReturnEndpoints.openTimeout
                      ? const Duration(milliseconds: 50)
                      : delay,
                  callback,
                ),
          ),
        );
      } finally {
        gate.complete();
        await f.recipient.close();
        expect(network.endpoints.single.closed, true);
      }
    },
  );

  test(
    'retiring a pending return registration releases the caller but owns late endpoint',
    () async {
      final gate = Completer<void>(), entered = Completer<void>();
      final network = _Network()
        ..hostGate = gate
        ..enteredHost = entered;
      final f = await _publicDownloadFixture(
        false,
        recipientNetwork: network,
        requestTimeout: const Duration(milliseconds: 30),
      );
      final downloading = f.download();
      final outcome = downloading.then<Object>(
        (v) => v,
        onError: (Object e) => e,
      );
      await entered.future.timeout(const Duration(seconds: 2));
      final closing = f.recipient.close();
      try {
        expect(
          await outcome.timeout(const Duration(milliseconds: 120)),
          isA<StateError>(),
        );
        await expectLater(
          closing.timeout(const Duration(milliseconds: 120)),
          throwsA(isA<TimeoutException>()),
        );
        expect(network.endpoints, isEmpty);
      } finally {
        gate.complete();
        expect(await outcome, isA<StateError>());
        await closing;
        expect(network.endpoints.single.closed, true);
      }
    },
  );
  test(
    'verified download completes even while endpoint close is pending',
    () async {
      final f = await _publicDownloadFixture(false);
      final gate = Completer<void>();
      f.network.nextCloseGate = gate;
      final downloading = f.download();
      try {
        for (
          var i = 0;
          i < 200 &&
              !(f.network.endpoints.length > 1 &&
                  f.network.endpoints.last.closed);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(f.network.endpoints.last.closed, true);
        expect(
          await f.recipientStorage.loadFile(f.manifest.contentId),
          f.bytes,
        );
        expect(
          await f.recipientStorage.loadFile('mf:${f.manifest.contentId}'),
          isNull,
        );
        expect(
          (await downloading.timeout(
            const Duration(seconds: 3),
          )).manifest.contentId,
          f.manifest.contentId,
        );
        expect(
          await f.recipientStorage.loadFile('mf:${f.manifest.contentId}'),
          isNotNull,
        );
      } finally {
        gate.complete();
        expect((await downloading).manifest.contentId, f.manifest.contentId);
      }
    },
  );
  test('same link joins the active download', () async {
    final f = await _publicDownloadFixture(false);
    final gate = Completer<void>();
    f.network.sendGate = gate;
    final first = f.download(), second = f.download();
    try {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(f.network.endpoints, hasLength(2));
      expect(f.network.sent, hasLength(1));
    } finally {
      gate.complete();
      await Future.wait([first, second]);
    }
  });
  test(
    'closing the public service cancels the logical verification wait',
    () async {
      final f = await _publicDownloadFixture(
        false,
        requestTimeout: const Duration(milliseconds: 40),
      );
      await f.download();
      final gate = Completer<void>(), entered = Completer<void>();
      f.recipientStorage.beforeRead = (id) async {
        if (id != f.manifest.contentId) return;
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      };
      final outcome = f.download().then<Object>(
        (v) => v,
        onError: (Object e) => e,
      );
      await entered.future.timeout(const Duration(seconds: 2));
      final closing = f.recipient.close();
      try {
        expect(
          await outcome.timeout(const Duration(milliseconds: 120)),
          isA<StateError>(),
        );
        await closing.timeout(const Duration(milliseconds: 120));
      } finally {
        gate.complete();
        expect(await outcome, isA<StateError>());
        await closing;
      }
    },
  );

  test(
    'a timed out public host closes a late endpoint and reclaims its slot',
    () async {
      final fixture = await _publicDownloadFixture(false);
      final entered = Completer<void>();
      final release = Completer<void>();
      final deadline = Completer<void Function()>();
      fixture.network
        ..hostGate = release
        ..enteredHost = entered;
      try {
        await runZoned(
          () async {
            final creating = fixture.owner.createFolderShare(
              folderId: 'timed-out-folder',
              folderName: 'Timed out',
              entries: [
                CloudFolderListingEntry.file(
                  name: fixture.manifest.name,
                  manifest: fixture.manifest,
                ),
              ],
            );
            final failed = expectLater(
              creating,
              throwsA(isA<TimeoutException>()),
            );
            await entered.future.timeout(const Duration(seconds: 2));
            (await deadline.future)();
            await failed;
            expect(fixture.owner.listFolderShares(), isEmpty);
            expect(release.isCompleted, isFalse);
            release.complete();
            await pumpEventQueue();
            expect(fixture.network.endpoints.last.closed, isTrue);
            fixture.network.hostGate = null;
            final retry = await fixture.owner.createFolderShare(
              folderId: 'retry',
              folderName: 'Retry',
              entries: [],
            );
            expect(retry.folderId, 'retry');
            expect(
              fixture.network.endpoints.last.endpointId,
              fixture
                  .network
                  .endpoints[fixture.network.endpoints.length - 2]
                  .endpointId,
            );
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, action) {
              final timer = parent.createTimer(zone, delay, action);
              if (delay == const Duration(seconds: 30) &&
                  entered.isCompleted &&
                  !deadline.isCompleted) {
                deadline.complete(() {
                  timer.cancel();
                  action();
                });
              }
              return timer;
            },
          ),
        );
      } finally {
        if (!release.isCompleted) release.complete();
      }
    },
  );

  test('hosting a new public link leaves existing share revocable', () async {
    final fixture = await _publicDownloadFixture(false);
    final liveEndpoint = fixture.network.endpoints.single;
    final started = Completer<void>();
    final release = Completer<void>();
    fixture.network
      ..hostGate = release
      ..enteredHost = started;
    final creating = fixture.owner.createFolderShare(
      folderId: 'independent-folder',
      folderName: 'Independent',
      entries: [
        CloudFolderListingEntry.file(
          name: fixture.manifest.name,
          manifest: fixture.manifest,
        ),
      ],
    );
    Future<bool>? revoking;
    try {
      await started.future.timeout(const Duration(seconds: 2));
      revoking = fixture.owner.revoke(fixture.shareId);
      expect(await revoking.timeout(const Duration(seconds: 2)), isTrue);
      expect(liveEndpoint.closed, isTrue);
      expect(release.isCompleted, isFalse);
      release.complete();
      await creating.timeout(const Duration(seconds: 2));
    } finally {
      if (!release.isCompleted) release.complete();
      await creating;
      await revoking;
    }
  });

  for (final folder in [false, true]) {
    final linkType = folder ? 'folder' : 'file';
    test('$linkType link repairs one damaged inline piece', () async {
      final fixture = await _publicDownloadFixture(folder);
      final storage = fixture.recipientStorage;
      final manifest = fixture.manifest;
      final cid = manifest.contentId;
      final split = manifest.pieceSize;
      final damaged = fixture.bytes.sublist(0, split)..[0] ^= 0xff;
      final intact = fixture.bytes.sublist(split);
      await storage.storeFilePiece(
        cid,
        0,
        manifest.pieceCount,
        split,
        manifest.size,
        damaged,
      );
      await storage.storeFilePiece(
        cid,
        1,
        manifest.pieceCount,
        split,
        manifest.size,
        intact,
      );
      storage.writtenPieces.clear();

      expect((await fixture.download()).manifest.contentId, cid);
      expect(await storage.loadFile(cid), fixture.bytes);
      expect(fixture.network.endpoints.last.sentCount, 1);
      expect(storage.writtenPieces, isNot(contains(1)));
    });

    test(
      '$linkType link resumes verified bytes and saves a missing manifest offline',
      () async {
        final (
          :recipientStorage,
          :owner,
          ownerStorage: _,
          :network,
          :bytes,
          :manifest,
          link: _,
          shareId: _,
          :download,
          recipient: _,
        ) = await _publicDownloadFixture(
          folder,
        );
        final cid = manifest.contentId;
        final manifestId = 'mf:$cid';

        recipientStorage.rejectedPiece = 1;
        await expectLater(download(), throwsA(same(recipientStorage.failure)));
        expect(await recipientStorage.hasFile(cid), isFalse);
        expect(
          await recipientStorage.readFileRange(cid, 0, 256),
          bytes.sublist(0, 256),
        );

        recipientStorage.writtenPieces.clear();
        recipientStorage.rejectedPiece = null;
        recipientStorage.rejectedFile = manifestId;
        await expectLater(download(), throwsA(same(recipientStorage.failure)));
        expect(recipientStorage.writtenPieces, [1]);
        expect(network.endpoints.last.sentCount, 1);
        expect(await recipientStorage.loadFile(cid), bytes);
        expect(await recipientStorage.loadFile(manifestId), isNull);

        await owner.close();
        final endpoints = network.endpoints.length;
        recipientStorage.rejectedFile = null;
        expect((await download()).manifest.contentId, cid);
        expect(network.endpoints, hasLength(endpoints));
        final saved = await recipientStorage.loadFile(manifestId);
        expect(
          ContentManifest.fromJson(jsonDecode(utf8.decode(saved!)))?.contentId,
          cid,
        );

        final attachmentManifest = Uint8List.fromList(
          utf8.encode(
            jsonEncode(manifest.withEvent(msgId: 'original').toJson()),
          ),
        );
        await recipientStorage.storeFile(manifestId, attachmentManifest);
        recipientStorage.rejectedFile = manifestId;
        expect((await download()).manifest.contentId, cid);
        expect(await recipientStorage.loadFile(manifestId), attachmentManifest);
      },
    );
  }

  for (final folder in [false, true]) {
    final linkType = folder ? 'folder' : 'file';
    for (final revoke in [false, true]) {
      final action = revoke ? 'revoking' : 'closing';
      test(
        '$action a hosted $linkType link retires a reply during its read',
        () async {
          final fixture = await _publicDownloadFixture(folder);
          final endpoint = fixture.network.endpoints.single;
          final reading = Completer<void>();
          final release = Completer<void>();
          fixture.ownerStorage.beforeRead = (id) async {
            if (id != fixture.manifest.contentId) return;
            if (!reading.isCompleted) reading.complete();
            await release.future;
          };
          final downloading = fixture.download();
          downloading.ignore();
          Future<void>? closing;
          try {
            await reading.future.timeout(const Duration(seconds: 2));
            if (revoke) {
              final withdrawn = folder
                  ? fixture.owner.revokeFolderShare(fixture.shareId)
                  : fixture.owner.revoke(fixture.shareId);
              expect(
                await withdrawn.timeout(const Duration(seconds: 2)),
                isTrue,
              );
            }
            var closed = false;
            closing = fixture.owner.close().then((_) {
              closed = true;
            });
            await _settle();
            expect(closed, isFalse);
            expect(endpoint.closed, isFalse);
          } finally {
            release.complete();
            await (closing ?? fixture.owner.close());
            await fixture.recipient.close();
          }
          expect(endpoint.closed, isTrue);
          expect(endpoint.sentCount, 0);
          expect(
            await fixture.recipientStorage.hasFile(fixture.manifest.contentId),
            isFalse,
          );
        },
      );
    }

    test(
      'closing a hosted $linkType link joins a reply already sending',
      () async {
        final fixture = await _publicDownloadFixture(folder);
        final endpoint = fixture.network.endpoints.single;
        final sending = Completer<void>();
        final release = Completer<void>();
        endpoint.beforeSend = () async {
          if (!sending.isCompleted) sending.complete();
          await release.future;
        };
        final downloading = fixture.download();
        downloading.ignore();
        Future<void>? closing;
        try {
          await sending.future.timeout(const Duration(seconds: 2));
          closing = fixture.owner.close();
          await _settle();
          expect(endpoint.closed, isFalse);
        } finally {
          release.complete();
          await (closing ?? fixture.owner.close());
          await fixture.recipient.close();
        }
        expect(endpoint.closed, isTrue);
        expect(endpoint.sentCount, 1);
      },
    );

    test('closing $linkType link interrupts a pending reply', () async {
      final recipientNetwork = _Network()..enteredSend = Completer<void>();
      final fixture = await _publicDownloadFixture(
        folder,
        recipientNetwork: recipientNetwork,
      );
      final downloading = fixture.download();
      downloading.ignore();
      await recipientNetwork.enteredSend!.future.timeout(
        const Duration(seconds: 2),
      );

      await fixture.recipient.close().timeout(
        const Duration(milliseconds: 400),
      );
      await expectLater(
        downloading.timeout(const Duration(milliseconds: 400)),
        throwsStateError,
      );
      expect(recipientNetwork.endpoints.single.closed, isTrue);
      expect(recipientNetwork.sent, hasLength(1));
      expect(
        await fixture.recipientStorage.hasFile(fixture.manifest.contentId),
        isFalse,
      );
    });

    test(
      'stalled $linkType send times out without closing its live handle',
      () async {
        final sending = Completer<void>(), release = Completer<void>();
        final network = _Network()
          ..enteredSend = sending
          ..sendGate = release;
        final fixture = await _publicDownloadFixture(
          folder,
          recipientNetwork: network,
          requestTimeout: const Duration(milliseconds: 40),
        );
        try {
          final reading = folder
              ? fixture.recipient.fetchFolderListing(fixture.link)
              : fixture.download();
          await expectLater(
            reading.timeout(const Duration(seconds: 2)),
            throwsA(folder ? isA<StateError>() : isA<TimeoutException>()),
          );
          expect(sending.isCompleted, true);
          expect(network.sent, hasLength(1));
          expect(network.endpoints.single.closed, false);
          final closing = fixture.recipient.close();
          await expectLater(
            closing.timeout(const Duration(milliseconds: 20)),
            throwsA(isA<TimeoutException>()),
          );
          release.complete();
          await closing.timeout(const Duration(seconds: 2));
          expect(network.endpoints.single.closed, true);
        } finally {
          if (!release.isCompleted) release.complete();
        }
      },
    );

    test(
      'closing $linkType link joins a send before closing its endpoint',
      () async {
        final sending = Completer<void>();
        final release = Completer<void>();
        final network = _Network()
          ..enteredSend = sending
          ..sendGate = release;
        final fixture = await _publicDownloadFixture(
          folder,
          recipientNetwork: network,
        );
        final reading = folder
            ? fixture.recipient.fetchFolderListing(fixture.link)
            : fixture.download();
        reading.ignore();
        await sending.future.timeout(const Duration(seconds: 2));

        var closed = false;
        final closing = fixture.recipient.close().then((_) => closed = true);
        try {
          await _settle();
          expect(closed, isFalse);
          expect(network.endpoints.single.closed, isFalse);
        } finally {
          release.complete();
          await closing;
        }
        await expectLater(reading, throwsStateError);
        expect(network.endpoints.single.closed, isTrue);
        expect(network.sent, hasLength(1));
      },
    );

    test(
      'closing $linkType link joins a manifest write already in progress',
      () async {
        final fixture = await _publicDownloadFixture(folder);
        final manifestId = 'mf:${fixture.manifest.contentId}';
        final entered = Completer<void>();
        final release = Completer<void>();
        fixture.recipientStorage.beforeWrite = (fileId) async {
          if (fileId != manifestId) return;
          entered.complete();
          await release.future;
        };
        final downloading = fixture.download();
        downloading.ignore();
        await entered.future.timeout(const Duration(seconds: 2));
        var closed = false;
        final closing = fixture.recipient.close().then((_) => closed = true);
        try {
          await _settle();
          expect(closed, isFalse);
        } finally {
          release.complete();
          await closing;
        }
        await expectLater(downloading, throwsStateError);
        expect(await fixture.recipientStorage.loadFile(manifestId), isNotNull);
        expect(fixture.network.endpoints.last.closed, isTrue);
      },
    );
  }

  group('cloudProviderSlotFor', () {
    // Every device of an identity derives the SAME member/capability host seed
    // and alias, so the slot is the ONLY thing keeping two of them from
    // registering as one provider. Each device computes its own with no
    // coordination, which only works while the rule stays a pure function of
    // the device set — hence these cases.
    NodeId id(int b) => NodeId(Uint8List.fromList(List.filled(32, b)));

    test('a lone device takes slot 0', () {
      expect(cloudProviderSlotFor(id(7), const []), 0);
    });

    test('slot is the position in hex order, not join order', () {
      final low = id(1);
      final mid = id(2);
      final high = id(3);
      // Same set, three different orderings of the member list: a device must
      // land on the same slot every time, or two devices disagree about who
      // owns which and collide.
      expect(cloudProviderSlotFor(mid, [low, high]), 1);
      expect(cloudProviderSlotFor(mid, [high, low]), 1);
      expect(cloudProviderSlotFor(low, [high, mid]), 0);
      expect(cloudProviderSlotFor(high, [mid, low]), 2);
    });

    test('every device of a group lands on a distinct slot', () {
      final devices = [for (var i = 0; i < 5; i++) id(i)];
      final slots = {
        for (final self in devices) cloudProviderSlotFor(self, devices),
      };
      expect(slots, {0, 1, 2, 3, 4});
    });

    test('self listed among the members does not shift the slot', () {
      final self = id(2);
      // The device log can echo this device back as a member; deduplicating is
      // what keeps the index from sliding by one against its peers.
      expect(cloudProviderSlotFor(self, [id(1), self, id(3)]), 1);
      expect(cloudProviderSlotFor(self, [id(1), id(3)]), 1);
    });

    test('past the device limit it fails closed instead of colliding', () {
      final devices = [
        for (var i = 0; i < kCloudProviderSlotLimit + 1; i++) id(i),
      ];
      // The last device would need slot 8, which does not exist: refusing to
      // host beats silently registering as somebody else's provider.
      expect(
        () => cloudProviderSlotFor(devices.last, devices),
        throwsStateError,
      );
      expect(cloudProviderSlotFor(devices.first, devices), 0);
    });
  });

  /// `close` has to be a BARRIER, not a flag.
  ///
  /// The provider closes the old service on an identity switch, and `close`
  /// knew only about registered shares and the sync. A folder listing or a
  /// download already in flight kept its own transient return endpoint,
  /// verified its pieces and wrote them — plus the manifest — into a storage
  /// the app had stopped showing. Only the next `adoptCapability` noticed,
  /// leaving orphan content behind (report22 XV-LIFE1).
  test('a closed cloud service starts no new anonymous client', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'a', createIfMissing: true);
    addTearDown(storage.close);

    final service = CloudCapabilityService(
      storage,
      _Network(),
      sync: _SyncPort(_SyncBackend(), 1),
      now: () => DateTime(2030),
      random: _Random(),
    );

    // Vacuity: a link this service cannot parse must fail for THAT reason
    // while it is open, or the refusal below proves only that the link is
    // bad rather than that the service is closed.
    await expectLater(
      service.fetchFolderListing('not-a-link'),
      throwsA(
        isA<Object>().having(
          (e) => e.toString(),
          'reason',
          isNot(contains('has been closed')),
        ),
      ),
    );

    await service.close();

    await expectLater(
      service.fetchFolderListing('not-a-link'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('has been closed'),
        ),
      ),
      reason: 'a closed service still opened an anonymous return endpoint',
    );
    await expectLater(
      service.download('not-a-link'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('has been closed'),
        ),
      ),
      reason: 'a closed service still fetched and committed pieces',
    );
  });

  test('an EXPIRED bearer link is refused before any network work', () async {
    // Found by break-checking: removing the expiry check failed NOTHING in the
    // suite. A bearer link is the whole authorisation — it names no recipient
    // — so the moment it outlives its window it must stop working, and the
    // refusal has to come before the download does anything observable.
    final backend = _SyncBackend();
    final owner = FakeHvContainer();
    final storage = owner.storage();
    await storage.open(password: 'a', createIfMissing: true);
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final manifest = ContentManifest.fromBytes('expiring.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    final service = CloudCapabilityService(
      storage,
      _Network(),
      sync: _SyncPort(backend, 1),
      now: () => DateTime(2030),
      random: _Random(),
    );
    final share = await service.createShare(
      CloudItem(
        id: 'expiring-item',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );

    // A recipient whose clock is past the window. Its store is empty, so a
    // refusal cannot be confused with "already had the bytes".
    final recipientContainer = FakeHvContainer();
    final recipientStorage = recipientContainer.storage();
    await recipientStorage.open(password: 'b', createIfMissing: true);
    final recipientNetwork = _Network();
    final recipient = CloudCapabilityService(
      recipientStorage,
      recipientNetwork,
      sync: _SyncPort(_SyncBackend(), 2),
      now: () => DateTime(2040),
    );

    await expectLater(
      recipient.download(share.link),
      throwsA(isA<StateError>()),
    );
    expect(
      await recipientStorage.hasFile(manifest.contentId),
      isFalse,
      reason: 'nothing may be committed for a link that no longer authorises',
    );
    expect(
      recipientNetwork.endpoints,
      isEmpty,
      reason: 'and it must be refused before any endpoint is published',
    );
  });

  test(
    'owner devices converge active alias and revoke through device log',
    () async {
      final backend = _SyncBackend();
      final ownerA = FakeHvContainer();
      final storageA = ownerA.storage();
      await storageA.open(password: 'a', createIfMissing: true);
      final bytes = Uint8List.fromList(List.generate(128, (i) => i));
      final manifest = ContentManifest.fromBytes('sync.bin', bytes);
      await storageA.storeFile(manifest.contentId, bytes);
      await storageA.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final networkA = _Network();
      final serviceA = CloudCapabilityService(
        storageA,
        networkA,
        sync: _SyncPort(backend, 1),
        now: () => DateTime(2030),
        random: _Random(),
      );
      final share = await serviceA.createShare(
        CloudItem(
          id: 'sync-item',
          kind: CloudItemKind.file,
          name: manifest.name,
          contentId: manifest.contentId,
          size: bytes.length,
          createdAtMs: 1,
          modifiedAtMs: 1,
          revision: 1,
          deleted: false,
        ),
      );
      expect(backend.rows.single.event.kind, DeviceSyncKind.cloudCapability);
      expect(backend.rows.single.event.toBody(), isNot(contains('nodeId')));

      final ownerB = FakeHvContainer();
      final storageB = ownerB.storage();
      await storageB.open(password: 'b', createIfMissing: true);
      final networkB = _Network();
      final serviceB = CloudCapabilityService(
        storageB,
        networkB,
        sync: _SyncPort(backend, 2),
        now: () => DateTime(2030),
      );
      await serviceB.start();
      expect((await serviceB.listShares()).single.link, share.link);
      expect(networkB.endpoints.single.closed, isFalse);
      expect(networkA.endpoints.single.providerSlot, 0);
      expect(networkB.endpoints.single.providerSlot, 1);
      expect(
        networkB.endpoints.single.servicePublicKey,
        networkA.endpoints.single.servicePublicKey,
      );
      expect(networkB.endpoints.single.appId, networkA.endpoints.single.appId);

      final earlier = NodeId.fromHex('0'.padLeft(64, '0'));
      backend.members[earlier.hex] = earlier;
      backend.changes.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(networkA.endpoints, hasLength(2));
      expect(networkA.endpoints.first.closed, isTrue);
      expect(networkA.endpoints.last.providerSlot, 1);
      expect(networkB.endpoints, hasLength(2));
      expect(networkB.endpoints.first.closed, isTrue);
      expect(networkB.endpoints.last.providerSlot, 2);

      for (var id = 3; id <= 9; id++) {
        final member = NodeId.fromHex(id.toRadixString(16).padLeft(64, '0'));
        backend.members[member.hex] = member;
      }
      final overflowContainer = FakeHvContainer();
      final overflowStorage = overflowContainer.storage();
      await overflowStorage.open(password: 'c', createIfMissing: true);
      final overflowNetwork = _Network();
      final overflowService = CloudCapabilityService(
        overflowStorage,
        overflowNetwork,
        sync: _SyncPort(backend, 9),
        now: () => DateTime(2030),
      );
      await overflowService.start();
      expect((await overflowService.listShares()).single.link, share.link);
      expect(
        overflowNetwork.endpoints,
        isEmpty,
        reason: 'devices outside the fixed eight slots must not publish',
      );
      await overflowService.close();
      await overflowStorage.close();

      expect(await serviceA.revoke(share.shareId), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(await serviceB.listShares(), isEmpty);
      expect(networkB.endpoints.every((endpoint) => endpoint.closed), isTrue);

      await serviceA.close();
      await serviceB.close();
      await storageA.close();
      await storageB.close();
      await backend.changes.close();
    },
  );

  /// The manifest is the only integrity anchor a downloader has: the bytes
  /// arrive from a host it does not trust, and nothing downstream re-checks
  /// them — there is no whole-file hash after the pieces are stored. So a host
  /// that serves the right LENGTH of wrong bytes must be refused per piece, or
  /// the recipient stores attacker content under a legitimate content id.
  test(
    'a host serving bytes that do not match the manifest is refused',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final honest = Uint8List.fromList(
        List.generate(5000, (i) => (i * 17) & 0xff),
      );
      final manifest = ContentManifest.fromBytes(
        'shared.bin',
        honest,
        pieceSize: 4096,
      );
      await storage.storeFile(manifest.contentId, honest, name: manifest.name);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final item = CloudItem(
        id: 'item-tamper',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: honest.length,
        mime: 'application/octet-stream',
        createdAtMs: 1,
        modifiedAtMs: 2,
        revision: 1,
        deleted: false,
      );
      final network = _Network();
      final host = CloudCapabilityService(
        storage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
      );
      final share = await host.createShare(item);

      // Swap the stored bytes for a same-length forgery AFTER the manifest is
      // published, so the host serves content the manifest does not describe.
      final forged = Uint8List.fromList(
        List.generate(5000, (i) => (i * 31) & 0xff),
      );
      await storage.storeFile(manifest.contentId, forged, name: manifest.name);

      final recipientContainer = FakeHvContainer();
      final recipientStorage = recipientContainer.storage();
      await recipientStorage.open(password: 'recipient', createIfMissing: true);
      final recipient = CloudCapabilityService(
        recipientStorage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
      );
      await expectLater(recipient.download(share.link), throwsStateError);
      expect(
        await recipientStorage.loadFile(manifest.contentId),
        isNull,
        reason:
            'nothing may be stored under the content id it does not hash to',
      );
      await recipient.close();
      await recipientStorage.close();
      await host.close();
      await storage.close();
    },
  );

  test(
    'encrypted registry rehosts, serves authorized chunk, and revoke is silent',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final bytes = Uint8List.fromList(
        List.generate(5000, (i) => (i * 17) & 0xff),
      );
      final manifest = ContentManifest.fromBytes(
        'shared.bin',
        bytes,
        pieceSize: 4096,
      );
      await storage.storeFile(manifest.contentId, bytes, name: manifest.name);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final item = CloudItem(
        id: 'item-1',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        mime: 'application/octet-stream',
        createdAtMs: 1,
        modifiedAtMs: 2,
        revision: 1,
        deleted: false,
      );
      final network = _Network();
      final first = CloudCapabilityService(
        storage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
      );
      final share = await first.createShare(item);
      final capability = await CloudCapabilityCodec.parse(share.link);
      expect(share.link, isNot(contains('nodeId')));
      expect(network.endpoints, hasLength(1));

      final returnService = Uint8List.fromList(List.filled(32, 7));
      final returnApp = Uint8List.fromList(List.filled(32, 8));
      network.endpoints.last.controller.add(
        _request(
          capability,
          returnService: returnService,
          returnApp: returnApp,
        ),
      );
      await _settle();
      expect(network.sent, hasLength(1));
      expect(network.endpoints.first.sentCount, 1);
      final response = network.sent.single;
      expect(utf8.decode(response.sublist(0, 4)), 'XCP1');
      final sealedLength = ByteData.sublistView(
        response,
      ).getUint16(60, Endian.big);
      final clear = await CloudCapabilityCodec.openChunk(
        capability: capability,
        pieceIndex: 0,
        chunkIndex: 0,
        sealed: Uint8List.fromList(response.sublist(62, 62 + sealedLength)),
      );
      expect(
        clear,
        Uint8List.sublistView(bytes, 0, CloudCapabilityCodec.publicChunkBytes),
      );

      final recipientContainer = FakeHvContainer();
      final recipientStorage = recipientContainer.storage();
      await recipientStorage.open(password: 'recipient', createIfMissing: true);
      final recipient = CloudCapabilityService(
        recipientStorage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
      );
      final downloaded = await recipient.download(share.link);
      expect(downloaded.manifest.contentId, manifest.contentId);
      expect(await recipientStorage.loadFile(manifest.contentId), bytes);
      expect(
        network.endpoints[1].sentCount,
        greaterThan(0),
        reason: 'the transient return endpoint must own every request source',
      );
      await recipient.close();
      await recipientStorage.close();

      await first.close();
      final second = CloudCapabilityService(
        storage,
        network,
        now: () => DateTime(2030),
      );
      await second.start();
      expect((await second.listShares()).single.link, share.link);
      expect(network.endpoints, hasLength(3));

      final before = network.sent.length;
      expect(await second.revoke(share.shareId), isTrue);
      expect(network.endpoints.last.closed, isTrue);
      expect(network.sent, hasLength(before));
      expect(await second.listShares(), isEmpty);
      expect(
        jsonDecode(
          utf8.decode(
            (await storage.loadFile('cloud.capabilities.registry.v2'))!,
          ),
        ),
        isEmpty,
      );

      await second.close();
      await storage.close();
    },
  );

  test(
    'revoke does not wait for descriptor withdrawal or reuse its slot',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final network = _Network();
      final closeGate = Completer<void>();
      network.nextCloseGate = closeGate;
      final service = CloudCapabilityService(
        storage,
        network,
        random: _Random(),
      );

      Future<CloudPublicShare> create(String id, int salt) async {
        final bytes = Uint8List.fromList(List.generate(32, (i) => i + salt));
        final manifest = ContentManifest.fromBytes('$id.bin', bytes);
        await storage.storeFile(manifest.contentId, bytes);
        await storage.storeFile(
          'mf:${manifest.contentId}',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        return service.createShare(
          CloudItem(
            id: id,
            kind: CloudItemKind.file,
            name: manifest.name,
            contentId: manifest.contentId,
            size: bytes.length,
            createdAtMs: salt,
            modifiedAtMs: salt,
            revision: 1,
            deleted: false,
          ),
        );
      }

      final first = await create('first', 1);
      expect(await service.revoke(first.shareId), isTrue);
      expect(closeGate.isCompleted, isFalse);
      await create('second', 2);
      expect(network.endpoints.map((endpoint) => endpoint.endpointId), [
        40,
        41,
      ]);

      closeGate.complete();
      await service.close();
      await storage.close();
    },
  );

  test(
    'all six advertised active shares persist beyond settings capacity',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final network = _Network();
      final service = CloudCapabilityService(
        storage,
        network,
        random: _Random(),
      );

      for (
        var index = 0;
        index < CloudCapabilityService.maxActiveShares;
        index++
      ) {
        final bytes = Uint8List.fromList(
          List.generate(64 + index, (offset) => index * 17 + offset),
        );
        final manifest = ContentManifest.fromBytes('six-$index.bin', bytes);
        await storage.storeFile(manifest.contentId, bytes);
        await storage.storeFile(
          'mf:${manifest.contentId}',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        await service.createShare(
          CloudItem(
            id: 'six-$index',
            kind: CloudItemKind.file,
            name: manifest.name,
            contentId: manifest.contentId,
            size: bytes.length,
            createdAtMs: index,
            modifiedAtMs: index,
            revision: 1,
            deleted: false,
          ),
        );
      }
      expect(await service.listShares(), hasLength(6));
      expect(network.endpoints, hasLength(6));

      await service.close();
      final reopened = CloudCapabilityService(storage, network);
      await reopened.start();
      expect(await reopened.listShares(), hasLength(6));
      expect(
        network.endpoints.where((endpoint) => !endpoint.closed),
        hasLength(6),
      );

      await reopened.close();
      await storage.close();
    },
  );

  test('malformed and wrong-MAC probes are dropped without response', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final bytes = Uint8List.fromList(List.generate(32, (i) => i));
    final manifest = ContentManifest.fromBytes('small.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    final network = _Network();
    final service = CloudCapabilityService(storage, network, random: _Random());
    final share = await service.createShare(
      CloudItem(
        id: 'item-2',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    final capability = await CloudCapabilityCodec.parse(share.link);
    final secondBytes = Uint8List.fromList(List.generate(33, (i) => i + 1));
    final secondManifest = ContentManifest.fromBytes('second.bin', secondBytes);
    await storage.storeFile(secondManifest.contentId, secondBytes);
    await storage.storeFile(
      'mf:${secondManifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(secondManifest.toJson()))),
    );
    await service.createShare(
      CloudItem(
        id: 'item-3',
        kind: CloudItemKind.file,
        name: secondManifest.name,
        contentId: secondManifest.contentId,
        size: secondBytes.length,
        createdAtMs: 2,
        modifiedAtMs: 2,
        revision: 1,
        deleted: false,
      ),
    );
    expect(network.endpoints.map((endpoint) => endpoint.endpointId), [40, 41]);
    final endpoint = network.endpoints.first;
    endpoint.controller.add(Uint8List.fromList([1, 2, 3]));
    final forged = _request(
      capability,
      returnService: Uint8List.fromList(List.filled(32, 1)),
      returnApp: Uint8List.fromList(List.filled(32, 2)),
    )..[157] ^= 1;
    endpoint.controller.add(forged);
    await _settle();
    expect(network.sent, isEmpty);
    await service.close();
    await storage.close();
  });

  test('public directory revokes a pruned folder durably', () async {
    final network = _Network();
    final box = FakeHvContainer();
    final storage = box.storage();
    await storage.open(password: 'o', createIfMissing: true);
    addTearDown(storage.close);
    var now = DateTime(2030);
    CloudCapabilityService open() {
      final service = CloudCapabilityService(storage, network, now: () => now);
      addTearDown(service.close);
      return service;
    }

    final first = open();
    final share = await first.createFolderShare(
      folderId: 'expired-directory',
      folderName: 'Fixture',
      entries: [],
      lifetime: const Duration(minutes: 1),
    );
    final registry = await storage.loadFile(
      'cloud.folder.capabilities.registry.v1',
    );
    expect(registry, isNotNull);
    await first.close();
    now = now.add(const Duration(minutes: 2));
    final second = open();
    await second.start();
    expect(second.listFolderShares(), isEmpty);
    expect(await second.revokeFolderShare(share.shareId), isFalse);
    expect(await second.revokePublishedFolderShare(share.shareId), isTrue);
    await second.close();

    // A clock correction and a stale registry do not resurrect the share.
    now = DateTime(2030);
    await storage.storeFile('cloud.folder.capabilities.registry.v1', registry!);
    final third = open();
    await third.start();
    expect(third.listFolderShares(), isEmpty);
    expect(await third.revokeFolderShare(share.shareId), isTrue);
  });

  test('a revoked folder share stays revoked across a restart', () async {
    // The registry says what was last written; the event log says what was
    // revoked. The folder path used to tear the share out of memory and
    // save the registry AFTER — so a registry write that failed left the
    // row on disk with nothing recording the withdrawal, and the next
    // launch re-hosted the bearer link for the rest of its seven-day life
    // (report22 XV-CAP-REVOKE). A full container is enough to trigger it.
    final network = _Network();
    final box = FakeHvContainer();
    final storage = box.storage();
    await storage.open(password: 'o', createIfMissing: true);
    final bytes = Uint8List.fromList(List.generate(300, (i) => i & 0xff));
    final manifest = ContentManifest.fromBytes(
      'doc.bin',
      bytes,
      pieceSize: 256,
    );
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );

    final owner = CloudCapabilityService(
      storage,
      network,
      now: () => DateTime(2030),
    );
    await owner.start();
    final share = await owner.createFolderShare(
      folderId: 'folder-revoked',
      folderName: 'Folder',
      entries: [
        CloudFolderListingEntry.file(name: 'doc.bin', manifest: manifest),
      ],
    );
    expect(owner.listFolderShares(), hasLength(1), reason: 'premise');
    // What the registry holds while the share is still active. The failure
    // being modelled is the revoke's registry write not landing, so this is
    // what is on disk when the app comes back.
    final activeRegistry = await storage.loadFile(
      'cloud.folder.capabilities.registry.v1',
    );
    expect(activeRegistry, isNotNull, reason: 'premise: a row was written');

    expect(await owner.revokeFolderShare(share.shareId), isTrue);
    await owner.close();

    // The revoke's registry write is undone — a full container, a crash
    // between the two writes. The tombstone in the event log is the only
    // thing left saying this share was withdrawn.
    await storage.storeFile(
      'cloud.folder.capabilities.registry.v1',
      activeRegistry!,
    );

    final second = CloudCapabilityService(
      storage,
      network,
      now: () => DateTime(2030),
    );
    await second.start();
    expect(
      second.listFolderShares(),
      isEmpty,
      reason:
          'a revoked folder share was hosted again after a restart, so '
          'the bearer link the person withdrew is serving',
    );
    await second.close();
    await storage.close();
  });

  test(
    'folder share hosts, serves a listing+file, then revokes silently',
    () async {
      // Owner and downloader share one network so anonymous datagrams route.
      final network = _Network();
      final ownerBox = FakeHvContainer();
      final ownerStorage = ownerBox.storage();
      await ownerStorage.open(password: 'o', createIfMissing: true);
      final entries = <CloudFolderListingEntry>[];
      final plaintext = <String, Uint8List>{};
      for (var i = 0; i < 2; i++) {
        final bytes = Uint8List.fromList(
          List.generate(500 + i * 120, (j) => (j * (i + 5)) & 0xff),
        );
        final manifest = ContentManifest.fromBytes(
          'doc$i.bin',
          bytes,
          pieceSize: 256,
        );
        await ownerStorage.storeFile(manifest.contentId, bytes);
        await ownerStorage.storeFile(
          'mf:${manifest.contentId}',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        plaintext[manifest.contentId] = bytes;
        entries.add(
          CloudFolderListingEntry.file(name: 'doc$i.bin', manifest: manifest),
        );
      }
      final owner = CloudCapabilityService(
        ownerStorage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
        folderClientTimeout: const Duration(milliseconds: 400),
      );
      final share = await owner.createFolderShare(
        folderId: 'folder-1',
        folderName: 'Проекты',
        entries: [
          entries.first,
          CloudFolderListingEntry.folder(
            name: 'вложенная',
            entries: [entries[1]],
          ),
        ],
      );
      expect(share.link, startsWith('xveil://cloud/v1#'));
      expect(owner.listFolderShares().single.folderId, 'folder-1');

      final downloaderBox = FakeHvContainer();
      final downloaderStorage = downloaderBox.storage();
      await downloaderStorage.open(password: 'd', createIfMissing: true);
      final downloader = CloudCapabilityService(
        downloaderStorage,
        network,
        now: () => DateTime(2030),
        random: _Random()..value = 99,
        folderClientTimeout: const Duration(milliseconds: 400),
      );

      final listing = await downloader.fetchFolderListing(share.link);
      expect(listing.name, 'Проекты');
      // One top-level file + the subfolder node + its one nested file.
      expect(listing.totalEntries, 3);
      final nested = listing.entries
          .firstWhere((e) => e.isFolder)
          .entries!
          .single;

      final capability = await downloader.downloadFolderFile(
        share.link,
        nested,
      );
      expect(
        await downloaderStorage.hasFile(capability.manifest.contentId),
        isTrue,
      );
      final fetched = await downloaderStorage.loadFile(
        capability.manifest.contentId,
      );
      expect(fetched, plaintext[capability.manifest.contentId]);

      // Revoke: the endpoint stops accepting, so a new open goes silent.
      expect(await owner.revokeFolderShare(share.shareId), isTrue);
      expect(owner.listFolderShares(), isEmpty);
      await _settle();
      await expectLater(
        downloader.fetchFolderListing(share.link),
        throwsA(anything),
      );

      await downloader.close();
      await owner.close();
      await ownerStorage.close();
      await downloaderStorage.close();
    },
  );

  test(
    'a removed file stops downloading after the share is refreshed',
    () async {
      final network = _Network();
      final ownerBox = FakeHvContainer();
      final ownerStorage = ownerBox.storage();
      await ownerStorage.open(password: 'o', createIfMissing: true);
      final entries = <CloudFolderListingEntry>[];
      for (var i = 0; i < 2; i++) {
        final bytes = Uint8List.fromList(
          List.generate(400 + i * 90, (j) => (j * (i + 2)) & 0xff),
        );
        final manifest = ContentManifest.fromBytes(
          'r$i.bin',
          bytes,
          pieceSize: 256,
        );
        await ownerStorage.storeFile(manifest.contentId, bytes);
        await ownerStorage.storeFile(
          'mf:${manifest.contentId}',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        entries.add(
          CloudFolderListingEntry.file(name: 'r$i.bin', manifest: manifest),
        );
      }
      final owner = CloudCapabilityService(
        ownerStorage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
        folderClientTimeout: const Duration(milliseconds: 400),
      );
      final share = await owner.createFolderShare(
        folderId: 'folder-2',
        folderName: 'Refresh',
        entries: entries,
      );
      final downloaderBox = FakeHvContainer();
      final downloaderStorage = downloaderBox.storage();
      await downloaderStorage.open(password: 'd', createIfMissing: true);
      final downloader = CloudCapabilityService(
        downloaderStorage,
        network,
        now: () => DateTime(2030),
        random: _Random()..value = 7,
        folderClientTimeout: const Duration(milliseconds: 400),
      );

      // Republish with only the first file (revision bumped to 2).
      expect(
        await owner.refreshFolderShare(
          share.shareId,
          folderName: 'Refresh',
          entries: [entries.first],
        ),
        isTrue,
      );
      expect(owner.listFolderShares().single.listingRevision, 2);
      final listing = await downloader.fetchFolderListing(share.link);
      expect(listing.revision, 2);
      expect(listing.totalEntries, 1);

      // The removed file is gone from the listing and no longer served.
      await expectLater(
        downloader.downloadFolderFile(share.link, entries[1]),
        throwsA(anything),
      );
      // The retained file still downloads.
      final capability = await downloader.downloadFolderFile(
        share.link,
        entries.first,
      );
      expect(
        await downloaderStorage.hasFile(capability.manifest.contentId),
        isTrue,
      );

      await downloader.close();
      await owner.close();
      await ownerStorage.close();
      await downloaderStorage.close();
    },
  );

  group('an unsealable listing (audit XV-18)', () {
    // Structurally impeccable — exactly the 512-entry cap, every name inside
    // its own limit — and far past the 256 KiB ceiling, which lives on the
    // CIPHERTEXT and so is invisible to every check that runs before the seal.
    List<CloudFolderListingEntry> bloated(ContentManifest manifest) => [
      for (var i = 0; i < CloudFolderListing.maxTotalEntries; i++)
        CloudFolderListingEntry.file(
          name: '${'w' * 500}$i',
          manifest: manifest,
        ),
    ];

    Future<
      ({
        _Network network,
        FakeHvContainer box,
        HiddenVolumeStorage storage,
        CloudCapabilityService owner,
        CloudFolderShareInfo share,
        ContentManifest manifest,
        CloudFolderListingEntry entry,
      })
    >
    ownerWithShare() async {
      final network = _Network();
      final box = FakeHvContainer();
      final storage = box.storage();
      await storage.open(password: 'o', createIfMissing: true);
      final bytes = Uint8List.fromList(
        List.generate(420, (j) => (j * 7) & 0xff),
      );
      final manifest = ContentManifest.fromBytes(
        'keep.bin',
        bytes,
        pieceSize: 256,
      );
      await storage.storeFile(manifest.contentId, bytes);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final entry = CloudFolderListingEntry.file(
        name: 'keep.bin',
        manifest: manifest,
      );
      final owner = CloudCapabilityService(
        storage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
        folderClientTimeout: const Duration(milliseconds: 400),
      );
      final share = await owner.createFolderShare(
        folderId: 'folder-xv18',
        folderName: 'Bloat',
        entries: [entry],
      );
      return (
        network: network,
        box: box,
        storage: storage,
        owner: owner,
        share: share,
        manifest: manifest,
        entry: entry,
      );
    }

    test('the sealed size is checked BEFORE the row is written, and the share '
        'goes on serving the listing it already had', () async {
      final f = await ownerWithShare();
      final downloaderBox = FakeHvContainer();
      final downloaderStorage = downloaderBox.storage();
      await downloaderStorage.open(password: 'd', createIfMissing: true);
      final downloader = CloudCapabilityService(
        downloaderStorage,
        f.network,
        now: () => DateTime(2030),
        random: _Random()..value = 21,
        folderClientTimeout: const Duration(milliseconds: 400),
      );
      expect((await downloader.fetchFolderListing(f.share.link)).revision, 1);

      await expectLater(
        f.owner.refreshFolderShare(
          f.share.shareId,
          folderName: 'Bloat',
          entries: bloated(f.manifest),
        ),
        throwsA(anything),
      );

      // The durable row must not have moved: it used to name revision 2 and a
      // listing whose bytes could never exist, which is what no restart could
      // undo.
      expect(
        f.owner.listFolderShares().single.listingRevision,
        1,
        reason: 'the refused revision was written down anyway',
      );
      // …and the live share must still answer. The refusal used to leave a
      // rejected future in the serving gate, so the host stopped answering the
      // OLD listing too — a share that had been working went silent over a
      // listing it never accepted.
      final still = await downloader.fetchFolderListing(f.share.link);
      expect(still.revision, 1);
      expect(still.totalEntries, 1);

      // And an ordinary republish still works afterwards.
      expect(
        await f.owner.refreshFolderShare(
          f.share.shareId,
          folderName: 'Bloat',
          entries: [f.entry],
        ),
        isTrue,
      );
      expect((await downloader.fetchFolderListing(f.share.link)).revision, 2);

      await downloader.close();
      await f.owner.close();
      await f.storage.close();
      await downloaderStorage.close();
    });

    test('a share left with a stored listing that cannot be sealed is hosted '
        'silent and can be republished', () async {
      final f = await ownerWithShare();
      await f.owner.close();

      // What the old write-then-seal order left on disk. Nothing produces this
      // any more, but a store that already holds it must not be a share that
      // is dead forever: it used to fail to host, which ALSO made
      // refreshFolderShare answer "unknown share" for the rest of time.
      const registryFile = 'cloud.folder.capabilities.registry.v1';
      final rows =
          jsonDecode(utf8.decode((await f.storage.loadFile(registryFile))!))
              as List;
      final row = Map<String, dynamic>.from(rows.single as Map);
      row['lrev'] = 2;
      row['listing'] = CloudFolderListing(
        name: 'Bloat',
        revision: 2,
        entries: bloated(f.manifest),
      ).toJson();
      await f.storage.storeFile(
        registryFile,
        Uint8List.fromList(utf8.encode(jsonEncode([row]))),
        name: 'cloud-capability-metadata',
      );

      final reopened = CloudCapabilityService(
        f.storage,
        f.network,
        now: () => DateTime(2030),
        random: _Random()..value = 33,
        folderClientTimeout: const Duration(milliseconds: 400),
      );
      final downloaderBox = FakeHvContainer();
      final downloaderStorage = downloaderBox.storage();
      await downloaderStorage.open(password: 'd', createIfMissing: true);
      final downloader = CloudCapabilityService(
        downloaderStorage,
        f.network,
        now: () => DateTime(2030),
        random: _Random()..value = 34,
        folderClientTimeout: const Duration(milliseconds: 400),
      );

      await reopened.start();
      expect((await reopened.listFolderSharesSettled()).single.hostingState,
          CloudShareHostingState.needsRefresh);

      expect(
        await reopened.refreshFolderShare(
          f.share.shareId,
          folderName: 'Bloat',
          entries: [f.entry],
        ),
        isTrue,
        reason: 'the share was unrepairable: registered, but never hosted',
      );
      expect((await reopened.listFolderSharesSettled()).single.hostingState,
          CloudShareHostingState.ready);
      final listing = await downloader.fetchFolderListing(f.share.link);
      expect(listing.revision, 3);
      expect(listing.totalEntries, 1);

      await downloader.close();
      await reopened.close();
      await f.storage.close();
      await downloaderStorage.close();
    });
  });

  /// A close that lands while `start` is re-hosting must not leave a live
  /// endpoint behind.
  ///
  /// `close` sweeps the hosted-share maps exactly once and then sets the flag.
  /// Every registration happens after awaits — a provider slot, an onion
  /// registration — so a `start` already inside `network.host` came back and
  /// wrote its host into a map nobody will read again: a registration that goes
  /// on answering, holds its provider slot, and has no reconcile left to notice
  /// it, because the service is closed.
  ///
  /// The assertion is on the ENDPOINT rather than on the service's maps: the
  /// map is private and, more to the point, an orphan is only harmful because
  /// it stays live on the network.
  test('closing while start re-hosts leaves no endpoint open', () async {
    final backend = _SyncBackend();
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'a', createIfMissing: true);
    final bytes = Uint8List.fromList(List.generate(64, (i) => i * 3));
    final manifest = ContentManifest.fromBytes('orphan.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );

    // A share persisted by one run of the app is what the next run re-hosts.
    final first = CloudCapabilityService(
      storage,
      _Network(),
      sync: _SyncPort(backend, 1),
      now: () => DateTime(2030),
      random: _Random(),
    );
    expect(
      await first.createShare(
        CloudItem(
          id: 'orphan-item',
          kind: CloudItemKind.file,
          name: manifest.name,
          contentId: manifest.contentId,
          size: bytes.length,
          createdAtMs: 1,
          modifiedAtMs: 1,
          revision: 1,
          deleted: false,
        ),
      ),
      isNotNull,
    );
    await first.close();

    final net = _Network();
    final second = CloudCapabilityService(
      storage,
      net,
      sync: _SyncPort(backend, 2),
      now: () => DateTime(2030),
      random: _Random(),
    );
    net.hostGate = Completer<void>();
    net.enteredHost = Completer<void>();
    final starting = second.start();
    await net.enteredHost!.future.timeout(const Duration(seconds: 5));

    // Inside `network.host`, with the row already read and the host about to
    // be registered.
    await second.close();
    net.hostGate!.complete();
    net.hostGate = null;
    await starting.catchError((_) {});

    expect(
      net.endpoints,
      isNotEmpty,
      reason:
          'no re-host was attempted, so this proves nothing — the persisted '
          'share stopped being re-hosted on start and the test needs fixing',
    );
    expect(
      net.endpoints.where((endpoint) => !endpoint.closed),
      isEmpty,
      reason:
          'start finished after close and left a live onion registration: it '
          'keeps answering, keeps its provider slot, and nothing will ever '
          'close it because the service it belongs to is gone',
    );
    await storage.close();
  });

  /// A revoke the person is told succeeded must not come back.
  ///
  group('saved share hosting availability', () {
    for (final folder in [false, true]) {
      test(
        'lost stream is pending and recovers without delaying lookup, folder=$folder',
        () async {
          errorJournal.clear();
          addTearDown(errorJournal.clear);
          var wall = DateTime(2030);
          var elapsed = Duration.zero;
          final f = await _publicDownloadFixture(
            folder,
            ownerNow: () => wall,
            ownerElapsed: () => elapsed,
            lifetime: const Duration(hours: 24),
          );
          Future<CloudShareHostingState> state() async => folder
              ? (await f.owner.listFolderSharesSettled()).single.hostingState
              : (await f.owner.listShares()).single.hostingState;
          expect(await state(), CloudShareHostingState.ready);
          // Recover the ordinary host endpoint halfway through a grant even
          // when the local calendar has been corrected backwards.
          elapsed = const Duration(hours: 12);
          wall = wall.subtract(const Duration(days: 3650));
          final old = f.network.endpoints.single;
          final entered = Completer<void>(), release = Completer<void>();
          f.network.hostGate = release;
          f.network.enteredHost = entered;
          if (folder) {
            await old.controller.close();
          } else {
            old.controller.addError(StateError('fixture stream interrupted'));
          }
          try {
            await pumpEventQueue();
            expect(await state(), CloudShareHostingState.pending);
            expect(old.closed, isTrue);
            expect(
              errorJournal.entries.any(
                (e) =>
                    e.kind ==
                    (folder
                        ? 'cloud-folder-host-stream'
                        : 'cloud-file-host-stream'),
              ),
              isTrue,
            );
            // The retry is now inside its network wait. A normal metadata
            // lookup must not wait for it or initiate another registration.
            await entered.future.timeout(const Duration(seconds: 3));
            expect(
              await state().timeout(const Duration(milliseconds: 300)),
              CloudShareHostingState.pending,
            );
            expect(release.isCompleted, isFalse);
            expect(f.network.endpoints, hasLength(1));
          } finally {
            f.network.hostGate = null;
            release.complete();
          }
          var recovered = CloudShareHostingState.pending;
          for (
            var i = 0;
            i < 100 && recovered != CloudShareHostingState.ready;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            recovered = await state();
          }
          expect(recovered, CloudShareHostingState.ready);
          expect(f.network.endpoints.where((e) => !e.closed), hasLength(1));
          final link = folder
              ? (await f.owner.listFolderSharesSettled()).single.link
              : (await f.owner.listShares()).single.link;
          expect(link, f.link);
          elapsed = const Duration(hours: 24);
          expect(await state(), CloudShareHostingState.expired,
              reason: 'endpoint replacement cannot restart the grant lifetime');
        },
      );
    }

    test(
      'local rehost cannot reinstall a share withdrawn while registration waits',
      () async {
        final f = await _publicDownloadFixture(true);
        final endpoint = f.network.endpoints.single;
        final entered = Completer<void>(), release = Completer<void>();
        f.network.hostGate = release;
        f.network.enteredHost = entered;
        await endpoint.controller.close();
        try {
          await entered.future.timeout(const Duration(seconds: 3));
          expect(
            await f.owner
                .revokeFolderShare(f.shareId)
                .timeout(const Duration(milliseconds: 300)),
            isTrue,
          );
          expect(await f.owner.listFolderSharesSettled(), isEmpty);
          expect(release.isCompleted, isFalse);
        } finally {
          f.network.hostGate = null;
          release.complete();
        }
        for (var i = 0; i < 100 && f.network.endpoints.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        for (
          var i = 0;
          i < 100 && f.network.endpoints.any((e) => !e.closed);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(f.network.endpoints, hasLength(2));
        expect(f.network.endpoints.every((e) => e.closed), isTrue);
        expect(await f.owner.listFolderSharesSettled(), isEmpty);
      },
    );

    test(
      'background sync commits rows before waiting for registration',
      () async {
        final source = await _publicDownloadFixture(false);
        final event = (await source.owner.archivableCloudEvents()).single;
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'target', createIfMissing: true);
        addTearDown(storage.close);
        final backend = _SyncBackend();
        addTearDown(backend.changes.close);
        final network = _Network();
        final service = CloudCapabilityService(
          storage,
          network,
          sync: _SyncPort(backend, 2),
          now: () => DateTime(2030),
        );
        addTearDown(service.close);
        await service.start();

        final entered = Completer<void>(), release = Completer<void>();
        network.hostGate = release;
        network.enteredHost = entered;
        backend.rows.add((
          event: event,
          author: NodeId.fromHex('1'.padLeft(64, '0')),
        ));
        backend.changes.add(null);
        try {
          await entered.future.timeout(const Duration(seconds: 3));
          final share = (await service.listShares().timeout(
            const Duration(milliseconds: 300),
          )).single;
          expect(share.link, source.link);
          expect(share.historyRecorded, isTrue);
          expect(share.hostingState, CloudShareHostingState.pending);
          expect(
            await service
                .revoke(share.shareId)
                .timeout(const Duration(milliseconds: 300)),
            isTrue,
          );
          expect(await service.listShares(), isEmpty);
          expect(release.isCompleted, isFalse);
        } finally {
          network.hostGate = null;
          release.complete();
        }
        for (
          var i = 0;
          i < 100 &&
              (network.endpoints.isEmpty ||
                  network.endpoints.any((e) => !e.closed));
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(network.endpoints, hasLength(1));
        expect(network.endpoints.single.closed, isTrue);
        expect(await service.listShares(), isEmpty);
      },
    );

    test(
      'saved shares distinguish elapsed lifetime from pending hosting',
      () async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'fixture', createIfMissing: true);
        addTearDown(storage.close);
        final originalWall = DateTime(2030);
        var now = originalWall;
        var elapsed = Duration.zero;
        final service = CloudCapabilityService(
          storage,
          _Network(),
          now: () => now,
          elapsed: () => elapsed,
          random: _Random(),
        );
        addTearDown(service.close);
        final bytes = Uint8List.fromList([1, 2, 3]);
        final manifest = ContentManifest.fromBytes('fixture.bin', bytes);
        await storage.storeFile(manifest.contentId, bytes);
        await storage.storeFile(
          'mf:${manifest.contentId}',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        final file = await service.createShare(
          CloudItem(
            id: 'fixture',
            kind: CloudItemKind.file,
            name: manifest.name,
            contentId: manifest.contentId,
            size: bytes.length,
            createdAtMs: 1,
            modifiedAtMs: 1,
            revision: 1,
            deleted: false,
          ),
          lifetime: const Duration(seconds: 1),
        );
        final folder = await service.createFolderShare(
          folderId: 'fixture-folder',
          folderName: 'Fixture',
          entries: [],
          lifetime: const Duration(seconds: 1),
        );
        expect(file.hostingState, CloudShareHostingState.ready);
        expect(folder.hostingState, CloudShareHostingState.ready);
        // The existing calendar-expiry gate still applies, even before the
        // additional elapsed bound. Correcting the calendar within the same
        // genuine elapsed lifetime restores normal availability.
        elapsed = const Duration(milliseconds: 500);
        now = originalWall.add(const Duration(days: 3650));
        expect(
          (await service.listShares()).single.hostingState,
          CloudShareHostingState.expired,
        );
        expect(
          (await service.listFolderSharesSettled()).single.hostingState,
          CloudShareHostingState.expired,
        );
        now = originalWall;
        expect((await service.listShares()).single.hostingState,
            CloudShareHostingState.ready);
        expect((await service.listFolderSharesSettled()).single.hostingState,
            CloudShareHostingState.ready);
        now = originalWall.subtract(const Duration(days: 3650));
        elapsed = const Duration(seconds: 1);
        final heldFile = (await service.listShares()).single;
        final heldFolder = (await service.listFolderSharesSettled()).single;
        expect(heldFile.hostingState, CloudShareHostingState.expired);
        expect(heldFolder.hostingState, CloudShareHostingState.expired);
        expect(heldFile.expiresAtMs, file.expiresAtMs);
        expect(heldFolder.expiresAtMs, folder.expiresAtMs);
      },
    );
  });

  test(
    'same boot preserves file and folder duration across service restart',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'fixture', createIfMissing: true);
      addTearDown(storage.close);
      final base = DateTime.utc(2030);
      var wall = base;
      var uptime = const Duration(hours: 100);
      var elapsed = Duration.zero;
      final marker = 'a' * 64;
      CloudCapabilityService make(_Network net) => CloudCapabilityService(
        storage,
        net,
        now: () => wall,
        elapsed: () => elapsed,
        bootClock: () async => BootSessionClock(marker, () => uptime),
        random: _Random(),
      );

      final bytes = Uint8List.fromList([1, 2, 3]);
      final manifest = ContentManifest.fromBytes('fixture.bin', bytes);
      await storage.storeFile(manifest.contentId, bytes);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );

      final first = make(_Network());
      addTearDown(first.close);
      final file = await first.createShare(
        CloudItem(
          id: 'fixture',
          kind: CloudItemKind.file,
          name: manifest.name,
          contentId: manifest.contentId,
          size: bytes.length,
          createdAtMs: 1,
          modifiedAtMs: 1,
          revision: 1,
          deleted: false,
        ),
        lifetime: const Duration(hours: 24),
      );
      final folder = await first.createFolderShare(
        folderId: 'fixture-folder',
        folderName: 'Fixture',
        entries: [],
        lifetime: const Duration(hours: 24),
      );
      final witnessBytes = await storage.loadFile(
        'local.cloud.host-deadlines.v1',
      );
      final witnesses = jsonDecode(utf8.decode(witnessBytes!)) as Map;
      expect(witnesses.keys, unorderedEquals([file.shareId, folder.shareId]));
      expect(
        await first.directoryFolderLifetime(folder.shareId, folder.link),
        HostedFolderLifetime.live,
      );
      expect(
        await first.directoryFolderLifetime(folder.shareId, file.link),
        HostedFolderLifetime.unknown,
      );
      await first.close();

      // A new service on the same boot sees the original elapsed duration.
      uptime += const Duration(hours: 12);
      elapsed = Duration.zero;
      wall = base.add(const Duration(days: 3650));
      final net = _Network();
      final second = make(net);
      addTearDown(second.close);
      await second.start();
      expect(
        net.endpoints,
        isEmpty,
        reason: 'calendar admission remains mandatory',
      );
      expect((await second.listShares()).single.link, file.link);
      expect((await second.listFolderSharesSettled()).single.link, folder.link);
      expect(
        (await second.listShares()).single.hostingState,
        CloudShareHostingState.expired,
      );

      expect(
        await second.directoryFolderLifetime(folder.shareId, folder.link),
        HostedFolderLifetime.calendarRefused,
      );

      // Correcting the local calendar recovers the retained metadata without
      // minting a new grant or changing its authenticated date.
      wall = base.add(const Duration(hours: 12));
      await second.listShares();
      for (var i = 0; i < 200; i++) {
        if ((await second.listShares()).single.hostingState ==
                CloudShareHostingState.ready &&
            (await second.listFolderSharesSettled()).single.hostingState ==
                CloudShareHostingState.ready) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        (await second.listShares()).single.hostingState,
        CloudShareHostingState.ready,
      );
      expect(
        (await second.listFolderSharesSettled()).single.hostingState,
        CloudShareHostingState.ready,
      );
      expect(
        await second.directoryFolderLifetime(folder.shareId, folder.link),
        HostedFolderLifetime.live,
      );
      await second.close();

      // The exact original elapsed deadline is still observed on a later
      // service lifetime; it cannot be renewed by opening xVeil again.
      uptime += const Duration(hours: 12);
      elapsed = Duration.zero;
      wall = base;
      final lastNetwork = _Network();
      final third = make(lastNetwork);
      addTearDown(third.close);
      await third.start();
      expect(lastNetwork.endpoints, isEmpty);
      expect(
        await third.directoryFolderLifetime(folder.shareId, folder.link),
        HostedFolderLifetime.ended,
      );
      expect(
        (await third.listShares()).single.hostingState,
        CloudShareHostingState.expired,
      );
      expect(
        (await third.listFolderSharesSettled()).single.hostingState,
        CloudShareHostingState.expired,
      );
    },
  );

  group('staged cloud share creation', () {
    const fileRegistry = 'cloud.capabilities.registry.v2';
    const folderRegistry = 'cloud.folder.capabilities.registry.v1';

    Future<
      ({
        _DownloadWriteFails storage,
        _Network network,
        CloudCapabilityService service,
        Future<String> Function() create,
        Future<List<String>> Function() links,
      })
    >
    fixture(bool folder) async {
      final storage = _DownloadWriteFails(FakeHvContainer().passwordOpener);
      await storage.open(password: 'fixture', createIfMissing: true);
      addTearDown(storage.close);
      final network = _Network();
      final service = CloudCapabilityService(
        storage,
        network,
        now: () => DateTime(2030),
        random: _Random(),
      );
      addTearDown(service.close);
      await service.start();
      final data = Uint8List.fromList([1, 2, 3]);
      final manifest = ContentManifest.fromBytes('fixture.txt', data);
      await storage.storeFile(manifest.contentId, data);
      await storage.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      final item = CloudItem(
        id: 'fixture',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: data.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      Future<String> create() async => folder
          ? (await service.createFolderShare(
              folderId: 'fixture-folder',
              folderName: 'Fixture',
              entries: [
                CloudFolderListingEntry.file(
                  name: manifest.name,
                  manifest: manifest,
                ),
              ],
            )).link
          : (await service.createShare(item)).link;
      Future<List<String>> links() async => folder
          ? [
              for (final share in await service.listFolderSharesSettled())
                share.link,
            ]
          : [for (final share in await service.listShares()) share.link];
      return (
        storage: storage,
        network: network,
        service: service,
        create: create,
        links: links,
      );
    }

    for (final folder in [false, true]) {
      final registry = folder ? folderRegistry : fileRegistry;

      test(
        'pending/refused creation is not visible or listening, folder=$folder',
        () async {
          final f = await fixture(folder);
          final before = await f.storage.loadFile(registry);
          final entered = Completer<void>(), release = Completer<void>();
          f.storage.rejectedFile = registry;
          f.storage.beforeWrite = (id) async {
            if (id == registry && !entered.isCompleted) {
              entered.complete();
              await release.future;
            }
          };
          final creation = f.create();
          final failed = expectLater(creation, throwsStateError);
          try {
            await entered.future.timeout(const Duration(seconds: 2));
            expect(f.network.endpoints, hasLength(1));
            expect(f.network.endpoints.single.controller.hasListener, isFalse);
            expect(f.service.listFolderShares(), isEmpty);
            var finished = false;
            final lookup = f.links().then((links) {
              finished = true;
              return links;
            });
            await pumpEventQueue();
            expect(finished, isFalse);
            release.complete();
            await failed;
            expect(await lookup, isEmpty);
          } finally {
            if (!release.isCompleted) release.complete();
          }
          expect(await f.storage.loadFile(registry), before);
          expect(f.network.endpoints.single.closed, isTrue);

          f.storage.rejectedFile = null;
          f.storage.beforeWrite = null;
          final link = await f.create();
          expect(await f.links(), [link]);
          expect(f.network.endpoints.last.controller.hasListener, isTrue);
        },
      );

      test(
        'lost acknowledgement with readable committed bytes succeeds, folder=$folder',
        () async {
          final f = await fixture(folder);
          f.storage.afterWrite = (id) async {
            if (id == registry) {
              throw StateError('fixture acknowledgement lost');
            }
          };
          final link = await f.create();
          expect(await f.links(), [link]);
          expect(f.network.endpoints, hasLength(1));
          expect(f.network.endpoints.single.controller.hasListener, isTrue);
          expect(
            jsonDecode(utf8.decode((await f.storage.loadFile(registry))!)),
            hasLength(1),
          );
        },
      );

      test(
        'uncertain committed creation survives list and direct retry, folder=$folder',
        () async {
          final f = await fixture(folder);
          f.storage.afterWrite = (id) async {
            if (id == registry) {
              f.storage.rejectedReadFile = registry;
              throw StateError('fixture acknowledgement lost');
            }
          };
          await expectLater(f.create(), throwsStateError);
          expect(f.service.listFolderShares(), isEmpty);
          expect(f.network.endpoints.single.closed, isTrue);
          await expectLater(f.links(), throwsStateError);
          await expectLater(f.create(), throwsStateError);
          expect(f.network.endpoints, hasLength(1));

          f.storage.rejectedReadFile = null;
          f.storage.afterWrite = null;
          final raw = (await f.storage.loadFile(registry))!;
          final expected =
              (jsonDecode(utf8.decode(raw)) as List).single['link'];
          // A different observer may settle the original operation before its
          // caller retries. The retry still returns that same saved link.
          expect(await f.links(), [expected]);
          expect(await f.create(), expected);
          expect(await f.links(), [expected]);
          expect(await f.storage.loadFile(registry), raw);
          expect(f.network.endpoints.where((e) => !e.closed), hasLength(1));
          if (!folder) {
            expect(
              (await f.service.listShares()).single.historyRecorded,
              isTrue,
            );
          }
        },
      );

      test(
        'closing during a gated creation retires the provisional endpoint, folder=$folder',
        () async {
          final f = await fixture(folder);
          final entered = Completer<void>(), release = Completer<void>();
          f.storage.beforeWrite = (id) async {
            if (id == registry && !entered.isCompleted) {
              entered.complete();
              await release.future;
            }
          };
          final creating = f.create();
          try {
            await entered.future.timeout(const Duration(seconds: 2));
            final closing = f.service.close();
            expect(f.network.endpoints.single.closed, isTrue);
            expect(f.network.endpoints.single.controller.hasListener, isFalse);
            var closed = false;
            final settled = closing.then((_) => closed = true);
            await pumpEventQueue();
            expect(closed, isFalse, reason: 'accepted write is still pending');
            release.complete();
            final link = await creating;
            await settled;
            expect(f.network.endpoints.single.closed, isTrue);
            final reopenedNetwork = _Network();
            final reopened = CloudCapabilityService(
              f.storage,
              reopenedNetwork,
              now: () => DateTime(2030),
            );
            addTearDown(reopened.close);
            await reopened.start();
            final links = folder
                ? [
                    for (final share
                        in await reopened.listFolderSharesSettled())
                      share.link,
                  ]
                : [for (final share in await reopened.listShares()) share.link];
            expect(links, [link]);
            expect(reopenedNetwork.endpoints, hasLength(1));
          } finally {
            if (!release.isCompleted) release.complete();
          }
        },
      );
    }
  });

  group('confirmed share withdrawal and cleanup', () {
    const eventsFile = 'cloud.capability.events.v2';
    const fileRegistry = 'cloud.capabilities.registry.v2';
    const folderRegistry = 'cloud.folder.capabilities.registry.v1';

    for (final folder in [false, true]) {
      test(
        'registry refusal does not undo a confirmed withdrawal, folder=$folder',
        () async {
          final f = await _publicDownloadFixture(folder);
          final registry = folder ? folderRegistry : fileRegistry;
          final before = (await f.ownerStorage.loadFile(registry))!;
          final scrubsBefore = f.ownerStorage.scrubCalls;
          f.ownerStorage.rejectedFile = registry;
          Future<CloudShareRevocationResult> revoke() => folder
              ? f.owner.revokeFolderShareWithStatus(f.shareId)
              : f.owner.revokeWithStatus(f.shareId);

          final result = await revoke();
          expect(result.revoked, isTrue);
          expect(result.cleanupPending, isTrue);
          expect(await f.ownerStorage.loadFile(registry), before);
          expect(f.ownerStorage.scrubCalls, scrubsBefore);
          expect(
            (await f.owner.archivableCloudEvents()).single.payload['deleted'],
            isTrue,
          );
          expect(f.network.endpoints.first.closed, isTrue);
          expect(
            folder ? f.owner.listFolderShares() : await f.owner.listShares(),
            isEmpty,
          );

          // An absent runtime row is not a reason to report failure for an
          // already-confirmed withdrawal. The old cache can still be cleaned.
          f.ownerStorage.rejectedFile = null;
          final retry = await revoke();
          expect(retry.revoked, isTrue);
          expect(retry.cleanupPending, isFalse);
          expect(
            jsonDecode(utf8.decode((await f.ownerStorage.loadFile(registry))!)),
            isEmpty,
          );
          expect(f.ownerStorage.scrubCalls, scrubsBefore + (folder ? 0 : 1));

          await f.owner.close();
          final reopened = CloudCapabilityService(
            f.ownerStorage,
            _Network(),
            now: () => DateTime(2030),
          );
          addTearDown(reopened.close);
          await reopened.start();
          expect(
            folder ? reopened.listFolderShares() : await reopened.listShares(),
            isEmpty,
          );
          expect(
            folder
                ? await reopened.revokeFolderShare(f.shareId)
                : await reopened.revoke(f.shareId),
            isTrue,
          );
          expect(await reopened.revoke('not-a-saved-share'), isFalse);
        },
      );
    }

    test('scrub refusal is a separate retryable cleanup result', () async {
      final f = await _publicDownloadFixture(false);
      f.ownerStorage.rejectScrub = true;
      final before = f.ownerStorage.scrubCalls;
      final result = await f.owner.revokeWithStatus(f.shareId);
      expect(result.revoked, isTrue);
      expect(result.cleanupPending, isTrue);
      expect(f.ownerStorage.scrubCalls, before + 1);
      expect(
        jsonDecode(utf8.decode((await f.ownerStorage.loadFile(fileRegistry))!)),
        isEmpty,
      );
      f.ownerStorage.rejectScrub = false;
      final retry = await f.owner.revokeWithStatus(f.shareId);
      expect(retry.revoked, isTrue);
      expect(retry.cleanupPending, isFalse);
      expect(f.ownerStorage.scrubCalls, before + 2);
    });

    test(
      'uncertain withdrawal can be confirmed by a later idempotent retry',
      () async {
        final f = await _publicDownloadFixture(false);
        f.ownerStorage.afterWrite = (id) async {
          if (id == eventsFile) {
            throw StateError('fixture acknowledgement lost');
          }
        };
        f.ownerStorage.rejectedReadFile = eventsFile;
        final first = await f.owner.revokeWithStatus(f.shareId);
        expect(first.revoked, isFalse);
        expect(f.network.endpoints.first.closed, isFalse);

        f.ownerStorage.rejectedReadFile = null;
        f.ownerStorage.afterWrite = null;
        final retry = await f.owner.revokeWithStatus(f.shareId);
        expect(retry.revoked, isTrue);
        expect(retry.cleanupPending, isFalse);
        expect(await f.owner.listShares(), isEmpty);
        expect(f.network.endpoints.first.closed, isTrue);
      },
    );

    test(
      'failed endpoint retirement is journaled and its slot is not reused',
      () async {
        errorJournal.clear();
        addTearDown(errorJournal.clear);
        final f = await _publicDownloadFixture(false);
        final endpoint = f.network.endpoints.first;
        endpoint.closeError = StateError('fixture endpoint withdrawal refused');
        expect(await f.owner.revoke(f.shareId), isTrue);
        await pumpEventQueue();
        expect(
          errorJournal.entries.any(
            (e) => e.kind == 'cloud-share-endpoint-retire',
          ),
          isTrue,
        );
        await f.owner.createFolderShare(
          folderId: 'next',
          folderName: 'Next',
          entries: const [],
        );
        expect(f.network.endpoints.last.endpointId, isNot(endpoint.endpointId));
        expect(f.owner.listFolderShares(), hasLength(1));
      },
    );
  });

  group('cloud capability reconcile persistence', () {
    const eventsFile = 'cloud.capability.events.v2';
    const fileRegistry = 'cloud.capabilities.registry.v2';
    const folderRegistry = 'cloud.folder.capabilities.registry.v1';

    Future<_DownloadWriteFails> targetStorage() async {
      final storage = _DownloadWriteFails(FakeHvContainer().passwordOpener);
      await storage.open(password: 'target', createIfMissing: true);
      addTearDown(storage.close);
      return storage;
    }

    CloudCapabilityService target(
      _DownloadWriteFails storage,
      _Network network, {
      CloudCapabilitySyncPort? sync,
    }) {
      final service = CloudCapabilityService(
        storage,
        network,
        sync: sync,
        now: () => DateTime(2030),
        random: _Random()..value = 71,
      );
      addTearDown(service.close);
      return service;
    }

    test(
      'refused history does not expose an imported share; retry is idempotent',
      () async {
        final f = await _publicDownloadFixture(false);
        final events = await f.owner.archivableCloudEvents();
        final storage = await targetStorage();
        final network = _Network();
        final service = target(storage, network);
        await service.start();
        final before = (await storage.loadFile(fileRegistry))!;
        storage.rejectedFile = eventsFile;
        await expectLater(
          service.adoptArchivedCloudEvents(events),
          throwsStateError,
        );
        expect(await service.listShares(), isEmpty);
        expect(network.endpoints, isEmpty);
        expect(await storage.loadFile(fileRegistry), before);

        storage.rejectedFile = null;
        expect(await service.adoptArchivedCloudEvents(events), 1);
        final share = (await service.listShares()).single;
        expect(share.link, f.link);
        expect(share.historyRecorded, isTrue);
        expect(network.endpoints, hasLength(1));

        // A normal repeated inventory/import should not rewrite either file.
        final writes = <String>[];
        storage.beforeWrite = (id) async => writes.add(id);
        expect(await service.adoptArchivedCloudEvents(events), 0);
        expect(writes, isEmpty);
        expect(network.endpoints, hasLength(1));
      },
    );

    test(
      'committed event restores the share offline even if cache writes fail',
      () async {
        final f = await _publicDownloadFixture(false);
        final events = await f.owner.archivableCloudEvents();
        final storage = await targetStorage();
        final service = target(storage, _Network());
        await service.start();
        final before = (await storage.loadFile(fileRegistry))!;
        storage.rejectedFile = fileRegistry;
        expect(await service.adoptArchivedCloudEvents(events), 1);
        expect((await service.listShares()).single.link, f.link);
        expect(await storage.loadFile(fileRegistry), before);
        expect((await service.archivableCloudEvents()).single.key, f.shareId);

        await service.close();
        final resumedNetwork = _Network();
        final resumed = target(storage, resumedNetwork);
        await resumed.start();
        final share = (await resumed.listShares()).single;
        expect(share.link, f.link);
        expect(share.historyRecorded, isTrue);
        expect(resumedNetwork.endpoints, hasLength(1));
        expect(await storage.loadFile(fileRegistry), before);

        storage.rejectedFile = null;
        expect((await resumed.listShares()).single.link, f.link);
        expect(
          jsonDecode(utf8.decode((await storage.loadFile(fileRegistry))!)),
          hasLength(1),
        );
      },
    );

    test(
      'an uncertain event write is read back before any further history change',
      () async {
        final f = await _publicDownloadFixture(false);
        final events = await f.owner.archivableCloudEvents();
        final storage = await targetStorage();
        final network = _Network();
        final service = target(storage, network);
        await service.start();
        storage.afterWrite = (id) async {
          if (id == eventsFile) {
            throw StateError('fixture acknowledgement lost');
          }
        };
        storage.rejectedReadFile = eventsFile;
        await expectLater(
          service.adoptArchivedCloudEvents(events),
          throwsStateError,
        );
        expect(network.endpoints, isEmpty);

        // No later import may overwrite the first unconfirmed snapshot.
        await expectLater(
          service.adoptArchivedCloudEvents([
            const DeviceSyncEvent(
              kind: DeviceSyncKind.cloudCapability,
              key: 'other-fixture',
              tsMs: 123,
              payload: {'deleted': true},
            ),
          ]),
          throwsStateError,
        );
        expect(network.endpoints, isEmpty);

        storage.afterWrite = null;
        storage.rejectedReadFile = null;
        final recovered = (await service.listShares()).single;
        expect(recovered.link, f.link);
        expect(recovered.historyRecorded, isTrue);
        expect(network.endpoints, hasLength(1));
        expect((await service.archivableCloudEvents()).single.key, f.shareId);
      },
    );

    test(
      'background storage failure is reported and retried without another notification',
      () async {
        errorJournal.clear();
        addTearDown(errorJournal.clear);
        final f = await _publicDownloadFixture(false);
        final event = (await f.owner.archivableCloudEvents()).single;
        final storage = await targetStorage();
        final backend = _SyncBackend();
        addTearDown(backend.changes.close);
        final network = _Network();
        final sync = _SyncPort(backend, 2);
        final service = target(storage, network, sync: sync);
        await service.start();
        final refused = Completer<void>(), retried = Completer<void>();
        storage.rejectedFile = eventsFile;
        storage.beforeWrite = (id) async {
          if (id != eventsFile) return;
          if (!refused.isCompleted) {
            refused.complete();
          } else if (!retried.isCompleted) {
            retried.complete();
          }
        };
        backend.rows.add((
          event: event,
          author: NodeId.fromHex('1'.padLeft(64, '0')),
        ));
        backend.changes.add(null);
        await refused.future.timeout(const Duration(seconds: 3));
        expect(await service.listShares(), isEmpty);
        expect(network.endpoints, isEmpty);
        expect(
          errorJournal.entries.any(
            (e) => e.kind == 'cloud-capability-reconcile',
          ),
          isTrue,
        );

        storage.rejectedFile = null;
        await retried.future.timeout(const Duration(seconds: 5));
        expect((await service.listShares()).single.link, f.link);
        expect(network.endpoints, hasLength(1));
      },
    );

    test(
      'folder withdrawal follows confirmed history and survives cache refusal',
      () async {
        final f = await _publicDownloadFixture(true);
        final withdrawal = DeviceSyncEvent(
          kind: DeviceSyncKind.cloudCapability,
          key: f.shareId,
          tsMs: DateTime(2030).millisecondsSinceEpoch + 1,
          payload: const {'deleted': true},
        );
        f.ownerStorage.rejectedFile = eventsFile;
        await expectLater(
          f.owner.adoptArchivedCloudEvents([withdrawal]),
          throwsStateError,
        );
        expect(f.owner.listFolderShares(), hasLength(1));
        expect((await f.recipient.fetchFolderListing(f.link)).totalEntries, 1);

        f.ownerStorage.rejectedFile = folderRegistry;
        expect(await f.owner.adoptArchivedCloudEvents([withdrawal]), 1);
        expect(f.owner.listFolderShares(), isEmpty);
        expect(f.network.endpoints.first.closed, isTrue);
        await f.owner.close();

        final reopened = target(f.ownerStorage, _Network());
        await reopened.start();
        expect(reopened.listFolderShares(), isEmpty);
        expect((await reopened.archivableCloudEvents()).single.key, f.shareId);
      },
    );
    test(
      'startup keeps a known folder withdrawal even at the history limit',
      () async {
        final f = await _publicDownloadFixture(true);
        await f.owner.close();
        final previous = [
          for (var i = 0; i < CloudCapabilityService.maxShareHistory; i++)
            DeviceSyncEvent(
              kind: DeviceSyncKind.cloudCapability,
              key: 'previous-fixture-$i',
              tsMs: i,
              payload: const {'deleted': true},
            ).toBody(),
        ];
        await f.ownerStorage.storeFile(
          eventsFile,
          Uint8List.fromList(utf8.encode(jsonEncode(previous))),
        );
        final backend = _SyncBackend();
        addTearDown(backend.changes.close);
        backend.rows.add((
          event: DeviceSyncEvent(
            kind: DeviceSyncKind.cloudCapability,
            key: f.shareId,
            tsMs: DateTime(2030).millisecondsSinceEpoch + 1,
            payload: const {'deleted': true},
          ),
          author: NodeId.fromHex('1'.padLeft(64, '0')),
        ));
        final network = _Network();
        final reopened = target(
          f.ownerStorage,
          network,
          sync: _SyncPort(backend, 2),
        );
        await reopened.start();
        expect(reopened.listFolderShares(), isEmpty);
        expect(network.endpoints, isEmpty);
        final archive = await reopened.archivableCloudEvents();
        expect(archive, hasLength(previous.length + 1));
        expect(archive.any((event) => event.key == f.shareId), isTrue);
      },
    );

    test(
      'an unreadable imported record does not poison subsequent local restore',
      () async {
        final storage = await targetStorage();
        final service = target(storage, _Network());
        await service.start();
        expect(
          await service.adoptArchivedCloudEvents([
            const DeviceSyncEvent(
              kind: DeviceSyncKind.cloudCapability,
              key: 'incomplete-fixture',
              tsMs: 1,
              payload: {'deleted': false},
            ),
          ]),
          0,
        );
        expect(await service.archivableCloudEvents(), isEmpty);
        await service.close();
        final reopened = target(storage, _Network());
        await reopened.start();
        expect(await reopened.listShares(), isEmpty);
      },
    );
  });

  group('folder refresh commit outcomes', () {
    const registry = 'cloud.folder.capabilities.registry.v1';

    test(
      'a gated and refused write keeps the last published snapshot',
      () async {
        final f = await _publicDownloadFixture(true);
        final oldBytes = (await f.ownerStorage.loadFile(registry))!;
        final entered = Completer<void>(), release = Completer<void>();
        f.ownerStorage.rejectedFile = registry;
        f.ownerStorage.beforeWrite = (id) async {
          if (id == registry && !entered.isCompleted) {
            entered.complete();
            await release.future;
          }
        };
        final refresh = f.owner.refreshFolderShare(
          f.shareId,
          folderName: 'New name',
          entries: const [],
        );
        final failed = expectLater(refresh, throwsStateError);
        try {
          await entered.future.timeout(const Duration(seconds: 2));
          final row = f.owner.listFolderShares().single;
          expect(row.listingRevision, 1);
          expect(row.folderName, 'Shared');
          final during = await f.recipient.fetchFolderListing(f.link);
          expect(during.revision, 1);
          expect(during.totalEntries, 1);
          expect(await f.ownerStorage.loadFile(registry), oldBytes);
        } finally {
          release.complete();
        }
        await failed;
        expect(f.owner.listFolderShares().single.listingRevision, 1);
        expect(await f.ownerStorage.loadFile(registry), oldBytes);
        expect((await f.recipient.fetchFolderListing(f.link)).revision, 1);

        f.ownerStorage.rejectedFile = null;
        f.ownerStorage.beforeWrite = null;
        expect(
          await f.owner.refreshFolderShare(
            f.shareId,
            folderName: 'Retry',
            entries: const [],
          ),
          isTrue,
        );
        final current = f.owner.listFolderShares().single;
        expect(current.listingRevision, 3);
        expect(current.folderName, 'Retry');
        final published = await f.recipient.fetchFolderListing(f.link);
        expect(published.revision, 3);
        expect(published.name, 'Retry');
        expect(published.entries, isEmpty);
      },
    );

    test(
      'exact durable readback confirms a lost write acknowledgement',
      () async {
        final f = await _publicDownloadFixture(true);
        f.ownerStorage.afterWrite = (id) async {
          if (id == registry) throw StateError('fixture acknowledgement lost');
        };
        expect(
          await f.owner.refreshFolderShare(
            f.shareId,
            folderName: 'Saved',
            entries: const [],
          ),
          isTrue,
        );
        expect(f.owner.listFolderShares().single.listingRevision, 2);
        final published = await f.recipient.fetchFolderListing(f.link);
        expect(published.revision, 2);
        expect(published.name, 'Saved');
        expect(published.entries, isEmpty);
        f.ownerStorage.afterWrite = null;

        await f.owner.close();
        final reopened = CloudCapabilityService(
          f.ownerStorage,
          f.network,
          now: () => DateTime(2030),
        );
        addTearDown(reopened.close);
        await reopened.start();
        expect(reopened.listFolderShares().single.listingRevision, 2);
        expect((await f.recipient.fetchFolderListing(f.link)).name, 'Saved');
      },
    );

    test(
      'uncertain readback preserves serving state and can be retried',
      () async {
        final f = await _publicDownloadFixture(true);
        f.ownerStorage.afterWrite = (id) async {
          if (id == registry) throw StateError('fixture acknowledgement lost');
        };
        f.ownerStorage.rejectedReadFile = registry;
        await expectLater(
          f.owner.refreshFolderShare(
            f.shareId,
            folderName: 'Unconfirmed',
            entries: const [],
          ),
          throwsStateError,
        );
        expect(f.owner.listFolderShares().single.listingRevision, 1);
        expect((await f.recipient.fetchFolderListing(f.link)).revision, 1);

        f.ownerStorage.afterWrite = null;
        f.ownerStorage.rejectedReadFile = null;
        expect(
          await f.owner.refreshFolderShare(
            f.shareId,
            folderName: 'Confirmed retry',
            entries: const [],
          ),
          isTrue,
        );
        final published = await f.recipient.fetchFolderListing(f.link);
        expect(published.revision, 3);
        expect(published.name, 'Confirmed retry');
        expect(f.owner.listFolderShares().single.listingRevision, 3);
      },
    );
  });

  test('a saved file link with refused history remains visible and repairable', () async {
    final storage = _DownloadWriteFails(FakeHvContainer().passwordOpener);
    await storage.open(password: 'fixture', createIfMissing: true);
    addTearDown(storage.close);
    final net = _Network();
    final service = CloudCapabilityService(storage, net, random: _Random());
    addTearDown(service.close);
    await service.start();

    final bytes = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('fixture.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );

    final entered = Completer<void>(), release = Completer<void>();
    storage.rejectedFile = _EventsWriteFails.eventsFile;
    storage.beforeWrite = (fileId) async {
      if (fileId == _EventsWriteFails.eventsFile && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    final creating = service.createShare(
      CloudItem(
        id: 'fixture',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    await entered.future.timeout(const Duration(seconds: 2));
    var listed = false;
    final listing = service.listShares().then((rows) {
      listed = true;
      return rows;
    });
    try {
      await pumpEventQueue();
      expect(listed, isFalse, reason: 'history write is still provisional');
    } finally {
      release.complete();
    }
    final share = await creating;
    expect(share.historyRecorded, isFalse);
    final unconfirmed = (await listing).single;
    expect(unconfirmed.link, share.link);
    expect(unconfirmed.historyRecorded, isFalse);
    expect(net.endpoints, hasLength(1));
    final savedBefore = await storage.loadFile(_EventsWriteFails.registryFile);
    expect(savedBefore, isNotNull);
    await expectLater(service.archivableCloudEvents(), throwsStateError);

    storage.rejectedFile = null;
    storage.beforeWrite = null;
    final repaired = (await service.listShares()).single;
    expect(repaired.link, share.link);
    expect(repaired.historyRecorded, isTrue);
    expect(net.endpoints, hasLength(1));
    expect(await storage.loadFile(_EventsWriteFails.registryFile), savedBefore);
    expect((await service.archivableCloudEvents()).single.key, share.shareId);

    await service.close();
    final reopened = CloudCapabilityService(storage, _Network());
    addTearDown(reopened.close);
    final after = (await reopened.listShares()).single;
    expect(after.link, share.link);
    expect(after.historyRecorded, isTrue);
  });

  /// The registry says what was last written; the EVENT LOG says what was
  /// revoked, and a restart reads the log to decide. Taking the row out first
  /// and recording the tombstone after left a window where the log still held
  /// the old active row — and the write that closed it swallowed its own
  /// error. When it failed, the next start folded the stale row and re-hosted
  /// the capability the person had just withdrawn, for the rest of its
  /// lifetime: seven days by default.
  test('a revoke whose tombstone will not go down is not a revoke', () async {
    final container = FakeHvContainer();
    final storage = _EventsWriteFails(
      container.passwordOpener,
      keysOpener: container.keysOpener,
    );
    await storage.open(password: 'pw', createIfMissing: true);
    final network = _Network();
    final service = CloudCapabilityService(storage, network, random: _Random());

    final bytes = Uint8List.fromList(List.generate(32, (i) => i));
    final manifest = ContentManifest.fromBytes('f.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    final share = await service.createShare(
      CloudItem(
        id: 'f',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    expect(await service.listShares(), hasLength(1));

    storage.fail = true;
    expect(
      await service.revoke(share.shareId),
      isFalse,
      reason: 'no tombstone on disk, no revoke to report',
    );
    expect(
      await service.listShares(),
      hasLength(1),
      reason: 'a refused revoke leaves the share whole, not half taken apart',
    );
    expect(
      jsonDecode(
        utf8.decode((await storage.loadFile(_EventsWriteFails.registryFile))!),
      ),
      hasLength(1),
      reason: 'the registry still holds the row it was never told to drop',
    );

    // The container comes back and the same call now goes through.
    storage.fail = false;
    expect(await service.revoke(share.shareId), isTrue);
    expect(await service.listShares(), isEmpty);

    await service.close();
    await storage.close();
  });

  /// The crash the new order leaves behind, and what a restart must do with it.
  ///
  /// With the tombstone written first, a crash before the registry save leaves
  /// a tombstone AND a row still in the registry. `_start` used to host every
  /// row it read and consult the event log afterwards, so that share was
  /// served from the moment the app opened.
  test('a tombstone outranks a row a crash left in the registry', () async {
    final container = FakeHvContainer();
    final storage = container.storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final network = _Network();
    final service = CloudCapabilityService(storage, network, random: _Random());

    final bytes = Uint8List.fromList(List.generate(32, (i) => i + 5));
    final manifest = ContentManifest.fromBytes('g.bin', bytes);
    await storage.storeFile(manifest.contentId, bytes);
    await storage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    final share = await service.createShare(
      CloudItem(
        id: 'g',
        kind: CloudItemKind.file,
        name: manifest.name,
        contentId: manifest.contentId,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ),
    );
    final liveRegistry = (await storage.loadFile(
      _EventsWriteFails.registryFile,
    ))!;

    expect(await service.revoke(share.shareId), isTrue);
    await service.close();

    // Put the registry back the way a crash between the two writes leaves it:
    // the tombstone is down, the row never came out.
    await storage.storeFile(_EventsWriteFails.registryFile, liveRegistry);

    final hostedBefore = network.endpoints.length;
    final restarted = CloudCapabilityService(
      storage,
      network,
      random: _Random(),
    );
    await restarted.start();
    expect(
      await restarted.listShares(),
      isEmpty,
      reason:
          'the log says it was revoked; the registry is only what was last '
          'written',
    );
    expect(
      network.endpoints.length,
      hostedBefore,
      reason: 'and nothing was put back on the network to find out',
    );

    await restarted.close();
    await storage.close();
  });
}
