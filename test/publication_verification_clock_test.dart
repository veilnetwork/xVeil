import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/data/node/publication_time.dart';

void main() {
  test('app boot never requests a shared clock, even with build pins', () {
    expect(publicationRoutesForBoot(anonymous: false), isEmpty);
    expect(publicationRoutesForBoot(anonymous: true), isEmpty);
    final pins = jsonEncode({
      'witnesses': [
        {'node_id': '01' * 32},
      ],
    });
    expect(
      () => publicationRoutesForBoot(anonymous: false, operatorRoutes: pins),
      throwsFormatException,
    );
    final explicit = jsonEncode({
      'witnesses': [
        {'address': '192.0.2.1:17996'},
      ],
    });
    expect(
      publicationRoutesForBoot(anonymous: false, operatorRoutes: explicit),
      explicit,
    );
    expect(
      publicationRoutesForBoot(anonymous: true, operatorRoutes: explicit),
      isEmpty,
    );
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
