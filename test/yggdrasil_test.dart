import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/remembered_peers.dart';
import 'package:xveil/data/node/yggdrasil.dart';

void main() {
  test(
    'only an opted-in non-anonymous P2P profile probes interfaces',
    () async {
      var probes = 0;
      for (final (anonymous, lan, setting) in [
        (true, true, '1'),
        (false, false, '1'),
        (false, true, null),
        (false, true, '0'),
      ]) {
        expect(
          await YggdrasilListener.discover(
            anonymous: anonymous,
            lanListen: lan,
            setting: () async => setting,
            port: 9000,
            addresses: () async {
              probes++;
              return [];
            },
          ),
          isNull,
        );
      }
      expect(probes, 0);
    },
  );

  test(
    'bind only a specific local node, tolerate disappearing interface',
    () async {
      final attempts = <String>[];
      final result = await YggdrasilListener.discover(
        anonymous: false,
        lanListen: true,
        setting: () async => '1',
        port: 9000,
        addresses: () async => [
          '::',
          '::1',
          '::ffff:10.1.1.1',
          '2001::1',
          '300::1',
          '200::1%en0',
          'host',
          '200::1"\n',
          '2ff::2',
          '200::1',
        ],
        available: (host, port) async {
          attempts.add(host);
          if (host == '200::1') throw StateError('gone');
          return true;
        },
      );
      expect(attempts, ['200::1', '2ff::2']);
      expect(result!.transport, 'tcp://[2ff::2]:9000');
      expect(result.config, contains('visibility = "trusted"'));
    },
  );

  test('never use direct Yggdrasil contacts as unpinned discovery seeds', () {
    final peers = mergeRemembered(
      [RememberedPeer(transport: 'tcp://[0200::1]:9000', lastSeenMs: 1)],
      ['tcp://[2ff::2]:9000', 'tcp://[2001:db8::1]:9000'],
      nowMs: 2,
    );
    expect(peers.single.transport, 'tcp://[2001:db8::1]:9000');
  });
}
