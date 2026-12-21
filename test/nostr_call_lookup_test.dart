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
  @override
  Future<OpenedMailboxMessage> open({
    required Uint8List blob,
    required int ourCertVersion,
  }) async => OpenedMailboxMessage(
    verifiedSender: _peer,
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
