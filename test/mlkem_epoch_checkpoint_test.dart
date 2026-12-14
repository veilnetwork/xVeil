import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xveil/data/node/mlkem_epoch_checkpoint.dart';
import 'package:xveil/data/storage/storage.dart';

final class _Storage implements Storage {
  final settings = <String, String>{};
  final writing = Completer<void>();
  final releaseWrite = Completer<void>();

  @override
  Future<String?> getSetting(String key) async {
    if (unavailable) throw StateError('unavailable');
    return settings[key];
  }

  bool unavailable = false;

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
    'holder mode passes the confirmed epoch to native authentication once',
    () async {
      final root = await Directory.systemTemp.createTemp('holder-epoch-');
      addTearDown(() => root.delete(recursive: true));
      final key = Uint8List(32);
      final digest = Hmac(
        sha256,
        key,
      ).convert(utf8.encode('xVeil/mailbox epoch storage/v1'));
      final prior = Uint8List(84)..setAll(0, ascii.encode('VMI1'));
      final local = Uint8List.fromList(prior)..[83] = 9;
      final storage = _Storage();
      storage.settings['node.mlkem_confirmed.v1.$digest'] = base64Encode(prior);
      storage.settings['node.mlkem_epoch.v1.$digest'] = base64Encode(local);
      final bridge = await MlKemEpochCheckpoint.open(
        root.path,
        storage,
        key,
        holderScoped: true,
      );
      addTearDown(bridge.close);
      expect(
        await File(
          p.join(root.path, 'mlkem-confirmed-v1-import'),
        ).readAsBytes(),
        prior,
      );
      final ack = File(p.join(root.path, 'mlkem-epoch-v1'));
      expect(await ack.exists(), isFalse);
      storage.releaseWrite.complete();
      await File('${ack.path}-proposal').writeAsBytes(local);
      await storage.writing.future.timeout(const Duration(seconds: 4));
      await bridge.close();
      expect(await ack.readAsBytes(), local);
      final next = await Directory(p.join(root.path, 'next')).create();
      final restored = await MlKemEpochCheckpoint.open(
        next.path,
        storage,
        key,
        holderScoped: true,
      );
      await restored.close();
      expect(
        await File(p.join(next.path, 'mlkem-epoch-v1')).readAsBytes(),
        local,
      );
      expect(
        await File(p.join(next.path, 'mlkem-confirmed-v1-import')).exists(),
        isFalse,
      );
    },
  );

  test(
    'an unreadable profile never grants first mailbox authorization',
    () async {
      final root = await Directory.systemTemp.createTemp('xveil-empty-');
      addTearDown(() => root.delete(recursive: true));
      final marker = File(p.join(root.path, 'mlkem-confirmed-v1-empty'));
      await marker.create();
      final storage = _Storage()..unavailable = true;
      final bridge = await MlKemEpochCheckpoint.open(
        root.path,
        storage,
        Uint8List(32),
        confirmed: true,
      );
      await bridge.close();
      expect(await marker.exists(), isFalse);
    },
  );

  for (final (confirmed, initial) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    final state = confirmed ? 'mlkem-confirmed-v1' : 'mlkem-epoch-v1';
    test(
      '$state (initial=$initial) acknowledges storage first and restores into a new runtime lease',
      () async {
        final root = await Directory.systemTemp.createTemp('xveil-epoch-');
        addTearDown(() => root.delete(recursive: true));
        final first = await Directory(p.join(root.path, 'first')).create();
        final second = await Directory(p.join(root.path, 'second')).create();
        final another = await Directory(p.join(root.path, 'another')).create();
        final storage = _Storage();
        final deviceKey = Uint8List(32)..[0] = 77;
        final proposal = Uint8List(84)
          ..setAll(0, [0x56, 0x4d, initial ? 0x49 : 0x45, 0x31])
          ..[11] = 10;

        final checkpoint = await MlKemEpochCheckpoint.open(
          first.path,
          storage,
          deviceKey,
          confirmed: confirmed,
        );
        addTearDown(checkpoint.close);
        final empty = File(p.join(first.path, '$state-empty'));
        expect(await empty.exists(), confirmed);
        try {
          await File(
            p.join(first.path, '$state-proposal'),
          ).writeAsBytes(proposal);
          await storage.writing.future.timeout(const Duration(seconds: 4));
          final ack = File(p.join(first.path, state));
          expect(await ack.exists(), isFalse);
          storage.releaseWrite.complete();
          await checkpoint.close();
          expect(await ack.readAsBytes(), proposal);
          expect(await empty.exists(), isFalse);
        } finally {
          if (!storage.releaseWrite.isCompleted) {
            storage.releaseWrite.complete();
          }
          await checkpoint.close();
        }

        final restored = await MlKemEpochCheckpoint.open(
          second.path,
          storage,
          deviceKey,
          confirmed: confirmed,
        );
        addTearDown(restored.close);
        expect(await File(p.join(second.path, state)).readAsBytes(), proposal);

        final otherMode = await MlKemEpochCheckpoint.open(
          another.path,
          storage,
          deviceKey,
          confirmed: !confirmed,
        );
        await otherMode.close();
        expect(
          await File(
            p.join(
              another.path,
              confirmed ? 'mlkem-epoch-v1' : 'mlkem-confirmed-v1',
            ),
          ).exists(),
          isFalse,
        );

        final otherDevice = await MlKemEpochCheckpoint.open(
          another.path,
          storage,
          Uint8List(32)..[0] = 78,
          confirmed: confirmed,
        );
        addTearDown(otherDevice.close);
        expect(await File(p.join(another.path, state)).exists(), isFalse);
      },
    );
  }
}
