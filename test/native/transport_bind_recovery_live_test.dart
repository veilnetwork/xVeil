import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/veil_addressing.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart';

void main() {
  final library = Platform.environment['VEIL_FFI_DYLIB'];
  for (final tcp in [false, true]) {
    test(
      'a late bind failure releases earlier endpoints on the same node tcp=$tcp',
      () async {
        final lib = DynamicLibrary.open(library!);
        final root = await Directory.systemTemp.createTemp(
          'xveil-bind-recovery-',
        );
        addTearDown(() => root.delete(recursive: true));
        final plan = localEndpointPlanFor(
          tcp ? 'windows' : 'linux',
          runtimeDir: root.path,
        );
        final config = File('${root.path}/node.toml');
        final identity = await File(
          'test/native/fixtures/ratchet_state_identity_0.toml',
        ).readAsString();
        await config.writeAsString(
          EmbeddedNode.composeConfig(
            identityToml: identity,
            listenTransport: 'quic://127.0.0.1:0',
            ipcSocket: plan.ipcEndpoint(root.path),
            adminSocket: plan.adminEndpoint(root.path),
            useBundledSeeds: false,
            meetingPoints: const [],
            lib: lib,
          ),
        );
        if (!Platform.isWindows) {
          await Process.run('chmod', ['700', root.path]);
          await Process.run('chmod', ['600', config.path]);
        }
        final socket = plan.ipcSocket(root.path);
        final controller = EmbeddedNodeController(
          configPath: config.path,
          appSocketPath: socket,
          lib: lib,
        );
        addTearDown(controller.dispose);
        await controller.start();
        expect(controller.current.phase, NodePhase.connected);
        final blocker = await veil.VeilClient.connect(socket);
        addTearDown(blocker.close);
        final occupied = await blocker.bindNamed(
          namespace: veilChatNamespace,
          name: veilRealtimeName,
          endpointId: veilRealtimeEndpointId,
        );
        addTearDown(occupied.close);

        // The collision occurs after the primary chat and media binds.
        // Closing either client alone won't unbind its native app handle.
        await expectLater(
          () async {
            final unexpected = await VeilFlutterTransport.connect(socket);
            await unexpected.dispose();
          },
          throwsA(
            isA<veil.VeilException>().having(
              (error) => error.toString(),
              'late bind failure',
              contains('endpoint $veilRealtimeEndpointId is already bound'),
            ),
          ),
        );
        await occupied.close();
        for (var attempt = 0; attempt < 2; attempt++) {
          final replacement = await VeilFlutterTransport.connect(socket);
          try {
            expect((await replacement.nodeId()).bytes, await blocker.nodeId());
          } finally {
            final closing = replacement.dispose();
            expect(replacement.dispose(), same(closing));
            await closing;
          }
        }
      },
      skip: library == null || (!tcp && Platform.isWindows)
          ? 'set VEIL_FFI_DYLIB; Unix control needs a Unix host'
          : false,
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}
