import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xveil/data/node/mlkem_epoch_checkpoint.dart';
import 'package:xveil/data/storage/storage.dart';

final class _Storage implements Storage {
  final settings = <String, String>{};
  final writing = Completer<void>();
  final releaseWrite = Completer<void>();

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> putSetting(String key, String value) async {
    if (!writing.isCompleted) writing.complete();
    await releaseWrite.future;
    settings[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'acknowledges storage first and restores into a new runtime lease',
    () async {
      final root = await Directory.systemTemp.createTemp('xveil-epoch-');
      addTearDown(() => root.delete(recursive: true));
      final first = await Directory(p.join(root.path, 'first')).create();
      final second = await Directory(p.join(root.path, 'second')).create();
      final another = await Directory(p.join(root.path, 'another')).create();
      final storage = _Storage();
      final deviceKey = Uint8List(32)..[0] = 77;
      final proposal = Uint8List(84)
        ..setAll(0, [0x56, 0x4d, 0x45, 0x31])
        ..[11] = 10;

      final checkpoint = await MlKemEpochCheckpoint.open(
        first.path,
        storage,
        deviceKey,
      );
      addTearDown(checkpoint.close);
      try {
        await File(
          p.join(first.path, 'mlkem-epoch-v1-proposal'),
        ).writeAsBytes(proposal);
        await storage.writing.future.timeout(const Duration(seconds: 4));
        final ack = File(p.join(first.path, 'mlkem-epoch-v1'));
        expect(await ack.exists(), isFalse);
        storage.releaseWrite.complete();
        await checkpoint.close();
        expect(await ack.readAsBytes(), proposal);
      } finally {
        if (!storage.releaseWrite.isCompleted) storage.releaseWrite.complete();
        await checkpoint.close();
      }

      final restored = await MlKemEpochCheckpoint.open(
        second.path,
        storage,
        deviceKey,
      );
      addTearDown(restored.close);
      expect(
        await File(p.join(second.path, 'mlkem-epoch-v1')).readAsBytes(),
        proposal,
      );

      final otherDevice = await MlKemEpochCheckpoint.open(
        another.path,
        storage,
        Uint8List(32)..[0] = 78,
      );
      addTearDown(otherDevice.close);
      expect(
        await File(p.join(another.path, 'mlkem-epoch-v1')).exists(),
        isFalse,
      );
    },
  );
}
