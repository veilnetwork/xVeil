import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/data/node/publication_time.dart';

void main() {
  test('only authorized sources can resolve the per-device routes', () async {
    final config = jsonEncode({
      'scope': '01' * 32,
      'witnesses': [
        for (var i = 1; i <= 3; i++)
          {'public_key': '0$i' * 32, 'node_id': '1$i' * 32},
      ],
    });
    for (final direct in [true, false]) {
      for (final entry in <List<String>?, int>{
        null: 3,
        []: 0,
        ['local_network']: 0,
        ['nostr']: 1,
        ['dht_bit_torrent']: 2,
      }.entries) {
        int seen = 0;
        final resolved = await publicationRoutesForBoot(
          config,
          direct: direct,
          points: entry.key,
          discover: (flags) async {
            seen = flags;
            throw const PublicationTimeUnavailable();
          },
        );
        expect(seen, direct ? entry.value : 0);
        expect(resolved, isNot(contains('node_id')));
        expect(resolved, isNot(contains('address')));
        expect('public_key'.allMatches(resolved), hasLength(3));
      }
    }
  });
  test('a missing route keeps its pin without a placeholder address', () {
    for (final count in [0, 1, 2, 3]) {
      final config = jsonEncode({
        'scope': '01' * 32,
        'witnesses': [
          for (var i = 1; i <= 3; i++)
            {
              'public_key': '0$i' * 32,
              if (i <= count) 'address': '192.0.2.$i:17996',
            },
        ],
      });
      final toml = withPublicationTime('', config);
      expect('[[publication_time.witnesses]]'.allMatches(toml), hasLength(3));
      expect('public_key = '.allMatches(toml), hasLength(3));
      expect('address = '.allMatches(toml), hasLength(count));
      expect(toml, isNot(contains('null')));
    }
  });

  test('a stalled read and suspend are charged to the original window', () {
    fakeAsync((clock) {
      var uptime = const Duration(minutes: 5);
      final reply = Completer<VerifiedDelegationTime?>();
      const interval = (earliestUnix: 1000, latestUnix: 1026);
      final source = PublicationVerificationClock(
        (_) => reply.future,
        uptime: () => uptime,
      );
      unawaited(source.start());
      expect(source.current, isNull);
      uptime += const Duration(seconds: 9);
      reply.complete(interval);
      clock.flushMicrotasks();
      expect(source.current, interval);
      uptime += const Duration(seconds: 15);
      expect(source.current, isNull);
      source.close();
    });
  });

  test('evidence arriving after close cannot restore the window', () {
    fakeAsync((clock) {
      final reply = Completer<VerifiedDelegationTime?>();
      final source = PublicationVerificationClock(
        (_) => reply.future,
        uptime: () => const Duration(minutes: 5),
      );
      unawaited(source.start());
      source.close();
      reply.complete((earliestUnix: 1000, latestUnix: 1026));
      clock.flushMicrotasks();
      expect(source.current, isNull);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('a regressing uptime invalidates a previously admitted interval', () {
    fakeAsync((clock) {
      var uptime = const Duration(minutes: 5);
      final source = PublicationVerificationClock(
        (_) async => (earliestUnix: 1000, latestUnix: 1026),
        uptime: () => uptime,
      );
      unawaited(source.start());
      clock.flushMicrotasks();
      uptime += const Duration(seconds: 6);
      expect(source.current, isNotNull);
      uptime -= const Duration(seconds: 1);
      expect(source.current, isNull);
      uptime += const Duration(seconds: 2);
      expect(source.current, isNull);
      source.close();
    });
  });
}
