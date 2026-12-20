import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/mainline_checkpoint.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';

import 'support/fake_setting_storage.dart';

class _Delayed extends FakeSettingStorage {
  final resume = Completer<void>();
  int writes = 0;

  @override
  Future<void> putSetting(String key, String value) async {
    writes++;
    await resume.future;
    return super.putSetting(key, value);
  }
}

void main() {
  final scope = 'a' * 64;
  const one = '[["11.1.1.1:6881",123]]';
  const two = '[["11.1.1.2:6881",234]]';
  test(
    'a full IPv6 snapshot fits the actual setting and scopes stay isolated',
    () async {
      final store = FakeSettingStorage();
      for (var i = 1; i <= 5; i++) {
        final checkpoint = (await MainlineCheckpoint.open(store, '$i' * 64))!;
        expect(checkpoint.initial, isNull);
        checkpoint.start(
          () => jsonEncode([
            for (var n = 1; n <= 64; n++)
              [
                '[2001:abcd:aaaa:bbbb:cccc:dddd:eeee:ffff]:${60000 + n}',
                1800000000 + i,
              ],
          ]),
        );
        await checkpoint.close();
        expect(
          utf8.encode(store.settings.values.single).length,
          lessThanOrEqualTo(kFakeSettingCap),
        );
      }
      expect((await MainlineCheckpoint.open(store, '1' * 64))!.initial, isNull);
      for (var i = 2; i <= 5; i++) {
        final rows =
            jsonDecode(
                  (await MainlineCheckpoint.open(store, '$i' * 64))!.initial!,
                )
                as List;
        expect(rows.length, greaterThanOrEqualTo(6));
        expect(rows.every((r) => r[1] == 1800000000 + i), isTrue);
      }
    },
  );
  test(
    'shutdown waits for pending commit, then saves latest data once',
    () async {
      final store = _Delayed();
      final checkpoint = (await MainlineCheckpoint.open(store, scope))!;
      var latest = one;
      checkpoint.start(() => latest);
      latest = two;
      final close = checkpoint.close();
      expect(store.writes, 1);
      store.resume.complete();
      await close;
      expect(store.writes, 2);
      expect((await MainlineCheckpoint.open(store, scope))!.initial, two);
    },
  );
  test('no response never overwrites a working set', () async {
    final store = FakeSettingStorage();
    expect(await MainlineCheckpoint.open(store, null), isNull);
    for (final rows in [one, null, '[]', 'garbage']) {
      final checkpoint = (await MainlineCheckpoint.open(store, scope))!;
      checkpoint.start(() => rows);
      await checkpoint.close();
    }
    expect((await MainlineCheckpoint.open(store, scope))!.initial, one);
  });

  final dylib = Platform.environment['XVEIL_MAINLINE_TEST_LIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  test(
    'deferred node round trips contacts through profile across two handles',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final dir = await Directory.systemTemp.createTemp('xv-dht-');
      addTearDown(() => dir.delete(recursive: true));
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final good = '[["11.1.1.1:6881",$now]]';
      for (var i = 0; i < 2; i++) {
        final store = HiddenVolumeStorage.async(
          workerSpaceOpener('${dir.path}/test.hv'),
        );
        expect(
          await store.open(
            password: 'mainline-stand-only',
            createIfMissing: i == 0,
          ),
          isTrue,
        );
        try {
          final node = EmbeddedNode.startDeferred(
            '${dir.path}/$i.sock',
            lib: lib,
          );
          try {
            expect(node.mainlineContacts(), isNull);
            final checkpoint = (await MainlineCheckpoint.open(store, scope))!;
            expect(checkpoint.initial, i == 0 ? isNull : equals(good));
            expect(
              node.restoreMainlineContacts(
                checkpoint.initial ??
                    '[["11.1.1.1:6881",$now],["127.0.0.1:80",$now]]',
              ),
              isTrue,
            );
            if (i == 1) {
              // Activate the real discovery worker without sending packets to
              // the fixture address. A zero peer target satisfies fallback.
              final config =
                  EmbeddedNode.composeConfig(
                    identityToml: EmbeddedNode.mineConfig(0, lib: lib),
                    listenTransport: 'tcp://127.0.0.1:0',
                    ipcSocket: '${dir.path}/app.sock',
                    adminSocket: '${dir.path}/$i.sock',
                    useBundledSeeds: false,
                    meetingPoints: const ['dht_bit_torrent'],
                    meetingPolicy: 'fallback',
                    lib: lib,
                  ).replaceAll(
                    RegExp(r'^meeting_min_peers\s*=.*$', multiLine: true),
                    'meeting_min_peers = 0',
                  );
              expect(config.contains('meeting_min_peers = 0'), isTrue);
              expect(config.contains('bootstrap = true'), isFalse);
              await node.applyConfigAsync(config);
              // Once the worker takes ownership, import must be closed.
              for (
                var retry = 0;
                retry < 100 && node.restoreMainlineContacts(good);
                retry++
              ) {
                await Future<void>.delayed(const Duration(milliseconds: 20));
              }
              expect(node.restoreMainlineContacts(good), isFalse);
            }
            expect(node.mainlineContacts(), good);
            checkpoint.start(node.mainlineContacts);
            await checkpoint.close();
            expect(checkpoint.initial, good);
          } finally {
            expect(
              await node.stopAsync(budget: const Duration(seconds: 60)),
              isTrue,
            );
          }
        } finally {
          await store.close();
        }
      }
    },
    skip: dylib == null || hv == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
