// The addresses this device reached before, kept across restarts.
//
// Reported from the field: "узлы, которые получаем через Nostr / mainline DHT
// не сохраняются между перезапусками — клиент их заново набирает как будто".
// It was true and it was visible in the code: a peer met at a meeting point
// went into the runtime's in-memory table and nowhere else, and `save_config`
// is called by an admin command and by tests — by nothing on any discovery
// path. Every launch paid the whole discovery round again.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/remembered_peers.dart';
import 'package:xveil/data/node/rendezvous_settings.dart';
import 'package:xveil/data/storage/storage.dart';

class _Mem implements Storage {
  final settings = <String, String>{};
  bool refuseWrites = false;

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> putSetting(String key, String value) async {
    if (refuseWrites) throw StateError('no');
    settings[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

RememberedPeer _peer(String t, int seen) =>
    RememberedPeer(transport: t, lastSeenMs: seen);

void main() {
  final scope = rememberedPeerScope(const RendezvousSettings())!;
  group('folding what was seen into what was known', () {
    test('a new address joins and an old one keeps its place', () {
      final merged = mergeRemembered(
        [_peer('tcp://b:2', 200), _peer('tcp://a:1', 100)],
        ['tcp://c:3'],
        nowMs: 300,
      );
      expect(
        merged.map((p) => p.transport),
        ['tcp://c:3', 'tcp://b:2', 'tcp://a:1'],
        reason: 'most recently seen first — that is what decides who survives',
      );
    });

    test('seeing a known address again moves it to the front', () {
      final merged = mergeRemembered(
        [_peer('tcp://b:2', 200), _peer('tcp://a:1', 100)],
        ['tcp://a:1'],
        nowMs: 300,
      );
      expect(merged.first.transport, 'tcp://a:1');
      expect(merged.first.lastSeenMs, 300);
      expect(merged.length, 2, reason: 'the same address is not two entries');
    });

    test('the list is bounded, and it is the oldest that falls off', () {
      final held = [for (var i = 19; i >= 0; i--) _peer('tcp://h$i:1', i)];
      final merged = mergeRemembered(held, const [], nowMs: 999, max: 5);
      expect(merged.length, 5);
      expect(
        merged.map((p) => p.transport),
        [
          'tcp://h19:1',
          'tcp://h18:1',
          'tcp://h17:1',
          'tcp://h16:1',
          'tcp://h15:1',
        ],
        reason:
            'a list that kept the FIRST week it ever saw would describe a '
            'network that no longer exists',
      );
    });

    test('blank addresses are not remembered', () {
      final merged = mergeRemembered(
        [_peer('', 100)],
        ['   ', 'tcp://a:1'],
        nowMs: 200,
      );
      expect(merged.map((p) => p.transport), ['tcp://a:1']);
    });
  });

  group('through the container', () {
    test('what is written comes back', () async {
      final storage = _Mem();
      await rememberPeers(
        storage,
        ['tcp://a:1', 'tcp://b:2'],
        scope: scope,
        nowMs: 10,
      );
      final back = await readRememberedPeers(storage, scope: scope);
      expect(back.map((p) => p.transport).toSet(), {'tcp://a:1', 'tcp://b:2'});
    });

    for (final interval in [
      const Duration(minutes: 2),
      const Duration(hours: 1),
      const Duration(days: 1),
      const Duration(days: 365),
      const Duration(days: 3650),
    ]) {
      for (final direction in [-1, 1]) {
        test('persisted discovery order survives clock correction '
            '${interval * direction}', () async {
          final storage = _Mem();
          final wall = DateTime.utc(2026, 12, 10).millisecondsSinceEpoch;
          final old = [
            for (var i = 0; i < kMaxRememberedPeers; i++) 'tcp://h$i:1',
          ];
          // An existing scoped cache in the writer's observation order.
          storage.settings[kRememberedPeersSetting] = jsonEncode([
            {
              'scope': scope,
              'peers': [
                for (var i = 0; i < old.length; i++)
                  _peer(old[i], wall - i).toJson(),
              ],
            },
          ]);
          final corrected = wall + direction * interval.inMilliseconds;
          final fresh = ['tcp://new:1', old.last, 'tcp://new:1'];
          final result = await rememberPeers(
            storage,
            fresh,
            scope: scope,
            nowMs: corrected,
          );
          expect(result.stored, isTrue);
          // A separate read models the restart before composing node config.
          final back = await readRememberedPeers(storage, scope: scope);
          expect(back.map((p) => p.transport), [
            'tcp://new:1',
            old.last,
            ...old.take(kMaxRememberedPeers - 2),
          ]);
          expect(back.first.lastSeenMs, corrected);
          expect(back[1].lastSeenMs, corrected);
          expect(back[2].lastSeenMs, wall);
          final next = await rememberPeers(
            storage,
            ['tcp://newer:1'],
            scope: scope,
            nowMs: wall,
          );
          expect(next.stored, isTrue);
          expect(
            (await readRememberedPeers(
              storage,
              scope: scope,
            )).map((p) => p.transport).take(3),
            ['tcp://newer:1', 'tcp://new:1', old.last],
          );
        });
      }
    }

    test(
      'different meeting-point names and keys keep separate restart caches',
      () async {
        final storage = _Mem();
        const choices = [
          RendezvousSettings(name: 'lab-one'),
          RendezvousSettings(name: 'lab-one', key: 'sample-key'),
          RendezvousSettings(name: 'lab-two', key: 'sample-key'),
          RendezvousSettings(name: 'lab-two', key: 'sample-key '),
        ];
        final scopes = [
          for (final choice in choices) rememberedPeerScope(choice)!,
        ];
        expect(scopes.toSet(), hasLength(choices.length));
        for (var i = 0; i < scopes.length; i++) {
          expect(await readRememberedPeers(storage, scope: scopes[i]), isEmpty);
          expect(
            (await rememberPeers(
              storage,
              ['tcp://scope$i:1'],
              scope: scopes[i],
              nowMs: 1000 - i,
            )).stored,
            isTrue,
          );
        }
        for (var i = 0; i < scopes.length; i++) {
          final restored = await readRememberedPeers(storage, scope: scopes[i]);
          expect(restored.map((p) => p.transport), ['tcp://scope$i:1']);
          final config = EmbeddedNode.withRememberedPeers('[global]\n', [
            for (final peer in restored) peer.transport,
          ]);
          expect(config, contains('"tcp://scope$i:1"'));
          for (var j = 0; j < scopes.length; j++) {
            if (i != j) expect(config, isNot(contains('"tcp://scope$j:1"')));
          }
        }
        expect(
          storage.settings[kRememberedPeersSetting],
          isNot(contains('sample-key')),
        );
        expect(rememberedPeerScope(null), isNull);
        expect(
          rememberedPeerScope(const RendezvousSettings(name: 'BAD')),
          isNull,
        );
      },
    );

    test('legacy unscoped addresses are not assigned to a new point', () async {
      final storage = _Mem();
      final legacy = jsonEncode([_peer('tcp://legacy:1', 100).toJson()]);
      storage.settings['peers:remembered'] = legacy;
      expect(await readRememberedPeers(storage, scope: scope), isEmpty);
      expect(
        (await rememberPeers(storage, [
          'tcp://current:1',
        ], scope: scope)).stored,
        isTrue,
      );
      expect(
        (await readRememberedPeers(
          storage,
          scope: scope,
        )).map((p) => p.transport),
        ['tcp://current:1'],
      );
      expect(storage.settings['peers:remembered'], legacy);
    });

    test(
      'scope inventory is bounded by observation order, not dates',
      () async {
        final storage = _Mem();
        final scopes = [
          for (var i = 0; i <= kMaxRememberedPeerScopes; i++)
            rememberedPeerScope(RendezvousSettings(name: 'lab-$i'))!,
        ];
        for (var i = 0; i < scopes.length; i++) {
          await rememberPeers(
            storage,
            ['tcp://h$i:1'],
            scope: scopes[i],
            nowMs: 100 - i,
          );
        }
        expect(
          await readRememberedPeers(storage, scope: scopes.first),
          isEmpty,
        );
        for (var i = 1; i < scopes.length; i++) {
          expect(
            (await readRememberedPeers(
              storage,
              scope: scopes[i],
            )).single.transport,
            'tcp://h$i:1',
          );
        }
      },
    );

    test('a damaged entry costs the shortcut and nothing else', () async {
      // An app that could not boot because a cache it keeps for speed would
      // not parse is worse than one that starts from the meeting points.
      final storage = _Mem()..settings[kRememberedPeersSetting] = 'not json';
      expect(await readRememberedPeers(storage, scope: scope), isEmpty);

      storage.settings[kRememberedPeersSetting] = jsonEncode([
        {
          'scope': scope,
          'peers': [
            {'t': 'tcp://good:1', 's': 5},
            {'nonsense': true},
            42,
          ],
        },
      ]);
      final back = await readRememberedPeers(storage, scope: scope);
      expect(back.map((p) => p.transport), ['tcp://good:1']);
    });

    test('a write that will not land does not fail the session', () async {
      final storage = _Mem()..refuseWrites = true;
      final outcome = await rememberPeers(
        storage,
        ['tcp://a:1'],
        scope: scope,
        nowMs: 1,
      );
      expect(outcome.kept.map((p) => p.transport), ['tcp://a:1']);
      expect(storage.settings, isEmpty);
      // And it SAYS so. A caller that marked this set as remembered anyway
      // would never write it again: the set does not change, so nothing looks
      // new, so the whole session goes unremembered after one transient
      // failure (report27 X22).
      expect(outcome.stored, isFalse);
    });

    test('a write that lands says so', () async {
      final storage = _Mem();
      final outcome = await rememberPeers(
        storage,
        ['tcp://a:1'],
        scope: scope,
        nowMs: 1,
      );
      expect(outcome.stored, isTrue);
      expect(storage.settings, isNotEmpty);
    });
  });

  group('into the config the node boots from', () {
    test('the addresses land in [global] where veil reads them', () {
      final toml = EmbeddedNode.withRememberedPeers(
        '[global]\nbootstrap = false\n',
        ['obfs4-tcp://198.51.100.7:5555', 'obfs4-tcp://198.51.100.8:5555'],
      );
      expect(
        toml,
        contains(
          'remembered_peers = ["obfs4-tcp://198.51.100.7:5555", '
          '"obfs4-tcp://198.51.100.8:5555"]',
        ),
      );
    });

    test('nothing remembered leaves the config exactly as it was', () {
      // A device that has met nobody must compose the config it always did —
      // an empty array in [global] reads as a decision somebody took.
      const before = '[global]\nbootstrap = false\n';
      expect(EmbeddedNode.withRememberedPeers(before, const []), before);
      expect(EmbeddedNode.withRememberedPeers(before, ['  ']), before);
    });

    test('writing twice replaces rather than repeats', () {
      var toml = EmbeddedNode.withRememberedPeers('[global]\n', ['tcp://a:1']);
      toml = EmbeddedNode.withRememberedPeers(toml, ['tcp://b:2']);
      expect(toml.split('remembered_peers').length - 1, 1);
      expect(toml, contains('"tcp://b:2"'));
      expect(toml, isNot(contains('"tcp://a:1"')));
    });

    test('duplicates are written once', () {
      final toml = EmbeddedNode.withRememberedPeers('[global]\n', [
        'tcp://a:1',
        'tcp://a:1',
      ]);
      expect(toml.split('"tcp://a:1"').length - 1, 1);
    });
  });
}
