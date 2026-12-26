import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart'
    show NostrChatRoute, NostrWriteFailure;
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/features/chat/chat_routes.dart';
import 'package:xveil/features/groups/group_routes.dart';
import 'package:xveil/features/settings/device_routes.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/providers.dart';

class _Queue extends Fake implements Storage, GroupOutboxReader {
  NodeId? pending;
  bool unavailable = false;
  @override
  Future<bool> hasPendingGroupSync(NodeId group) async {
    if (unavailable) throw StateError('closed');
    return pending == group;
  }
}

class _Groups extends Fake implements GroupService {
  _Groups(this.selfId, this.members);
  @override
  final _Queue storage = _Queue();
  @override
  final NodeId selfId;
  final List<NodeId> members;
  @override
  bool get isDisposed => false;
  @override
  Future<List<NodeId>> addressableOwnDevices() async => members;
  @override
  Future<List<NodeId>?> channelMembersOf(NodeId group, NodeId channel) async =>
      members;
}

class _Messaging extends Fake implements MessagingService {
  @override
  bool get isAnonymousIdentity => false;
  @override
  NodeId? identityOfDevice(NodeId device) => null;
  @override
  NodeId? verifiedGroupIdentity(NodeId device) => verified[device];
  final verified = <NodeId, NodeId>{};
  final checks = <NodeId>[];
  final permissions = <NodeId, bool?>{};
  @override
  Future<bool?> inspectDirectPullPolicy(NodeId peer) async {
    checks.add(peer);
    return permissions.containsKey(peer) ? permissions[peer] : true;
  }
}

class _Local implements VeilFlutterTransport {
  int reads = 0;
  List<PeerInfo> active = [];
  Completer<List<PeerInfo>>? pending;
  @override
  Future<List<PeerInfo>> mailboxPeers() async {
    reads++;
    return pending?.future ?? active;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Route extends Fake implements NostrChatRoute {
  @override
  Future<bool> Function()? allowEndpoints;
  @override
  bool get recentlyResponded => true;
  @override
  NostrWriteFailure? writeFailure;
}

class _Routes extends Fake implements NostrChats {
  _Route route = _Route();
  @override
  late NodeId me;
  @override
  Map<String, bool> groupFallbackPolicy = {};
  @override
  Future<bool> get ready async => true;
  @override
  NostrChatRoute? volunteerRoute(NodeId peer) => route;
  @override
  bool hasCheckpoint(NodeId peer) => true;
  @override
  NostrChatSettings? settings(NodeId peer) => (
    code: '',
    urls: '',
    groups: true,
    endpoints: true,
    alongsideRelays: false,
  );
}

class _Network implements NetworkObservationSource {
  int reads = 0;
  @override
  Future<NetworkObservation> current() async {
    reads++;
    return const NetworkObservation(NetworkAttachment.wifi, validated: true);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final contact = NodeId(Uint8List(32)..first = 1);
  final other = NodeId(Uint8List(32)..first = 2);
  PeerInfo peer(
    NodeId id, {
    bool? relay = false,
    PeerState state = PeerState.active,
    String uri = 'tcp://[201::1]:7777',
  }) => PeerInfo(
    nodeId: id,
    state: state,
    direction: PeerDirection.outbound,
    transport: uri,
    relayCapable: relay,
  );
  ChatRoutes inspect(
    List<PeerInfo>? peers, {
    NetworkObservation? network,
    bool? alongside = false,
    bool responded = true,
    NostrWriteFailure? failure,
    bool loaded = true,
  }) => ChatRoutes.inspect(
    contact: contact,
    network: network,
    peers: peers,
    alongside: alongside,
    nostrLoaded: loaded,
    responded: responded,
    writeFailure: failure,
    cached: true,
  );

  test(
    'read responses do not hide failed writes or override consent',
    () async {
      for (final failure in NostrWriteFailure.values) {
        final result = inspect([], failure: failure);
        expect(
          inspect([], alongside: null, failure: failure).nostr,
          NostrLink.off,
        );
        expect(
          inspect([peer(contact)], failure: failure).nostr,
          NostrLink.suspended,
        );
        for (final language in ['en', 'ru', 'es']) {
          final l = await AppL10n.delegate.load(Locale(language));
          final lines = result.describe(l);
          expect(lines, isNot(contains(l.chatRouteNostrReply)));
          expect(lines, contains(l.chatRouteNostrScope));
          expect(
            lines,
            contains(switch (failure) {
              NostrWriteFailure.rejected => l.chatRouteNostrRejected,
              NostrWriteFailure.preparation =>
                l.chatRouteNostrPreparationFailed,
              _ => l.chatRouteNostrUnconfirmed,
            }),
          );
        }
      }
    },
  );

  test(
    'file permission follows verified physical peers without Nostr',
    () async {
      final client = _Local();
      final checked = <NodeId>[];
      var verified = true;
      Future<ChatRoutes> read(Future<bool?> Function(NodeId) policy) =>
          ChatRoutes.read(
            peer: contact,
            client: client,
            chats: null,
            networkState: _Network().current,
            verifiedDevice: (id) => verified && id == other,
            filePolicy: (id) {
              checked.add(id);
              return policy(id);
            },
          );

      client.active = [peer(other), peer(other), peer(contact)];
      final denied = await read((_) async => false);
      expect(checked, [other, contact]);
      expect(denied.fileAllowed, isFalse);
      final mixed = await read((id) async => id == contact);
      expect(mixed.fileAllowed, isTrue);
      final unknown = await read((id) async => id == contact ? false : null);
      expect(unknown.fileAllowed, isNull);
      expect(
        (await read((_) async => throw StateError('closed'))).fileAllowed,
        isNull,
      );
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        expect(
          denied.describe(l),
          containsAll([l.chatRouteYgg, l.chatRouteFilesDenied]),
        );
        expect(mixed.describe(l), isNot(contains(l.chatRouteFilesDenied)));
        expect(unknown.describe(l), contains(l.chatRouteFilesUnknown));
      }
      final changed = await read((_) async {
        verified = false;
        return false;
      });
      expect(changed.fileAllowed, isNull);
      checked.clear();
      client.active = [peer(other, relay: true)];
      final relay = await read((_) async => false);
      expect(checked, isEmpty);
      expect(relay.direct, DirectLink.absent);
      final l = await AppL10n.delegate.load(const Locale('en'));
      expect(relay.describe(l), isNot(contains(l.chatRouteFilesUnknown)));
    },
  );

  test(
    'default network status cannot overrule an authenticated local session',
    () {
      final local = inspect(
        [peer(contact)],
        network: const NetworkObservation(NetworkAttachment.offline),
        alongside: true,
      );
      expect(local.internet, InternetCheck.noNetwork);
      expect(local.direct, DirectLink.yggdrasil);
      expect(local.relay, RelayLink.absent);
      expect(local.nostr, NostrLink.suspended);
      expect(
        inspect([peer(contact, uri: 'tcp://192.0.2.1:8000')]).direct,
        DirectLink.direct,
      );
      expect(
        inspect(
          [],
          network: const NetworkObservation(NetworkAttachment.wifi),
        ).internet,
        InternetCheck.attached,
      );
      expect(
        inspect(
          [],
          network: const NetworkObservation(
            NetworkAttachment.cellular,
            validated: false,
          ),
        ).internet,
        InternetCheck.unverified,
      );
    },
  );

  test('the pause reason follows the current route and chat policy', () async {
    for (final language in ['en', 'ru', 'es']) {
      final l = await AppL10n.delegate.load(Locale(language));
      final reasons = {
        l.chatRouteNostrPausedDirect,
        l.chatRouteNostrPausedRelay,
        l.chatRouteNostrPausedUnknown,
      };
      expect(reasons, hasLength(3));
      Iterable<String> pauses(ChatRoutes routes) =>
          routes.describe(l).where(reasons.contains);
      final relay = peer(other, relay: true);
      final unknown = peer(other, relay: null);
      expect(pauses(inspect([peer(contact), relay])), [
        l.chatRouteNostrPausedDirect,
      ]);
      expect(pauses(inspect([relay])), [l.chatRouteNostrPausedRelay]);
      expect(pauses(inspect([unknown])), [l.chatRouteNostrPausedUnknown]);
      expect(pauses(inspect([unknown], alongside: true)), isEmpty);
      expect(pauses(inspect([relay], alongside: true)), isEmpty);
      expect(pauses(inspect(null)), isEmpty);
      expect(pauses(inspect([])), isEmpty);
    }
  });

  test('only live peers count and partition policy controls Nostr', () {
    final peers = [
      peer(contact, state: PeerState.closed),
      peer(other, relay: true),
    ];
    final isolated = inspect(peers);
    expect(isolated.direct, DirectLink.absent);
    expect(isolated.relay, RelayLink.connected);
    expect(isolated.nostr, NostrLink.suspended);
    expect(inspect(peers, alongside: true).nostr, NostrLink.responded);
    expect(
      inspect(peers, alongside: true, responded: false).nostr,
      NostrLink.configured,
    );
    expect(inspect(peers, alongside: null).nostr, NostrLink.off);
    expect(inspect([], loaded: false).nostr, NostrLink.unknown);
    expect(inspect([peer(other, relay: null)]).relay, RelayLink.unknown);
    expect(inspect([peer(other, relay: null)]).nostr, NostrLink.suspended);
    expect(inspect(null).nostr, NostrLink.unknown);
    expect(inspect(null).direct, DirectLink.unknown);
    expect(inspect(null).internet, InternetCheck.unknown);
  });

  test(
    'a currently verified device counts as the contact even in parallel mode',
    () {
      for (final verified in [true, false]) {
        final result = ChatRoutes.inspect(
          contact: contact,
          network: null,
          peers: [peer(other)],
          alongside: true,
          nostrLoaded: true,
          responded: true,
          cached: true,
          verifiedDevice: (id) => verified && id == other,
        );
        expect(
          result.direct,
          verified ? DirectLink.yggdrasil : DirectLink.absent,
        );
        expect(
          result.nostr,
          verified ? NostrLink.suspended : NostrLink.responded,
        );
      }
    },
  );

  test(
    'a recent relay response does not imply a certificate or delivery',
    () async {
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        final result = ChatRoutes.inspect(
          contact: contact,
          network: null,
          peers: [],
          alongside: false,
          nostrLoaded: true,
          responded: true,
          cached: false,
        );
        expect(
          result.describe(l),
          containsAll([
            l.chatRouteNostrReply,
            l.chatRouteReceipt,
            l.chatRouteNostrScope,
            l.nostrChatNoCache,
          ]),
        );
        expect(result.describe(l), isNot(contains(l.chatRouteNoPath)));
      }
    },
  );

  test(
    'group delivery and address exchange reflect separate local choices',
    () async {
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        for (final groups in [true, false]) {
          for (final endpoints in [true, false]) {
            final result = ChatRoutes.inspect(
              contact: contact,
              network: null,
              peers: [],
              alongside: false,
              nostrLoaded: true,
              responded: false,
              cached: true,
              groups: groups,
              endpoints: endpoints,
              endpointAllowed: true,
            );
            final lines = result.describe(l);
            expect(lines.contains(l.chatRouteGroupsOn), groups);
            expect(lines.contains(l.chatRouteGroupsOff), !groups);
            expect(lines.contains(l.chatRouteEndpointsOn), endpoints);
            expect(lines.contains(l.chatRouteEndpointsOff), !endpoints);
          }
        }
      }
    },
  );

  final self = NodeId.fromHex('cc' * 32);
  final outside = NodeId.fromHex('dd' * 32);
  final device = NodeId.fromHex('ee' * 32);
  test('channel checks report community sync independently of connectivity', () async {
    final service = _Groups(self, [self, contact]);
    final client = _Local()..active = [peer(contact)];
    Future<GroupRoutes> read() async => (await GroupRoutes.read(
      service: service,
      group: outside,
      channel: other,
      client: client,
      messaging: _Messaging(),
      chats: null,
    ))!;
    service.storage.pending = outside;
    final queued = await read();
    expect(queued.direct, 1);
    service.storage.pending = other;
    final unrelated = await read();
    for (final language in ['en', 'ru', 'es']) {
      final l = await AppL10n.delegate.load(Locale(language));
      expect(queued.describe(l), contains(l.communityRouteSyncPending));
      expect(queued.describe(l), isNot(contains(l.groupRouteSyncPending)));
      expect(unrelated.describe(l), isNot(contains(l.communityRouteSyncPending)));
    }
    service.storage.unavailable = true;
    expect((await read()).direct, 1);
  });
  testWidgets('group selection bounds mailbox reads during a chat outage', (
    tester,
  ) async {
    final transport = _Local()..pending = Completer<List<PeerInfo>>();
    final delayed = expectLater(
      GroupPeerSnapshot.read(transport),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump(const Duration(seconds: 2));
    await delayed;
    transport.pending!.complete([peer(outside, relay: true)]);
    transport.pending = null;
    transport.active = [
      peer(contact),
      peer(other, state: PeerState.closed, relay: true),
    ];
    final current = await GroupPeerSnapshot.read(transport);
    expect(current.active, {contact});
    expect(current.relay, isFalse);
    expect(transport.reads, 2);
  });

  test(
    'group candidate policy matches Nostr admission for mixed relay capabilities',
    () {
      for (final a in [true, false, null]) {
        for (final b in [true, false, null]) {
          final active = [peer(other, relay: a), peer(outside, relay: b)];
          final view = GroupPeerSnapshot.fromPeers(active);
          expect(view.allowsFallback(null), isFalse);
          for (final parallel in [true, false]) {
            expect(
              view.allowsFallback(parallel),
              nostrChatPermitted(contact, active, alongsideRelays: parallel),
            );
          }
        }
      }
    },
  );

  test(
    'group routes count each eligible identity once and keep relay policy',
    () async {
      GroupRoutes? read({
        bool member = true,
        bool parallel = false,
        bool? relay = true,
      }) => GroupRoutes.inspect(
        self: self,
        members: [if (member) self, contact, other, other],
        peers: [
          peer(contact, uri: 'tcp://127.0.0.1:1234'),
          peer(device),
          peer(other, state: PeerState.closed),
          peer(outside, relay: relay),
        ],
        verifiedIdentity: (id) => id == device ? contact : null,
        configuration: (_) =>
            (alongside: parallel, cached: true, failure: null),
        fallback: {
          for (final id in [contact, other, outside, self]) id.hex: parallel,
        },
      );
      expect(read(member: false), isNull);
      expect(read()!.direct, 1);
      expect(read()!.yggdrasil, 1);
      expect(read()!.mailboxes, 0);
      expect(read()!.paused, 1);
      expect(read(relay: null)!.paused, 1);
      expect(read(parallel: true)!.paused, 0);
      expect(read(relay: false)!.paused, 0);
      expect(read(relay: null)!.mailboxes, 0);
      expect(read(relay: false)!.mailboxes, 1);
      expect(read(parallel: true)!.mailboxes, 1);
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        final lines = const GroupRoutes(
          0,
          0,
          false,
          1,
          withoutDirect: 1,
        ).describe(l);
        expect(
          lines,
          containsAll([
            l.groupRouteNostr(1),
            l.groupRouteLimit,
            l.chatRouteNoRelay,
          ]),
        );
        expect(read()!.describe(l), contains(l.groupRoutePaused(1)));
        expect(read()!.describe(l), isNot(contains(l.groupRouteWaiting(1))));
        expect(read()!.describe(l), isNot(contains(l.groupRouteLimit)));
        expect(
          read(relay: false)!.describe(l),
          containsAll([
            l.groupRoutePartial(1),
            l.groupRouteLimit,
            l.groupRouteNostr(1),
          ]),
        );
        expect(
          const GroupRoutes(0, 0, null, null, withoutDirect: 1).describe(l),
          containsAll([l.chatRouteNostrUnknown, l.chatRouteRelayUnknown]),
        );
      }
    },
  );

  test(
    'room media policy counts active roster identities independently of Nostr',
    () async {
      final messaging = _Messaging()..verified[device] = contact;
      messaging.permissions[contact] = null;
      messaging.permissions[other] = false;
      final client = _Local()
        ..active = [
          peer(self),
          peer(device),
          peer(contact),
          peer(other),
          peer(outside),
        ];
      final checked = <NodeId>[];
      Future<GroupRoutes?> read(List<NodeId> members) => GroupRoutes.read(
        service: _Groups(self, members),
        group: outside,
        channel: other,
        client: client,
        messaging: messaging,
        chats: null,
        mediaPolicy: (member) async {
          checked.add(member);
          if (member == other) throw StateError('unavailable');
          return false;
        },
      );
      expect(await read([contact, other]), isNull);
      expect(checked, isEmpty);
      final routes = (await read([self, contact, contact, other]))!;
      expect(checked, [contact, other]);
      expect(messaging.checks, [contact, other]);
      expect(routes.direct, 2);
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        expect(routes.describe(l), [
          l.groupRouteDirect(2, 2),
          l.groupRouteMediaDenied(1),
          l.groupRouteMediaUnknown(1),
          l.groupRouteFilesDenied(1),
          l.groupRouteFilesUnknown(1),
          l.chatRouteNoRelay,
          l.chatRouteNostrUnknown,
        ]);
      }
      checked.clear();
      client.active = [peer(device), peer(other, state: PeerState.closed)];
      expect((await read([self, contact, other]))!.mediaDenied, 1);
      expect(checked, [contact]);
      messaging.verified.clear();
      messaging.checks.clear();
      checked.clear();
      expect((await read([self, contact, other]))!.mediaDenied, 0);
      expect(checked, isEmpty);
      expect(messaging.checks, isEmpty);
    },
  );

  testWidgets(
    'a stalled policy read preserves routes and bounds the entire roster',
    (tester) async {
      final pending = Completer<bool?>();
      final checked = <NodeId>[];
      final result = GroupRoutes.read(
        service: _Groups(self, [self, contact, other]),
        group: outside,
        channel: other,
        client: _Local()..active = [peer(contact), peer(other)],
        messaging: _Messaging(),
        chats: _Routes()..me = self,
        mediaPolicy: (id) {
          checked.add(id);
          return pending.future;
        },
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      pending.complete(true);
      await tester.pump();
      final routes = (await result)!;
      expect(checked, [contact]);
      expect(routes.direct, 2);
      expect(routes.mediaUnknown, 2);
      expect(routes.filesUnknown, 2);
      expect(routes.mediaDenied, 0);
    },
  );

  test(
    'channel snapshots distinguish recent Nostr write failures locally',
    () async {
      final client = _Local();
      final chats = _Routes()..me = self;
      final service = _Groups(self, [self, contact, contact]);
      Future<GroupRoutes> read() async => (await GroupRoutes.read(
        service: service,
        group: outside,
        channel: other,
        client: client,
        messaging: _Messaging(),
        chats: chats,
      ))!;
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        chats.groupFallbackPolicy.clear();
        for (final failure in NostrWriteFailure.values) {
          chats.route.writeFailure = failure;
          final expected = switch (failure) {
            NostrWriteFailure.rejected => l.groupRouteRejected(1),
            NostrWriteFailure.preparation => l.groupRoutePreparationFailed(1),
            _ => l.groupRouteUnconfirmed(1),
          };
          expect((await read()).describe(l), [
            l.groupRouteDirect(0, 0),
            l.chatRouteNoRelay,
            expected,
            l.groupRouteLimit,
          ]);
        }
        client.active = [peer(other, relay: true)];
        expect((await read()).describe(l), [
          l.groupRouteDirect(0, 0),
          l.chatRouteRelay,
          l.groupRoutePaused(1),
        ]);
        client.active = [peer(contact)];
        expect((await read()).describe(l), [
          l.groupRouteDirect(1, 1),
          l.chatRouteNoRelay,
        ]);
        client.active = [];
        chats.route.writeFailure = null;
        expect((await read()).describe(l), contains(l.groupRouteWaiting(1)));
        chats.groupFallbackPolicy[contact.hex] = false;
        expect((await read()).describe(l), contains(l.groupRouteNostr(1)));
      }
    },
  );

  test('mixed group reports one reason per indirect identity', () async {
    final expired = NodeId.fromHex('ab' * 32);
    final waiting = NodeId.fromHex('bc' * 32);
    final paused = NodeId.fromHex('cd' * 32);
    GroupRoutes inspectMixed(bool ready) => GroupRoutes.inspect(
      self: self,
      members: [
        self,
        contact,
        other,
        outside,
        expired,
        expired,
        waiting,
        paused,
      ],
      peers: [peer(device, relay: null)],
      verifiedIdentity: (id) => id == device ? contact : null,
      fallback: ready ? {other.hex: true, paused.hex: false} : null,
      configuration: (id) {
        expect(ready, isTrue);
        expect(id, isNot(anyOf(self, contact)));
        if (id == outside) return null;
        return (
          alongside: id != paused && id != expired,
          cached: id != expired,
          failure: id == expired || id == paused
              ? NostrWriteFailure.rejected
              : null,
        );
      },
    )!;
    final routes = inspectMixed(true);
    expect(routes.withoutDirect, 5);
    final unknown = inspectMixed(false);
    for (final language in ['en', 'ru', 'es']) {
      final l = await AppL10n.delegate.load(Locale(language));
      expect(
        routes.describe(l),
        containsAll([
          l.groupRouteNostr(1),
          l.groupRouteDisabled(1),
          l.groupRouteRefreshNeeded(1),
          l.groupRouteWaiting(1),
          l.groupRoutePaused(1),
          l.chatRouteRelayUnknown,
        ]),
      );
      expect(unknown.describe(l), [
        l.groupRouteDirect(1, 1),
        l.chatRouteRelayUnknown,
        l.chatRouteNostrUnknown,
        l.groupRoutePartial(5),
        l.groupRouteLimit,
      ]);
    }
  });

  test(
    'device snapshots distinguish relay replies and file delivery',
    () async {
      for (final language in ['en', 'ru', 'es']) {
        final l = await AppL10n.delegate.load(Locale(language));
        final missing = const DeviceRoutes(
          DirectLink.absent,
          RelayLink.absent,
          DeviceDiscoveryStatus.responded,
        ).describe(l);
        expect(
          missing,
          containsAll([
            l.deviceRouteWaiting,
            l.chatRouteNostrReply,
            l.deviceRouteScope,
          ]),
        );
        final unknown = const DeviceRoutes(
          DirectLink.unknown,
          RelayLink.unknown,
          DeviceDiscoveryStatus.denied,
        ).describe(l);
        expect(
          unknown,
          containsAll([l.chatRoutePeersUnknown, l.deviceRouteDenied]),
        );
        expect(unknown, isNot(contains(l.deviceRouteWaiting)));
        for (final entry in {
          DeviceDiscoveryStatus.preparationFailed:
              l.deviceRoutePreparationFailed,
          DeviceDiscoveryStatus.rejected: l.deviceRouteRejected,
          DeviceDiscoveryStatus.unconfirmed: l.deviceRouteUnconfirmed,
        }.entries) {
          expect(
            DeviceRoutes(
              DirectLink.absent,
              RelayLink.absent,
              entry.key,
            ).describe(l),
            [
              l.deviceRouteAbsent,
              l.chatRouteNoRelay,
              entry.value,
              l.deviceRouteWaiting,
              l.deviceRouteScope,
            ],
          );
        }
        for (final status in DeviceDiscoveryStatus.values) {
          final connected = DeviceRoutes(
            DirectLink.direct,
            RelayLink.connected,
            status,
          ).describe(l);
          expect(
            connected,
            containsAll([l.deviceRouteDirect, l.chatRouteRelay]),
          );
          expect(connected, isNot(contains(l.deviceRouteWaiting)));
        }
      }
    },
  );

  testWidgets(
    'device check requires the exact linked key and current profile',
    (tester) async {
      final client = _Local()
        ..active = [peer(other), peer(device, state: PeerState.closed)];
      final groups = _Groups(self, [other, device]);
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(NodeStatus.stopped),
        myInvite: BootstrapInvite(
          publicKey: Uint8List(32),
          nonce: Uint8List(4),
        ),
        transport: client,
      );
      final container = ProviderContainer(
        overrides: [
          realStackProvider.overrideWith((ref) => stack),
          groupServiceProvider.overrideWithValue(groups),
          nostrChatsProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      final l = await AppL10n.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showDeviceRoutes(context, ref, device),
                  child: const Text('Inspect'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(client.reads, 0);
      await tester.tap(find.text('Inspect'));
      await tester.pumpAndSettle();
      expect(find.text(l.deviceRouteAbsent), findsOneWidget);
      expect(find.text(l.deviceRouteWaiting), findsOneWidget);
      client.active = [peer(device)];
      await tester.tap(find.text(l.chatRouteRefresh));
      await tester.pumpAndSettle();
      expect(client.reads, 2);
      expect(find.text(l.chatRouteYgg), findsOneWidget);
      expect(find.textContaining(device.hex), findsNothing);
      expect(find.textContaining('201::1'), findsNothing);
      groups.members.clear();
      await tester.tap(find.text(l.chatRouteRefresh));
      await tester.pumpAndSettle();
      expect(find.text(l.chatRouteYgg), findsNothing);
      expect(find.text(l.deviceRouteUnverified), findsOneWidget);
      container.read(realStackProvider.notifier).state = null;
      await tester.pumpAndSettle();
      expect(find.text(l.chatRouteRefresh), findsNothing);
      expect(find.text(l.cloudUnavailable), findsOneWidget);
    },
  );

  testWidgets(
    'channel route check uses only its roster and drops a retired profile',
    (tester) async {
      final client = _Local()..active = [peer(contact), peer(outside)];
      final groups = _Groups(self, [self, contact]);
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(NodeStatus.stopped),
        myInvite: BootstrapInvite(
          publicKey: Uint8List(32),
          nonce: Uint8List(4),
        ),
        transport: client,
      );
      final container = ProviderContainer(
        overrides: [
          realStackProvider.overrideWith((ref) => stack),
          groupServiceProvider.overrideWithValue(groups),
          messagingServiceProvider.overrideWithValue(_Messaging()),
        ],
      );
      addTearDown(container.dispose);
      final l = await AppL10n.delegate.load(const Locale('en'));
      Future<void> showChannel(NodeId channel) => tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: GroupRoutesTile(
                  service: groups,
                  group: other,
                  channel: channel,
                ),
              ),
            ),
          ),
        ),
      );
      await showChannel(device);
      expect(client.reads, 0);
      await tester.tap(find.text(l.groupRouteCheck));
      await tester.pumpAndSettle();
      expect(find.textContaining(l.groupRouteDirect(1, 1)), findsOneWidget);
      expect(find.textContaining(contact.hex), findsNothing);
      expect(find.textContaining('201::1'), findsNothing);
      await showChannel(outside);
      await tester.pumpAndSettle();
      expect(find.textContaining(l.groupRouteDirect(1, 1)), findsNothing);
      expect(client.reads, 1);
      client.active = [];
      await tester.tap(find.text(l.groupRouteCheck));
      await tester.pumpAndSettle();
      expect(client.reads, 2);
      expect(find.textContaining(l.groupRouteLimit), findsOneWidget);
      client.active = [peer(contact)];
      await tester.tap(find.text(l.chatRouteRefresh));
      await tester.pumpAndSettle();
      expect(client.reads, 3);
      expect(find.textContaining(l.groupRouteDirect(1, 1)), findsOneWidget);
      container.read(realStackProvider.notifier).state = null;
      await tester.pumpAndSettle();
      expect(find.textContaining(l.groupRouteDirect(1, 1)), findsNothing);
    },
  );

  testWidgets(
    'address exchange follows live P2P consent and route replacement',
    (tester) async {
      final client = _Local();
      final chats = _Routes();
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(NodeStatus.stopped),
        myInvite: BootstrapInvite(
          publicKey: Uint8List(32),
          nonce: Uint8List(4),
        ),
        transport: client,
      );
      final l = await AppL10n.delegate.load(const Locale('en'));
      var checks = 0;
      chats.route.allowEndpoints = () async {
        checks++;
        return false;
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realStackProvider.overrideWith((_) => stack),
            networkObservationSourceProvider.overrideWithValue(_Network()),
          ],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ChatRoutesTile(peer: contact, chats: chats),
              ),
            ),
          ),
        ),
      );
      expect(checks, 0);
      await tester.tap(find.text(l.chatRouteTitle));
      await tester.pumpAndSettle();
      expect(checks, 1);
      expect(find.text(l.deviceRouteDenied), findsOneWidget);
      expect(find.text(l.chatRouteEndpointsOn), findsNothing);
      expect(find.text(l.chatRouteGroupsOn), findsOneWidget);
      Future<void> refresh() async {
        final button = find.text(l.chatRouteRefresh);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pump();
      }

      chats.route.allowEndpoints = () async => true;
      await refresh();
      await tester.pumpAndSettle();
      expect(find.text(l.chatRouteEndpointsOn), findsOneWidget);
      final gate = Completer<bool>();
      chats.route.allowEndpoints = () => gate.future;
      await refresh();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text(l.chatRouteEndpointUnknown), findsOneWidget);
      await refresh();
      chats.route = _Route();
      gate.complete(true);
      await tester.pumpAndSettle();
      expect(find.text(l.chatRouteNostrUnknown), findsOneWidget);
      expect(find.text(l.chatRouteEndpointsOn), findsNothing);
    },
  );

  testWidgets(
    'only expand and refresh read local status, no addresses appear',
    (tester) async {
      final client = _Local();
      final network = _Network();
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(NodeStatus.stopped),
        myInvite: BootstrapInvite(
          publicKey: Uint8List(32),
          nonce: Uint8List(4),
        ),
        transport: client,
      );
      final container = ProviderContainer(
        overrides: [
          realStackProvider.overrideWith((ref) => stack),
          networkObservationSourceProvider.overrideWithValue(network),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ChatRoutesTile(
                  peer: contact,
                  chats: null,
                  filePolicy: (_) async => false,
                ),
              ),
            ),
          ),
        ),
      );
      expect(client.reads, 0);
      expect(network.reads, 0);
      await tester.tap(find.text('Chat connections'));
      await tester.pumpAndSettle();
      expect(find.textContaining('confirmed internet access'), findsOneWidget);
      expect(find.textContaining('temporary relay invitation'), findsOneWidget);
      client.active = [peer(contact)];
      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Yggdrasil'), findsOneWidget);
      expect(
        find.textContaining('block direct file transfers'),
        findsOneWidget,
      );
      expect(find.textContaining('201::1'), findsNothing);
      expect(find.textContaining(contact.hex), findsNothing);
      expect(find.textContaining('temporary relay invitation'), findsNothing);
      expect(client.reads, 2);
      expect(network.reads, 2);
      container.read(realStackProvider.notifier).state = null;
      await tester.pumpAndSettle();
      expect(find.textContaining('Yggdrasil'), findsNothing);
    },
  );
}
