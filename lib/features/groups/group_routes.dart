import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../data/node/yggdrasil.dart';
import '../../data/transport/veil_flutter_transport.dart';
import '../../data/transport/veil_transport.dart';
import '../../l10n/app_localizations.dart';
import '../../state/group_service_providers.dart';
import '../../state/messaging.dart';
import '../../state/nostr_chat.dart';
import '../../state/providers.dart';

/// Aggregate observations only. Neither a connected relay nor a response
/// from a mailbox proves that the other group member received anything.
class GroupRoutes {
  const GroupRoutes(this.direct, this.yggdrasil, this.relay, this.mailboxes);

  final int direct;
  final int yggdrasil;
  final bool? relay;
  final int? mailboxes;

  static GroupRoutes? inspect({
    required NodeId self,
    required Iterable<NodeId> members,
    required List<PeerInfo> peers,
    required NodeId? Function(NodeId) verifiedIdentity,
    required Set<String>? fallback,
    required bool? Function(NodeId) alongside,
  }) {
    final roster = members.toSet();
    if (!roster.remove(self)) return null;
    final active = peers.where((p) => p.isActive).toList();
    final live = <NodeId>{};
    final ygg = <NodeId>{};
    for (final p in active) {
      final identity = verifiedIdentity(p.nodeId) ?? p.nodeId;
      if (!roster.contains(identity)) continue;
      live.add(identity);
      if (isYggdrasilTransport(p.transport)) ygg.add(identity);
    }
    final relay = active.any((p) => p.relayCapable == true)
        ? true
        : active.any((p) => p.relayCapable == null)
        ? null
        : false;
    var count = 0;
    if (fallback != null && fallback.isNotEmpty) {
      for (final member in roster) {
        if (live.contains(member) || !fallback.contains(member.hex)) continue;
        final parallel = alongside(member);
        if (parallel != null &&
            nostrChatPermitted(member, active, alongsideRelays: parallel)) {
          count++;
        }
      }
    }
    return GroupRoutes(
      live.length,
      ygg.length,
      relay,
      fallback == null ? null : count,
    );
  }

  List<String> describe(AppL10n l) => [
    l.groupRouteDirect(direct, yggdrasil),
    switch (relay) {
      true => l.chatRouteRelay,
      false => l.chatRouteNoRelay,
      null => l.chatRouteRelayUnknown,
    },
    if (mailboxes == null)
      l.chatRouteNostrUnknown
    else if (mailboxes == 0)
      l.groupRouteNostrNone
    else
      l.groupRouteNostr(mailboxes!),
    if (direct == 0 && relay == false) l.groupRouteLimit,
  ];
}

class GroupRoutesTile extends ConsumerStatefulWidget {
  const GroupRoutesTile({
    super.key,
    required this.service,
    required this.group,
    required this.channel,
  });
  final GroupService service;
  final NodeId group;
  final NodeId? channel;

  @override
  ConsumerState<GroupRoutesTile> createState() => _GroupRoutesTileState();
}

class _GroupRoutesTileState extends ConsumerState<GroupRoutesTile> {
  late final stack = ref.read(realStackProvider);
  Future<GroupRoutes?>? snapshot;

  Future<GroupRoutes?> load(VeilFlutterTransport client) async {
    final service = widget.service;
    final channel = widget.channel;
    final messaging = ref.read(messagingServiceProvider);
    final chats = ref.exists(nostrChatsProvider)
        ? ref.read(nostrChatsProvider)
        : null;
    final (members, peers, ready) = await (
      channel == null
          ? service
                .stateOf(widget.group)
                .then((s) => s?.members.values.map((m) => m.nodeId))
          : service.channelMembersOf(widget.group, channel),
      client.mailboxPeers(),
      chats?.ready ?? Future.value(false),
    ).wait;
    if (!mounted || members == null || service.isDisposed) return null;
    return GroupRoutes.inspect(
      self: service.selfId,
      members: members,
      peers: peers,
      verifiedIdentity: (device) {
        final identity = messaging.identityOfDevice(device);
        return identity != null &&
                messaging.deviceProofAllowed(identity, device)
            ? identity
            : null;
      },
      fallback: ready && chats?.me == service.selfId
          ? chats!.groupFallbackPeers
          : null,
      alongside: (peer) => chats?.settings(peer)?.alongsideRelays,
    );
  }

  @override
  Widget build(BuildContext context) {
    final client = stack?.transport;
    if (client is! VeilFlutterTransport ||
        stack != ref.watch(realStackProvider) ||
        !identical(widget.service, ref.watch(groupServiceProvider)) ||
        ref.watch(messagingServiceProvider).isAnonymousIdentity) {
      return const SizedBox.shrink();
    }
    final l = AppL10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (snapshot != null)
          FutureBuilder<GroupRoutes?>(
            future: snapshot,
            builder: (context, state) {
              if (state.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              return Text(
                (state.data?.describe(l) ?? [l.chatRoutePeersUnknown]).join(
                  '\n\n',
                ),
              );
            },
          ),
        TextButton.icon(
          icon: const Icon(Icons.route_outlined),
          label: Text(
            snapshot == null ? l.groupRouteCheck : l.chatRouteRefresh,
          ),
          onPressed: () => setState(() {
            snapshot = load(client).timeout(const Duration(seconds: 4));
          }),
        ),
      ],
    );
  }
}
