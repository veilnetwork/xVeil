import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/data_transfer.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/content_manifest.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/file_label.dart';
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
    final fileId = RegExp(
      r'^(?:[a-fA-F0-9]{64}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12})$',
    );
    final files = <String, Uint8List>{};
    final events = <DeviceSyncEvent>[];
    final gone = <String>{};
    await for (final record in reader.records(
      password: password,
      onlyKinds: {
        TransferRecordKind.sync,
        TransferRecordKind.file,
        TransferRecordKind.identity,
        TransferRecordKind.credential,
      },
    )) {
      if (record.kind == TransferRecordKind.file) {
        final key = record.meta['id'];
        if (key is! String || record.payload == null) return '';
        final descriptor = key.startsWith(kContentManifestFilePrefix);
        if (!fileId.hasMatch(
          descriptor ? key.substring(kContentManifestFilePrefix.length) : key,
        )) {
          continue;
        }
        if ((!descriptor && !header.includesFiles) ||
            files.containsKey(key) ||
            files.length >= 100000) {
          return '';
        }
        files[key] = record.payload!;
        continue;
      }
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
    // Never duplicate a blob for repeated sends. Resolve references only
    // after folding deletions and checking the complete authenticated stream.
    final verified = <String, String>{};
    final rows = <Map<String, dynamic>>[];
    for (final event in folded.values) {
      if (event.kind != DeviceSyncKind.msgMirror || gone.contains(event.key)) {
        continue;
      }
      final data = event.payload;
      final edit = folded[(DeviceSyncKind.msgEdit, event.key)];
      final body = edit == null ? data['body'] : deviceMessageEdit(edit)?.body;
      if (!const ['incoming', 'outgoing'].contains(data['dir'])) continue;
      final id = data['cid'];
      Map<String, dynamic>? attachment;
      if (id != null) {
        if (id is! String || !fileId.hasMatch(id)) continue;
        final label = data['fname'];
        final raw = files[id];
        final size = data['fsize'];
        final first = !verified.containsKey(id);
        if (first) {
          var name = label is String && isSafeFileLabel(label)
              ? label
              : 'attachment.bin';
          final descriptor = files['$kContentManifestFilePrefix$id'];
          if (descriptor != null) {
            final manifest = ContentManifest.fromJson(
              jsonDecode(utf8.decode(descriptor)) as Map<String, dynamic>,
            );
            if (manifest == null ||
                manifest.contentId != id ||
                (raw != null && !manifest.verifyWhole(raw))) {
              return '';
            }
            name = manifest.name;
          } else if (raw != null && raw.length > 3800000) {
            // Same ceiling as native single-record legacy files without a manifest.
            return '';
          }
          verified[id] = name;
        }
        if (raw != null && size != null && size != raw.length) return '';
        attachment = {
          'id': id,
          'name': verified[id],
          if (first && raw != null) 'data': base64Encode(raw),
        };
      } else if (body is! String || body.isEmpty) {
        continue;
      }
      rows.add({
        's': event.tsMs,
        'mine': data['dir'] == 'outgoing',
        'b': body is String ? body : '',
        'file': ?attachment,
      });
    }
    rows.sort((a, b) => (a['s'] as int).compareTo(b['s'] as int));
    return jsonEncode(rows);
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
