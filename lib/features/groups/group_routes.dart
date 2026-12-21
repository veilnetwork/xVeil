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
  const GroupRoutes(
    this.direct,
    this.yggdrasil,
    this.relay,
    this.mailboxes, {
    required this.withoutDirect,
    this.paused = 0,
  });

  final int paused;
  final int withoutDirect;
  final int direct;
  final int yggdrasil;
  final bool? relay;
  final int? mailboxes;

  /// Read the local roster, mailbox peer table and existing Nostr state.
  static Future<GroupRoutes?> read({
    required GroupService service,
    required NodeId group,
    required NodeId? channel,
    required VeilFlutterTransport client,
    required MessagingService messaging,
    required NostrChats? chats,
  }) async {
    final (members, peers, ready) = await (
      channel == null
          ? service
                .stateOf(group)
                .then((s) => s?.members.values.map((m) => m.nodeId))
          : service.channelMembersOf(group, channel),
      client.mailboxPeers(),
      chats?.ready ?? Future.value(false),
    ).wait;
    if (members == null || service.isDisposed) return null;
    return GroupRoutes.inspect(
      self: service.selfId,
      members: members,
      peers: peers,
      verifiedIdentity: messaging.verifiedGroupIdentity,
      fallbackOnly: (member) {
        final settings = chats?.settings(member);
        return settings != null && settings.groups && !settings.alongsideRelays;
      },
      fallback: ready && chats?.me == service.selfId
          ? chats!.groupFallbackPolicy
          : null,
    );
  }

  static GroupRoutes? inspect({
    required NodeId self,
    required Iterable<NodeId> members,
    required List<PeerInfo> peers,
    required NodeId? Function(NodeId) verifiedIdentity,
    required Map<String, bool>? fallback,
    required bool Function(NodeId) fallbackOnly,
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
    final snapshot = GroupPeerSnapshot.fromPeers(active);
    final remaining = roster.difference(live);
    final count = fallback == null
        ? null
        : remaining
              .where((member) => snapshot.allowsFallback(fallback[member.hex]))
              .length;
    return GroupRoutes(
      live.length,
      ygg.length,
      snapshot.relay,
      count,
      withoutDirect: remaining.length,
      paused: fallback != null && snapshot.relay != false
          ? remaining.where(fallbackOnly).length
          : 0,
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
    else if (mailboxes! > 0)
      l.groupRouteNostr(mailboxes!)
    else if (paused == 0 && withoutDirect > 0)
      l.groupRouteNostrNone,
    if (paused > 0) l.groupRoutePaused(paused),
    if (withoutDirect > 0 && relay == false) ...[
      if (direct > 0) l.groupRoutePartial(withoutDirect),
      l.groupRouteLimit,
    ],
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

  @override
  void didUpdateWidget(GroupRoutesTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.group != oldWidget.group ||
        widget.channel != oldWidget.channel ||
        !identical(widget.service, oldWidget.service)) {
      snapshot = null;
    }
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
            snapshot = GroupRoutes.read(
              service: widget.service,
              group: widget.group,
              channel: widget.channel,
              client: client,
              messaging: ref.read(messagingServiceProvider),
              chats: ref.exists(nostrChatsProvider)
                  ? ref.read(nostrChatsProvider)
                  : null,
            ).timeout(const Duration(seconds: 4));
          }),
        ),
      ],
    );
  }
}
