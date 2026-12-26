import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_addressing.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/group_content.dart';
import 'package:xveil/state/nostr_chat.dart' show DeviceDiscoveryStatus;

final _me = NodeId.fromHex('ab' * 32);
final _peer = NodeId.fromHex('cd' * 32);

class _Crypto extends Fake implements VeilMailboxCrypto {
  @override
  Future<Uint8List> seal({
    required NodeId recipient,
    required Uint8List appId,
    required int endpointId,
    required Uint8List data,
  }) async => data;

  NodeId sender = _peer;
  @override
  Future<OpenedMailboxMessage> open({
    required Uint8List blob,
    required int ourCertVersion,
  }) async => OpenedMailboxMessage(
    verifiedSender: sender,
    appId: chatAppIdFor(_me),
    endpointId: veilChatEndpointId,
    data: blob,
  );
}

class _Events extends Fake implements NostrMailEvents {
  bool ready = true;
  @override
  Map<String, dynamic>? signSealed(Uint8List label, Uint8List sealed) =>
      ready ? {} : null;
}

class _Relay extends Fake implements NostrMailRelay {
  @override
  final _Events events = _Events();
  @override
  bool get recentlyResponded => true;
  bool acceptWrites = true;
  void Function()? beforeWrite;
  int submissions = 0;
  Future<bool> Function()? delayedWrite;
  int watches = 0;
  Completer<void>? disconnect;
  Completer<void>? closing;
  bool stopped = false;
  Future<void> Function(String, Uint8List)? push;

  @override
  Future<void> watchReplies(
    Uint8List label, {
    required Future<bool> Function() allowed,
    required Future<void> stop,
    required Future<void> Function(String, Uint8List) receive,
  }) async {
    if (!await allowed()) return;
    watches++;
    push = receive;
    final loss = disconnect;
    await (loss == null ? stop : Future.any([stop, loss.future]));
    if (closing != null) await closing!.future;
    stopped = true;
  }

  @override
  Future<bool> publish(
    Map<String, dynamic> event, {
    Future<bool> Function()? allowed,
    void Function()? onRejected,
  }) async {
    beforeWrite?.call();
    if (allowed != null && !await allowed()) return false;
    submissions++;
    final accepted = await delayedWrite?.call() ?? acceptWrites;
    if (!accepted) onRejected?.call();
    return accepted;
  }

  Map<String, Uint8List>? page;
  final sent = Completer<void>();
  final release = Completer<void>();
  int requests = 0;
  bool? latest;
  @override
  Future<Map<String, Uint8List>> fetch(
    Uint8List label, {
    required Future<bool> Function() allowed,
    bool latestOffers = false,
  }) async {
    if (!await allowed()) return {};
    requests++;
    latest = latestOffers;
    if (!sent.isCompleted) sent.complete();
    await release.future;
    if (page != null) return page!;
    final ts = DateTime.now().millisecondsSinceEpoch;
    Uint8List offer(int time) => WireEnvelope.p2pEndpoints(
      jsonEncode({
        'v': 1,
        'ts': time,
        'e': ['test'],
      }),
    ).withFrameId('p2p:ep:$time').encode();
    return {
      'expired': offer(ts - 180000),
      'endpoint': offer(ts),
      // A deferred offer must not starve the rest of the fetched page.
      'chat': const WireEnvelope.message('later', id: 'm').encode(),
    };
  }
}

void main() {
  late _Relay relay;
  late bool active, consent, pending;
  late List<WireKind> delivered;
  setUp(() {
    relay = _Relay();
    active = consent = pending = true;
    delivered = [];
  });

  Future<void> receive(InboundMessage m) async {
    delivered.add(WireEnvelope.decode(m.payload).kind);
  }

  NostrChatRoute create({
    bool enabled = true,
    Future<bool> Function()? policy,
    bool groups = false,
    Future<void> Function(InboundMessage)? replies,
    _Relay? second,
  }) {
    final route = NostrChatRoute(
      me: _me,
      peer: _peer,
      crypto: _Crypto(),
      groups: groups,
      onEndpointReply: replies,
      onGroupReply: groups ? receive : null,
      allowed: policy ?? () async => active,
      accepted: () async => true,
      allowEndpoints: enabled ? () async => consent : null,
      outgoing: Uint8List(32),
      incoming: Uint8List(32)..first = 1,
      relays: [relay, ?second],
    );
    addTearDown(route.close);
    return route;
  }

  Uint8List endpoint(
    int time, {
    bool request = true,
    bool mesh = true,
    NodeId? target,
    bool device = false,
  }) => WireEnvelope.p2pEndpoints(
    jsonEncode({
      'v': 1,
      'ts': time,
      if (device) 'd': _me.hex,
      'e': ['test'],
      if (request) 'r': 1,
      if (mesh)
        'y': {
          'owner': _me.hex,
          'to': (target ?? _peer).hex,
          'key': base64Encode(Uint8List(32)),
          'sig': base64Encode(Uint8List(64)),
        },
    }),
  ).withFrameId('p2p:ep:$time').encode();

  test(
    'device discovery distinguishes read replies from address publication',
    () async {
      final route = NostrChatRoute(
        me: _me,
        peer: _peer,
        crypto: _Crypto(),
        allowed: () async => true,
        accepted: () async => true,
        allowEndpoints: () async => true,
        deviceRoute: (identity: _me, offer: (_) => true),
        outgoing: Uint8List(32),
        incoming: Uint8List(32)..first = 1,
        relays: [relay],
      );
      addTearDown(route.close);
      final wire = endpoint(
        DateTime.now().millisecondsSinceEpoch,
        device: true,
        request: false,
      );
      DeviceDiscoveryStatus status() => DeviceDiscoveryStatus.observed(route);
      relay.events.ready = false;
      expect(await route.deposit(wire), 0);
      expect(relay.submissions, 0);
      expect(status(), DeviceDiscoveryStatus.preparationFailed);
      relay.events.ready = true;
      relay.acceptWrites = false;
      expect(await route.deposit(wire), 0);
      relay.release.complete();
      await route.drain(receive);
      expect(relay.requests, 1);
      expect(route.recentlyResponded, isTrue);
      expect(status(), DeviceDiscoveryStatus.rejected);
      relay.delayedWrite = () => throw TimeoutException('test timeout');
      expect(await route.deposit(wire), 0);
      expect(status(), DeviceDiscoveryStatus.unconfirmed);
      relay.delayedWrite = null;
      relay.acceptWrites = true;
      expect(await route.deposit(wire), 1);
      expect(status(), DeviceDiscoveryStatus.responded);
    },
  );

  test(
    'one accepting relay suffices and late refusals cannot override it',
    () async {
      final second = _Relay()..acceptWrites = false;
      final route = create(groups: true, second: second);
      final first = Completer<bool>();
      final sent = Completer<void>();
      relay.delayedWrite = () {
        sent.complete();
        return first.future;
      };
      final now = DateTime.now().millisecondsSinceEpoch;
      final older = route.deposit(endpoint(now, request: false));
      await sent.future;
      relay.delayedWrite = null;
      expect(await route.deposit(endpoint(now + 1, request: false)), 1);
      first.complete(false);
      expect(await older, 0);
      expect(route.writeFailure, isNull);
      expect(route.groupRelayResponded, isTrue);
    },
  );

  for (final mode in ['route', 'contact', 'endpoint']) {
    test('a change during socket setup cancels a stale $mode write', () async {
      final route = create(replies: receive);
      final wire = mode == 'endpoint'
          ? endpoint(DateTime.now().millisecondsSinceEpoch)
          : const WireEnvelope.message('pending', id: 'm').encode();
      relay.beforeWrite = () {
        if (mode == 'route') active = false;
        if (mode == 'contact') route.stopReplies();
        if (mode == 'endpoint') route.stopEndpointReplies();
      };
      expect(await route.deposit(wire), 0);
      expect(relay.submissions, 0);
      expect(route.writeFailure, isNull);
      expect(route.hasAcceptedDeposit, isFalse);
      relay.beforeWrite = null;
      active = true;
      expect(await route.deposit(wire), 1);
      expect(relay.submissions, 1);
    });
  }

  test('a late relay OK cannot restart a revoked address watch', () async {
    final route = create(replies: receive);
    relay.delayedWrite = () async {
      route.stopEndpointReplies();
      return true;
    };
    expect(
      await route.deposit(endpoint(DateTime.now().millisecondsSinceEpoch)),
      1,
    );
    await pumpEventQueue();
    expect(relay.submissions, 1);
    expect(relay.watches, 0);
  });

  test('changing address consent does not cancel private text', () async {
    final route = create();
    relay.beforeWrite = route.stopEndpointReplies;
    expect(
      await route.deposit(const WireEnvelope.message('chat', id: 'm').encode()),
      1,
    );
    expect(relay.submissions, 1);
  });

  test('an unacknowledged write is not an explicit relay rejection', () async {
    final route = create(groups: true);
    relay.delayedWrite = () => throw TimeoutException('test timeout');
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(await route.deposit(endpoint(now, request: false)), 0);
    expect(route.writeFailure, NostrWriteFailure.timeout);
    expect(route.groupRelayResponded, isFalse);
  });

  test('a rejected write does not count as an accepted deposit', () async {
    final route = create(replies: receive, groups: true);
    final wire = endpoint(
      DateTime.now().millisecondsSinceEpoch,
      request: false,
    );
    relay.acceptWrites = false;
    expect(await route.deposit(wire), 0);
    expect(route.hasAcceptedDeposit, isFalse);
    expect(route.writeFailure, NostrWriteFailure.rejected);
    expect(route.groupRelayResponded, isFalse);
    relay.acceptWrites = true;
    expect(await route.deposit(wire), 1);
    expect(route.hasAcceptedDeposit, isTrue);
    expect(route.writeFailure, isNull);
    expect(route.groupRelayResponded, isTrue);
  });

  test(
    'Veil recovery closes offers and immediate loss rechecks once',
    () async {
      final route = create(replies: receive);
      route.listenForOffers();
      await pumpEventQueue();
      final stale = relay.push!;
      route.observeFallback(false);
      route.observeFallback(true);
      route.observeFallback(true);
      await pumpEventQueue();
      expect(relay.stopped, isTrue);
      expect(relay.watches, 2);
      final wire = endpoint(DateTime.now().millisecondsSinceEpoch);
      await stale('request', wire);
      expect(delivered, isEmpty);
      await relay.push!('request', wire);
      expect(delivered, [WireKind.p2pEndpoints]);
    },
  );

  test('an inventory change cannot grant fallback or P2P consent', () async {
    final route = create(replies: receive);
    route.observeFallback(false);
    active = false;
    route.observeFallback(true);
    await pumpEventQueue();
    expect(relay.watches, 0);
    active = true;
    consent = false;
    route.observeFallback(false);
    route.observeFallback(true);
    await pumpEventQueue();
    expect(relay.watches, 0);
    consent = true;
    route.refreshEndpointPolicy();
    await pumpEventQueue();
    expect(relay.watches, 1);
    route.refreshEndpointPolicy();
    route.close();
    await pumpEventQueue();
    expect(relay.watches, 1);
    expect(relay.stopped, isTrue);
  });

  test('live offer subscription requires both permissions', () async {
    create(enabled: false, replies: receive).listenForOffers();
    await pumpEventQueue();
    final route = create(replies: receive);
    consent = false;
    route.listenForOffers();
    await pumpEventQueue();
    consent = true;
    active = false;
    route.listenForOffers();
    await pumpEventQueue();
    expect(relay.watches, 0);
    active = true;
    route.listenForOffers();
    await pumpEventQueue();
    expect(relay.watches, 1);
    consent = false;
    await relay.push!('late', endpoint(DateTime.now().millisecondsSinceEpoch));
    await pumpEventQueue();
    expect(delivered, isEmpty);
    expect(relay.stopped, isTrue);
  });

  test('live offers share one watch and stop on revocation', () async {
    final route = create(replies: receive);
    route.listenForOffers();
    route.listenForOffers();
    await pumpEventQueue();
    final now = DateTime.now().millisecondsSinceEpoch;
    await relay.push!('first', endpoint(now));
    await relay.push!('first', endpoint(now));
    await relay.push!(
      'chat',
      const WireEnvelope.message('later', id: 'm').encode(),
    );
    expect(await route.deposit(endpoint(now + 1)), 1);
    await relay.push!('second', endpoint(now + 2));
    expect(relay.watches, 1);
    expect(relay.stopped, isFalse);
    route.stopEndpointReplies();
    await relay.push!('late', endpoint(now + 3));
    await pumpEventQueue();
    expect(relay.stopped, isTrue);
    expect(delivered, [WireKind.p2pEndpoints, WireKind.p2pEndpoints]);
  });

  test(
    'only an accepted reciprocal mesh request starts a bounded watch',
    () async {
      final route = create(replies: receive);
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(await route.deposit(endpoint(now, request: false)), 1);
      expect(await route.deposit(endpoint(now + 1, mesh: false)), 1);
      expect(await route.deposit(endpoint(now + 2, target: _me)), 1);
      relay.acceptWrites = false;
      expect(await route.deposit(endpoint(now + 3)), 0);
      await pumpEventQueue();
      expect(relay.watches, 0);
      relay.acceptWrites = true;
      expect(await route.deposit(endpoint(now + 4)), 1);
      expect(await route.deposit(endpoint(now + 5)), 1);
      await pumpEventQueue();
      expect(relay.watches, 1);
      await relay.push!(
        'chat',
        const WireEnvelope.message('later', id: 'm').encode(),
      );
      await relay.push!('expired', endpoint(now - 180000));
      expect(delivered, isEmpty);
      expect(relay.stopped, isFalse);
      await relay.push!('endpoint', endpoint(now, mesh: false, request: false));
      await pumpEventQueue();
      expect(relay.stopped, isTrue);
      expect(delivered, [WireKind.p2pEndpoints]);
      expect(await route.deposit(endpoint(now + 6)), 1);
      await pumpEventQueue();
      expect(relay.watches, 1);
      relay.release.complete();
      await route.drain(receive);
      expect(delivered, [WireKind.p2pEndpoints, WireKind.message]);
    },
  );

  for (final mode in ['close', 'inactive', 'revoked', 'policy change']) {
    test('live mesh response ignored after $mode on all relays', () async {
      final second = _Relay();
      final route = create(replies: receive, second: second);
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(await route.deposit(endpoint(now)), 2);
      await pumpEventQueue();
      if (mode == 'close') route.close();
      if (mode == 'policy change') route.stopEndpointReplies();
      if (mode == 'inactive') active = false;
      if (mode == 'revoked') consent = false;
      await relay.push!('endpoint', endpoint(now));
      await pumpEventQueue();
      expect(relay.stopped && second.stopped, isTrue);
      consent = active = true;
      await second.push!('endpoint', endpoint(now));
      expect(delivered, isEmpty);
    });
  }

  testWidgets('a poll overlapping a restarted watch renews only once', (
    tester,
  ) async {
    final route = create(replies: receive);
    route.observeFallback(false);
    route.observeFallback(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 15));
    route.listenForOffers();
    route.listenForOffers();
    await tester.pump();
    expect(relay.watches, 1);
    final stale = relay.push!;
    await tester.pump(const Duration(seconds: 14));
    expect(relay.watches, 2);
    final wire = endpoint(DateTime.now().millisecondsSinceEpoch);
    await stale('request', wire);
    expect(delivered, isEmpty);
    await relay.push!('request', wire);
    expect(delivered, [WireKind.p2pEndpoints]);
    await tester.pump(const Duration(seconds: 29));
    expect(relay.watches, 2);
    await relay.push!('late', wire);
    expect(delivered, hasLength(1));
  });

  testWidgets('a silent relay is released after one polling interval', (
    tester,
  ) async {
    final route = create(replies: receive);
    expect(
      await route.deposit(endpoint(DateTime.now().millisecondsSinceEpoch)),
      1,
    );
    await tester.pump();
    expect(relay.watches, 1);
    await tester.pump(const Duration(seconds: 30));
    expect(relay.stopped, isTrue);
    expect(delivered, isEmpty);
  });

  final group = '01' * 32;
  String transfer(NodeId to, {String? gid}) =>
      'grp:${gid ?? group}:${'02' * 32}:${to.hex}';
  Uint8List snapshot(NodeId to, {String? gid}) => const WireEnvelope.groupEntry(
    '{}',
  ).withFrameId(transfer(to, gid: gid)).encode();

  test(
    'group rebinding during relay setup withholds the old snapshot',
    () async {
      final route = create(groups: true, replies: receive);
      final wire = snapshot(_peer);
      var current = true;
      relay.beforeWrite = () => current = false;
      expect(
        await route.deposit(
          wire,
          groupCurrent: (id) {
            expect(id, transfer(_peer));
            return current;
          },
        ),
        0,
      );
      expect(current, isFalse);
      expect(relay.submissions, 0);
      expect(relay.watches, 0);
      relay.beforeWrite = null;
      expect(await route.deposit(wire, groupCurrent: (_) => true), 1);
      expect(relay.submissions, 1);
    },
  );

  test('return of Veil cancels group replies and a queued renewal', () async {
    final route = create(groups: true, replies: receive);
    expect(await route.deposit(snapshot(_peer)), 1);
    route.listenForOffers();
    await pumpEventQueue();
    expect(relay.watches, 2);
    route.listenForOffers();
    route.observeFallback(false);
    await pumpEventQueue();
    expect(relay.stopped, isTrue);
    expect(relay.watches, 2);
    expect(route.groupRelayResponded, isFalse);
  });

  test(
    'group subscription handles only replies for this group and direction',
    () async {
      final second = _Relay();
      final route = create(groups: true, enabled: false, second: second);
      relay.acceptWrites = second.acceptWrites = false;
      expect(await route.deposit(snapshot(_peer)), 0);
      expect(relay.watches, 0);
      relay.acceptWrites = second.acceptWrites = true;
      expect(await route.deposit(snapshot(_peer)), 2);
      await pumpEventQueue();
      expect(relay.watches, 1);
      expect(second.watches, 1);
      final push = relay.push!;
      await push('chat', const WireEnvelope.message('later', id: 'm').encode());
      await push('endpoint', endpoint(DateTime.now().millisecondsSinceEpoch));
      await push('different', snapshot(_me, gid: '04' * 32));
      await push('outbound', snapshot(_peer));
      await push('wrongAck', WireEnvelope.ack(transfer(_me)).encode());
      await push(
        'otherAck',
        WireEnvelope.ack(transfer(_peer, gid: '03' * 32)).encode(),
      );
      expect(delivered, isEmpty);
      await Future.wait([
        push('item', snapshot(_me)),
        second.push!('item', snapshot(_me)),
      ]);
      await push('receipt', WireEnvelope.ack(transfer(_peer)).encode());
      expect(delivered, [WireKind.groupEntry, WireKind.ack]);
      active = false;
      await push('revoked', snapshot(_me));
      await pumpEventQueue();
      expect(relay.stopped && second.stopped, isTrue);
      expect(delivered, hasLength(2));
    },
  );

  test(
    'one window follows at most 16 published groups on this route',
    () async {
      final route = create(groups: true);
      for (var i = 1; i <= 17; i++) {
        final gid = i.toRadixString(16).padLeft(64, '0');
        expect(await route.deposit(snapshot(_peer, gid: gid)), 1);
        await pumpEventQueue();
        await relay.push!('item $i', snapshot(_me, gid: gid));
        expect(delivered, hasLength(i > 16 ? 16 : i));
      }
      expect(relay.watches, 1);
      route.close();
      await pumpEventQueue();
      expect(relay.stopped, isTrue);
    },
  );

  testWidgets(
    'a fresh group write reopens only a lost watch once within its deadline',
    (tester) async {
      final other = _Relay();
      final route = create(groups: true, second: other);
      final first = relay.disconnect = Completer<void>();
      expect(await route.deposit(snapshot(_peer)), 2);
      await tester.pump(const Duration(seconds: 20));
      final stale = relay.push!;
      first.complete();
      await tester.pump();
      expect(relay.watches, 1);
      expect(await route.deposit(snapshot(_peer)), 0);
      expect(relay.watches, 1);
      relay.disconnect = Completer<void>();
      final next = '03' * 32;
      expect(await route.deposit(snapshot(_peer, gid: next)), 2);
      await tester.pump();
      expect(relay.watches, 2);
      expect(other.watches, 1);
      await stale('expired', snapshot(_me));
      expect(delivered, isEmpty);
      await relay.push!('new', snapshot(_me, gid: next));
      expect(delivered, [WireKind.groupEntry]);
      relay.disconnect!.complete();
      await tester.pump();
      expect(await route.deposit(snapshot(_peer, gid: '04' * 32)), 2);
      await tester.pump(const Duration(seconds: 10));
      expect(relay.watches, 2);
      expect(other.stopped, isTrue);
      expect(await route.deposit(snapshot(_peer, gid: '05' * 32)), 2);
      await tester.pump();
      expect(other.watches, 1);
      expect(relay.watches, 2);
    },
  );

  testWidgets(
    'an explicit refusal then acceptance of the same snapshot recovers once',
    (tester) async {
      final other = _Relay();
      final route = create(groups: true, second: other);
      for (final n in ['01', '03']) {
        final lost = relay.disconnect = Completer<void>();
        expect(await route.deposit(snapshot(_peer, gid: n * 32)), 2);
        await tester.pump();
        lost.complete();
        await tester.pump();
      }
      expect(relay.watches, 2);
      expect(other.watches, 1);
      await tester.pump(const Duration(seconds: 20));
      final queued = snapshot(_peer, gid: '04' * 32);
      other.acceptWrites = relay.acceptWrites = false;
      final refused = <String>[];
      expect(await route.deposit(queued, onGroupRefused: refused.add), 0);
      expect(await route.deposit(queued, onGroupRefused: refused.add), 0);
      expect(refused, [transfer(_peer, gid: '04' * 32)]);
      expect(relay.watches, 2);
      other.acceptWrites = relay.acceptWrites = true;
      expect(await route.deposit(snapshot(_peer, gid: '05' * 32)), 2);
      expect(relay.watches, 2);
      final last = relay.disconnect = Completer<void>();
      expect(await route.deposit(queued), 2);
      await tester.pump();
      expect(relay.watches, 3);
      expect(other.watches, 1);
      await relay.push!('recovered', snapshot(_me, gid: '04' * 32));
      expect(delivered, [WireKind.groupEntry]);
      last.complete();
      await tester.pump();
      final more = snapshot(_peer, gid: '06' * 32);
      other.acceptWrites = relay.acceptWrites = false;
      expect(await route.deposit(more), 0);
      other.acceptWrites = relay.acceptWrites = true;
      expect(await route.deposit(more), 2);
      await tester.pump(const Duration(seconds: 10));
      expect(relay.watches, 3);
      expect(other.stopped, isTrue);
    },
  );

  for (final pause in [false, true]) {
    testWidgets(
      'group refusal cannot cross relays or route changes (pause: $pause)',
      (tester) async {
        final other = _Relay();
        final route = create(groups: true, second: other);
        for (final n in ['01', '03']) {
          final lost = relay.disconnect = Completer<void>();
          expect(await route.deposit(snapshot(_peer, gid: n * 32)), 2);
          await tester.pump();
          lost.complete();
          await tester.pump();
        }
        final queued = snapshot(_peer, gid: '04' * 32);
        other.acceptWrites = relay.acceptWrites = false;
        expect(await route.deposit(queued), 0);
        if (pause) {
          route.observeFallback(false);
          await tester.pump();
          route.observeFallback(true);
          relay.acceptWrites = true;
        } else {
          other.acceptWrites = true;
        }
        expect(await route.deposit(queued), 1);
        await tester.pump(const Duration(seconds: 30));
        expect(relay.watches, 2);
      },
    );
  }

  testWidgets(
    'group fallback return needs a new accepted write and retains the deadline',
    (tester) async {
      final route = create(groups: true);
      expect(await route.deposit(snapshot(_peer)), 1);
      await tester.pump(const Duration(seconds: 22));
      route.observeFallback(false);
      await tester.pump();
      expect(relay.stopped, isTrue);
      route.observeFallback(true);
      await tester.pump();
      expect(relay.watches, 1);
      final next = '03' * 32;
      relay.acceptWrites = false;
      expect(await route.deposit(snapshot(_peer, gid: next)), 0);
      expect(relay.watches, 1);
      relay.acceptWrites = true;
      relay.stopped = false;
      expect(await route.deposit(snapshot(_peer, gid: next)), 1);
      await tester.pump();
      expect(relay.watches, 2);
      expect(relay.stopped, isFalse);
      await tester.pump(const Duration(seconds: 8));
      expect(relay.stopped, isTrue);
    },
  );

  testWidgets(
    'early retry excludes partial success, chunks and a closed window',
    (tester) async {
      final other = _Relay();
      final route = create(groups: true, second: other);
      final refused = <String>[];
      Future<int> send(Uint8List wire) =>
          route.deposit(wire, onGroupRefused: refused.add);
      expect(await send(snapshot(_peer)), 2);
      relay.acceptWrites = false;
      expect(await send(snapshot(_peer, gid: '03' * 32)), 1);
      other.acceptWrites = false;
      final chunk = const WireEnvelope.groupEntryChunk(
        '{}',
      ).withFrameId('grpc:${transfer(_peer)}:0').encode();
      expect(await send(chunk), 0);
      await tester.pump(const Duration(seconds: 30));
      expect(await send(snapshot(_peer, gid: '04' * 32)), 0);
      expect(refused, isEmpty);
    },
  );

  testWidgets('chunks share a single fixed group reply window', (tester) async {
    final route = create(groups: true);
    Uint8List chunk(int i) => const WireEnvelope.groupEntryChunk(
      '{}',
    ).withFrameId('grpc:${transfer(_peer)}:$i').encode();
    expect(await route.deposit(chunk(0)), 1);
    await tester.pump(const Duration(seconds: 28));
    expect(await route.deposit(chunk(1)), 1);
    await tester.pump();
    expect(relay.watches, 1);
    expect(relay.stopped, isFalse);
    await relay.push!(
      'committed',
      WireEnvelope.ack('grpa:${transfer(_peer)}').encode(),
    );
    expect(delivered, [WireKind.ack]);
    await tester.pump(const Duration(seconds: 2));
    expect(relay.stopped, isTrue);
    await relay.push!('late', snapshot(_me));
    expect(delivered, hasLength(1));
  });

  test('a contact veto stops group replies even before any response', () async {
    final route = create(groups: true);
    expect(await route.deposit(snapshot(_peer)), 1);
    await pumpEventQueue();
    route.stopReplies();
    await pumpEventQueue();
    expect(relay.stopped, isTrue);
    await relay.push!('late', snapshot(_me));
    expect(delivered, isEmpty);
  });

  for (final revoke in [false, true]) {
    test(
      'a new group write waits for teardown and respects veto=$revoke',
      () async {
        final route = create(groups: true);
        relay.closing = Completer<void>();
        expect(await route.deposit(snapshot(_peer)), 1);
        await pumpEventQueue();
        route.observeFallback(false);
        route.observeFallback(true);
        expect(await route.deposit(snapshot(_peer, gid: '03' * 32)), 1);
        expect(await route.deposit(snapshot(_peer, gid: '04' * 32)), 1);
        await pumpEventQueue();
        expect(relay.watches, 1);
        if (revoke) route.stopReplies();
        relay.closing!.complete();
        await pumpEventQueue();
        expect(relay.watches, revoke ? 1 : 2);
      },
    );
  }

  test(
    'a stale relay confirmation cannot resume a paused group watch',
    () async {
      final route = create(groups: true);
      expect(await route.deposit(snapshot(_peer)), 1);
      await pumpEventQueue();
      relay.delayedWrite = () async {
        route.observeFallback(false);
        route.observeFallback(true);
        return true;
      };
      expect(await route.deposit(snapshot(_peer, gid: '03' * 32)), 1);
      await pumpEventQueue();
      expect(relay.stopped, isTrue);
      expect(relay.watches, 1);
    },
  );

  test('a contact policy change prevents a late group subscription', () async {
    final route = create(groups: true);
    relay.delayedWrite = () async {
      route.stopReplies();
      return true;
    };
    expect(await route.deposit(snapshot(_peer)), 1);
    await pumpEventQueue();
    expect(relay.watches, 0);
    expect(route.groupRelayResponded, isFalse);
  });

  WireEnvelope request() {
    final r = GroupContentRequest(
      groupId: NodeId.fromHex('ef' * 32),
      contentId: 'aa' * 32,
      requester: _me,
      nonce: '00112233445566778899aabb',
      tsMs: DateTime.now().millisecondsSinceEpoch,
      signature: Uint8List(64),
      authorPubKey: Uint8List(32),
    );
    return WireEnvelope.groupContentRequest(jsonEncode(r.toJson())).withFrameId(
      'gcr:${r.groupId.hex}:${r.contentId}:${r.nonce}:${_peer.hex}',
    );
  }

  for (final mode in [
    'groups off',
    'refused write',
    'wrong id',
    'stream off',
    'revoke stream',
    'route restored',
    'cancel',
    'revoke endpoints',
    'call',
  ]) {
    test('holder lookup with $mode', () async {
      final route = create(groups: mode != 'groups off');
      relay.acceptWrites = mode != 'refused write';
      final frame = request();
      expect(
        await route.deposit(frame.encode()),
        mode == 'groups off' || !relay.acceptWrites ? 0 : 1,
      );
      var stream = mode != 'stream off';
      final file = route.lookupGroupContentEndpoints(
        receive,
        frameId: mode == 'wrong id' ? 'other' : frame.frameId!,
        pending: () => pending,
        allowStream: () async => stream,
      );
      if ([
        'groups off',
        'refused write',
        'wrong id',
        'stream off',
      ].contains(mode)) {
        relay.release.complete();
        await file;
        expect(relay.requests, 0);
        return;
      }
      await relay.sent.future.timeout(const Duration(seconds: 2));
      if (mode == 'cancel') pending = false;
      if (mode == 'revoke stream') stream = false;
      if (mode == 'route restored') active = false;
      if (mode == 'revoke endpoints') consent = false;
      final call = mode == 'call'
          ? route.lookupCallEndpoints(receive, callPending: () => true)
          : null;
      relay.release.complete();
      await file;
      await call;
      expect(relay.requests, call == null ? 1 : 2);
      expect(delivered, call == null ? isEmpty : [WireKind.p2pEndpoints]);
      consent = active = true;
      await route.drain(receive);
      expect(
        delivered,
        unorderedEquals([WireKind.message, WireKind.p2pEndpoints]),
      );
    });
  }

  test(
    'linked route delivers only fresh offers to the device verifier',
    () async {
      final master = NodeId.fromHex('ef' * 32);
      final crypto = _Crypto();
      final offers = <String>[];
      final route = NostrChatRoute(
        me: _me,
        peer: _peer,
        crypto: crypto,
        allowed: () async => active,
        accepted: () async => active,
        allowEndpoints: () async => consent,
        deviceRoute: (
          identity: master,
          offer: (body) {
            offers.add(body);
            return true;
          },
        ),
        outgoing: Uint8List(32),
        incoming: Uint8List(32)..first = 1,
        relays: [relay],
      );
      addTearDown(route.close);
      relay.release.complete();
      await route.drain(receive);
      expect(offers, isEmpty);
      expect(relay.requests, 1);
      expect(relay.latest, isTrue);
      crypto.sender = master;
      consent = false;
      await route.drain(receive);
      expect(relay.requests, 1, reason: 'denial precedes the subscription');
      expect(offers, isEmpty);
      consent = true;
      await route.drain(receive);
      await route.drain(receive);
      expect(offers, hasLength(1));
      expect(delivered, isEmpty);
      final ts = DateTime.now().millisecondsSinceEpoch;
      for (final fields in [
        <String, Object>{},
        {
          'd': _me.hex,
          'y': {'owner': master.hex, 'to': _me.hex},
        },
        {
          'd': _peer.hex,
          'y': {'owner': master.hex, 'to': _peer.hex},
        },
        {
          'd': _me.hex,
          'y': {'owner': _peer.hex, 'to': _peer.hex},
        },
      ]) {
        final wire = WireEnvelope.p2pEndpoints(
          jsonEncode({
            'v': 1,
            'ts': ts,
            'e': ['test'],
            ...fields,
          }),
        ).withFrameId('p2p:ep:$ts').encode();
        expect(await route.deposit(wire), 0);
      }
      expect(
        await route.deposit(
          const WireEnvelope.message('never', id: 'm').encode(),
        ),
        0,
      );
    },
  );

  for (final linked in [false, true]) {
    test(
      'route return during a poll defers only addresses (linked=$linked)',
      () async {
        final offers = <String>[];
        var routeChecks = 0;
        final route = NostrChatRoute(
          me: _me,
          peer: _peer,
          crypto: _Crypto(),
          allowed: () async {
            routeChecks++;
            return active;
          },
          accepted: () async => true,
          allowEndpoints: () async => true,
          deviceRoute: linked
              ? (
                  identity: _peer,
                  offer: (String body) {
                    offers.add(body);
                    return true;
                  },
                )
              : null,
          outgoing: Uint8List(32),
          incoming: Uint8List(32)..first = 1,
          relays: [relay],
        );
        addTearDown(route.close);
        final reading = route.drain(receive);
        await relay.sent.future.timeout(const Duration(seconds: 2));
        active = false;
        relay.release.complete();
        await reading;
        expect(routeChecks, 2, reason: 'subscribe and one fresh offer');
        expect(offers, isEmpty);
        expect(delivered, linked ? isEmpty : [WireKind.message]);
        active = true;
        await route.drain(receive);
        await route.drain(receive);
        expect(offers, hasLength(linked ? 1 : 0));
        expect(
          delivered,
          linked ? isEmpty : [WireKind.message, WireKind.p2pEndpoints],
        );
      },
    );
  }

  test('denying endpoints leaves ordinary chat subscriptions intact', () async {
    final route = create();
    consent = false;
    relay.release.complete();
    await route.drain(receive);
    expect(relay.requests, 1);
    expect(relay.latest, isFalse);
    expect(delivered, [WireKind.message]);
  });

  for (final mode in ['disabled', 'inactive', 'denied', 'cancelled']) {
    test('no call lookup request when $mode', () async {
      final route = create(enabled: mode != 'disabled');
      active = mode != 'inactive';
      consent = mode != 'denied';
      pending = mode != 'cancelled';
      relay.release.complete();
      await route.lookupCallEndpoints(receive, callPending: () => pending);
      expect(relay.requests, 0);
      expect(delivered, isEmpty);
    });
  }

  for (final contact in [true, false]) {
    test(
      'a poll started before a policy change (contact=$contact) leaves stale work unread',
      () async {
        final route = create();
        final poll = route.drain(receive);
        await relay.sent.future;
        if (contact) {
          route.stopReplies();
        } else {
          route.stopEndpointReplies();
        }
        relay.release.complete();
        await poll;
        expect(delivered, contact ? isEmpty : [WireKind.message]);
        await route.drain(receive);
        await route.drain(receive);
        expect(
          delivered,
          unorderedEquals([WireKind.message, WireKind.p2pEndpoints]),
        );
      },
    );
  }

  for (final mode in [
    'cancel',
    'revoke',
    'close',
    'route restored',
    'policy change',
    'contact change',
  ]) {
    test('ignore a delayed endpoint after $mode', () async {
      final route = create();
      final lookup = route.lookupCallEndpoints(
        receive,
        callPending: () => pending,
      );
      await relay.sent.future;
      if (mode == 'cancel') pending = false;
      if (mode == 'revoke') consent = false;
      if (mode == 'policy change') route.stopEndpointReplies();
      if (mode == 'contact change') route.stopReplies();
      if (mode == 'route restored') active = false;
      if (mode == 'close') route.close();
      relay.release.complete();
      await lookup;
      expect(delivered, isEmpty);
    });
  }

  test('a returning direct route invalidates a late publish check', () async {
    final started = Completer<void>();
    final decision = Completer<bool>();
    var writing = false;
    relay.beforeWrite = () => writing = true;
    final route = create(
      policy: () async {
        if (!writing) return true;
        started.complete();
        return decision.future;
      },
    );
    final send = route.deposit(
      const WireEnvelope.message('pending', id: 'm').encode(),
    );
    await started.future.timeout(const Duration(seconds: 1));
    route.observeFallback(false);
    decision.complete(true);
    expect(await send, 0);
    expect(relay.submissions, 0);
  });

  for (final revoke in [false, true]) {
    test('mailbox delivers before a silent relay, revoke=$revoke', () async {
      final fast = _Relay();
      final route = create(second: fast, groups: true);
      final group = const WireEnvelope.groupEntry(
        '{}',
      ).withFrameId('grp:${'12' * 32}:${'34' * 32}:${_me.hex}').encode();
      final invite = const WireEnvelope.spaceInvite(
        '{}',
      ).withFrameId('space-invite:${'56' * 32}').encode();
      fast.page = {'group': group, 'invite': invite};
      relay.page = {
        ...fast.page!,
        'chat': const WireEnvelope.message('later', id: 'm').encode(),
      };
      final counts = <int>[];
      route.onPollForTest = (verified, timeouts, errors) =>
          counts.addAll([verified, timeouts, errors]);
      final poll = route.drain(receive);
      await Future.wait([relay.sent.future, fast.sent.future]);
      fast.release.complete();
      await pumpEventQueue();
      final early = [...delivered];
      if (revoke) route.stopReplies();
      relay.release.complete();
      await poll;
      expect(early, [WireKind.groupEntry, WireKind.spaceInvite]);
      expect(delivered, [...early, if (!revoke) WireKind.message]);
      expect(counts, [3, 0, 0]);
      await route.drain(receive);
      expect(delivered, [...early, WireKind.message]);
    });
  }

  test('mirror duplicates wait for the next poll after a decline', () async {
    final fast = _Relay();
    final route = create(second: fast);
    final frame = const WireEnvelope.message('first', id: 'm').encode();
    fast.page = {'first': frame};
    relay.page = {
      'first': frame,
      'second': const WireEnvelope.message('next', id: 'n').encode(),
    };
    final entered = Completer<void>();
    final release = Completer<void>();
    final ids = <String>[];
    Future<void> deliver(InboundMessage message) async {
      final id = WireEnvelope.decode(message.payload).id!;
      ids.add(id);
      if (id == 'm' && !entered.isCompleted) {
        entered.complete();
        await release.future;
        message.onDeclined!('try again');
      }
    }

    final poll = route.drain(deliver);
    fast.release.complete();
    await entered.future.timeout(const Duration(seconds: 1));
    relay.release.complete();
    await pumpEventQueue();
    expect(ids, ['m']);
    release.complete();
    await poll;
    expect(ids, ['m', 'n']);
    await route.drain(deliver);
    await route.drain(deliver);
    expect(ids, ['m', 'n', 'm']);
  });

  test('a fast relay wins once, leaving chat for the regular poll', () async {
    final slow = _Relay();
    final route = create(second: slow);
    final first = Completer<void>();
    final lookup = route.lookupCallEndpoints((m) async {
      await receive(m);
      if (!first.isCompleted) first.complete();
    }, callPending: () => pending);
    relay.release.complete();
    await first.future.timeout(const Duration(seconds: 1));
    expect(delivered, [WireKind.p2pEndpoints]);
    expect(relay.latest, isTrue);
    slow.release.complete();
    await lookup;
    await route.lookupCallEndpoints(receive, callPending: () => pending);
    expect(relay.requests, 1);
    expect(slow.requests, 1);
    await route.drain(receive);
    expect(relay.latest, isFalse);
    expect(delivered, [WireKind.p2pEndpoints, WireKind.message]);
  });
}
