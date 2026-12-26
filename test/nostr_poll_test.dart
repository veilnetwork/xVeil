import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/nostr_device_code.dart';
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

class _PairedStore extends _Store {
  _PairedStore(super.me, super.peers, this.local);
  final NodeId local;

  @override
  Future<String?> getSetting(String key) async => jsonEncode({
    peers.first.hex: [
      NostrDeviceCode.create(me, local, peers.first),
      'wss://relay.invalid',
      false,
      false,
      true,
    ],
    peers.last.hex: [
      NostrChatCode.create(me, peers.last),
      'wss://relay.invalid',
    ],
  });
}

class _Messaging extends Fake implements MessagingService {
  @override
  Future<bool> Function(NodeId)? isOwnDevice;
  @override
  Future<List<NodeId>> Function()? myOtherDevices;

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
  late NodeId deviceNodeId;
  @override
  Future<List<PeerInfo>> mailboxPeers() async => [];
  @override
  VeilMailboxCrypto mailboxCrypto() => _Crypto();
}

class _Events extends Fake implements NostrMailEvents {}

void main() {
  for (final disconnected in [false, true]) {
    testWidgets('device wake coalesces, disconnected=$disconnected', (
      tester,
    ) async {
      final me = NodeId.fromHex('ab' * 32);
      final local = NodeId.fromHex('cd' * 32);
      final peers = [NodeId.fromHex('12' * 32), NodeId.fromHex('34' * 32)];
      final store = _PairedStore(me, peers, local);
      final links = StreamController<bool>.broadcast(sync: true);
      var checks = 0;
      final chats = NostrChats(
        me,
        store,
        _Transport()..deviceNodeId = local,
        _Messaging()
          ..isOwnDevice = ((p) async => p == peers.first)
          ..myOtherDevices = () async => [peers.first],
        _Events(),
        null,
        endpointPolicy: (_) async {
          checks++;
          return false;
        },
        deviceConnectivity: links.stream,
      );
      try {
        expect(await chats.ready, isTrue);
        await tester.pump();
        expect(store.checks, peers);
        links.add(true);
        chats.refreshEndpointPolicy();
        chats.refreshEndpointPolicy();
        if (disconnected) links.add(false);
        store.release.complete(null);
        await tester.pump();
        expect(store.checks, [...peers, if (!disconnected) peers.first]);
        expect(checks, disconnected ? 0 : 1);
        links.add(true);
        links.add(true);
        await tester.pump();
        expect(checks, 1);
        expect(store.checks.where((p) => p == peers.last), hasLength(1));
      } finally {
        chats.close();
        expect(links.hasListener, isFalse);
        await links.close();
        await tester.pump();
      }
    });
  }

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
