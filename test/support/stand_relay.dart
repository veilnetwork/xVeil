import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart' show BootstrapPeerCfg;
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart' show registerRuntimeBootstrapPeers;

import 'isolated_chat.dart';
import 'stand_gate.dart';

Future<void> expectOnlyStandRelay(
  List<VeilFlutterTransport> clients,
  BootstrapInvite pin, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final clock = Stopwatch()..start();
  for (final client in clients) {
    while (true) {
      final live = (await client.peers()).where((p) => p.isActive);
      if (live.length == 1 &&
          live.single.nodeId == pin.nodeId &&
          live.single.relayCapable == true) {
        break;
      }
      if (clock.elapsed >= timeout) {
        fail('Expected only the pinned Veil relay');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

Future<void> registerStandRelay(
  BootstrapInvite initialPin,
  VeilFlutterTransport client,
  StandGate path,
) async {
  final seed = BootstrapPeerCfg(
    publicKey: base64.encode(initialPin.publicKey),
    nonce: base64.encode(initialPin.nonce),
    algo: initialPin.algo,
    transport: 'tcp://[::1]:${path.port}',
  );
  expect(
    await registerRuntimeBootstrapPeers([seed], client.joinP2PEndpoint),
    1,
  );
}

/// Bring up one pinned regular relay after the direct room is established.
/// Each process owns a separate loopback gate to the same disposable node.
Future<void> Function(bool) roomRelaySwitch({
  required IsolatedChatStand stand,
  required int index,
  required List<NodeId> ids,
  required VeilFlutterTransport client,
  required Future<void> Function(String, String) publish,
  required Future<String> Function() readPin,
  required Future<void> Function(String) barrier,
  required Future<void> Function(String, Future<bool> Function()) wait,
  required Future<void> Function(NodeId?) verifyRoutes,
}) {
  late StandGate path;
  late Future<void> Function() stopRelay;
  late BootstrapInvite pin;
  return (online) async {
    if (online) {
      if (index == 0) {
        final regular =
            await IsolatedChatStand(stand.lib, const [
              '201::1',
              '201::2',
              '201::3',
            ]).start(
              2,
              regularRelay: true,
              identityFixture:
                  'test/native/fixtures/public_discovery_identity_0.toml',
            );
        stopRelay = regular.stop;
        await publish(
          'veil-relay',
          BootstrapInvite(
            publicKey: regular.invite.publicKey,
            nonce: regular.invite.nonce,
            algo: regular.invite.algo,
            transport: 'tcp://[::1]:${regular.port}',
          ).toUri(),
        );
      }
      await barrier('relay-started');
      pin = BootstrapInvite.parse(await readPin());
      final target = Uri.parse(pin.transport!);
      expect(target.scheme, 'tcp');
      expect(target.host, '::1');
      expect(ids, isNot(contains(pin.nodeId)));
      path = await StandGate.open(target.port);
      await registerStandRelay(pin, client, path);
    } else {
      path.cut();
      await barrier('relay-cut');
      if (index == 0) await stopRelay();
    }
    await wait('relay online=$online', () async {
      final live = (await client.mailboxPeers()).where((p) => p.isActive);
      return live.any((p) => p.nodeId == pin.nodeId) == online;
    });
    await verifyRoutes(online ? pin.nodeId : null);
    await barrier(online ? 'relay-admitted' : 'relay-removed');
  };
}
