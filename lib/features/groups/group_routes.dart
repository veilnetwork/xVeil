import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../data/node/yggdrasil.dart';
import '../../data/storage/storage.dart' show GroupOutboxReader;
import '../../data/transport/nostr_mail.dart' show NostrWriteFailure;
import '../../data/transport/veil_flutter_transport.dart';
import '../../data/transport/veil_transport.dart';
import '../../l10n/app_localizations.dart';
import '../../state/group_service_providers.dart';
import '../../state/messaging.dart';
import '../../state/nostr_chat.dart';
import '../../state/p2p_policy_controller.dart';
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
    this.syncPending = false,
    this.community = false,
    this.mediaDenied = 0,
    this.mediaUnknown = 0,
    this.filesDenied = 0,
    this.filesUnknown = 0,
    this.paused = 0,
    this.disabled = 0,
    this.refreshNeeded = 0,
    this.waiting = 0,
    this.rejected = 0,
    this.unconfirmed = 0,
    this.preparationFailed = 0,
  });

  final int disabled;
  final bool syncPending;
  final bool community;
  final int refreshNeeded;
  final int waiting;
  final int rejected;
  final int unconfirmed;
  final int preparationFailed;
  final int mediaDenied;
  final int mediaUnknown;
  final int filesDenied;
  final int filesUnknown;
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
    Future<bool?> Function(NodeId)? mediaPolicy,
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
    final roster = members.toSet();
    if (!roster.contains(service.selfId)) return null;
    var pending = false;
    if (service.storage case GroupOutboxReader reader) {
      try {
        pending = await reader
            .hasPendingGroupSync(group)
            .timeout(const Duration(milliseconds: 500));
      } catch (_) {
        // A busy or closing outbox must not hide the route observations.
      }
    }
    if (service.isDisposed) return null;
    final media = <NodeId, bool?>{};
    final files = <NodeId, bool?>{};
    // Room media and signed group attachment requests address members by
    // roster identity. A linked device session counts for its owner once.
    final seen = <NodeId>{};
    const budget = Duration(seconds: 1);
    final watch = Stopwatch()..start();
    membersLoop:
    for (final peer in peers) {
      if (!peer.isActive) continue;
      final member =
          messaging.verifiedGroupIdentity(peer.nodeId) ?? peer.nodeId;
      if (member == service.selfId ||
          !roster.contains(member) ||
          !seen.add(member)) {
        continue;
      }
      for (final (check, results) in [
        if (mediaPolicy != null) (mediaPolicy, media),
        (messaging.inspectDirectPullPolicy, files),
      ]) {
        final remaining = budget - watch.elapsed;
        if (remaining <= Duration.zero || service.isDisposed) break membersLoop;
        try {
          results[member] = await check(member).timeout(remaining);
        } on TimeoutException {
          break membersLoop;
        } catch (_) {
          results[member] = null;
        }
      }
    }
    if (service.isDisposed) return null;
    return GroupRoutes.inspect(
      self: service.selfId,
      members: roster,
      syncPending: pending,
      community: channel != null,
      mediaDecisions: mediaPolicy == null ? null : media,
      fileDecisions: files,
      peers: peers,
      verifiedIdentity: messaging.verifiedGroupIdentity,
      configuration: (member) {
        final settings = chats?.settings(member);
        if (settings == null || !settings.groups) return null;
        return (
          alongside: settings.alongsideRelays,
          cached: chats!.hasCheckpoint(member),
          failure: chats.volunteerRoute(member)?.writeFailure,
        );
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
    bool syncPending = false,
    bool community = false,
    Map<NodeId, bool?>? mediaDecisions,
    Map<NodeId, bool?>? fileDecisions,
    required ({bool alongside, bool cached, NostrWriteFailure? failure})?
    Function(NodeId)
    configuration,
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
    var count = 0, disabled = 0, refreshNeeded = 0, paused = 0, waiting = 0;
    var rejected = 0, unconfirmed = 0, preparationFailed = 0;
    if (fallback != null) {
      for (final member in remaining) {
        final config = configuration(member);
        if (config == null) {
          disabled++;
        } else if (!config.cached) {
          refreshNeeded++;
        } else if (!snapshot.allowsFallback(config.alongside)) {
          paused++;
        } else if (config.failure case final failure?) {
          // A recent read alone cannot establish publication readiness.
          switch (failure) {
            case NostrWriteFailure.rejected:
              rejected++;
            case NostrWriteFailure.preparation:
              preparationFailed++;
            case NostrWriteFailure.transport ||
                NostrWriteFailure.timeout ||
                NostrWriteFailure.unconfirmed:
              unconfirmed++;
          }
        } else if (snapshot.allowsFallback(fallback[member.hex])) {
          count++;
        } else {
          waiting++;
        }
      }
    }
    return GroupRoutes(
      live.length,
      ygg.length,
      snapshot.relay,
      fallback == null ? null : count,
      withoutDirect: remaining.length,
      syncPending: syncPending,
      community: community,
      mediaDenied: live.where((id) => mediaDecisions?[id] == false).length,
      mediaUnknown: mediaDecisions == null
          ? 0
          : live.where((id) => mediaDecisions[id] == null).length,
      filesDenied: live.where((id) => fileDecisions?[id] == false).length,
      filesUnknown: fileDecisions == null
          ? 0
          : live.where((id) => fileDecisions[id] == null).length,
      paused: paused,
      disabled: disabled,
      refreshNeeded: refreshNeeded,
      waiting: waiting,
      rejected: rejected,
      unconfirmed: unconfirmed,
      preparationFailed: preparationFailed,
    );
  }

  List<String> describe(AppL10n l) => [
    l.groupRouteDirect(direct, yggdrasil),
    if (syncPending)
      community ? l.communityRouteSyncPending : l.groupRouteSyncPending,
    if (mediaDenied > 0) l.groupRouteMediaDenied(mediaDenied),
    if (mediaUnknown > 0) l.groupRouteMediaUnknown(mediaUnknown),
    if (filesDenied > 0) l.groupRouteFilesDenied(filesDenied),
    if (filesUnknown > 0) l.groupRouteFilesUnknown(filesUnknown),
    switch (relay) {
      true => l.chatRouteRelay,
      false => l.chatRouteNoRelay,
      null => l.chatRouteRelayUnknown,
    },
    if (mailboxes == null)
      l.chatRouteNostrUnknown
    else if (mailboxes! > 0)
      l.groupRouteNostr(mailboxes!),
    if (waiting > 0) l.groupRouteWaiting(waiting),
    if (rejected > 0) l.groupRouteRejected(rejected),
    if (unconfirmed > 0) l.groupRouteUnconfirmed(unconfirmed),
    if (preparationFailed > 0) l.groupRoutePreparationFailed(preparationFailed),
    if (refreshNeeded > 0) l.groupRouteRefreshNeeded(refreshNeeded),
    if (disabled > 0) l.groupRouteDisabled(disabled),
    if (paused > 0) l.groupRoutePaused(paused),
    if (withoutDirect > 0 && relay != true) ...[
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
              mediaPolicy: ref
                  .read(p2pPolicyProvider.notifier)
                  .inspectGroupMediaPeer,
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
