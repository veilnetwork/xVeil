import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/nostr_chat.dart';

class _Store extends Fake implements Storage {
  _Store(this.me, this.peers);
  final NodeId me;
  final List<NodeId> peers;
  final checks = <NodeId>[];
  final release = Completer<Contact?>();

  @override
  Future<String?> getSetting(String key) async => jsonEncode({
    for (final peer in peers)
      peer.hex: [NostrChatCode.create(me, peer), 'wss://relay.invalid'],
  });

  @override
  Future<Contact?> getContact(NodeId nodeId) async {
    checks.add(nodeId);
    if (nodeId == peers.first) return release.future;
    return null; // No one is accepted. No network request should be made.
  }
}

class _Messaging extends Fake implements MessagingService {
  @override
  bool get isAnonymousIdentity => false;

  @override
  bool deviceProofAllowed(NodeId peer, NodeId device) => false;

  @override
  NostrChatRoute? Function(NodeId)? nostrRouteFor;
}

class _Crypto extends Fake implements VeilMailboxCrypto {}

class _Transport extends Fake implements VeilFlutterTransport {
  @override
  VeilMailboxCrypto mailboxCrypto() => _Crypto();
}

class _Events extends Fake implements NostrMailEvents {}

void main() {
  for (final restored in [false, true]) {
    testWidgets('route loss during a poll, restored=$restored', (tester) async {
      final me = NodeId.fromHex('ab' * 32);
      final peers = [NodeId.fromHex('12' * 32), NodeId.fromHex('34' * 32)];
      final store = _Store(me, peers);
      final chats = NostrChats(
        me,
        store,
        _Transport(),
        _Messaging(),
        _Events(),
        null,
      );
      final online = [
        for (final id in peers)
          PeerInfo(
            nodeId: id,
            direction: PeerDirection.inbound,
            state: PeerState.active,
            transport: 'yggdrasil',
            relayCapable: false,
          ),
      ];
      try {
        expect(await chats.ready, isTrue);
        await tester.pump();
        chats.observePeers(online);
        chats.observePeers([]);
        chats.observePeers([]);
        await tester.pump();
        expect(store.checks, [...peers, peers.last]);
        if (restored) chats.observePeers(online);
        store.release.complete(null);
        await tester.pump();
        expect(store.checks, [
          ...peers,
          peers.last,
          if (!restored) peers.first,
        ]);
      } finally {
        chats.close();
        if (!store.release.isCompleted) store.release.complete(null);
        await tester.pump();
      }
    });
  }

  testWidgets('a stalled mailbox does not skip other contacts or stack polls', (
    tester,
  ) async {
    final me = NodeId.fromHex('ab' * 32);
    final peers = [NodeId.fromHex('12' * 32), NodeId.fromHex('34' * 32)];
    final store = _Store(me, peers);
    final chats = NostrChats(
      me,
      store,
      _Transport(),
      _Messaging(),
      _Events(),
      null,
    );
    try {
      expect(await chats.ready, isTrue);
      await tester.pump();
      expect(store.checks, peers);
      await tester.pump(const Duration(seconds: 30));
      expect(store.checks, [...peers, peers.last]);
    } finally {
      chats.close();
      store.release.complete(null);
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 30));
    expect(store.checks, [...peers, peers.last]);
  });
}
