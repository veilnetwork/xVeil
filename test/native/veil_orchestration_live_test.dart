import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/node/veil_node.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';

/// Env-gated smoke for spawning and restarting a real CLI node.
/// Set XVEIL_TEST_VEIL_CLI, XVEIL_TEST_VEIL_CONFIG (with IPC enabled), and
/// VEIL_FFI_DYLIB to matching native binaries and an isolated fixture config.
void main() {
  final cli = Platform.environment['XVEIL_TEST_VEIL_CLI'];
  final config = Platform.environment['XVEIL_TEST_VEIL_CONFIG'];
  final library = Platform.environment['VEIL_FFI_DYLIB'];
  final enabled = [
    cli,
    config,
    library,
  ].every((path) => path != null && path.isNotEmpty);

  test(
    'the CLI node reopens authenticated IPC after a stop',
    () async {
      final socket = '${File(config!).parent.path}/app.sock';
      final controller = veilSubprocessController(
        veilCliPath: cli!,
        configPath: config,
        appSocketPath: socket,
      );
      addTearDown(controller.dispose);

      final invite = await veilBootstrapInvite(
        veilCliPath: cli,
        configPath: config,
      );
      for (var attempt = 0; attempt < 2; attempt++) {
        await controller.start();
        expect(
          controller.current.phase,
          NodePhase.connected,
          reason: controller.outputTail.join('\n'),
        );
        final transport = await VeilFlutterTransport.connect(socket);
        try {
          expect(await transport.nodeId(), invite.nodeId);
        } finally {
          await transport.dispose();
        }
        await controller.stop();
        expect(controller.current.phase, NodePhase.stopped);
        expect(await veilSocketProbe(socket)(), isFalse);
      }
    },
    skip: enabled ? false : 'set CLI, config and FFI paths',
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
