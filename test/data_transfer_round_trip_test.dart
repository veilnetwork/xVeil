// Export a device, import it into another, and check what actually arrives.
//
// The case this exists for is the one that was asked for: two devices of ONE
// identity that lived apart, merged offline. So the assertions are about the
// merge, not about the file — the file has its own test next door:
//
//  * everything the first device holds leaves as an event the SECOND device's
//    appliers already understand (the same events a sibling device would have
//    sent, which is what keeps one merge rule instead of two);
//  * importing the same archive twice adds nothing the second time — proved by
//    folding the delivered events the way the live path folds them;
//  * an archive from a DIFFERENT identity is refused before a byte is applied;
//  * an archive carrying an identity is refused by a device that has one.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart'
    show kSovereignBundleSetting, kSovereignIdentitySetting;
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/storage/file_store.dart' show kMaxStoredFileBytes;
import 'support/fake_hv_container.dart';
import 'package:xveil/domain/call_log.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/state/data_export.dart';
import 'package:xveil/state/data_import.dart';
import 'package:xveil/state/device_sync_appliers.dart';

/// An in-memory space: only what an export reads and an import writes.
///
/// Anything else reached through this hits `noSuchMethod` and fails loudly,
/// the same posture as the other fakes in this suite — a default that quietly
/// satisfies a test is worse than a missing method.
class _Space implements Storage {
  _Space({this.nodeConfig});

  UserProfile? profile;
  String? nodeConfig;
  final Map<String, String> settings = {};
  final List<Conversation> conversations = [];
  final Map<String, List<Message>> messages = {};
  final Map<String, int> readMarks = {};
  final Map<String, Map<String, int>> logicalReadMarks = {};
  final List<CallLogEntry> calls = [];
  final Map<String, Uint8List> files = {};

  @override
  Future<UserProfile?> loadProfile() async => profile;

  @override
  Future<void> saveProfile(UserProfile p) async => profile = p;

  @override
  Future<String?> loadNodeConfig() async => nodeConfig;

  @override
  Future<void> saveNodeConfig(String toml) async => nodeConfig = toml;

  @override
  Future<List<String>> settingsKeys() async => [
    for (final key in settings.keys) 'set:$key',
  ];

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> putSetting(String key, String value) async =>
      settings[key] = value;

  @override
  Future<List<Conversation>> loadConversations() async => conversations;

  @override
  Future<List<Message>> loadMessages(String conversationId, {int? limit}) async =>
      messages[conversationId] ?? const [];

  @override
  Future<int> readMarker(String conversationId) async =>
      readMarks[conversationId] ?? 0;

  @override
  Future<Map<String, int>?> readPositions(String conversationId) async =>
      logicalReadMarks[conversationId];

  @override
  Future<List<CallLogEntry>> callLogEntries() async => calls;

  @override
  Future<SharedContentReferenceSnapshot>
  sharedContentReferenceSnapshot() async => SharedContentReferenceSnapshot(
    // Bare cids, as the real store reports them: a cid is listed when it has a
    // payload OR an `mf:` manifest, and the manifest's own file id is not a
    // member. A fake that listed `mf:<cid>` as a cid would send the exporter
    // looking for `mf:mf:<cid>` and the test would pass on it.
    storedContentIds: {
      for (final k in files.keys)
        if (k.startsWith(kContentManifestFilePrefix))
          k.substring(kContentManifestFilePrefix.length)
        else
          k,
    },
    referencedContentIds: files.keys.toSet(),
    complete: true,
  );

  @override
  Future<int?> fileSize(String fileId) async => files[fileId]?.length;

  @override
  Future<Uint8List?> readFileRange(String id, int offset, int length) async {
    final bytes = files[id];
    if (bytes == null) return null;
    final end = offset + length;
    return Uint8List.sublistView(
      bytes,
      offset,
      end > bytes.length ? bytes.length : end,
    );
  }

  @override
  Future<bool> hasFile(String fileId) async => files.containsKey(fileId);

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async =>
      files[fileId] = bytes;

  // Present because the sovereign credential is read through it. Without the
  // override `noSuchMethod` throws, the credential reader catches that as "no
  // credential", and a test asserting the credential travels would have been
  // measuring the fixture.
  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async =>
      files[fileId];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InterruptedIdentityInstallSpace extends _Space {
  bool failCredential = false;
  bool failConfig = false;

  @override
  Future<void> saveNodeConfig(String toml) async {
    if (failConfig) throw const FileSystemException('fixture config write');
    return super.saveNodeConfig(toml);
  }

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (failCredential && fileId == kSovereignBundleSetting) {
      throw const FileSystemException('fixture credential write');
    }
    return super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
  }
}

class _PausedCredentialInstallSpace extends _Space {
  final firstWriteEntered = Completer<void>();
  final releaseFirstWrite = Completer<void>();
  int credentialWrites = 0;

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (fileId == kSovereignBundleSetting) {
      credentialWrites++;
      if (credentialWrites == 1) {
        firstWriteEntered.complete();
        await releaseFirstWrite.future;
      }
    }
    return super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
  }
}

class _UnreadableCredentialSpace extends _Space {
  _UnreadableCredentialSpace()
    : super(nodeConfig: '[identity]\nkey = "fixture"');

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async =>
      fileId == kSovereignBundleSetting
      ? null
      : super.loadFile(fileId, maxBytes: maxBytes);
}

class _ProfileWriteFailureSpace extends _Space {
  _ProfileWriteFailureSpace(this.error);

  final Object error;

  @override
  Future<void> saveProfile(UserProfile p) async => throw error;
}

class _ProfileReadBoundarySpace extends _Space {
  _ProfileReadBoundarySpace(this.onRead);

  final void Function() onRead;

  @override
  Future<UserProfile?> loadProfile() async {
    onRead();
    return super.loadProfile();
  }
}

/// Production GC inventory excludes legacy UUID attachments.
class _GcInventorySpace extends _Space {
  @override
  Future<SharedContentReferenceSnapshot>
  sharedContentReferenceSnapshot() async =>
      const SharedContentReferenceSnapshot(
        storedContentIds: {},
        referencedContentIds: {},
        complete: true,
      );
}

/// Collects what the appliers would have been given.
///
/// Standing in for the real appliers on purpose: they live inside the running
/// app's providers, and what this test is about is WHICH events reach them.
class _Collector {
  final events = <DeviceSyncEvent>[];

  DeviceSyncAppliers get appliers {
    final a = DeviceSyncAppliers();
    a.register(events.add);
    return a;
  }
}

/// 64 hex characters that differ per [n] — a node id shaped like a real one.
String hexOf(int n) => (n.toRadixString(16) * 64).substring(0, 64);

_Space _deviceWithHistory() {
  final space = _Space(nodeConfig: '[identity]\nkey = "secret"\n');
  space.profile = const UserProfile(displayName: 'Ann', username: 'ann');
  space.settings['locale'] = 'ru';
  space.settings['nickname:claimed'] = '{"name":"ann","weight":9}';
  space.settings['window_width'] = '900';

  final peer = NodeId.fromHex(hexOf(3));
  space.conversations.add(
    Conversation(peer: Contact(nodeId: peer, name: 'Bob')),
  );
  space.messages[peer.hex] = [
    Message(
      id: 'm1',
      conversationId: peer.hex,
      direction: MessageDirection.outgoing,
      body: 'first',
      timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
      status: MessageStatus.sent,
    ),
    Message(
      id: 'm2',
      conversationId: peer.hex,
      direction: MessageDirection.incoming,
      body: 'second',
      timestamp: DateTime.fromMillisecondsSinceEpoch(2000),
      status: MessageStatus.sent,
    ),
  ];
  space.readMarks[peer.hex] = 2000;
  space.calls.add(
    const CallLogEntry(
      id: 'c1',
      peerHex: 'ff',
      outgoing: true,
      video: false,
      outcome: CallLogOutcome.completed,
      atMs: 1500,
    ),
  );
  space.files['file-1'] = Uint8List.fromList(utf8.encode('an attachment'));
  return space;
}

TransferSeal cheapCost() => TransferSeal(
  salt: Uint8List.fromList(List<int>.generate(16, (i) => i)),
  memoryKib: 1024,
  iterations: 1,
  parallelism: 1,
  chunkBytes: 64 * 1024,
);

/// A stand-in group layer: it hands out snapshots by id and remembers what it
/// was asked to put back.
///
/// The real one is exercised where it lives (`group_service_test`, report27
/// X08): that a snapshot carries the epoch keys and that a restore rebuilds a
/// readable group is the group layer's business. What belongs HERE is the
/// plumbing — that a group leaves as a record, arrives as one, and is counted
/// honestly when it cannot be put back.
class _Groups implements ArchiveGroups {
  _Groups(this.snapshots);

  final Map<String, String> snapshots;
  final List<String> restored = [];

  /// Ids whose restore answers no, so the refusal count has something to count.
  final Set<String> refuse = {};

  @override
  Future<List<String>> archivableGroupIds() async => snapshots.keys.toList();

  @override
  Future<String?> archiveSnapshot(String groupIdHex) async =>
      snapshots[groupIdHex];

  @override
  Future<int> archivableGroupBytes() async {
    var total = 0;
    for (final body in snapshots.values) {
      total += body.length;
    }
    return total;
  }

  @override
  Future<bool> restoreSnapshot(String snapshotJson) async {
    final id = (jsonDecode(snapshotJson) as Map)['id'] as String;
    if (refuse.contains(id)) return false;
    restored.add(id);
    return true;
  }
}

/// A stand-in cloud layer: it hands out rows and remembers what it took.
///
/// The real merge is exercised where it lives (`cloud_service_test`, report27
/// X08). What belongs here is that the rows leave, arrive, reach the layer that
/// claims them — and are counted rather than quietly passed off as merged when
/// no layer does.
class _Cloud implements ArchiveCloud {
  _Cloud(this.kinds, [this.rows = const []]);

  final Set<DeviceSyncKind> kinds;
  final List<DeviceSyncEvent> rows;
  final List<DeviceSyncEvent> adopted = [];

  @override
  bool claimsSyncKind(DeviceSyncKind kind) => kinds.contains(kind);

  @override
  Future<List<DeviceSyncEvent>> archivableCloudEvents() async => rows;

  @override
  Future<int> adoptArchivedCloudEvents(List<DeviceSyncEvent> events) async {
    adopted.addAll(events);
    return events.length;
  }
}

DeviceSyncEvent _cloudRow(DeviceSyncKind kind, String key) =>
    DeviceSyncEvent(kind: kind, key: key, tsMs: 7000, payload: const {});

class _OfflineGroups extends _Groups {
  _OfflineGroups() : super({});
  @override
  Future<List<String>> archivableGroupIds() async =>
      throw StateError('offline group service');
}

class _OfflineCloud extends _Cloud {
  _OfflineCloud() : super({DeviceSyncKind.cloudEntry});
  @override
  Future<List<DeviceSyncEvent>> archivableCloudEvents() async =>
      throw StateError('offline cloud service');
}

class _StalledCloud extends _Cloud {
  _StalledCloud() : super({DeviceSyncKind.cloudEntry});
  final pending = Completer<List<DeviceSyncEvent>>();
  @override
  Future<List<DeviceSyncEvent>> archivableCloudEvents() => pending.future;
}

class _CloudWriteFailure extends _Cloud {
  _CloudWriteFailure(this.error) : super({DeviceSyncKind.cloudEntry});

  final FileSystemException error;
  int attempts = 0;

  @override
  Future<int> adoptArchivedCloudEvents(List<DeviceSyncEvent> events) async {
    attempts++;
    throw error;
  }
}

Future<Uint8List> _exportOf(
  _Space space, {
  String? password,
  bool includeIdentity = false,
  bool includeFiles = true,
  ArchiveGroups? groups,
  List<ArchiveCloud> cloud = const [],
}) async {
  final out = BytesBuilder();
  await DataExporter(
    storage: space,
    nodeIdHex: hexOf(1),
    syncedSettingKeys: {'locale'},
    groups: groups,
    cloud: cloud,
    nowMs: () => 5000,
  ).run(
    sink: (b) async => out.add(b),
    password: password,
    includeIdentity: includeIdentity,
    includeFiles: includeFiles,
    cost: password == null ? null : cheapCost(),
  );
  return out.takeBytes();
}

Future<Uint8List> _archiveRecords(
  List<TransferRecord> records, {
  bool includesIdentity = false,
}) async {
  final out = BytesBuilder();
  final writer = await DataTransferWriter.open(
    sink: (bytes) async => out.add(bytes),
    header: TransferHeader(
      createdMs: 1,
      nodeIdHex: hexOf(1),
      includesIdentity: includesIdentity,
      includesFiles: true,
    ),
  );
  for (final record in records) {
    await writer.add(record);
  }
  await writer.close();
  return out.takeBytes();
}

void main() {
  test('unavailable online sections do not prevent local data export', () async {
    final source = _deviceWithHistory();
    source.settings['identity.trusted_renewal.v1'] = 'device-only record';
    final exporter = DataExporter(
      storage: source,
      nodeIdHex: hexOf(1),
      syncedSettingKeys: {'locale'},
      groups: _OfflineGroups(),
      cloud: [_OfflineCloud()],
    );
    expect((await exporter.plan()).unavailableSections, isTrue);
    final out = BytesBuilder();
    final report = await exporter.run(sink: (bytes) async => out.add(bytes));
    expect(report.unavailableSections, isTrue);
    expect(report.groups, 0);
    expect(report.files, 1);
    final target = _Space();
    final collector = _Collector();
    await DataImporter(
      storage: target,
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(out.takeBytes()));
    expect(target.files['file-1'], source.files['file-1']);
    expect(collector.events.where((e) => e.kind == DeviceSyncKind.msgMirror), hasLength(2));
    expect(target.settings.containsKey('identity.trusted_renewal.v1'), isFalse);
  });

  test('offline export does not wait forever for optional service', () async {
    final cloud = _StalledCloud();
    final exporter = DataExporter(
      storage: _deviceWithHistory(),
      nodeIdHex: hexOf(1),
      syncedSettingKeys: {},
      cloud: [cloud],
      optionalReadTimeout: const Duration(milliseconds: 5),
    );
    final out = BytesBuilder();
    final report = await exporter.run(sink: (bytes) async => out.add(bytes));
    expect(report.unavailableSections, isTrue);
    expect(report.files, 1);
    expect((await DataImporter.inspect(Stream.value(out.takeBytes()))).nodeIdHex, hexOf(1));
    cloud.pending.complete([]);
  });

  test('optional section refusal cannot hide operation cancellation', () async {
    final source = _deviceWithHistory();
    final exporter = DataExporter(
      storage: source,
      nodeIdHex: hexOf(1),
      syncedSettingKeys: {},
      groups: _OfflineGroups(),
    );
    var calls = 0;
    await expectLater(
      exporter.run(
        sink: (_) async {},
        checkCurrent: () {
          if (++calls >= 8) throw StateError('identity switched');
        },
      ),
      throwsStateError,
    );
  });

  test(
    'backup includes message attachments outside the GC inventory',
    () async {
      final space = _GcInventorySpace();
      final peer = NodeId.fromHex(hexOf(3));
      const id = 'e1a1bbf7-670f-4d10-83af-596fce28ba38';
      space.conversations.add(
        Conversation(
          peer: Contact(nodeId: peer, name: 'Peer'),
        ),
      );
      space.messages[peer.hex] = [
        Message(
          id: 'attachment-message',
          conversationId: peer.hex,
          direction: MessageDirection.outgoing,
          body: 'attachment',
          timestamp: DateTime.fromMillisecondsSinceEpoch(1),
          fileId: id,
        ),
      ];
      space.files[id] = Uint8List.fromList([1, 2, 3]);
      final target = _Space();
      final plan = await DataExporter(
        storage: space,
        nodeIdHex: hexOf(1),
        syncedSettingKeys: {},
      ).plan();
      expect(plan.files, 1);
      await DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(await _exportOf(space)));
      expect(target.files[id], [1, 2, 3]);
    },
  );

  test(
    'export preserves valid manifests and empty files while omitting unusable data',
    () async {
      final space = _Space();
      final manifest = ContentManifest.fromBytes('pending.bin', Uint8List(1));
      final cid = manifest.contentId;
      final manifestId = '$kContentManifestFilePrefix$cid';
      final manifestBytes = utf8.encode(jsonEncode(manifest.toJson()));
      final damagedId = 'a' * 64;
      final damagedManifestId = '$kContentManifestFilePrefix$damagedId';
      final short = ContentManifest.fromBytes('short.bin', Uint8List(3));
      final shortId = short.contentId;
      final shortManifestId = '$kContentManifestFilePrefix$shortId';
      final shortManifestBytes = utf8.encode(jsonEncode(short.toJson()));
      space.files[manifestId] = manifestBytes;
      space.files[damagedManifestId] = Uint8List.fromList([1]);
      space.files[damagedId] = Uint8List.fromList([1, 2, 3]);
      space.files[shortManifestId] = shortManifestBytes;
      space.files[shortId] = Uint8List(2);
      space.files['empty'] = Uint8List(0);
      final out = BytesBuilder();
      final exporter = DataExporter(
        storage: space,
        nodeIdHex: hexOf(1),
        syncedSettingKeys: {},
      );
      expect((await exporter.plan()).files, 1);
      final report = await exporter.run(sink: (b) async => out.add(b));
      expect(report.skippedFiles, unorderedEquals([cid, damagedId, shortId]));
      final target = _Space();
      await DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(out.takeBytes()));
      expect(target.files.containsKey(cid), isFalse);
      expect(target.files['empty'], isEmpty);
      expect(target.files[manifestId], manifestBytes);
      expect(target.files[damagedId], isNull);
      expect(target.files[damagedManifestId], isNull);
      expect(target.files[shortId], isNull);
      expect(target.files[shortManifestId], shortManifestBytes);
    },
  );

  group('file manifest recovery integrity', () {
    final payload = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('fixture.bin', payload);
    final id = manifest.contentId;
    final manifestId = '$kContentManifestFilePrefix$id';
    final valid = utf8.encode(jsonEncode(manifest.toJson()));
    final damaged = Uint8List.fromList([1, 2, 3]);
    TransferRecord file(String key, Uint8List data) => TransferRecord(
      kind: TransferRecordKind.file,
      meta: {'id': key},
      payload: data,
    );
    Future<DataImportReport> restore(
      _Space target,
      List<TransferRecord> records,
    ) async => DataImporter(
      storage: target,
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(await _archiveRecords(records)));
    final corrupt = isA<ImportInterrupted>()
        .having((e) => e.partial.filesAdded, 'completed files', 0)
        .having(
          (e) => e.cause,
          'cause',
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.corrupt,
          ),
        );

    test('a damaged manifest is rejected before it is recorded', () async {
      for (final present in [false, true]) {
        final target = _Space();
        if (present) target.files[manifestId] = valid;
        await expectLater(
          restore(target, [file(manifestId, damaged)]),
          throwsA(corrupt),
        );
        expect(target.files[manifestId], present ? valid : isNull);
      }
    });

    test('a lost manifest read is not an unverified legacy file', () async {
      final target = _Space()..files[manifestId] = damaged;
      await expectLater(restore(target, [file(id, payload)]), throwsA(corrupt));
      expect(target.files[id], isNull);
      expect(target.files[manifestId], damaged);
    });

    test('a verified manifest repairs the damaged metadata and file', () async {
      final target = _Space()
        ..files[manifestId] = damaged
        ..files[id] = Uint8List.fromList([9, 9, 9]);
      final report = await restore(target, [
        file(manifestId, valid),
        file(id, payload),
      ]);
      expect(report.filesAdded, 2);
      expect(target.files[id], payload);
      expect(target.files[manifestId], valid);
    });

    test(
      'malformed file metadata is reported as an interrupted restore',
      () async {
        final target = _Space();
        await expectLater(
          restore(target, [
            TransferRecord(kind: TransferRecordKind.file, payload: payload),
          ]),
          throwsA(corrupt),
        );
        expect(target.files, isEmpty);
      },
    );
  });

  group('large archive file streaming', () {
    Set<String> liveSpools() => {
      for (final entry in Directory.systemTemp.listSync(followLinks: false))
        if (entry is Directory &&
            entry.uri.pathSegments.where((s) => s.isNotEmpty).last
                .startsWith('xveil-archive-$pid-'))
          entry.path,
    };
    late Set<String> initialSpools;
    setUp(() => initialSpools = liveSpools());
    tearDown(() => expect(liveSpools(), initialSpools,
      reason: 'success, damaged input and cancellation release staging'));

    final payload = Uint8List.fromList(List.generate(
      kMaxStoredFileBytes + ContentManifest.defaultPieceSize, (i) => i % 251,
    ));
    final manifest = ContentManifest.fromBytes('large-fixture.bin', payload);
    final id = manifest.contentId;
    Future<Uint8List> archive({Uint8List? fileBytes}) => _archiveRecords([
      TransferRecord(
        kind: TransferRecordKind.file,
        meta: {'id': '$kContentManifestFilePrefix$id'},
        payload: utf8.encode(jsonEncode(manifest.toJson())),
      ),
      TransferRecord(
        kind: TransferRecordKind.file,
        meta: {'id': id},
        payload: fileBytes ?? payload,
      ),
    ]);

    Stream<List<int>> chunks(Uint8List bytes, {
      Future<void> Function(int offset)? beforeRead,
    }) async* {
      const size = 64 * 1024;
      for (var i = 0; i < bytes.length; i += size) {
        await beforeRead?.call(i);
        yield Uint8List.sublistView(bytes, i, (i + size).clamp(0, bytes.length));
      }
    }

    Future<Storage> opened() async {
      final target = FakeHvContainer().storage();
      await target.open(password: 'fixture', createIfMissing: true);
      addTearDown(target.close);
      return target;
    }

    DataImporter importer(Storage target) => DataImporter(
      storage: target, appliers: _Collector().appliers, selfNodeIdHex: hexOf(1),
    );

    test('verifies the whole archive before publishing file pieces', () async {
      final target = await opened();
      final bytes = await archive();
      var checkedBeforeEnd = false;
      final report = await importer(target).run(bytes: chunks(bytes,
        beforeRead: (offset) async {
          if (offset > manifest.pieceSize && offset < bytes.length ~/ 2) {
            checkedBeforeEnd = true;
            expect(liveSpools().difference(initialSpools), isNotEmpty);
            expect(await target.readFileRange(id, 0, manifest.pieceLength(0)),
              isNull);
            expect(await target.hasFile(id), false);
          }
        },
      ));
      expect(checkedBeforeEnd, true);
      expect(report.filesAdded, 2);
      expect(await target.hasFile(id), true);
      expect(await target.fileSize(id), payload.length);
      for (var i = 0; i < manifest.pieceCount; i++) {
        final first = i * manifest.pieceSize;
        expect(await target.readFileRange(id, first, manifest.pieceLength(i)),
          Uint8List.sublistView(payload, first, first + manifest.pieceLength(i)));
      }
    });

    test('truncation publishes no pieces and retry completes it',
        () async {
      final target = await opened();
      final bytes = await archive();
      final cut = Uint8List.sublistView(bytes, 0, bytes.length - payload.length ~/ 2);
      final restore = importer(target);
      await expectLater(restore.run(bytes: chunks(cut)),
        throwsA(isA<ImportInterrupted>()
          .having((e) => e.partial.filesAdded, 'manifest only', 1)
          .having((e) => e.cause, 'failure', isA<TransferException>()
            .having((e) => e.failure, 'code', TransferFailure.truncated))));
      expect(await target.hasFile(id), false);
      expect(await target.readFileRange(id, 0, manifest.pieceLength(0)), isNull);
      expect(await target.fileSize(id), isNull);
      final completed = await restore.run(bytes: chunks(bytes));
      expect(completed.filesAdded, 1);
      expect(await target.hasFile(id), true);
    });

    test('a damaged last piece never publishes the earlier pieces', () async {
      final target = await opened();
      final damaged = Uint8List.fromList(payload);
      damaged[damaged.length - 1] ^= 1;
      await expectLater(importer(target).run(bytes: chunks(await archive(fileBytes: damaged))),
        throwsA(isA<ImportInterrupted>()
          .having((e) => e.partial.filesAdded, 'manifest only', 1)
          .having((e) => e.cause, 'failure', isA<TransferException>()
            .having((e) => e.failure, 'code', TransferFailure.corrupt))));
      expect(await target.hasFile(id), false);
      expect(await target.fileSize(id), isNull);
      final last = manifest.pieceCount - 1;
      expect(await target.readFileRange(id, last * manifest.pieceSize,
        manifest.pieceLength(last)), isNull);
    });

    test('identity switch during a streamed file stops without a second error',
        () async {
      final target = await opened();
      final bytes = await archive();
      var current = true;
      final report = await importer(target).run(
        stillOurs: () => current,
        bytes: chunks(bytes, beforeRead: (offset) async {
          if (offset > manifest.pieceSize * 2) current = false;
        }),
      );
      expect(report.stoppedForIdentityChange, true);
      expect(report.filesAdded, 1);
      expect(await target.hasFile(id), false);
      expect(await target.fileSize(id), isNull);
    });
  });

  test('archive file records cannot create a master roster', () async {
    final out = BytesBuilder();
    final writer = await DataTransferWriter.open(
      sink: (b) async => out.add(b),
      header: TransferHeader(
        createdMs: 1,
        nodeIdHex: hexOf(1),
        includesIdentity: false,
        includesFiles: true,
        counts: {},
        fileBytes: 2,
      ),
    );
    await writer.add(
      TransferRecord(
        kind: TransferRecordKind.file,
        meta: {'id': 'master:roster.v2'},
        payload: Uint8List.fromList(utf8.encode('[]')),
      ),
    );
    await writer.close();
    final target = _Space();
    await expectLater(
      DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(out.takeBytes())),
      throwsA(
        isA<ImportInterrupted>().having(
          (e) => (e.cause as TransferException).failure,
          'failure',
          TransferFailure.corrupt,
        ),
      ),
    );
    expect(target.files, isEmpty);
  });


  /// An archive that stops part-way says what it already applied.
  ///
  /// A streaming import applies as it reads — that is what lets an archive
  /// larger than memory be merged at all — so a truncated file leaves real
  /// changes behind. They were reported as the same bare failure a file that
  /// was never readable gets, with nothing to say part of it had landed and
  /// nothing to say whether trying again was safe (report27 X10). It is: every
  /// record here is idempotent.
  test('a truncated archive reports what it managed to merge', () async {
    final archive = await _exportOf(_deviceWithHistory());
    // Cut it short well past the header, so records really do apply first.
    final cut = Uint8List.sublistView(archive, 0, (archive.length * 3) ~/ 4);

    final collector = _Collector();
    final target = _Space();
    Object? thrown;
    try {
      await DataImporter(
        storage: target,
        appliers: collector.appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(cut));
    } catch (e) {
      thrown = e;
    }

    expect(
      thrown,
      isA<ImportInterrupted>(),
      reason:
          'a truncated archive threw $thrown — the same shape a file that was '
          'never readable throws, with nothing about what had already landed',
    );
    final partial = (thrown! as ImportInterrupted).partial;
    expect(
      partial.syncEvents,
      greaterThan(0),
      reason:
          'the report says nothing was applied, and the appliers were handed '
          '${collector.events.length} events',
    );
    expect(
      partial.syncEvents,
      collector.events.length,
      reason: 'the count must be what actually reached the appliers',
    );
    expect(
      (thrown as ImportInterrupted).cause,
      isA<TransferException>(),
      reason: 'the reason it stopped has to travel with it',
    );
  });

  test('an OS read refusal retains the archive import counters', () async {
    final archive = await _exportOf(_deviceWithHistory());
    final collector = _Collector();
    const refused = FileSystemException(
      'read failed',
      '/chosen/archive',
      OSError('Permission denied', 13),
    );
    Stream<List<int>> input() async* {
      yield Uint8List.sublistView(archive, 0, (archive.length * 3) ~/ 4);
      throw refused;
    }

    await expectLater(
      DataImporter(
        storage: _Space(),
        appliers: collector.appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: input()),
      throwsA(
        isA<ImportInterrupted>()
            .having(
              (e) => e.partial.syncEvents,
              'applied entries',
              greaterThan(0),
            )
            .having(
              (e) => (e.cause as TransferReadFailure).error,
              'read refusal',
              same(refused),
            ),
      ),
    );
  });

  test('a destination write failure retains saved archive settings', () async {
    final header = TransferHeader(
      createdMs: 1,
      nodeIdHex: hexOf(1),
      includesIdentity: false,
      includesFiles: false,
    );
    final archive = utf8.encode(
      '$kDataTransferMagic\n${jsonEncode(header.toJson())}\n'
      '{"k":"setting","key":"nickname:claimed","v":"fixture"}\n'
      '{"k":"profile","displayName":"should not be applied"}\n'
      '{"k":"end"}\n',
    );
    const refused = FileSystemException(
      'write failed',
      '/storage/profile',
      OSError('No space left on device', 28),
    );
    final storage = _ProfileWriteFailureSpace(refused);
    final appliers = DeviceSyncAppliers();
    var settled = false;
    appliers.register((_) {}, settle: () async => settled = true);

    await expectLater(
      DataImporter(
        storage: storage,
        appliers: appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(archive)),
      throwsA(
        isA<ImportInterrupted>()
            .having(
              (error) => error.partial.settingsFilled,
              'saved settings',
              1,
            )
            .having(
              (error) => error.partial.profileFilled,
              'saved profile',
              false,
            )
            .having((error) => error.cause, 'write refusal', same(refused)),
      ),
    );
    expect(settled, isTrue);
    expect(storage.settings, {'nickname:claimed': 'fixture'});
    expect(storage.profile, isNull);
  });

  test(
    'a closed destination retains the report and settles admitted work',
    () async {
      final refused = StateError('Destination storage is closed');
      final appliers = DeviceSyncAppliers();
      var settled = false;
      appliers.register(
        (_) {},
        settle: () async => throw StateError('First settle failed'),
      );
      appliers.register((_) {}, settle: () async => settled = true);
      final storage = _ProfileWriteFailureSpace(refused);
      final header = TransferHeader(
        createdMs: 1,
        nodeIdHex: hexOf(1),
        includesIdentity: false,
        includesFiles: false,
      );
      final bytes = utf8.encode(
        '$kDataTransferMagic\n${jsonEncode(header.toJson())}\n'
        '{"k":"setting","key":"nickname:claimed","v":"fixture"}\n'
        '{"k":"profile","displayName":"refused"}\n'
        '{"k":"end"}\n',
      );
      await expectLater(
        DataImporter(
          storage: storage,
          appliers: appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(bytes)),
        throwsA(
          isA<ImportInterrupted>()
              .having(
                (error) => error.partial.settingsFilled,
                'saved settings',
                1,
              )
              .having((error) => error.cause, 'first failure', same(refused)),
        ),
      );
      expect(settled, isTrue);
      expect(storage.settings, {'nickname:claimed': 'fixture'});
    },
  );

  for (final (valid, destinationRefusal) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test('a source close refusal preserves the archive outcome '
        '(valid=$valid, destination refused=$destinationRefusal)', () async {
      final header = TransferHeader(
        createdMs: 1,
        nodeIdHex: hexOf(1),
        includesIdentity: false,
        includesFiles: false,
      );
      final cloud = _Cloud({DeviceSyncKind.cloudEntry});
      final row = _cloudRow(DeviceSyncKind.cloudEntry, 'saved item');
      final cloudRecord = jsonEncode({'k': 'sync', 'b': row.toBody()});
      final bytes = utf8.encode(
        '$kDataTransferMagic\n${jsonEncode(header.toJson())}\n'
        '{"k":"setting","key":"nickname:claimed","v":"fixture"}\n'
        '$cloudRecord\n'
        '${destinationRefusal ? '{"k":"profile","displayName":"refused"}\n' : ''}'
        '${valid ? '{"k":"end"}' : '{"k":7}'}\n',
      );
      const readFailure = FileSystemException(
        'cannot close archive',
        '/chosen/archive',
        OSError('I/O error', 5),
      );
      const writeFailure = FileSystemException('cannot write profile');
      var cancelled = 0;
      final stream = StreamController<List<int>>(
        onCancel: () async {
          cancelled++;
          throw readFailure;
        },
      );
      stream.add(bytes);
      addTearDown(stream.close);
      final storage = destinationRefusal
          ? _ProfileWriteFailureSpace(writeFailure)
          : _Space();
      await expectLater(
        DataImporter(
          storage: storage,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
          cloud: [cloud],
        ).run(bytes: stream.stream),
        throwsA(
          isA<ImportInterrupted>()
              .having(
                (error) => error.partial.settingsFilled,
                'saved settings',
                1,
              )
              .having(
                (error) => error.partial.cloudRowsAdopted,
                'saved cloud rows',
                destinationRefusal ? 0 : 1,
              )
              .having(
                (error) => error.cause,
                'first failure',
                destinationRefusal
                    ? same(writeFailure)
                    : valid
                    ? isA<TransferReadFailure>().having(
                        (e) => e.error,
                        'close failure',
                        same(readFailure),
                      )
                    : isA<TransferException>().having(
                        (e) => e.failure,
                        'format failure',
                        TransferFailure.corrupt,
                      ),
              ),
        ),
      );
      expect(cancelled, 1);
      expect(
        cloud.adopted.map((event) => event.key),
        destinationRefusal ? isEmpty : [row.key],
      );
      expect(storage.settings, {'nickname:claimed': 'fixture'});
    });
  }

  for (final truncated in [false, true]) {
    test('a cloud destination write failure retains import progress '
        '(truncated: $truncated)', () async {
      final archive = await _exportOf(
        _Space()..settings['nickname:claimed'] = 'fixture',
        cloud: [
          _Cloud(
            {DeviceSyncKind.cloudEntry},
            [_cloudRow(DeviceSyncKind.cloudEntry, 'item')],
          ),
        ],
      );
      final lines = utf8.decode(archive).trimRight().split('\n');
      expect(jsonDecode(lines.last), containsPair('k', 'end'));
      final input = truncated
          ? utf8.encode('${lines.take(lines.length - 1).join('\n')}\n')
          : archive;
      const refused = FileSystemException('cloud write failed');
      final cloud = _CloudWriteFailure(refused);
      final appliers = DeviceSyncAppliers();
      var settled = false;
      appliers.register((_) {}, settle: () async => settled = true);

      await expectLater(
        DataImporter(
          storage: _Space(),
          appliers: appliers,
          selfNodeIdHex: hexOf(1),
          cloud: [cloud],
        ).run(bytes: Stream.value(input)),
        throwsA(
          isA<ImportInterrupted>()
              .having(
                (error) => error.partial.settingsFilled,
                'saved settings',
                1,
              )
              .having(
                (error) => error.partial.cloudRowsAdopted,
                'saved cloud rows',
                0,
              )
              .having(
                (error) => error.cause,
                'first failure',
                truncated
                    ? isA<TransferException>().having(
                        (error) => error.failure,
                        'failure',
                        TransferFailure.truncated,
                      )
                    : same(refused),
              ),
        ),
      );
      expect(cloud.attempts, 1);
      expect(settled, isTrue);
    });
  }

  test(
    'malformed metadata retains the report of applied archive settings',
    () async {
      final header = TransferHeader(
        createdMs: 1,
        nodeIdHex: hexOf(1),
        includesIdentity: false,
        includesFiles: false,
      );
      final archive = utf8.encode(
        '$kDataTransferMagic\n${jsonEncode(header.toJson())}\n'
        '{"k":"setting","key":"nickname:claimed","v":"fixture"}\n'
        '{"k":7}\n'
        '{"k":"profile","displayName":"should not be applied"}\n'
        '{"k":"end"}\n',
      );
      final storage = _Space();
      await expectLater(
        DataImporter(
          storage: storage,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(archive)),
        throwsA(
          isA<ImportInterrupted>()
              .having(
                (error) => error.partial.settingsFilled,
                'saved settings',
                1,
              )
              .having(
                (error) => error.cause,
                'cause',
                isA<TransferException>().having(
                  (error) => error.failure,
                  'failure',
                  TransferFailure.corrupt,
                ),
              ),
        ),
      );
      expect(storage.settings, {'nickname:claimed': 'fixture'});
      expect(storage.profile, isNull);
    },
  );

  test('an invalid identity payload is reported as corrupt', () async {
    final header = TransferHeader(
      createdMs: 1,
      nodeIdHex: hexOf(1),
      includesIdentity: true,
      includesFiles: false,
    );
    final output = BytesBuilder();
    final writer = await DataTransferWriter.open(
      sink: (bytes) async => output.add(bytes),
      header: header,
    );
    await writer.add(
      TransferRecord(
        kind: TransferRecordKind.identity,
        payload: Uint8List.fromList([0xff]),
      ),
    );
    await writer.close();
    await expectLater(
      DataImporter.readIdentity(Stream.value(output.takeBytes())),
      throwsA(
        isA<TransferException>().having(
          (error) => error.failure,
          'failure',
          TransferFailure.corrupt,
        ),
      ),
    );
  });

  /// A write that threw is not a merge that finished.
  ///
  /// The apply gate survives a failed write on purpose — it must not poison
  /// the slot behind it — and the count stopped there. `settle` returned
  /// normally, the importer reported a merge, and the screen said so with part
  /// of the archive not on disk. The only counter beside it,
  /// `unconfirmedAppliers`, is about appliers that cannot report at all, which
  /// is a different fact (report27 X06).
  test('a merge whose writes failed says so', () async {
    final archive = await _exportOf(_deviceWithHistory());
    final gate = DeviceSyncApplyGate();
    final report = await DataImporter(
      storage: _Space(),
      appliers: DeviceSyncAppliers()
        ..register(
          (event, {attachmentThumb}) async {
            gate.offer(event, () => () async {
              throw StateError('the disk said no');
            });
          },
          settle: gate.settle,
          failures: () => gate.failedApplies,
        ),
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));

    expect(
      report.syncEvents,
      greaterThan(3),
      reason: 'premise: the archive has to carry events to fail on',
    );
    expect(
      report.failedApplies,
      report.syncEvents,
      reason:
          'every write threw and the report counts ${report.failedApplies} of '
          'them — a merge that reports success with nothing written is the one '
          'outcome a person cannot act on',
    );
  });

  test('an import stops when the identity it belongs to is switched away', () async {
    // The appliers are an app-wide registry that a switch re-populates, so an
    // import that ran on past one sent the REST of somebody's archive into the
    // identity they had just moved to (report27 X02).
    final archive = await _exportOf(_deviceWithHistory());
    final target = _Space();
    final collector = _Collector();

    // What a full import applies, for comparison.
    final wholeTarget = _Space();
    final wholeCollector = _Collector();
    final whole = await DataImporter(
      storage: wholeTarget,
      appliers: wholeCollector.appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));
    expect(whole.syncEvents, greaterThan(3), reason: 'nothing to cut short');

    var ours = true;
    final report = await DataImporter(
      storage: target,
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
    ).run(
      bytes: Stream.value(archive),
      // Ours for the first three records, somebody else's after that.
      stillOurs: () => ours,
      onProgress: (records) {
        if (records == 4) ours = false;
      },
    );

    expect(
      report.syncEvents,
      lessThan(whole.syncEvents),
      reason: 'the rest of the archive went into the identity switched TO',
    );
    expect(report.syncEvents, lessThanOrEqualTo(3));
    expect(report.stoppedForIdentityChange, isTrue);
    expect(
      collector.events.length,
      lessThan(wholeCollector.events.length),
      reason: 'the appliers kept receiving records after the switch',
    );
  });

  test(
    'an identity switch during a storage read prevents the following write',
    () async {
      final header = TransferHeader(
        createdMs: 1,
        nodeIdHex: hexOf(1),
        includesIdentity: false,
        includesFiles: false,
      );
      final bytes = utf8.encode(
        '$kDataTransferMagic\n${jsonEncode(header.toJson())}\n'
        '{"k":"setting","key":"nickname:claimed","v":"preserved"}\n'
        '{"k":"profile","displayName":"too late"}\n'
        '{"k":"end"}\n',
      );
      var ours = true;
      final storage = _ProfileReadBoundarySpace(() => ours = false);
      final report = await DataImporter(
        storage: storage,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(bytes), stillOurs: () => ours);

      expect(report.settingsFilled, 1);
      expect(report.stoppedForIdentityChange, isTrue);
      expect(storage.settings, {'nickname:claimed': 'preserved'});
      expect(report.profileFilled, isFalse);
      expect(storage.profile, isNull);
    },
  );

  test(
    'an import settles its original applier after a switch and drops buffered rows',
    () async {
      final header = TransferHeader(
        createdMs: 1,
        nodeIdHex: hexOf(1),
        includesIdentity: false,
        includesFiles: false,
      );
      final cloudRow = _cloudRow(DeviceSyncKind.cloudEntry, 'queued');
      final syncRow = DeviceSyncEvent(
        kind: DeviceSyncKind.contactUp,
        key: hexOf(3),
        tsMs: 1,
        payload: const {},
      );
      String line(DeviceSyncEvent row) =>
          jsonEncode({'k': 'sync', 'b': row.toBody()});
      final bytes = utf8.encode(
        '$kDataTransferMagic\n${jsonEncode(header.toJson())}\n'
        '${line(cloudRow)}\n${line(syncRow)}\n{"k":"end"}\n',
      );
      final cloud = _Cloud({DeviceSyncKind.cloudEntry});
      final appliers = DeviceSyncAppliers();
      var ours = true, oldSettled = false, newSettled = false;
      var remainingOld = 0, deliveredToNew = 0;
      late final void Function() removeFirst, removeSecond;
      removeFirst = appliers.register((_) async {
        await Future<void>.value();
        ours = false;
        removeFirst();
        removeSecond();
        appliers.register(
          (_) => deliveredToNew++,
          settle: () async => newSettled = true,
        );
      }, settle: () async => oldSettled = true);
      removeSecond = appliers.register((_) => remainingOld++);
      final report = await DataImporter(
        storage: _Space(),
        appliers: appliers,
        cloud: [cloud],
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(bytes), stillOurs: () => ours);

      expect(report.syncEvents, 1);
      expect(report.stoppedForIdentityChange, isTrue);
      expect(remainingOld, 0);
      expect(deliveredToNew, 0);
      expect(oldSettled, isTrue);
      expect(newSettled, isFalse);
      expect(report.cloudRowsAdopted, 0);
      expect(cloud.adopted, isEmpty);
    },
  );

  test('an archive never outranks what a live device already decided', () async {
    // The exporter stamped mirrored settings and contact status with the
    // moment of EXPORT, so importing an archive from a device that had been
    // offline for a month made every stale value the newest the fold had seen:
    // `accepted` could go back to `blocked`, with nothing said (report27 X05).
    // Nothing records when a status was actually decided, so the archive's
    // events carry an order, not a clock — and lose to every real one.
    final archive = await _exportOf(_deviceWithHistory());
    final reader = await DataTransferReader.open(Stream.value(archive));
    final stamps = <int>[];
    await for (final record in reader.records()) {
      if (record.kind != TransferRecordKind.sync) continue;
      final body = jsonDecode(record.meta['b'] as String) as Map;
      final kind = body['k'];
      if (kind != 'settingSet' && kind != 'contactUp') continue;
      stamps.add(body['ts'] as int);
    }

    expect(stamps, isNotEmpty, reason: 'nothing was exported to check');
    // 5000 is this harness's export clock; a real device stamps in
    // milliseconds since 1970. Either would outrank a live decision.
    expect(
      stamps.every((ts) => ts < 5000),
      isTrue,
      reason:
          'an archived setting or contact status can overwrite a newer one '
          'on the device it is imported into',
    );
    // And the order WITHIN the archive still holds, or two events about one
    // key fold in the wrong order.
    expect(stamps, equals([...stamps]..sort()));
  });

  test('archive carries portable logical read state', () async {
    final source = _deviceWithHistory();
    final peer = hexOf(3);
    source.logicalReadMarks[peer] = {peer: 9};
    final archive = await _exportOf(source);
    final collector = _Collector();
    await DataImporter(
      storage: _Space(),
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));
    final event = collector.events.singleWhere(
      (e) => e.kind == DeviceSyncKind.readPosition,
    );
    expect(deviceReadPosition(event)?.seq, 9);
  });

  test('everything the device holds leaves as events the other side knows', () async {
    final archive = await _exportOf(_deviceWithHistory());

    final target = _Space();
    final collector = _Collector();
    final report = await DataImporter(
      storage: target,
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));

    final kinds = collector.events.map((e) => e.kind).toSet();
    expect(kinds, contains(DeviceSyncKind.msgMirror));
    expect(kinds, contains(DeviceSyncKind.contactUp));
    expect(kinds, contains(DeviceSyncKind.readMark));
    expect(kinds, contains(DeviceSyncKind.callLog));
    expect(kinds, contains(DeviceSyncKind.settingSet));

    // Both messages, keyed by message id and stamped with their own time —
    // which is what lets the receiving side order them against its own.
    final mirrors = collector.events
        .where((e) => e.kind == DeviceSyncKind.msgMirror)
        .toList();
    expect(mirrors.map((e) => e.key).toSet(), {'m1', 'm2'});
    expect(mirrors.firstWhere((e) => e.key == 'm2').tsMs, 2000);

    // Contacts travel under TWO keys — preferences under the peer's id and
    // the relationship status under 's:<id>' — exactly as the live emit does,
    // so an alias edit and a block cannot overwrite one another. Asserted by
    // the KEY, because an event of the right KIND with the wrong key is the
    // shape this got wrong: a literal 's:$peerHex' put every contact in one
    // slot, where the fold keeps one of them.
    final contactKeys = collector.events
        .where((e) => e.kind == DeviceSyncKind.contactUp)
        .map((e) => e.key)
        .toSet();
    final peerHex = hexOf(3);
    expect(contactKeys, contains(peerHex));
    expect(contactKeys, contains('s:$peerHex'));
    for (final key in contactKeys) {
      expect(
        key,
        isNot(contains(r'$')),
        reason: 'a key that still holds a template is not a key',
      );
    }

    // The read mark carries the WATERMARK, not the export time.
    final mark = collector.events.firstWhere(
      (e) => e.kind == DeviceSyncKind.readMark,
    );
    expect(mark.tsMs, 2000);

    // A synced setting travels as an event; a machine-local one does not, and
    // an identity-level one lands as a setting the target did not have.
    expect(
      collector.events
          .where((e) => e.kind == DeviceSyncKind.settingSet)
          .map((e) => e.key),
      ['locale'],
    );
    expect(target.settings['nickname:claimed'], contains('ann'));
    // A window size belongs to the machine it was measured on. It used to
    // travel — every non-synced key did — and carrying it would point one
    // device at another device's idea of its own screen.
    expect(target.settings['window_width'], isNull);

    expect(target.files['file-1'], isNotNull);
    expect(utf8.decode(target.files['file-1']!), 'an attachment');
    expect(report.filesAdded, 1);
    expect(report.profileFilled, isTrue);
    expect(target.profile?.displayName, 'Ann');
  });

  test('importing the same archive twice adds nothing the second time', () async {
    final archive = await _exportOf(_deviceWithHistory());
    final target = _Space();
    final collector = _Collector();
    final importer = DataImporter(
      storage: target,
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
    );

    final first = await importer.run(bytes: Stream.value(archive));
    final second = await importer.run(bytes: Stream.value(archive));

    expect(first.filesAdded, 1);
    expect(second.filesAdded, 0, reason: 'the bytes were already here');
    expect(second.filesAlreadyHere, 1);
    expect(second.settingsFilled, 0, reason: 'nothing was missing any more');
    expect(second.settingsKept, greaterThan(0));

    // The events were delivered twice, and that is fine: folded the way the
    // live path folds them, twice as many events collapse onto the same slots.
    final folded = foldDeviceSync(collector.events);
    final half = foldDeviceSync(
      collector.events.take(collector.events.length ~/ 2),
    );
    expect(
      folded.length,
      half.length,
      reason: 'a second import must converge on the same state, not double it',
    );
  });

  /// report27 X08 — groups leave in the archive and arrive on the other side.
  ///
  /// The archive used to carry conversations, settings, the call journal and
  /// files, while the screen offered to save "everything this identity has".
  /// Groups and Spaces were not in it at all, so a person who kept a backup and
  /// lost the device lost every group in it and had no way to know beforehand.
  test('groups leave in the archive and land on the other side', () async {
    final source = _Groups({
      'aa' * 32: jsonEncode({'id': 'one'}),
      'bb' * 32: jsonEncode({'id': 'two'}),
    });
    final archive = await _exportOf(_deviceWithHistory(), groups: source);

    final destination = _Groups({});
    final report = await DataImporter(
      storage: _Space(),
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
      groups: destination,
    ).run(bytes: Stream.value(archive));

    expect(
      destination.restored,
      ['one', 'two'],
      reason: 'the archive carried no groups, or the importer dropped them',
    );
    expect(report.groupsRestored, 2);
    expect(report.groupsRefused, 0);
  });

  /// A group that cannot be put back is COUNTED, never dropped in silence.
  ///
  /// A group missing afterwards looks exactly like a group the archive never
  /// carried, and the two call for opposite things from the person: try again,
  /// or stop looking.
  test('a group the far side refuses is reported, not silently lost', () async {
    final source = _Groups({
      'aa' * 32: jsonEncode({'id': 'one'}),
      'bb' * 32: jsonEncode({'id': 'two'}),
    });
    final archive = await _exportOf(_deviceWithHistory(), groups: source);

    final destination = _Groups({})..refuse.add('two');
    final refusing = await DataImporter(
      storage: _Space(),
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
      groups: destination,
    ).run(bytes: Stream.value(archive));
    expect(
      refusing.groupsRestored,
      1,
      reason: 'a group the far side refused was counted as restored',
    );
    expect(refusing.groupsRefused, 1, reason: 'a refusal must be counted');

    // And an import with no group layer at all says so too, rather than
    // reporting an archive that carried groups as one that carried none.
    final blind = await DataImporter(
      storage: _Space(),
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));
    expect(blind.groupsRestored, 0);
    expect(
      blind.groupsRefused,
      2,
      reason:
          'an import that cannot reach the group layer reported the groups as '
          'absent instead of as unapplied',
    );
  });

  /// report27 X08 — the cloud tree travels, and reaches the layer that owns it.
  ///
  /// Cloud rows ride the same `sync` record everything else does, but NO
  /// applier applies them: the bridge has an explicit arm saying the cloud
  /// services do. Handing them to the appliers anyway would have counted them
  /// as merged and dropped them.
  test('cloud rows reach the layer that claims them', () async {
    final source = _Cloud(
      {DeviceSyncKind.cloudEntry, DeviceSyncKind.cloudFolder},
      [
        _cloudRow(DeviceSyncKind.cloudEntry, 'item-1'),
        _cloudRow(DeviceSyncKind.cloudFolder, 'folder-1'),
      ],
    );
    final shares = _Cloud({DeviceSyncKind.cloudCapability}, [
      _cloudRow(DeviceSyncKind.cloudCapability, 'share-1'),
    ]);
    final archive = await _exportOf(
      _deviceWithHistory(),
      cloud: [source, shares],
    );

    final index = _Cloud({
      DeviceSyncKind.cloudEntry,
      DeviceSyncKind.cloudFolder,
    });
    final registry = _Cloud({DeviceSyncKind.cloudCapability});
    final collector = _Collector();
    final report = await DataImporter(
      storage: _Space(),
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
      cloud: [index, registry],
    ).run(bytes: Stream.value(archive));

    // Asked FIRST, because it is what separates "went to the wrong place"
    // from "never left": a row that reached the appliers is a row this import
    // counted as merged and dropped.
    expect(
      collector.events.map((e) => e.kind),
      isNot(contains(DeviceSyncKind.cloudEntry)),
      reason:
          'a cloud row went to the appliers, which apply none of them — it '
          'would be counted as merged and dropped',
    );
    expect(
      index.adopted.map((e) => e.key),
      ['item-1', 'folder-1'],
      reason: 'the cloud index rows did not reach the index',
    );
    expect(
      registry.adopted.map((e) => e.key),
      ['share-1'],
      reason: 'a share grant went to the wrong layer, or to none',
    );
    expect(report.cloudRowsAdopted, 3);
  });

  /// With no cloud layer wired, the rows are REFUSED, never counted as merged.
  ///
  /// The two look identical afterwards — a tree that is not there — and call
  /// for opposite things from the person.
  test('cloud rows with nobody to take them are reported, not merged', () async {
    final archive = await _exportOf(
      _deviceWithHistory(),
      cloud: [
        _Cloud({DeviceSyncKind.cloudEntry}, [
          _cloudRow(DeviceSyncKind.cloudEntry, 'item-1'),
          _cloudRow(DeviceSyncKind.cloudEntry, 'item-2'),
        ]),
      ],
    );

    final blind = await DataImporter(
      storage: _Space(),
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));
    expect(blind.cloudRowsAdopted, 0);
    expect(
      blind.cloudRowsRefused,
      2,
      reason:
          'an import with no cloud layer reported the tree as absent instead '
          'of as unapplied',
    );

    // And a layer that does not claim the kind is the same case: the row was
    // carried and nobody took it.
    final wrongLayer = await DataImporter(
      storage: _Space(),
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
      cloud: [_Cloud({DeviceSyncKind.cloudCapability})],
    ).run(bytes: Stream.value(archive));
    expect(wrongLayer.cloudRowsAdopted, 0);
    expect(
      wrongLayer.cloudRowsRefused,
      2,
      reason:
          'a row no wired layer claims was carried and nobody took it, and '
          'the report said nothing — the same silence as having no layer',
    );
  });

  /// report27 X08 — a content manifest travels even when the bytes do not.
  ///
  /// `mf:<cid>` is how a piecewise-stored blob is read back and how a device
  /// knows the content exists at all. It is a few hundred bytes and it was in
  /// neither half of the archive: not a settings key (the allowlist is one
  /// entry) and not a content id (`storedContentIds` holds bare cids). So a
  /// restored device had the bytes and nothing describing them, and an archive
  /// without files said nothing about what this identity had.
  test('content manifests travel, with or without the bytes', () async {
    final space = _deviceWithHistory();
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final manifest = ContentManifest.fromBytes('attachment.bin', bytes);
    final cid = manifest.contentId;
    space.files[cid] = bytes;
    space.files['$kContentManifestFilePrefix$cid'] = Uint8List.fromList(
      utf8.encode(jsonEncode(manifest.toJson())),
    );

    final withoutFiles = await _exportOf(space, includeFiles: false);
    final lean = _Space();
    await DataImporter(
      storage: lean,
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(withoutFiles));
    expect(
      lean.files.keys,
      contains('$kContentManifestFilePrefix$cid'),
      reason:
          'an archive without files carried nothing about this content at '
          'all, so the restored device cannot even ask a peer for it',
    );
    expect(
      lean.files.keys,
      isNot(contains(cid)),
      reason: 'and the bytes must NOT ride along in a no-files export',
    );

    // With the files, both travel.
    final whole = await _exportOf(space);
    final full = _Space();
    final report = await DataImporter(
      storage: full,
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(whole));
    expect(full.files.keys, containsAll([cid, '$kContentManifestFilePrefix$cid']));
    expect(report.filesAdded, greaterThanOrEqualTo(2));
  });

  test(
    'malformed profile metadata does not abort remaining import records',
    () async {
      for (final meta in [
        <String, Object?>{'displayName': 42},
        <String, Object?>{
          'username': <String>['bad'],
        },
      ]) {
        final bytes = BytesBuilder();
        final writer = await DataTransferWriter.open(
          sink: (b) async => bytes.add(b),
          header: TransferHeader(
            createdMs: 1,
            nodeIdHex: hexOf(1),
            includesIdentity: false,
            includesFiles: false,
          ),
        );
        await writer.add(
          TransferRecord(kind: TransferRecordKind.profile, meta: meta),
        );
        await writer.add(
          const TransferRecord(
            kind: TransferRecordKind.setting,
            meta: {'key': 'nickname:claimed', 'v': 'after malformed profile'},
          ),
        );
        await writer.close();
        final target = _Space();
        final report = await DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(bytes.toBytes()));
        expect(report.profileFilled, isFalse);
        expect(target.profile, isNull);
        expect(target.settings['nickname:claimed'], 'after malformed profile');
      }
    },
  );

  test('the profile is filled, never overwritten', () async {
    final archive = await _exportOf(_deviceWithHistory());
    final target = _Space()
      ..profile = const UserProfile(displayName: 'Already Here', username: 'me');

    await DataImporter(
      storage: target,
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));

    expect(target.profile?.displayName, 'Already Here');
    expect(target.profile?.username, 'me');
  });

  test('a setting this device already has is kept', () async {
    final archive = await _exportOf(_deviceWithHistory());
    final target = _Space()..settings['nickname:claimed'] = '{"name":"mine"}';

    final report = await DataImporter(
      storage: target,
      appliers: _Collector().appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive));

    expect(target.settings['nickname:claimed'], '{"name":"mine"}');
    expect(report.settingsKept, greaterThan(0));
  });

  test('an archive from another identity is refused before anything lands', () async {
    final archive = await _exportOf(_deviceWithHistory());
    final target = _Space();

    await expectLater(
      DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(2), // a different identity
      ).run(bytes: Stream.value(archive)),
      throwsA(
        isA<ImportRefused>().having(
          (e) => e.reason,
          'reason',
          ImportRefusal.otherIdentity,
        ),
      ),
    );
    expect(target.files, isEmpty, reason: 'nothing may be applied on refusal');
    expect(target.settings, isEmpty);
  });

  test(
    'a conflicting key in an exported archive reports the profile already saved',
    () async {
      final archive = await _exportOf(
        _deviceWithHistory(),
        includeIdentity: true,
      );
      final target = _Space(nodeConfig: '[identity]\nkey = "mine"\n');

      await expectLater(
        DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(archive)),
        throwsA(
          isA<ImportInterrupted>()
              .having((e) => e.partial.profileFilled, 'saved profile', isTrue)
              .having(
                (e) => e.cause,
                'reason',
                isA<ImportRefused>().having(
                  (e) => e.reason,
                  'reason',
                  ImportRefusal.identityWouldBeReplaced,
                ),
              ),
        ),
      );
      expect(target.nodeConfig, contains('mine'), reason: 'never replaced');
      expect(
        target.profile?.displayName,
        _deviceWithHistory().profile?.displayName,
      );
      expect(target.settings, isEmpty);
    },
  );

  test(
    'a late key refusal settles prior sync work and discards buffered cloud rows',
    () async {
      final out = BytesBuilder();
      final writer = await DataTransferWriter.open(
        sink: (bytes) async => out.add(bytes),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: true,
          includesFiles: false,
        ),
      );
      final sync = DeviceSyncEvent(
        kind: DeviceSyncKind.contactUp,
        key: hexOf(3),
        tsMs: 1,
        payload: const {},
      );
      for (final event in [
        sync,
        _cloudRow(DeviceSyncKind.cloudEntry, 'queued'),
      ]) {
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.sync,
            meta: {'b': event.toBody()},
          ),
        );
      }
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.identity,
          payload: utf8.encode('[identity]\nkey = "different"'),
        ),
      );
      await writer.add(
        const TransferRecord(
          kind: TransferRecordKind.setting,
          meta: {'key': 'nickname:claimed', 'v': 'later'},
        ),
      );
      await writer.close();

      final cloud = _Cloud({DeviceSyncKind.cloudEntry});
      final target = _Space(nodeConfig: '[identity]\nkey = "mine"');
      final delivered = <DeviceSyncEvent>[];
      var settled = false;
      final appliers = DeviceSyncAppliers()
        ..register(delivered.add, settle: () async => settled = true);
      await expectLater(
        DataImporter(
          storage: target,
          appliers: appliers,
          selfNodeIdHex: hexOf(1),
          cloud: [cloud],
        ).run(bytes: Stream.value(out.takeBytes())),
        throwsA(
          isA<ImportInterrupted>()
              .having((e) => e.partial.syncEvents, 'dispatched entries', 1)
              .having((e) => e.partial.cloudRowsAdopted, 'saved cloud rows', 0)
              .having((e) => e.cause, 'original refusal', isA<ImportRefused>()),
        ),
      );
      expect(settled, isTrue);
      expect(delivered.map((event) => event.key), [sync.key]);
      expect(cloud.adopted, isEmpty);
      expect(target.nodeConfig, '[identity]\nkey = "mine"');
      expect(target.settings, isEmpty);
    },
  );

  test('a fresh device adopts the identity the archive carries', () async {
    final archive = await _exportOf(_deviceWithHistory(), includeIdentity: true);
    final target = _Space();

    final report = await DataImporter(
      storage: target,
      appliers: _Collector().appliers,
      selfNodeIdHex: '', // nothing here yet
    ).run(bytes: Stream.value(archive));

    expect(report.identityAdopted, isTrue);
    expect(target.nodeConfig, contains('secret'));
  });

  group('what an identity may replace', () {
    // The refusal stands for one rule: an archive must never put ANOTHER
    // device's node key onto this one, because two devices of an identity
    // sharing a key are one node. It used to enforce that by counting — any
    // stored identity refused any archive carrying one — which is stricter
    // than the rule and strict enough to break the only route the app has for
    // restoring an identity from an archive: adopt the key on a clean install,
    // then merge the rest of the SAME file once there is a session. The second
    // step met its own first step and called it a clone.
    const toml = '[identity]\nkey = "mine"';

    Future<Uint8List> identityArchive() async {
      final out = BytesBuilder();
      final w = await DataTransferWriter.open(
        sink: (b) async => out.add(b),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: true,
          includesFiles: false,
        ),
      );
      await w.add(
        TransferRecord(
          kind: TransferRecordKind.identity,
          payload: Uint8List.fromList(utf8.encode(toml)),
        ),
      );
      await w.close();
      return out.toBytes();
    }

    test('the key this device already runs on is adopted again as a no-op', () async {
      final bytes = await identityArchive();
      final target = _Space(nodeConfig: toml);
      final report = await DataImporter(
        storage: target,
        appliers: DeviceSyncAppliers()..register((_, {attachmentThumb}) async {}),
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(bytes));
      expect(report.identityAdopted, isTrue);
      expect(
        target.nodeConfig,
        toml,
        reason: 'nothing was replaced, so nothing may have changed',
      );
    });

    test('a DIFFERENT key for the same identity is still refused', () async {
      // The clone this guard exists for: same identity, another device's key.
      final bytes = await identityArchive();
      final target = _Space(nodeConfig: '[identity]\nkey = "another device"');
      await expectLater(
        DataImporter(
          storage: target,
          appliers: DeviceSyncAppliers()
            ..register((_, {attachmentThumb}) async {}),
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(bytes)),
        throwsA(
          isA<ImportRefused>().having(
            (e) => e.reason,
            'reason',
            ImportRefusal.identityWouldBeReplaced,
          ),
        ),
      );
      expect(target.nodeConfig, '[identity]\nkey = "another device"');
    });

    test('the identity can be read out without applying anything', () async {
      // What a clean install needs before it has a container: the key, with
      // nothing written and nothing merged.
      final bytes = await identityArchive();
      expect(
        await DataImporter.readIdentity(Stream.value(bytes)),
        toml,
      );
    });

    test('an archive with no identity reads as none, not as a failure', () async {
      final out = BytesBuilder();
      final w = await DataTransferWriter.open(
        sink: (b) async => out.add(b),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: false,
          includesFiles: false,
        ),
      );
      await w.close();
      expect(
        await DataImporter.readIdentity(Stream.value(out.toBytes())),
        isNull,
      );
    });
  });

  group('the header is a preview, not an authority (report24 CH-W3/CH-W4)', () {
    test('an identity record in a data-only archive is refused', () async {
      // The header says keys:false; the body carries one anyway. Written by
      // hand, because the exporter cannot produce this shape — which is the
      // point: an archive is a file, and a file says what its author wrote.
      final out = BytesBuilder();
      final w = await DataTransferWriter.open(
        sink: (b) async => out.add(b),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: false,
          includesFiles: false,
        ),
      );
      await w.add(
        TransferRecord(
          kind: TransferRecordKind.identity,
          payload: Uint8List.fromList(utf8.encode('[identity]\nkey = "theirs"')),
        ),
      );
      await w.close();

      final target = _Space(nodeConfig: '[identity]\nkey = "mine"');
      await expectLater(
        DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(out.takeBytes())),
        throwsA(isA<ImportRefused>()),
      );
      expect(
        target.nodeConfig,
        contains('mine'),
        reason: 'the identity in use may never be overwritten by a file',
      );
    });

    test('a fresh device still refuses an identity the header did not declare',
        () async {
      final out = BytesBuilder();
      final w = await DataTransferWriter.open(
        sink: (b) async => out.add(b),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: false, // the lie
          includesFiles: false,
        ),
      );
      await w.add(
        TransferRecord(
          kind: TransferRecordKind.identity,
          payload: Uint8List.fromList(utf8.encode('[identity]\nkey = "x"')),
        ),
      );
      await w.close();

      final target = _Space(); // nothing here at all
      await expectLater(
        DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: '',
        ).run(bytes: Stream.value(out.takeBytes())),
        throwsA(isA<ImportRefused>()),
      );
      expect(target.nodeConfig, isNull);
    });

    test('a settings record cannot plant key material', () async {
      final out = BytesBuilder();
      final w = await DataTransferWriter.open(
        sink: (b) async => out.add(b),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: false,
          includesFiles: false,
        ),
      );
      // The key that holds base64 master signing material, absent locally —
      // so no overwrite is needed, only a gap to fill.
      await w.add(
        const TransferRecord(
          kind: TransferRecordKind.setting,
          meta: {'key': 'node.master_key.v1', 'v': 'INJECTED'},
        ),
      );
      await w.add(
        const TransferRecord(
          kind: TransferRecordKind.setting,
          meta: {'key': 'ratchet.local_instance.v1', 'v': 'INJECTED'},
        ),
      );
      await w.close();

      final target = _Space();
      final report = await DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(out.takeBytes()));

      expect(target.settings['node.master_key.v1'], isNull);
      expect(target.settings['ratchet.local_instance.v1'], isNull);
      expect(report.settingsFilled, 0);
      expect(report.settingsRefused, 2, reason: 'refused, and said so');
    });

    test('the exporter does not write what the importer would refuse', () async {
      final space = _deviceWithHistory();
      space.settings['node.master_key.v1'] = 'SECRET';
      space.settings['ratchet.local_instance.v1'] = 'STATE';

      final archive = await _exportOf(space);
      final target = _Space();
      final report = await DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(archive));

      expect(
        utf8.decode(archive, allowMalformed: true),
        isNot(contains('SECRET')),
        reason: 'key material must not be in the file at all',
      );
      expect(report.settingsRefused, 0, reason: 'nothing to refuse on arrival');
      expect(target.settings['nickname:claimed'], isNotNull);
    });
  });

  test('an import with nothing listening is refused, not reported as done', () async {
    final archive = await _exportOf(_deviceWithHistory());

    await expectLater(
      DataImporter(
        storage: _Space(),
        appliers: DeviceSyncAppliers(), // nobody registered
        selfNodeIdHex: hexOf(1),
      ).run(bytes: Stream.value(archive)),
      throwsA(
        isA<ImportRefused>().having(
          (e) => e.reason,
          'reason',
          ImportRefusal.noAppliers,
        ),
      ),
    );
  });

  test('a sealed archive round-trips through the same merge', () async {
    final archive = await _exportOf(_deviceWithHistory(), password: 'pw');
    final target = _Space();
    final collector = _Collector();

    final report = await DataImporter(
      storage: target,
      appliers: collector.appliers,
      selfNodeIdHex: hexOf(1),
    ).run(bytes: Stream.value(archive), password: 'pw');

    expect(report.syncEvents, greaterThan(0));
    expect(utf8.decode(target.files['file-1']!), 'an attachment');
  });

  test('the plan counts what an export would carry, before it runs', () async {
    final plan = await DataExporter(
      storage: _deviceWithHistory(),
      nodeIdHex: hexOf(1),
      syncedSettingKeys: {'locale'},
    ).plan();

    // Only the settings that actually travel: the space also holds
    // `window_width`, which is this machine's, and the count used to include
    // it (report24 CH-W1).
    expect(plan.settings, 2, reason: 'locale (synced) + nickname:claimed');
    expect(plan.contacts, 1);
    expect(plan.messages, 2);
    expect(plan.callLogEntries, 1);
    expect(plan.files, 1);
    expect(plan.fileBytes, 13);
    expect(plan.estimatedBytesWithFiles, greaterThan(plan.estimatedBytesWithoutFiles));
    expect(plan.groups, 0, reason: 'this device has no group layer wired');
    expect(plan.cloudRows, 0);
  });

  /// report27 X08 — the preview counts the groups and the cloud tree too.
  ///
  /// It listed conversations, messages and calls while the screen offered
  /// "everything this identity has", so a person had no way to see beforehand
  /// that groups were not in the file. And a group's history DOMINATES the size
  /// of an archive that has one: a preview that leaves it out answers
  /// "megabytes" for a file that turns out to be gigabytes, which is the one
  /// question the preview is asked.
  test('the plan counts the groups and the cloud tree it will carry', () async {
    final body = jsonEncode({'id': 'one', 'pad': 'x' * 4000});
    final plan = await DataExporter(
      storage: _deviceWithHistory(),
      nodeIdHex: hexOf(1),
      syncedSettingKeys: {'locale'},
      groups: _Groups({'aa' * 32: body, 'bb' * 32: body}),
      cloud: [
        _Cloud({DeviceSyncKind.cloudEntry}, [
          _cloudRow(DeviceSyncKind.cloudEntry, 'item-1'),
        ]),
      ],
    ).plan();

    expect(plan.groups, 2, reason: 'both groups must be counted');
    expect(plan.cloudRows, 1);
    expect(
      plan.estimatedBytesWithoutFiles,
      greaterThan(2 * body.length),
      reason:
          'the size the person is shown ignores the groups, so an archive '
          'with a long history reads as a small file',
    );
  });

  group('the credential travels with the identity', () {
    // THE THIRD PLACE THE SAME ROOT SHOWED UP. The exporter wrote the node
    // config and the header called it "keys". But the address a person's
    // contacts hold comes from the hybrid master in the sovereign credential,
    // whose Falcon half is reproducible from nothing at all — so an archive
    // without it restored a device that talks on the right wire key and
    // answers where nobody writes. Measured in the field: "восстановилась
    // другая личность (другой node_id)".
    Uint8List credentialBytes() =>
        Uint8List.fromList(ascii.encode('XVSB') + List<int>.filled(120, 3));

    _Space deviceWithCredential() {
      final space = _deviceWithHistory();
      space.files[kSovereignBundleSetting] = credentialBytes();
      return space;
    }

    test(
      'an identity export refuses missing or unreadable local keys',
      () async {
        final unreadable = _UnreadableCredentialSpace();
        unreadable.files[kSovereignBundleSetting] = credentialBytes();
        unreadable.settings[kSovereignBundleSetting] = base64Encode(
          credentialBytes(),
        );
        for (final storage in [
          _Space(),
          _Space(nodeConfig: ' \n '),
          _deviceWithHistory()..files[kSovereignBundleSetting] = Uint8List(0),
          _deviceWithHistory()..files[kSovereignBundleSetting] = Uint8List(32),
          unreadable,
        ]) {
          var written = 0;
          final exporter = DataExporter(
            storage: storage,
            nodeIdHex: hexOf(1),
            syncedSettingKeys: {},
          );
          await expectLater(
            exporter.run(
              includeIdentity: true,
              sink: (bytes) async => written += bytes.length,
            ),
            throwsA(
              isA<DocumentExportException>().having(
                (error) => error.stage,
                'stage',
                'archive-identity',
              ),
            ),
          );
          expect(written, 0);
          final dataOnly = await _exportOf(storage);
          expect(
            await DataImporter.readIdentity(Stream.value(dataOnly)),
            isNull,
          );
        }
      },
    );

    test(
      'a linked device cannot back up its identity with only the device key',
      () async {
        final source = _deviceWithHistory();
        final exporter = DataExporter(
          storage: source,
          nodeIdHex: hexOf(1),
          localDeviceNodeIdHex: hexOf(2),
          syncedSettingKeys: {},
        );
        final out = BytesBuilder();
        Future<DataExportReport> export() => exporter.run(
          includeIdentity: true,
          sink: (bytes) async => out.add(bytes),
        );
        await expectLater(
          export(),
          throwsA(
            isA<DocumentExportException>().having(
              (error) => error.stage,
              'stage',
              'archive-identity',
            ),
          ),
        );
        expect(out.length, 0);

        source.settings[kSovereignBundleSetting] = base64Encode(
          credentialBytes(),
        );
        await export();
        expect(
          await DataImporter.readCredential(Stream.value(out.toBytes())),
          credentialBytes(),
        );
      },
    );

    test(
      'an empty credential record is a damaged archive, not a legacy backup',
      () async {
        final out = BytesBuilder();
        final writer = await DataTransferWriter.open(
          sink: (bytes) async => out.add(bytes),
          header: TransferHeader(
            createdMs: 1,
            nodeIdHex: hexOf(1),
            includesIdentity: true,
            includesFiles: false,
          ),
        );
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.identity,
            payload: utf8.encode('[identity]\nkey = "fixture"'),
          ),
        );
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.credential,
            payload: Uint8List(0),
          ),
        );
        await writer.close();
        final reader = await DataTransferReader.open(
          Stream.value(out.toBytes()),
        );
        try {
          await expectLater(
            DataImporter.readIdentityMaterial(reader),
            throwsA(
              isA<TransferException>().having(
                (error) => error.failure,
                'failure',
                TransferFailure.corrupt,
              ),
            ),
          );
        } finally {
          await reader.close();
        }
      },
    );

    test('a data-only archive cannot install a credential record', () async {
      final out = BytesBuilder();
      final writer = await DataTransferWriter.open(
        sink: (bytes) async => out.add(bytes),
        header: TransferHeader(
          createdMs: 1,
          nodeIdHex: hexOf(1),
          includesIdentity: false,
          includesFiles: false,
        ),
      );
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.credential,
          payload: credentialBytes(),
        ),
      );
      await writer.close();
      final storage = _Space();
      await expectLater(
        DataImporter(
          storage: storage,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(out.toBytes())),
        throwsA(isA<ImportRefused>()),
      );
      expect(storage.files[kSovereignBundleSetting], isNull);
    });

    test('an identity export carries it, and a fresh device takes it', () async {
      final archive = await _exportOf(
        deviceWithCredential(),
        includeIdentity: true,
      );
      expect(
        await DataImporter.readCredential(Stream.value(archive)),
        credentialBytes(),
        reason: 'the archive has to hold the key the identity is named by',
      );

      final target = _Space();
      final report = await DataImporter(
        storage: target,
        appliers: _Collector().appliers,
        selfNodeIdHex: '',
      ).run(bytes: Stream.value(archive));

      expect(report.credentialAdopted, isTrue);
      expect(target.files[kSovereignBundleSetting], credentialBytes());
    });

    test(
      'data-only export omits identity files even in a stale inventory',
      () async {
        final source = deviceWithCredential()
          ..files[kSovereignIdentitySetting] = Uint8List.fromList([1, 2]);
        final target = _Space();
        await DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: hexOf(1),
        ).run(bytes: Stream.value(await _exportOf(source)));
        expect(target.files[kSovereignBundleSetting], isNull);
        expect(target.files[kSovereignIdentitySetting], isNull);
      },
    );

    test('an export without the identity carries no credential', () async {
      // The control. `includeIdentity: false` is a person choosing to hand
      // over their conversations and not their identity, and the credential is
      // the most identity-shaped thing in the container.
      final archive = await _exportOf(deviceWithCredential());
      expect(await DataImporter.readCredential(Stream.value(archive)), isNull);
    });

    test(
      'onboarding reads the node config and credential from one archive',
      () async {
        final source = deviceWithCredential();
        final archive = await _exportOf(source, includeIdentity: true);
        final reader = await DataTransferReader.open(Stream.value(archive));
        try {
          final material = await DataImporter.readIdentityMaterial(reader);
          expect(material.config, source.nodeConfig!.trim());
          expect(material.credential, credentialBytes());
        } finally {
          await reader.close();
        }
      },
    );

    test(
      'onboarding scans legacy attachments through the end marker',
      () async {
        final out = BytesBuilder();
        const config = '[identity]\nkey = "fixture"';
        final writer = await DataTransferWriter.open(
          sink: (chunk) async => out.add(chunk),
          header: TransferHeader(
            createdMs: 1,
            nodeIdHex: hexOf(1),
            includesIdentity: true,
            includesFiles: true,
          ),
        );
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.identity,
            payload: utf8.encode(config),
          ),
        );
        final attachment = Uint8List(256 * 1024);
        await writer.add(
          TransferRecord(kind: TransferRecordKind.file, payload: attachment),
        );
        await writer.close();

        final archive = out.takeBytes();
        final reader = await DataTransferReader.open(Stream.value(archive));
        try {
          final material = await DataImporter.readIdentityMaterial(reader);
          expect(material.config, config);
          expect(material.credential, isNull);
        } finally {
          await reader.close();
        }

        final cut = Uint8List.sublistView(archive, 0, archive.length - 32);
        final truncated = await DataTransferReader.open(Stream.value(cut));
        try {
          await expectLater(
            DataImporter.readIdentityMaterial(truncated),
            throwsA(
              isA<TransferException>().having(
                (e) => e.failure,
                'failure',
                TransferFailure.truncated,
              ),
            ),
          );
        } finally {
          await truncated.close();
        }
      },
    );

    test(
      'an incomplete archive never installs either identity record',
      () async {
        final source = deviceWithCredential();
        final archive = await _exportOf(source, includeIdentity: true);
        final truncated = Uint8List.sublistView(
          archive,
          0,
          archive.length - 16,
        );
        final target = _Space();
        final reader = await DataTransferReader.open(Stream.value(truncated));
        try {
          await expectLater(
            DataImporter.readIdentityMaterial(reader),
            throwsA(isA<TransferException>()),
          );
        } finally {
          await reader.close();
        }
        await expectLater(
          DataImporter(
            storage: target,
            appliers: _Collector().appliers,
            selfNodeIdHex: '',
          ).run(bytes: Stream.value(truncated)),
          throwsA(
            isA<ImportInterrupted>()
                .having((e) => e.partial.identityAdopted, 'config', false)
                .having(
                  (e) => e.partial.credentialAdopted,
                  'credential',
                  false,
                ),
          ),
        );
        expect(target.nodeConfig, isNull);
        expect(target.files[kSovereignBundleSetting], isNull);
      },
    );

    test(
      'duplicate identity records are refused in preview and merge',
      () async {
        final identity = TransferRecord(
          kind: TransferRecordKind.identity,
          payload: utf8.encode('[identity]\nkey = "fixture"'),
        );
        final credential = TransferRecord(
          kind: TransferRecordKind.credential,
          payload: credentialBytes(),
        );
        for (final duplicate in [identity, credential]) {
          final archive = await _archiveRecords([
            identity,
            credential,
            duplicate,
          ], includesIdentity: true);
          final reader = await DataTransferReader.open(Stream.value(archive));
          try {
            await expectLater(
              DataImporter.readIdentityMaterial(reader),
              throwsA(isA<TransferException>()),
            );
          } finally {
            await reader.close();
          }
          final target = _Space();
          await expectLater(
            DataImporter(
              storage: target,
              appliers: _Collector().appliers,
              selfNodeIdHex: '',
            ).run(bytes: Stream.value(archive)),
            throwsA(isA<ImportRefused>()),
          );
          expect(target.nodeConfig, isNull);
          expect(target.files[kSovereignBundleSetting], isNull);
        }
      },
    );

    test(
      'a failed credential write does not install the device config',
      () async {
        final archive = await _exportOf(
          deviceWithCredential(),
          includeIdentity: true,
        );
        final target = _InterruptedIdentityInstallSpace()
          ..failCredential = true;
        await expectLater(
          DataImporter(
            storage: target,
            appliers: _Collector().appliers,
            selfNodeIdHex: '',
          ).run(bytes: Stream.value(archive)),
          throwsA(
            isA<ImportInterrupted>()
                .having((e) => e.partial.identityAdopted, 'config', false)
                .having(
                  (e) => e.partial.credentialAdopted,
                  'credential',
                  false,
                ),
          ),
        );
        expect(target.nodeConfig, isNull);
        expect(target.files[kSovereignBundleSetting], isNull);
      },
    );

    test(
      'a failed config write keeps the credential and permits exact retry',
      () async {
        final source = deviceWithCredential();
        final archive = await _exportOf(source, includeIdentity: true);
        final target = _InterruptedIdentityInstallSpace()..failConfig = true;
        final importer = DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: '',
        );
        await expectLater(
          importer.run(bytes: Stream.value(archive)),
          throwsA(
            isA<ImportInterrupted>()
                .having((e) => e.partial.identityAdopted, 'config', false)
                .having((e) => e.partial.credentialAdopted, 'credential', true),
          ),
        );
        expect(target.nodeConfig, isNull);
        expect(target.files[kSovereignBundleSetting], credentialBytes());
        target.failConfig = false;
        final report = await importer.run(bytes: Stream.value(archive));
        expect(report.identityAdopted, true);
        expect(target.nodeConfig, source.nodeConfig!.trim());
        expect(target.files[kSovereignBundleSetting], credentialBytes());
      },
    );

    test('concurrent archive restores cannot combine two identity pairs',
        () async {
      final firstCredential = credentialBytes();
      final secondCredential = Uint8List.fromList(
        ascii.encode('XVSB') + List<int>.filled(120, 4),
      );
      const firstConfig = '[identity]\nkey = "first fixture"';
      const secondConfig = '[identity]\nkey = "second fixture"';
      Future<Uint8List> archive(String config, Uint8List credential) =>
        _archiveRecords([
          TransferRecord(kind: TransferRecordKind.identity,
            payload: utf8.encode(config)),
          TransferRecord(kind: TransferRecordKind.credential,
            payload: credential),
        ], includesIdentity: true);
      final first = await archive(firstConfig, firstCredential);
      final second = await archive(secondConfig, secondCredential);
      final target = _PausedCredentialInstallSpace();
      Future<DataImportReport> restore(Stream<List<int>> bytes) =>
          DataImporter(storage: target, appliers: _Collector().appliers,
            selfNodeIdHex: '').run(bytes: bytes);
      final firstRun = restore(Stream.value(first));
      await target.firstWriteEntered.future.timeout(const Duration(seconds: 5));
      final secondRead = Completer<void>();
      Stream<List<int>> secondBytes() async* {
        try {
          yield second;
        } finally {
          secondRead.complete();
        }
      }
      final secondRefused = expectLater(
        restore(secondBytes()),
        throwsA(isA<ImportRefused>().having(
          (e) => e.reason, 'reason', ImportRefusal.identityWouldBeReplaced,
        )),
      );
      try {
        await secondRead.future.timeout(const Duration(seconds: 5));
        // Let the second reader reach the shared publication queue.
        await Future<void>.delayed(Duration.zero);
        expect(target.credentialWrites, 1);
        expect(target.nodeConfig, isNull);
      } finally {
        target.releaseFirstWrite.complete();
      }
      expect((await firstRun).identityAdopted, isTrue);
      await secondRefused;
      expect(target.credentialWrites, 1);
      expect(target.nodeConfig, firstConfig);
      expect(target.files[kSovereignBundleSetting], firstCredential);
    });

    test('another identity credential is refused, not adopted over', () async {
      final archive = await _exportOf(
        deviceWithCredential(),
        includeIdentity: true,
      );
      final target = _Space();
      target.files[kSovereignBundleSetting] = Uint8List.fromList(
        ascii.encode('XVSB') + List<int>.filled(120, 9),
      );
      await expectLater(
        DataImporter(
          storage: target,
          appliers: _Collector().appliers,
          selfNodeIdHex: '',
        ).run(bytes: Stream.value(archive)),
        throwsA(
          isA<ImportInterrupted>()
              .having((e) => e.partial.profileFilled, 'saved profile', isTrue)
              .having(
                (e) => e.partial.identityAdopted,
                'saved node config',
                isFalse,
              )
              .having(
                (e) => e.partial.credentialAdopted,
                'credential replaced',
                isFalse,
              )
              .having((e) => e.cause, 'original refusal', isA<ImportRefused>()),
        ),
      );
      expect(
        target.files[kSovereignBundleSetting]!.last,
        9,
        reason: 'the credential this device runs on must survive the refusal',
      );
      expect(
        target.nodeConfig,
        isNull,
        reason: 'the rejected credential must not leave a different config',
      );
    });
  });
}
