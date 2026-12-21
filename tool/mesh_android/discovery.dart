// Shared by the macOS and Android halves of the disposable attachment stand.
import 'dart:ffi';

import 'package:veil_flutter/veil_flutter.dart' show VeilException;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/yggdrasil_binding.dart';

class MeshDiscovery {
  MeshDiscovery({
    required DynamicLibrary lib,
    required this.client,
    required MessagingService chat,
    required HiddenVolumeStorage store,
    required FfiRatchetStateHandle handle,
    required this.mesh,
    required BootstrapInvite self,
    required this.peer,
    required String identity,
  }) {
    Future<bool> permitted(NodeId id) async => _enabled && id == peer;
    mail = NostrChats(
      self.nodeId,
      store,
      client,
      chat,
      NostrMailEvents.load(library: lib)!,
      handle,
      endpointPolicy: permitted,
    );
    endpoints = P2PEndpointService(
      chat,
      localAllowsP2P: permitted,
      messagingAllowsP2P: permitted,
      yggdrasilListener: mesh.listener,
      embeddedYggdrasil: mesh,
      yggdrasilBinding: () async => YggdrasilBinding(
        NativeGroupSigner(
          identityToml: identity,
          selfId: self.nodeId,
          selfPubKey: self.publicKey,
          lib: lib,
        ),
      ),
      myIdentity: () => self,
      myTransportIdentity: () async => self,
      selfNode: client.nodeId,
      listenScheme: () => 'tcp',
      listenPort: () => Uri.parse(mesh.listener.transport).port,
      lanListenEnabled: () => true,
      // Never advertise the test-only checkpoint gate or LAN candidates.
      localAddresses: () async => [],
      acceptedPeers: () async => [peer],
      pnetStatus: client.peerPnetStatus,
      joinEndpoint: (uri) async {
        _joins++;
        await client.joinP2PEndpoint(uri);
      },
    );
    endpoints.onDirectSessionUp = chat.onDirectSessionUp;
    chat.routeFor = endpoints.routeFor;
    endpoints.start();
  }

  final VeilFlutterTransport client;
  final EmbeddedYggdrasil mesh;
  int _joins = 0;
  final NodeId peer;
  late final NostrChats mail;
  late final P2PEndpointService endpoints;
  bool _enabled = false;

  Future<void> prepare(String code, String url) async {
    if (!await mail.save(peer, (
          code: code,
          urls: url,
          alongsideRelays: false,
          groups: false,
          endpoints: true,
        )) ||
        !mail.hasCheckpoint(peer)) {
      throw StateError('missing contact checkpoint');
    }
  }

  Future<void> allow() async {
    if (endpoints.knownEndpoints(peer).isNotEmpty ||
        (await client.mailboxPeers()).any((p) => p.isActive)) {
      throw StateError('unexpected route before consent');
    }
    _enabled = true;
    await endpoints.announceLocalEndpoints();
  }

  // A busy local IPC lane is evidence of neither admission nor disconnect.
  // Leave the enclosing bounded wait in charge of the next observation.
  Future<bool> admissionIs(bool expected) async {
    try {
      return await client.mailboxPeerAdmitted(peer) == expected;
    } on VeilException catch (error) {
      if (!error.message.contains('pnet_status timed out')) rethrow;
      return false;
    }
  }

  Future<BootstrapInvite?> connected() async {
    final offers = endpoints.knownEndpoints(peer);
    if (offers.isEmpty) return null;
    final offer = BootstrapInvite.parse(offers.single);
    final target = offer.transport!;
    final active = (await client.mailboxPeers()).where((p) => p.isActive);
    if (active.isEmpty || !await admissionIs(true)) return null;
    if (offer.nodeId != peer ||
        !isCanonicalYggdrasilEndpoint(target) ||
        Uri.parse(target).port != 9000 ||
        active.single.nodeId != peer ||
        active.single.transport != target ||
        active.single.relayCapable == true) {
      throw StateError('session did not match signed mesh offer');
    }
    if (mesh.listensFor(offer) != (_joins == 0)) {
      throw StateError('unexpected dial role ($_joins join attempts)');
    }
    return offer;
  }

  void close() {
    _enabled = false;
    endpoints.dispose();
    mail.close();
  }
}
