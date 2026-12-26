import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../data/transport/veil_flutter_transport.dart';
import '../../data/transport/veil_transport.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/group_service_providers.dart';
import '../../state/identity_guard.dart';
import '../../state/nostr_chat.dart';
import '../../state/providers.dart';
import '../chat/chat_routes.dart';

/// Observations for one physical key. No address, code or identifiers
/// survive in the snapshot. Never initiate discovery from this screen.
class DeviceRoutes {
  const DeviceRoutes(this.direct, this.relay, this.discovery);

  final DirectLink direct;
  final RelayLink relay;
  final DeviceDiscoveryStatus discovery;

  static Future<DeviceRoutes> read(
    NodeId device,
    VeilFlutterTransport client,
    NostrChats? chats,
  ) async {
    const limit = Duration(seconds: 3);
    List<PeerInfo>? peers;
    try {
      peers = await client.mailboxPeers().timeout(limit);
    } catch (_) {
      // A stalled IPC lane cannot establish that the node is offline.
    }
    final (direct, relay) = peerLinks(peers, (id) => id == device);
    var discovery = DeviceDiscoveryStatus.unknown;
    if (chats != null) {
      try {
        discovery = await chats
            .deviceDiscoveryStatus(device, peers)
            .timeout(limit);
      } catch (_) {
        // Preserve the peer observations if settings could not be read.
      }
    }
    return DeviceRoutes(direct, relay, discovery);
  }

  List<String> describe(AppL10n l) => [
    switch (direct) {
      DirectLink.direct => l.deviceRouteDirect,
      DirectLink.yggdrasil => l.chatRouteYgg,
      DirectLink.absent => l.deviceRouteAbsent,
      DirectLink.unknown => l.chatRoutePeersUnknown,
    },
    if (direct != DirectLink.unknown)
      switch (relay) {
        RelayLink.connected => l.chatRouteRelay,
        RelayLink.absent => l.chatRouteNoRelay,
        RelayLink.unknown => l.chatRouteRelayUnknown,
      },
    switch (discovery) {
      DeviceDiscoveryStatus.unknown => l.chatRouteNostrUnknown,
      DeviceDiscoveryStatus.off => l.deviceRouteOff,
      DeviceDiscoveryStatus.unverified => l.deviceRouteUnverified,
      DeviceDiscoveryStatus.denied => l.deviceRouteDenied,
      DeviceDiscoveryStatus.meshUnavailable => l.deviceRouteMesh,
      DeviceDiscoveryStatus.suspended => l.deviceRoutePaused,
      DeviceDiscoveryStatus.configured => l.chatRouteNostrWaiting,
      DeviceDiscoveryStatus.responded => l.chatRouteNostrReply,
      DeviceDiscoveryStatus.rejected => l.deviceRouteRejected,
      DeviceDiscoveryStatus.unconfirmed => l.deviceRouteUnconfirmed,
      DeviceDiscoveryStatus.preparationFailed => l.deviceRoutePreparationFailed,
    },
    if (direct == DirectLink.absent && relay == RelayLink.absent)
      l.deviceRouteWaiting,
    l.deviceRouteScope,
  ];
}

Future<void> showDeviceRoutes(
  BuildContext context,
  WidgetRef ref,
  NodeId device,
) {
  final stack = ref.read(realStackProvider);
  final client = stack?.transport;
  final service = ref.read(groupServiceProvider);
  final chats = ref.read(nostrChatsProvider);
  final lease = ref.leaseIdentity();
  Future<DeviceRoutes?> load() async {
    if (client is! VeilFlutterTransport || service == null) return null;
    final snapshot = await DeviceRoutes.read(device, client, chats);
    if (service.isDisposed ||
        !(await service.addressableOwnDevices().timeout(
          const Duration(seconds: 3),
        )).contains(device)) {
      return null;
    }
    return snapshot;
  }

  Future<DeviceRoutes?>? pending;
  return showDialog<void>(
    context: context,
    builder: (context) => Consumer(
      builder: (context, owner, _) {
        owner.watch(appControllerProvider);
        final current =
            client is VeilFlutterTransport &&
            service != null &&
            owner.watch(realStackProvider) == stack &&
            owner.watch(groupServiceProvider) == service &&
            owner.watch(nostrChatsProvider) == chats &&
            owner.holdsIdentity(lease);
        final l = AppL10n.of(context);
        return StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text(l.deviceRouteTitle),
            scrollable: true,
            content: !current
                ? Text(l.cloudUnavailable)
                : FutureBuilder<DeviceRoutes?>(
                    future: pending ??= load(),
                    builder: (_, state) {
                      if (state.connectionState != ConnectionState.done) {
                        return const LinearProgressIndicator();
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final line
                              in state.data?.describe(l) ??
                                  [
                                    state.hasError
                                        ? l.devicesRosterUnavailable
                                        : l.deviceRouteUnverified,
                                  ])
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(line),
                            ),
                        ],
                      );
                    },
                  ),
            actions: [
              if (current)
                TextButton(
                  onPressed: () => update(() {
                    pending = load();
                  }),
                  child: Text(l.chatRouteRefresh),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(MaterialLocalizations.of(context).closeButtonLabel),
              ),
            ],
          ),
        );
      },
    ),
  );
}
