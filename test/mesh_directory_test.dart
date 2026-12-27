import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/mesh_dht.dart';
import 'package:xveil/data/node/mesh_snapshot.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil_peers.dart';
import 'package:xveil/features/settings/yggdrasil_settings.dart';
import 'package:xveil/l10n/app_localizations.dart';

import 'support/fake_setting_storage.dart';

class _Live extends HttpOverrides {}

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
  test(
    'only pinned TCP records are resolved and nonpublic answers are rejected',
    () async {
      final hosts = <String>[];
      final items = await MeshDiscovery.parsePage(
        '''
* `tcp://node.example:9100?key=$key`
* `tcp://bad.local:9100?key=$key`
* `tcp://other.example:80`
* `tls://other.example:80?key=$key`
* `tcp://127.0.0.1:80?key=$key`
* `tcp://other.example:80?key=${key}0`
''',
        (host) async {
          hosts.add(host);
          return [InternetAddress('192.168.1.1'), InternetAddress('1.2.3.4')];
        },
      );
      expect(hosts, ['node.example']);
      expect(items.single.spec, '1.2.3.4:9100#$key');
    },
  );
  test('directory signature, rollback and payload changes', () async {
    final record = MeshRecord.snapshot;
    expect(await record.valid(0), isTrue);
    expect(await record.valid(record.seq + 1), isFalse);
    final modified = Uint8List.fromList(record.value)..last = 0;
    expect(
      await MeshRecord(record.seq, modified, record.signature).valid(0),
      isFalse,
    );
    expect(
      await MeshRecord(record.seq + 1, record.value, record.signature).valid(0),
      isFalse,
    );
    expect(
      decodeMeshList(
        MeshRecord(
          1,
          Uint8List.fromList('1\n${reservePeers.first}'.codeUnits),
          record.signature,
        ),
      ),
      isEmpty,
    );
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
      github: source,
      dht: source,
      reserve: peers,
      active: () => true,
    ).toList();
    expect(items.map((p) => p.spec), [peers.first.spec]);
    expect(calls, 0);
    store.settings[meshPreferencesKey] = 'custom\ninvalid';
    await expectLater(MeshPreferences.read(store), throwsFormatException);
  });
  test(
    'own, last good, GitHub, DHT, reserve are lazy and deduplicated',
    () async {
      final seen = <String>[];
      final prefs = MeshPreferences(MeshChoice.mixed, [peers.first]);
      final items = meshCandidates(
        prefs,
        cached: peers[1],
        github: () async {
          seen.add('github');
          throw const SocketException('offline');
        },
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
        github: () async {
          seen.add('github');
          throw const SocketException('offline');
        },
        dht: () async {
          seen.add('dht');
          return [peers[0], peers[2]];
        },
        reserve: peers,
        active: () => true,
      ).toList();
      expect(all, peers);
      expect(seen, ['github', 'dht']);
    },
  );
  test('disabled Mainline with failed HTTPS reaches bundled reserve', () async {
    final items = meshCandidates(
      MeshPreferences(MeshChoice.automatic, []),
      cached: null,
      github: () async => throw const SocketException('offline'),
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
    () => HttpOverrides.runWithHttpOverrides(() async {
      expect(EmbeddedYggdrasil.automatic, isTrue);
      final store = FakeSettingStorage()
        ..settings[yggdrasilSetting] = '1'
        ..settings[yggdrasilSystemOnlySetting] = '0';
      final directory = MeshDiscovery(
        store,
        MeshPreferences(MeshChoice.automatic, []),
        false,
      );
      try {
        expect(await directory.github(), isNotEmpty);
      } finally {
        directory.close();
      }
      for (final warm in [false, true]) {
        final node = await EmbeddedYggdrasil.start(
          profile: store,
          anonymous: false,
          lanListen: true,
          executable: worker,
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
    }, _Live()),
    skip: worker == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
