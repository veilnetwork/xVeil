import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/data/transport/wire_envelope.dart';

class _UnusedCrypto extends Fake implements VeilMailboxCrypto {}

class _UnusedRelay extends Fake implements NostrMailRelay {
  @override
  bool get recentlyResponded => true;
}

void main() {
  final peer = NodeId.fromHex('ab' * 32);
  final tid = 'grp:${'cd' * 32}:${'ef' * 32}:${peer.hex}';
  Uint8List chunk(int i) => const WireEnvelope.groupEntryChunk(
    '{}',
  ).withFrameId('grpc:$tid:$i').encode();

  late NostrChatRoute route;
  late List<Completer<bool>> gates;
  setUp(() {
    gates = [];
    route = NostrChatRoute(
      me: NodeId.fromHex('12' * 32),
      peer: peer,
      crypto: _UnusedCrypto(),
      groups: true,
      allowed: () {
        final gate = Completer<bool>();
        gates.add(gate);
        return gate.future;
      },
      accepted: () async => true,
      outgoing: Uint8List(32),
      incoming: Uint8List(32)..first = 1,
      relays: [_UnusedRelay()],
    );
    addTearDown(route.close);
  });

  test('late permission cannot restore a revoked group route hint', () async {
    Future<void> check() async {
      var pending = true;
      final lookup = route.findOffer(() => pending);
      pending = false;
      await lookup;
    }

    final initial = check();
    gates.single.complete(true);
    await initial;
    expect(route.groupRelayResponded, isTrue);
    final slow = check();
    final newer = check();
    gates.last.complete(false);
    await newer;
    expect(route.groupRelayResponded, isFalse);
    gates[1].complete(true);
    await slow;
    expect(route.groupRelayResponded, isFalse);
  });

  test('tail chunks wait for capacity and recheck consent in order', () async {
    final writes = List.generate(16, (i) => route.deposit(chunk(i)));
    expect(gates, hasLength(4));
    expect(await route.deposit(chunk(16)), 0);
    gates.first.complete(false);
    expect(await writes.first, 0);
    await Future<void>.delayed(Duration.zero);
    expect(gates, hasLength(5));
    // Both an active duplicate and a queued duplicate must return immediately.
    expect(await route.deposit(chunk(4)), 0);
    expect(await route.deposit(chunk(5)), 0);
    for (var i = 1; i < writes.length; i++) {
      gates[i].complete(false);
      expect(await writes[i], 0);
      await Future<void>.delayed(Duration.zero);
      expect(gates.length, lessThanOrEqualTo(i + 5));
    }
    expect(gates, hasLength(16));
  });

  test(
    'queued chunk loses its group binding while waiting for capacity',
    () async {
      final active = List.generate(4, (i) => route.deposit(chunk(i)));
      var current = true;
      final queued = route.deposit(
        chunk(4),
        groupCurrent: (id) {
          expect(id, 'grpc:$tid:4');
          return current;
        },
      );
      current = false;
      gates.first.complete(false);
      expect(await queued, 0);
      expect(gates, hasLength(4));
      for (final gate in gates.skip(1)) {
        gate.complete(false);
      }
      await Future.wait(active);
      final retry = route.deposit(chunk(4), groupCurrent: (_) => true);
      expect(gates, hasLength(5));
      gates.last.complete(false);
      expect(await retry, 0);
    },
  );

  for (final close in [true, false]) {
    test(
      'revocation (close=$close) discards queued chunks before in-flight checks finish',
      () async {
        final writes = List.generate(6, (i) => route.deposit(chunk(i)));
        if (close) {
          route.close();
        } else {
          route.stopReplies();
        }
        expect(await Future.wait(writes.skip(4)), [0, 0]);
        for (final gate in gates) {
          gate.complete(true);
        }
        expect(await Future.wait(writes.take(4)), [0, 0, 0, 0]);
        expect(gates, hasLength(4));
        expect(route.groupRelayResponded, isFalse);
        if (!close) {
          final retry = route.deposit(chunk(0));
          expect(gates, hasLength(5));
          gates.last.complete(false);
          expect(await retry, 0);
        }
      },
    );
  }
}
