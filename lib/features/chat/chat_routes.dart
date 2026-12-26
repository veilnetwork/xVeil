import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../data/node/yggdrasil.dart';
import '../../data/transport/nostr_mail.dart' show NostrWriteFailure;
import '../../data/transport/veil_flutter_transport.dart';
import '../../data/transport/veil_transport.dart';
import '../../l10n/app_localizations.dart';
import '../../state/network_observation.dart';
import '../../state/nostr_chat.dart';
import '../../state/providers.dart';

enum InternetCheck { noNetwork, validated, unverified, attached, unknown }

enum DirectLink { yggdrasil, direct, absent, unknown }

enum RelayLink { connected, absent, unknown }

enum NostrLink {
  off,
  suspended,
  configured,
  responded,
  rejected,
  preparationFailed,
  unconfirmed,
  unknown,
}

/// A device check matches a single physical key. A chat may also use
/// authenticated devices belonging to the contact.
(DirectLink, RelayLink) peerLinks(
  List<PeerInfo>? peers,
  bool Function(NodeId) matches,
) {
  final active = peers?.where((p) => p.isActive);
  final direct = active?.where((p) => matches(p.nodeId));
  return (
    direct == null
        ? DirectLink.unknown
        : direct.any((p) => isYggdrasilTransport(p.transport))
        ? DirectLink.yggdrasil
        : direct.isNotEmpty
        ? DirectLink.direct
        : DirectLink.absent,
    active == null
        ? RelayLink.unknown
        : active.any((p) => p.relayCapable == true)
        ? RelayLink.connected
        : active.any((p) => p.relayCapable == null)
        ? RelayLink.unknown
        : RelayLink.absent,
  );
}

/// A snapshot contains no endpoint, peer identifier or chat content.
class ChatRoutes {
  const ChatRoutes(
    this.internet,
    this.direct,
    this.relay,
    this.nostr,
    this.cached, {
    this.groups = false,
    this.endpoints = false,
    this.endpointAllowed,
    this.fileAllowed,
  });

  final InternetCheck internet;
  final DirectLink direct;
  final RelayLink relay;
  final NostrLink nostr;
  final bool cached;
  final bool groups;
  final bool endpoints;
  final bool? endpointAllowed;
  final bool? fileAllowed;

  static Future<ChatRoutes> read({
    required NodeId peer,
    required VeilFlutterTransport client,
    required NostrChats? chats,
    required Future<NetworkObservation?> Function() networkState,
    required bool Function(NodeId)? verifiedDevice,
    Future<bool?> Function(NodeId)? filePolicy,
  }) async {
    final (network, peers, ready) = await (
      _read(networkState),
      _read(client.mailboxPeers),
      _read(() async => chats == null || await chats.ready),
    ).wait;
    final route = chats?.volunteerRoute(peer);
    final settings = chats?.settings(peer);
    // The address-sharing toggle alone cannot override the local P2P
    // policy. Ask the same gate as the sender without publishing an offer.
    final consent = route?.allowEndpoints;
    // File streams target a physical key. Only report denial if every
    // currently verified direct destination has explicitly failed the gate.
    Set<NodeId> activeDevices() => {
      for (final p in peers ?? const <PeerInfo>[])
        if (p.isActive &&
            (p.nodeId == peer || verifiedDevice?.call(p.nodeId) == true))
          p.nodeId,
    };
    final devices = activeDevices();
    final (allowed, files) = await (
      _read(
        () async =>
            ready == true && settings?.endpoints == true && consent != null
            ? await consent()
            : null,
      ),
      _read(() async {
        if (filePolicy == null || devices.isEmpty) return null;
        final timer = Stopwatch()..start();
        bool? result = false;
        for (final device in devices) {
          if (timer.elapsed >= _readTimeout) return null;
          final decision = await filePolicy(device);
          if (decision == true) return true;
          if (decision == null) result = null;
        }
        return result;
      }),
    ).wait;
    final current =
        identical(route, chats?.volunteerRoute(peer)) &&
        settings == chats?.settings(peer);
    final currentDevices = activeDevices();
    return ChatRoutes.inspect(
      contact: peer,
      network: network,
      peers: peers,
      alongside: settings?.alongsideRelays,
      groups: settings?.groups ?? false,
      endpoints: settings?.endpoints ?? false,
      endpointAllowed: current ? allowed : null,
      fileAllowed: setEquals(devices, currentDevices) ? files : null,
      nostrLoaded: ready == true && current,
      responded: route?.recentlyResponded == true,
      writeFailure: route?.writeFailure,
      cached: chats?.hasCheckpoint(peer) == true,
      verifiedDevice: currentDevices.contains,
    );
  }

  factory ChatRoutes.inspect({
    required NodeId contact,
    required NetworkObservation? network,
    required List<PeerInfo>? peers,
    required bool? alongside,
    required bool nostrLoaded,
    required bool responded,
    NostrWriteFailure? writeFailure,
    required bool cached,
    bool groups = false,
    bool endpoints = false,
    bool? endpointAllowed,
    bool? fileAllowed,
    bool Function(NodeId)? verifiedDevice,
  }) {
    final internet = switch (network) {
      null => InternetCheck.unknown,
      NetworkObservation(attachment: NetworkAttachment.offline) =>
        InternetCheck.noNetwork,
      NetworkObservation(validated: true) => InternetCheck.validated,
      NetworkObservation(validated: false) => InternetCheck.unverified,
      _ => InternetCheck.attached,
    };
    final active = peers?.where((p) => p.isActive);
    final devices = <NodeId>{
      for (final p in active ?? const <PeerInfo>[])
        if (p.nodeId == contact || verifiedDevice?.call(p.nodeId) == true)
          p.nodeId,
    };
    final (direct, relay) = peerLinks(peers, devices.contains);
    return ChatRoutes(
      internet,
      direct,
      relay,
      !nostrLoaded
          ? NostrLink.unknown
          : alongside == null
          ? NostrLink.off
          : peers == null
          ? NostrLink.unknown
          : !nostrChatPermitted(
              contact,
              peers,
              alongsideRelays: alongside,
              verifiedDevice: devices.contains,
            )
          ? NostrLink.suspended
          : writeFailure == NostrWriteFailure.rejected
          ? NostrLink.rejected
          : writeFailure == NostrWriteFailure.preparation
          ? NostrLink.preparationFailed
          : writeFailure != null
          ? NostrLink.unconfirmed
          : responded
          ? NostrLink.responded
          : NostrLink.configured,
      cached,
      groups: groups,
      endpoints: endpoints,
      endpointAllowed: endpointAllowed,
      fileAllowed: fileAllowed,
    );
  }

  List<String> describe(AppL10n l) => [
    switch (internet) {
      InternetCheck.noNetwork => l.chatRouteOffline,
      InternetCheck.validated => l.chatRouteInternet,
      InternetCheck.unverified => l.chatRouteUnverified,
      InternetCheck.attached => l.chatRouteAttached,
      InternetCheck.unknown => l.chatRouteUnknown,
    },
    switch (direct) {
      DirectLink.direct => l.chatRouteDirect,
      DirectLink.yggdrasil => l.chatRouteYgg,
      DirectLink.absent => l.chatRouteNoDirect,
      DirectLink.unknown => l.chatRoutePeersUnknown,
    },
    if (direct == DirectLink.direct || direct == DirectLink.yggdrasil)
      if (fileAllowed == null)
        l.chatRouteFilesUnknown
      else if (fileAllowed == false)
        l.chatRouteFilesDenied,
    if (direct != DirectLink.unknown)
      switch (relay) {
        RelayLink.connected => l.chatRouteRelay,
        RelayLink.absent => l.chatRouteNoRelay,
        RelayLink.unknown => l.chatRouteRelayUnknown,
      },
    switch (nostr) {
      NostrLink.off => l.chatRouteNostrOff,
      NostrLink.configured => l.chatRouteNostrWaiting,
      NostrLink.responded => l.chatRouteNostrReply,
      NostrLink.rejected => l.chatRouteNostrRejected,
      NostrLink.preparationFailed => l.chatRouteNostrPreparationFailed,
      NostrLink.unconfirmed => l.chatRouteNostrUnconfirmed,
      NostrLink.suspended => switch ((direct, relay)) {
        (DirectLink.direct || DirectLink.yggdrasil, _) =>
          l.chatRouteNostrPausedDirect,
        (_, RelayLink.connected) => l.chatRouteNostrPausedRelay,
        _ => l.chatRouteNostrPausedUnknown,
      },
      NostrLink.unknown => l.chatRouteNostrUnknown,
    },
    if (nostr == NostrLink.configured ||
        nostr == NostrLink.responded ||
        nostr == NostrLink.rejected ||
        nostr == NostrLink.preparationFailed ||
        nostr == NostrLink.unconfirmed) ...[
      l.chatRouteNostrScope,
      groups ? l.chatRouteGroupsOn : l.chatRouteGroupsOff,
      if (!endpoints)
        l.chatRouteEndpointsOff
      else
        switch (endpointAllowed) {
          true => l.chatRouteEndpointsOn,
          false => l.deviceRouteDenied,
          null => l.chatRouteEndpointUnknown,
        },
      if (!cached) l.nostrChatNoCache,
    ],
    if (direct == DirectLink.absent &&
        relay == RelayLink.absent &&
        nostr == NostrLink.off)
      l.chatRouteNoPath
    else
      l.chatRouteReceipt,
  ];
}

const _readTimeout = Duration(seconds: 3);

Future<T?> _read<T>(Future<T> Function() load) async {
  try {
    return await load().timeout(_readTimeout);
  } catch (_) {
    return null;
  }
}

/// Reads the OS and local IPC only, on demand. The chat route owns all
/// actual Nostr traffic and its normal per-contact policy.
class ChatRoutesTile extends ConsumerStatefulWidget {
  const ChatRoutesTile({
    super.key,
    required this.peer,
    required this.chats,
    this.verifiedDevice,
    this.filePolicy,
  });
  final bool Function(NodeId)? verifiedDevice;
  final Future<bool?> Function(NodeId)? filePolicy;
  final NodeId peer;
  final NostrChats? chats;
  @override
  ConsumerState<ChatRoutesTile> createState() => _ChatRoutesTileState();
}

class _ChatRoutesTileState extends ConsumerState<ChatRoutesTile> {
  late final stack = ref.read(realStackProvider);
  Future<ChatRoutes>? snapshot;

  @override
  void didUpdateWidget(ChatRoutesTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.peer != oldWidget.peer ||
        !identical(widget.chats, oldWidget.chats)) {
      snapshot = null;
    }
  }

  Future<ChatRoutes> load(VeilFlutterTransport client) => ChatRoutes.read(
    peer: widget.peer,
    client: client,
    chats: widget.chats,
    networkState: ref.read(networkObservationSourceProvider).current,
    verifiedDevice: widget.verifiedDevice,
    filePolicy: widget.filePolicy,
  );

  @override
  Widget build(BuildContext context) {
    final client = stack?.transport;
    if (client is! VeilFlutterTransport ||
        stack != ref.watch(realStackProvider) ||
        stack?.myInvite.nodeId == widget.peer) {
      return const SizedBox.shrink();
    }
    final l = AppL10n.of(context);
    return ExpansionTile(
      key: ValueKey((widget.peer, widget.chats)),
      leading: const Icon(Icons.route_outlined),
      title: Text(l.chatRouteTitle),
      onExpansionChanged: (open) => setState(() {
        snapshot = open ? load(client) : null;
      }),
      childrenPadding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        if (snapshot != null)
          FutureBuilder<ChatRoutes>(
            future: snapshot,
            builder: (context, state) {
              if (state.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final line
                      in state.data?.describe(l) ?? [l.chatRouteUnknown])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(line),
                    ),
                  TextButton.icon(
                    icon: const Icon(Icons.refresh),
                    label: Text(l.chatRouteRefresh),
                    onPressed: () => setState(() {
                      snapshot = load(client);
                    }),
                  ),
                ],
              );
            },
          ),
      ],
    );
  }
}
