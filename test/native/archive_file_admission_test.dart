import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/file_store.dart' show kMaxStoredFileBytes;
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/state/data_export.dart';
import 'package:xveil/state/data_import.dart';
import 'package:xveil/state/device_sync_appliers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final enabled = Platform.environment['XVEIL_NATIVE_ARCHIVE_FILES'] == '1';
  final self = List.filled(64, '1').join();
  late Directory dir;
  final stores = <HiddenVolumeStorage>[];

  Future<HiddenVolumeStorage> create(String name) async {
    final path = '${dir.path}/$name.hv';
    HvKvLogStore(hv.HvSpace.create(
      path: path,
      password: Uint8List.fromList(utf8.encode('fixture-password')),
      argon: hv.ArgonPreset.min,
    )).close();
    final storage = HiddenVolumeStorage.async(workerSpaceOpener(path));
    stores.add(storage);
    expect(await storage.open(password: 'fixture-password'), isTrue);
    return storage;
  }

  setUp(() async {
    if (!enabled) return;
    expect(ensureHiddenVolumeLoaded(), isTrue);
    dir = await Directory.systemTemp.createTemp('xveil-archive-files-');
  });
  tearDown(() async {
    if (!enabled) return;
    for (final storage in stores) {
      await storage.close();
    }
    stores.clear();
    await dir.delete(recursive: true);
  });

  DeviceSyncAppliers appliers() => DeviceSyncAppliers()
    ..register((_, {attachmentThumb}) async {});

  test('UUID attachment bytes survive archive import and cold reopen', () async {
    final source = await create('source');
    final target = await create('target');
    const id = 'e1a1bbf7-670f-4d10-83af-596fce28ba38';
    final peer = NodeId.fromHex(List.filled(64, '2').join());
    final bytes = Uint8List.fromList(List.generate(70000, (i) => i % 251));
    await source.upsertContact(Contact(nodeId: peer, status: ContactStatus.accepted));
    await source.appendMessage(Message(
      id: 'fixture-message', conversationId: peer.hex,
      direction: MessageDirection.outgoing, body: 'fixture attachment',
      timestamp: DateTime.fromMillisecondsSinceEpoch(1), fileId: id,
    ));
    await source.storeFile(id, bytes);
    expect((await source.sharedContentReferenceSnapshot()).storedContentIds,
        isNot(contains(id)), reason: 'exercise the real CID-only GC inventory');
    final out = BytesBuilder();
    final report = await DataExporter(storage: source, nodeIdHex: self,
        syncedSettingKeys: {}).run(sink: (b) async => out.add(b));
    expect(report.files, 1);
    expect(report.skippedFiles, isEmpty);
    await DataImporter(storage: target, appliers: appliers(), selfNodeIdHex: self)
        .run(bytes: Stream.value(out.takeBytes()));
    await target.close();
    expect(await target.open(password: 'fixture-password'), isTrue);
    expect(await target.loadFile(id), bytes);
    expect(await source.loadFile(id), bytes);
  }, skip: !enabled);

  test('untrusted file record cannot turn a normal space into a master', () async {
    final target = await create('roster-target');
    final out = BytesBuilder();
    final writer = await DataTransferWriter.open(sink: (b) async => out.add(b),
      header: TransferHeader(createdMs: 1, nodeIdHex: self,
        includesIdentity: false, includesFiles: true, counts: {}, fileBytes: 0));
    await writer.add(TransferRecord(kind: TransferRecordKind.file,
      meta: {'id': 'master:roster.v2'}, payload: Uint8List.fromList(utf8.encode(
        jsonEncode([{'l': 'injected', 'k': base64Encode(Uint8List(64))}])))));
    await writer.close();
    await expectLater(DataImporter(storage: target, appliers: appliers(),
      selfNodeIdHex: self).run(bytes: Stream.value(out.takeBytes())),
      throwsA(isA<ImportInterrupted>()));
    await target.close();
    expect(await target.open(password: 'fixture-password'), isTrue);
    expect(await target.loadRoster(), isNull);
    expect(await target.hasFile('master:roster.v2'), isFalse);
  }, skip: !enabled);

  test(
    'large archived file completes a partial download and survives reopen',
    () async {
      final source = await create('large-source');
      final target = await create('large-target');
      source.useOnDiskTier(Directory('${dir.path}/large-source-blobs'));
      target.useOnDiskTier(Directory('${dir.path}/large-target-blobs'));
      final bytes = Uint8List(kExportFileByteCeiling);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i % 251;
      }
      final manifest = ContentManifest.fromBytes('large.bin', bytes);
      final id = manifest.contentId;
      final manifestId = '$kContentManifestFilePrefix$id';
      await source.storeFile(
        manifestId,
        utf8.encode(jsonEncode(manifest.toJson())),
      );
      Future<void> putPiece(HiddenVolumeStorage storage, int i) =>
          storage.storeFilePiece(
            id,
            i,
            manifest.pieceCount,
            manifest.pieceSize,
            bytes.length,
            Uint8List.sublistView(
              bytes,
              i * manifest.pieceSize,
              i * manifest.pieceSize + manifest.pieceLength(i),
            ),
            name: manifest.name,
          );
      for (var i = 0; i < manifest.pieceCount; i++) {
        await putPiece(source, i);
      }
      await putPiece(target, 0);
      expect(await target.hasFile(id), isFalse);

      final out = BytesBuilder();
      final exported = await DataExporter(
        storage: source,
        nodeIdHex: self,
        syncedSettingKeys: {},
      ).run(sink: (b) async => out.add(b));
      expect(exported.files, 1);
      expect(exported.skippedFiles, isEmpty);
      final archive = out.takeBytes();
      final importer = DataImporter(
        storage: target,
        appliers: appliers(),
        selfNodeIdHex: self,
      );
      final imported = await importer.run(bytes: Stream.value(archive));
      expect(imported.filesAdded, 2);
      await target.close();
      expect(await target.open(password: 'fixture-password'), isTrue);
      expect(await target.hasFile(id), isTrue);
      expect(manifest.verifyWhole((await target.loadFile(id))!), isTrue);
      final retry = await importer.run(bytes: Stream.value(archive));
      expect(retry.filesAdded, 0);
      expect(retry.filesAlreadyHere, 2);
    },
    skip: !enabled,
  );

  test(
    'export keeps the manifest and skips an incomplete on-disk payload',
    () async {
      final source = await create('partial-source');
      source.useOnDiskTier(
        Directory('${dir.path}/partial-source-blobs'),
        minBytes: 1,
      );
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final manifest = ContentManifest.fromBytes(
        'partial.bin',
        bytes,
        pieceSize: 2,
        chunkBytes: 2,
      );
      final id = manifest.contentId;
      final manifestId = '$kContentManifestFilePrefix$id';
      final rawManifest = utf8.encode(jsonEncode(manifest.toJson()));
      await source.storeFile(manifestId, rawManifest);
      await source.storeFilePiece(
        id,
        0,
        2,
        2,
        4,
        Uint8List.sublistView(bytes, 0, 2),
        name: manifest.name,
      );
      expect(await source.fileSize(id), bytes.length);
      expect(await source.hasFile(id), isFalse);

      final exporter = DataExporter(
        storage: source,
        nodeIdHex: self,
        syncedSettingKeys: {},
      );
      expect((await exporter.plan()).files, 0);
      final out = BytesBuilder();
      final exported = await exporter.run(sink: (b) async => out.add(b));
      expect(exported.contentManifests, 1);
      expect(exported.skippedFiles, [id]);
      final target = await create('partial-target');
      await DataImporter(
        storage: target,
        appliers: appliers(),
        selfNodeIdHex: self,
      ).run(bytes: Stream.value(out.takeBytes()));
      expect(await target.loadFile(manifestId), rawManifest);
      expect(await target.hasFile(id), isFalse);
    },
    skip: !enabled,
  );

  test('damaged archive does not publish any pieces of a large file', () async {
    final target = await create('damaged-target');
    target.useOnDiskTier(Directory('${dir.path}/damaged-blobs'));
    final bytes = Uint8List(kMaxStoredFileBytes + 1);
    final manifest = ContentManifest.fromBytes('damaged.bin', bytes);
    final id = manifest.contentId;
    bytes[bytes.length - 1] = 1;

    final out = BytesBuilder();
    final writer = await DataTransferWriter.open(
      sink: (b) async => out.add(b),
      header: TransferHeader(
        createdMs: 1,
        nodeIdHex: self,
        includesIdentity: false,
        includesFiles: true,
      ),
    );
    await writer.add(
      TransferRecord(
        kind: TransferRecordKind.file,
        meta: {'id': '$kContentManifestFilePrefix$id'},
        payload: utf8.encode(jsonEncode(manifest.toJson())),
      ),
    );
    await writer.add(
      TransferRecord(
        kind: TransferRecordKind.file,
        meta: {'id': id},
        payload: bytes,
      ),
    );
    await writer.close();

    await expectLater(
      DataImporter(
        storage: target,
        appliers: appliers(),
        selfNodeIdHex: self,
      ).run(bytes: Stream.value(out.takeBytes())),
      throwsA(
        isA<ImportInterrupted>().having(
          (e) => (e.cause as TransferException).failure,
          'failure',
          TransferFailure.corrupt,
        ),
      ),
    );
    expect(await target.fileSize(id), isNull);
    expect(await target.hasFile(id), isFalse);
  }, skip: !enabled);

  for (final (label, large, onDisk) in [
    ('inline', false, false),
    ('on-disk', true, true),
    ('partially stored in an older container', true, false),
  ]) {
    test('archive repairs a damaged file ($label)', () async {
      final source = await create('repair-source');
      final target = await create('repair-target');
      final targetBlobs = Directory('${dir.path}/repair-target-blobs');
      source.useOnDiskTier(Directory('${dir.path}/repair-source-blobs'));
      if (onDisk) target.useOnDiskTier(targetBlobs);
      final bytes = Uint8List(large ? kMaxStoredFileBytes + 1 : 70000)
        ..[0] = 45;
      final manifest = ContentManifest.fromBytes('repair.bin', bytes);
      final id = manifest.contentId;
      final manifestId = '$kContentManifestFilePrefix$id';
      final rawManifest = utf8.encode(jsonEncode(manifest.toJson()));
      File? intactPiece;
      List<int>? intactCiphertext;
      await source.storeFile(manifestId, rawManifest);
      await target.storeFile(manifestId, Uint8List.fromList([0]));
      if (large) {
        Future<void> putPiece(
          HiddenVolumeStorage storage,
          int index,
          Uint8List piece,
        ) => storage.storeFilePiece(
          id,
          index,
          manifest.pieceCount,
          manifest.pieceSize,
          bytes.length,
          piece,
          name: manifest.name,
        );
        for (var index = 0; index < manifest.pieceCount; index++) {
          final start = index * manifest.pieceSize;
          final piece = Uint8List.sublistView(
            bytes,
            start,
            start + manifest.pieceLength(index),
          );
          await putPiece(source, index, piece);
          if (onDisk) await putPiece(target, index, piece);
        }
        if (onDisk) {
          final blob = targetBlobs.listSync().whereType<Directory>().single;
          File('${blob.path}/p0').writeAsBytesSync([0]);
          intactPiece = File('${blob.path}/p1');
          intactCiphertext = intactPiece.readAsBytesSync();
        } else {
          await putPiece(target, 0, Uint8List(manifest.pieceLength(0)));
          target.useOnDiskTier(targetBlobs);
        }
      } else {
        await source.storeFile(id, bytes);
        await target.storeFile(id, Uint8List.fromList(bytes)..[0] = 0);
      }
      expect(await target.hasFile(id), onDisk || !large);

      final out = BytesBuilder();
      await DataExporter(
        storage: source,
        nodeIdHex: self,
        syncedSettingKeys: {},
      ).run(sink: (chunk) async => out.add(chunk));
      final archive = out.takeBytes();
      final importer = DataImporter(
        storage: target,
        appliers: appliers(),
        selfNodeIdHex: self,
      );
      final result = await importer.run(bytes: Stream.value(archive));
      expect(result.filesAdded, 2);
      await target.close();
      expect(await target.open(password: 'fixture-password'), isTrue);
      expect(await target.loadFile(manifestId), rawManifest);
      expect(manifest.verifyWhole((await target.loadFile(id))!), isTrue);
      if (intactPiece != null) {
        expect(intactPiece.readAsBytesSync(), intactCiphertext);
      }
      if (large && !onDisk) {
        expect(targetBlobs.existsSync(), isFalse);
      }
      final repeat = await importer.run(bytes: Stream.value(archive));
      expect(repeat.filesAdded, 0);
      expect(repeat.filesAlreadyHere, 2);
    }, skip: !enabled);
  }
}
