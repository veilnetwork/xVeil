import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart' show BootstrapPeerCfg;
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart' show registerRuntimeBootstrapPeers;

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
