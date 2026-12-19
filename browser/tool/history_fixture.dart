import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/data_transfer.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/content_manifest.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/device_sync.dart';

Future<void> main(List<String> args) async {
  final long = args.contains('long');
  final files = args.contains('files');
  final corrupt = args.contains('corrupt');
  args = args
      .where((arg) => !{'files', 'long', 'corrupt'}.contains(arg))
      .toList();
  final bytes = BytesBuilder();
  final writer = await DataTransferWriter.open(
    sink: (chunk) async => bytes.add(chunk),
    header: TransferHeader(
      createdMs: 1,
      nodeIdHex: args.length == 2 ? args.first : 'a' * 64,
      includesIdentity: false,
      includesFiles: files,
    ),
    password: 'history-password',
    cost: args.contains('production')
        ? null
        : TransferSeal(
            salt: Uint8List(16),
            memoryKib: 1024,
            iterations: 1,
            parallelism: 1,
            chunkBytes: 128,
          ),
  );
  for (final (id, peer, kind) in [
    ('visible', 'b', DeviceSyncKind.msgMirror),
    ('hidden', 'c', DeviceSyncKind.msgMirror),
    ('deleted', 'b', DeviceSyncKind.msgMirror),
    ('deleted', 'b', DeviceSyncKind.msgGone),
  ]) {
    final event = DeviceSyncEvent(
      kind: kind,
      key: id,
      tsMs: 1,
      payload: {
        'peer': args.length == 2 && peer == 'b' ? args.last : peer * 64,
        'dir': 'incoming',
        'body': id,
      },
    );
    await writer.add(
      TransferRecord(
        kind: TransferRecordKind.sync,
        meta: {'b': event.toBody()},
      ),
    );
  }
  if (long) {
    for (var n = 2; n <= 205; n++) {
      final event = DeviceSyncEvent(
        kind: DeviceSyncKind.msgMirror,
        key: 'older-$n',
        tsMs: n,
        payload: {
          'peer': args.length == 2 ? args.last : 'b' * 64,
          'dir': 'outgoing',
          'body': '$n ${'я' * 350}',
        },
      );
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.sync,
          meta: {'b': event.toBody()},
        ),
      );
    }
  }
  if (files) {
    final payload = Uint8List.fromList(List.generate(8193, (i) => i % 251));
    final manifest = ContentManifest.fromBytes(
      'пример.bin',
      payload,
      pieceSize: 4096,
    );
    final peer = args.length == 2 ? args.last : 'b' * 64;
    const legacy = '11111111-2222-3333-4444-555555555555';
    const removed = '11111111-2222-3333-4444-555555555556';
    const other = '11111111-2222-3333-4444-555555555557';
    for (final (n, cid) in [
      (1, manifest.contentId),
      (2, manifest.contentId),
      (3, legacy),
      (4, 'e' * 64),
      (5, removed),
      (6, other),
      (7, removed),
    ]) {
      final event = DeviceSyncEvent(
        kind: n == 7 ? DeviceSyncKind.msgGone : DeviceSyncKind.msgMirror,
        key: n == 7 ? 'item-5' : 'item-$n',
        tsMs: 300 + n,
        payload: {
          'peer': n == 6 ? 'c' * 64 : peer,
          'dir': 'incoming',
          'body': '',
          'cid': cid,
          'fname': n == 3 ? '../file.bin' : 'label.bin',
          'fsize': n < 3 ? payload.length : 3,
        },
      );
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.sync,
          meta: {'b': event.toBody()},
        ),
      );
    }
    if (corrupt) payload[5000] ^= 1;
    for (final entry in {
      'mf:${manifest.contentId}': utf8.encode(jsonEncode(manifest.toJson())),
      manifest.contentId: payload,
      legacy: [1, 2, 3],
      removed: [4, 5, 6],
      other: [7, 8, 9],
    }.entries) {
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: {'id': entry.key},
          payload: Uint8List.fromList(entry.value),
        ),
      );
    }
  }
  await writer.close();
  stdout.write(base64Encode(bytes.takeBytes()));
}
