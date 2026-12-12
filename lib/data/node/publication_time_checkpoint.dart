import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/log.dart';
import '../storage/storage.dart';

/// Keeps Veil's sealed sample in the open identity profile when its temporary
/// runtime directory is replaced. Only Veil authenticates the record.
final class PublicationTimeCheckpoint {
  PublicationTimeCheckpoint._(this._file, this._storage);

  static const _setting = 'node.publication_time.v1';
  static const _size = 76;
  final File _file;
  final Storage _storage;
  String? _restored;

  static Future<PublicationTimeCheckpoint> restore(
    String dir,
    Storage storage,
  ) async {
    final checkpoint = PublicationTimeCheckpoint._(
      File(p.join(dir, 'publication-time-v1')),
      storage,
    );
    try {
      await File(p.join(dir, 'publication-time-v1-host')).create();
      final saved = await storage.getSetting(_setting);
      if (saved != null && saved.length == ((_size + 2) ~/ 3) * 4) {
        final bytes = base64Decode(saved);
        if (_validShape(bytes)) {
          await checkpoint._file.writeAsBytes(bytes, flush: true);
          checkpoint._restored = saved;
        }
      }
    } on Object catch (error) {
      devLog(
        () => 'xVeil[time]: checkpoint restore failed (${error.runtimeType})',
      );
    }
    return checkpoint;
  }

  Future<void> save() async {
    try {
      if (await FileSystemEntity.type(_file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return;
      }
      final input = await _file.open();
      final Uint8List bytes;
      try {
        bytes = await input.read(_size + 1);
      } finally {
        await input.close();
      }
      if (!_validShape(bytes)) return;
      final encoded = base64Encode(bytes);
      if (encoded == _restored) return;
      await _storage.putSetting(_setting, encoded);
      _restored = encoded;
    } on Object catch (error) {
      devLog(
        () => 'xVeil[time]: checkpoint save failed (${error.runtimeType})',
      );
    }
  }

  static bool _validShape(Uint8List bytes) =>
      bytes.length == _size &&
      bytes[0] == 0x56 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x54 &&
      bytes[3] == 0x31;
}
