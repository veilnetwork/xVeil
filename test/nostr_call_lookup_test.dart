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

final _me = NodeId.fromHex('ab' * 32);
final _peer = NodeId.fromHex('cd' * 32);

class _Crypto extends Fake implements VeilMailboxCrypto {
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

class _Relay extends Fake implements NostrMailRelay {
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
    final ts = DateTime.now().millisecondsSinceEpoch;
    Uint8List offer(int time) => WireEnvelope.p2pEndpoints(
      jsonEncode({
        'v': 1,
        'ts': time,
        'e': ['test'],
      }),
    ).withFrameId('p2p:ep:$time').encode();
    return {
      'chat': const WireEnvelope.message('later', id: 'm').encode(),
      'expired': offer(ts - 180000),
      'endpoint': offer(ts),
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

  NostrChatRoute create({bool enabled = true, _Relay? second}) {
    final route = NostrChatRoute(
      me: _me,
      peer: _peer,
      crypto: _Crypto(),
      groups: false,
      allowed: () async => active,
      accepted: () async => true,
      allowEndpoints: enabled ? () async => consent : null,
      outgoing: Uint8List(32),
      incoming: Uint8List(32)..first = 1,
      relays: [relay, ?second],
    );
    addTearDown(route.close);
    return route;
  }

  Future<void> receive(InboundMessage m) async {
    delivered.add(WireEnvelope.decode(m.payload).kind);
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

  for (final mode in ['cancel', 'revoke', 'close']) {
    test('ignore a delayed endpoint after $mode', () async {
      final route = create();
      final lookup = route.lookupCallEndpoints(
        receive,
        callPending: () => pending,
      );
      await relay.sent.future;
      if (mode == 'cancel') pending = false;
      if (mode == 'revoke') consent = false;
      if (mode == 'close') route.close();
      relay.release.complete();
      await lookup;
      expect(delivered, isEmpty);
    });
  }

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
