import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/data_transfer.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/device_sync.dart';

Future<void> main(List<String> args) async {
  final long = args.contains('long');
  args = args.where((arg) => arg != 'long').toList();
  final bytes = BytesBuilder();
  final writer = await DataTransferWriter.open(
    sink: (chunk) async => bytes.add(chunk),
    header: TransferHeader(
      createdMs: 1,
      nodeIdHex: args.length == 2 ? args.first : 'a' * 64,
      includesIdentity: false,
      includesFiles: false,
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
  await writer.close();
  stdout.write(base64Encode(bytes.takeBytes()));
}
