import 'dart:async';
import 'dart:typed_data';

import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/remembered_peers.dart';
import 'package:xveil/data/node/yggdrasil.dart';

import 'support/fake_setting_storage.dart';

void main() {
  test('address checks share a probe and cannot undo revocation', () async {
    final pending = Completer<List<String>>();
    var reads = 0;
    final listener = (await YggdrasilListener.discover(
      anonymous: false,
      lanListen: true,
      setting: () async => '1',
      port: 9000,
      addresses: () async {
        if (++reads == 1) return ['201::5'];
        if (reads == 2) throw StateError('interface enumeration failed');
        return pending.future;
      },
      available: (_, _) async => true,
    ))!;
    expect(await listener.hasLocalAddress(), isFalse);
    final one = listener.hasLocalAddress();
    final two = listener.hasLocalAddress();
    expect(reads, 3);
    listener.revoke();
    pending.complete(['201::5']);
    expect(await one, isFalse);
    expect(await two, isFalse);
    expect(await listener.hasLocalAddress(), isFalse);
    expect(reads, 3);
  });

  test('restore only a usable profile port on a current interface', () async {
    final profile = FakeSettingStorage();
    final probes = <int>[];
    Future<YggdrasilListener?> discover({bool occupied = false}) =>
        YggdrasilListener.discover(
          anonymous: false,
          lanListen: true,
          setting: () async => '1',
          port: 9064,
          profile: profile,
          addresses: () async => ['201::5'],
          available: (host, port) async {
            probes.add(port);
            if (occupied && port == 9000) throw StateError('busy');
            return true;
          },
        );
    await profile.putSetting(yggdrasilPortSetting, '9000');
    expect((await discover())?.transport, 'tcp://[201::5]:9000');
    expect(probes, [9000]);
    probes.clear();
    final moved = await discover(occupied: true);
    expect(moved?.port, 9064);
    expect(probes, [9000, 9064]);
    await moved!.rememberPort(profile);
    expect(profile.settings.values.single, '9064');
    for (final invalid in ['9064', '22', '-1', '65536', 'bad']) {
      probes.clear();
      await profile.putSetting(yggdrasilPortSetting, invalid);
      expect((await discover())?.port, 9064);
      expect(probes, [9064]);
    }
  });

  test('contact invitations accept only canonical TCP node addresses', () {
    expect(isCanonicalYggdrasilEndpoint('tcp://[201::1]:9000'), isTrue);
    for (final endpoint in [
      'tcp://[201::1]:0',
      'tcp://[201::1]:65536',
      'tcp://[201::1]',
      'tcp://[201::1]:9000/path',
      'tcp://name@[201::1]:9000',
      'tcp://[300::1]:9000',
      'tcp://[::1]:9000',
      'tcp://[0201::1]:9000',
      'quic://[201::1]:9000',
      'tcp://[201::1]:9000?x=1',
    ]) {
      expect(isCanonicalYggdrasilEndpoint(endpoint), isFalse, reason: endpoint);
    }
  });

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
      final master = BootstrapInvite(
        publicKey: Uint8List(32),
        nonce: Uint8List(0),
        algo: 'ed25519',
      );
      expect(result.invitationFor(master, master), isNull);
      final node = BootstrapInvite(
        publicKey: Uint8List(32),
        nonce: Uint8List.fromList([1]),
        algo: 'ed25519',
      );
      expect(result.invitationFor(master, node)?.transport, result.transport);
      final device = BootstrapInvite(
        publicKey: Uint8List(32)..first = 1,
        nonce: node.nonce,
        algo: node.algo,
      );
      expect(result.invitationFor(master, device), isNull);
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
