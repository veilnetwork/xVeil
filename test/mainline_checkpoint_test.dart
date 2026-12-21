import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/mainline_checkpoint.dart';
import 'package:xveil/data/node/mainline_seeds.dart';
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
    'trimming retains the latest responder of each family in lookup order',
    () async {
      final store = FakeSettingStorage();
      final rows = [
        for (var n = 1; n <= 62; n++)
          [
            '[2001:db8:${n.toRadixString(16)}:bbbb:cccc:dddd:eeee:ffff]:6881',
            1790000000,
          ],
        ['192.0.2.1:6881', 1790000001],
        ['[2001:db8:ffff::1]:6881', 1790000002],
      ];
      for (var i = 1; i <= 4; i++) {
        final checkpoint = (await MainlineCheckpoint.open(store, '$i' * 64))!;
        checkpoint.start(() => jsonEncode(rows));
        await checkpoint.close();
      }
      for (var i = 1; i <= 4; i++) {
        final reopened = (await MainlineCheckpoint.open(store, '$i' * 64))!;
        final kept = jsonDecode(reopened.initial!) as List;
        expect(kept.first, rows.first);
        expect(kept.sublist(kept.length - 2), rows.sublist(62));
        expect(kept, [...rows.take(kept.length - 2), ...rows.skip(62)]);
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

  test('manual UDP hints are numeric, bounded and unique by IP', () {
    expect(MainlineSeeds.parse(' 192.0.2.1:6881\n[2001:db8::1]:65535 '), [
      '192.0.2.1:6881',
      '[2001:db8::1]:65535',
    ]);
    for (final invalid in [
      'localhost:6881',
      '127.0.0.1:6881',
      '10.1.1.1:1',
      '172.16.0.2:1',
      '192.168.1.1:80',
      '100.64.1.1:53',
      '169.254.1.1:99',
      '[::1]:80',
      '[::ffff:7f00:1]:80',
      '[fe80::1%en0]:6881',
      '[fc00::1]:443',
      '192.0.2.1:0',
      '192.0.2.1:65536',
      '192.0.2.1:5"',
      '192.0.2.1:5\n[global]',
      '192.0.2.1:1\n192.0.2.1:2',
      '192.0.2.1:1\n192.0.2.2:1\n192.0.2.3:1\n192.0.2.4:1',
    ]) {
      expect(
        () => MainlineSeeds.parse(invalid),
        throwsFormatException,
        reason: invalid,
      );
    }
  });

  test('hints stay scoped and independent of verified contacts', () async {
    final storage = FakeSettingStorage();
    const base = '[global]\nmainline_seeds = []\n[identity]\n';
    await MainlineSeeds.save(storage, scope, '192.0.2.1:6881');
    expect(await MainlineSeeds.compose(base, storage, 'b' * 64), base);
    expect(
      await MainlineSeeds.compose(base, storage, scope),
      base.replaceFirst('[]', '["192.0.2.1:6881"]'),
    );
    expect((await MainlineCheckpoint.open(storage, scope))!.initial, isNull);
    storage.settings[storage.settings.keys.single] = 'bad';
    expect(await MainlineSeeds.compose(base, storage, scope), base);
    await MainlineSeeds.save(storage, scope, '');
    expect(await MainlineSeeds.read(storage, scope), isEmpty);
  });

  final dylib = Platform.environment['XVEIL_MAINLINE_TEST_LIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  test(
    'encrypted profile preserves reordering without newer timestamps on close',
    () async {
      final dir = await Directory.systemTemp.createTemp('xv-dht-order-');
      addTearDown(() => dir.delete(recursive: true));
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final rows = [
        for (var n = 1; n <= 7; n++) ['11.1.$n.1:6881', now - n],
      ];
      final initial = jsonEncode(rows);
      final rotated = jsonEncode([rows.last, ...rows.take(6)]);
      for (var pass = 0; pass < 2; pass++) {
        final store = HiddenVolumeStorage.async(
          workerSpaceOpener('${dir.path}/test.hv'),
        );
        try {
          expect(
            await store.open(
              password: 'mainline-order-test',
              createIfMissing: pass == 0,
            ),
            isTrue,
          );
          final checkpoint = (await MainlineCheckpoint.open(store, scope))!;
          if (pass == 0) {
            var snapshot = initial;
            checkpoint.start(() => snapshot);
            await checkpoint.flush();
            expect(checkpoint.initial, initial);
            // Model a silent pass during the write coalescing interval.
            snapshot = rotated;
          } else {
            expect(checkpoint.initial, rotated);
          }
          await checkpoint.close();
        } finally {
          await store.close();
        }
      }
    },
    skip: hv == null,
  );

  test(
    'deferred node round trips contacts through profile across two handles',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      final dir = await Directory.systemTemp.createTemp('xv-dht-');
      addTearDown(() => dir.delete(recursive: true));
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final full = [
        for (var n = 1; n <= 61; n++)
          [
            '[2001:db8:${n.toRadixString(16)}:bbbb:cccc:dddd:eeee:ffff]:6881',
            now - 60,
          ],
        ['11.1.1.1:6881', now],
        ['[2001:db8:ffff::1]:6881', now],
      ];
      final good = jsonEncode(full);
      String? retained;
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
            expect(checkpoint.initial, retained);
            expect(
              node.restoreMainlineContacts(
                checkpoint.initial ??
                    jsonEncode([
                      ...full.take(61),
                      ['127.0.0.1:80', now],
                      ...full.skip(61),
                    ]),
              ),
              isTrue,
            );
            if (i == 0) {
              await MainlineSeeds.save(
                store,
                scope,
                '192.0.2.1:6881\n[2001:db8::1]:6881',
              );
            }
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
              final composed = await MainlineSeeds.compose(
                config,
                store,
                scope,
              );
              expect(
                composed,
                contains(
                  'mainline_seeds = ["192.0.2.1:6881", "[2001:db8::1]:6881"]',
                ),
              );
              await node.applyConfigAsync(composed);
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
            expect(node.mainlineContacts(), retained ?? good);
            checkpoint.start(node.mainlineContacts);
            await checkpoint.close();
            retained ??= checkpoint.initial!;
            expect(checkpoint.initial, retained);
            final saved = jsonDecode(retained) as List;
            expect(saved.length, lessThan(full.length));
            expect(saved, [...full.take(saved.length - 2), ...full.skip(61)]);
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
