import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/features/chat/chat_routes.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/providers.dart';

class _Local implements VeilFlutterTransport {
  int reads = 0;
  List<PeerInfo> active = [];
  @override
  Future<List<PeerInfo>> mailboxPeers() async {
    reads++;
    return active;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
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
    bool loaded = true,
  }) => ChatRoutes.inspect(
    contact: contact,
    network: network,
    peers: peers,
    alongside: alongside,
    nostrLoaded: loaded,
    responded: responded,
    cached: true,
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
                child: ChatRoutesTile(peer: contact, chats: null),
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
