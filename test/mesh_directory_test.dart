import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/mesh_dht.dart';
import 'package:xveil/data/node/mesh_seeds.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil_peers.dart';
import 'package:xveil/features/settings/yggdrasil_settings.dart';
import 'package:xveil/l10n/app_localizations.dart';

import 'support/fake_setting_storage.dart';

void main() {
  final peers = reservePeers.map((s) => MeshPeer.parse(s)!).toList();
  final key = peers.first.key;
  test('only pinned public IPv4 TCP addresses reach provisioning', () {
    for (final addr in [
      '127.0.0.1',
      '10.1.1.1',
      '192.168.3.4',
      '0.0.0.0',
      '172.31.255.2',
      '169.254.169.254',
      '198.18.2.3',
      '192.0.2.5',
      '100.64.1.1',
      '224.1.1.1',
      '[::1]',
      'example.com',
      '127.1',
    ]) {
      expect(MeshPeer.parse('$addr:80#$key'), isNull);
    }
    for (final value in [
      '1.2.3.4:80',
      '1.2.3.4:0#$key',
      '1.2.3.4:65536#$key',
      '1.2.3.4:80#${'0' * 64}',
      '1.2.3.4:80#$key?other',
    ]) {
      expect(MeshPeer.parse(value), isNull);
    }
    final rec = MeshPeer.parse('1.2.3.4:443#$key')!.record();
    expect(rec.sublist(32), [8, 1, 187, 1, 2, 3, 4]);
  });
  test('DHT compact peers are public, limited, and distinct by /24', () {
    final found = DhtCandidates();
    found.add([
      for (final ip in [
        [127, 0, 0, 1],
        [10, 0, 0, 1],
        [169, 254, 1, 1],
        [1, 1, 1, 1],
        [1, 1, 1, 2],
      ])
        Uint8List.fromList([...ip, 0x23, 0x29]),
      Uint8List.fromList([8, 8, 8, 8, 0, 80]),
      Uint8List(5),
      'malformed',
    ]);
    expect(found.items, [('1.1.1.1', 9001)]);
    found.add([
      for (int i = 1; i < 200; i++) Uint8List.fromList([5, 1, i, 1, 5, 20]),
    ]);
    expect(found.items, hasLength(32));
    expect(meshReferrals(found.items, []), hasLength(6));
  });
  test('a learned pin cannot be overwritten by a new DHT referral', () async {
    final store = FakeSettingStorage();
    final directory = MeshDiscovery(
      store,
      MeshPreferences(MeshChoice.automatic, []),
      false,
    );
    addTearDown(directory.close);
    final trusted = MeshPeer.parse('1.1.1.1:9001#$key')!;
    await directory.remember(trusted);
    final next = meshReferrals([
      ('1.1.1.1', 9001),
      ('8.8.8.8', 8080),
    ], await directory.known());
    expect(next.first.key, key);
    expect(next.first.record()[32], 8);
    expect(next.last.key, isEmpty);
    expect(next.last.record()[32], 9);
  });
  test('custom mode touches no public source, cache or reserve', () async {
    final settings = MeshPreferences.parse(MeshChoice.custom, peers.first.spec);
    final store = FakeSettingStorage()
      ..settings[meshPreferencesKey] = settings.encoded;
    final read = await MeshPreferences.read(store);
    var calls = 0;
    Future<List<MeshPeer>> source() async {
      calls++;
      return peers;
    }

    final items = await meshCandidates(
      read,
      cached: peers[1],
      dht: source,
      reserve: peers,
      active: () => true,
    ).toList();
    expect(items.map((p) => p.spec), [peers.first.spec]);
    expect(calls, 0);
    store.settings[meshPreferencesKey] = 'custom\ninvalid';
    await expectLater(MeshPreferences.read(store), throwsFormatException);
  });
  test('own, last good, DHT, reserve are lazy and deduplicated', () async {
    final seen = <String>[];
    final prefs = MeshPreferences(MeshChoice.mixed, [peers.first]);
    final items = meshCandidates(
      prefs,
      cached: peers[1],
      dht: () async {
        seen.add('dht');
        return [peers[0], peers[2]];
      },
      reserve: peers,
      active: () => true,
    );
    expect(await items.first, peers.first);
    expect(seen, isEmpty);
    final all = await meshCandidates(
      prefs,
      cached: peers[1],
      dht: () async {
        seen.add('dht');
        return [peers[0], peers[2]];
      },
      reserve: peers,
      active: () => true,
    ).toList();
    expect(all, peers);
    expect(seen, ['dht']);
  });
  test('disabled Mainline reaches bundled reserve', () async {
    final items = meshCandidates(
      MeshPreferences(MeshChoice.automatic, []),
      cached: null,
      dht: null,
      reserve: peers,
      active: () => true,
    );
    expect(await items.toList(), peers);
  });
  testWidgets(
    'manual settings reject missing key then save a pinned neighbour',
    (tester) async {
      MeshPreferences? saved;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  saved = await showDialog<MeshPreferences>(
                    context: context,
                    builder: (_) =>
                        MeshEditor(MeshPreferences(MeshChoice.custom, [])),
                  );
                },
                child: const Text('edit'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '1.2.3.4:80');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(saved, isNull);
      await tester.enterText(find.byType(TextField), peers.first.spec);
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(saved!.choice, MeshChoice.custom);
      expect(saved!.text, peers.first.spec);
    },
  );
  final worker = Platform.environment['XV_DIRECTORY_TEST_WORKER'];
  test(
    'opt-in live public directory and worker with cold and warm starts',
    () async {
      expect(EmbeddedYggdrasil.automatic, isTrue);
      final store = FakeSettingStorage()
        ..settings[yggdrasilSetting] = '1'
        ..settings[yggdrasilSystemOnlySetting] = '0';
      for (final warm in [false, true]) {
        final node = await EmbeddedYggdrasil.start(
          profile: store,
          anonymous: false,
          lanListen: true,
          executable: worker,
          allowMainline: true,
        );
        expect(node, isNotNull);
        try {
          if (!node!.listener.canAdvertise) {
            await node.connectivity
                .firstWhere((v) => v)
                .timeout(const Duration(seconds: 100));
          }
          await Future<void>.delayed(const Duration(seconds: 2));
          expect(
            store.settings.keys.any((k) => k.contains('lastGood')),
            isTrue,
          );
          expect(node.listener.canAdvertise, isTrue, reason: 'warm=$warm');
        } finally {
          await node?.close();
        }
        expect(node.running, isFalse);
      }
    },
    skip: worker == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
