import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/data_transfer.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/device_sync.dart';

@JS('xveilHistory')
external set readHistory(JSFunction value);

// Consume the entire authenticated archive before exposing even one row.
// Never import keys, permissions, delivery state or files into a live chat.
Future<String> history(
  Uint8List bytes,
  String password,
  String owner,
  String peer,
) async {
  if (bytes.length > 32 << 20 ||
      password.isEmpty ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(peer)) {
    return '';
  }
  final reader = await DataTransferReader.open(Stream.value(bytes));
  try {
    final header = reader.header;
    final seal = header.seal;
    if (header.nodeIdHex != owner ||
        header.includesIdentity ||
        seal == null ||
        seal.memoryKib > kTransferKdfMemoryKib ||
        seal.iterations > kTransferKdfIterations ||
        seal.parallelism > kTransferKdfParallelism) {
      return '';
    }
    final events = <DeviceSyncEvent>[];
    final gone = <String>{};
    await for (final record in reader.records(
      password: password,
      onlyKinds: {
        TransferRecordKind.sync,
        TransferRecordKind.identity,
        TransferRecordKind.credential,
      },
    )) {
      if (record.kind != TransferRecordKind.sync) return '';
      final event = DeviceSyncEvent.fromBody(
        record.meta['b'] as String,
        requireV1: true,
      );
      if (event == null || event.payload['peer'] != peer) continue;
      if (deviceMessageDeletionPeer(event) == peer) gone.add(event.key);
      final batch = deviceMessageDeletionBatch(event);
      if (batch?.peer == peer) gone.addAll(batch!.ids);
      if (event.kind == DeviceSyncKind.msgMirror ||
          event.kind == DeviceSyncKind.msgEdit) {
        events.add(event);
      }
      if (events.length > 50000 || gone.length > 50000) return '';
    }
    final folded = foldDeviceSync(events);
    final rows = <Map<String, dynamic>>[];
    for (final event in folded.values) {
      if (event.kind != DeviceSyncKind.msgMirror || gone.contains(event.key)) {
        continue;
      }
      final data = event.payload;
      final edit = folded[(DeviceSyncKind.msgEdit, event.key)];
      final body = edit == null ? data['body'] : deviceMessageEdit(edit)?.body;
      if (body is! String ||
          body.isEmpty ||
          data['cid'] != null ||
          !const ['incoming', 'outgoing'].contains(data['dir'])) {
        continue;
      }
      rows.add({'s': event.tsMs, 'mine': data['dir'] == 'outgoing', 'b': body});
    }
    rows.sort((a, b) => (a['s'] as int).compareTo(b['s'] as int));
    var budget = 60000;
    final recent = <Map<String, dynamic>>[];
    for (final row in rows.reversed.take(100)) {
      budget -= utf8.encode(jsonEncode(row)).length + 1;
      if (budget < 0) break;
      recent.add(row);
    }
    return jsonEncode(recent.reversed.toList());
  } finally {
    await reader.close(ignoreFailure: true);
  }
}

void main() {
  Cryptography.instance = DartCryptography.defaultInstance;
  readHistory =
      ((JSUint8Array data, JSString password, JSString owner, JSString peer) =>
              (() async {
                final bytes = data.toDart;
                try {
                  return (await history(
                    bytes,
                    password.toDart,
                    owner.toDart,
                    peer.toDart,
                  )).toJS;
                } catch (_) {
                  return ''.toJS;
                } finally {
                  bytes.fillRange(0, bytes.length, 0);
                }
              })().toJS)
          .toJS;
}
