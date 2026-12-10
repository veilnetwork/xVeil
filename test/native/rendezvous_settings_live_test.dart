import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/node/rendezvous_settings.dart';

import '../support/fake_setting_storage.dart';

class _OpenStorage extends FakeSettingStorage {
  @override
  bool get isOpen => true;
}

void main() {
  final path = Platform.environment['VEIL_FFI_DYLIB'];
  final skip = path == null || path.isEmpty
      ? 'set VEIL_FFI_DYLIB to a matching node-embedded library'
      : false;

  test(
    'saved rendezvous scope applies through the native deferred boot',
    () async {
      final lib = DynamicLibrary.open(path!);
      final dir = await Directory.systemTemp.createTemp('xveil-rendezvous-');
      final ipc = '${dir.path}/app.sock';
      final admin = '${dir.path}/admin.sock';
      EmbeddedNodeController? controller;
      List<Directory> workDirs = [];
      try {
        final identity = await File(
          'test/native/fixtures/ratchet_state_identity_0.toml',
        ).readAsString();
        final storage = _OpenStorage();
        const choice = RendezvousSettings(
          name: 'local-test',
          key: 'key with "quotes" and Unicode é',
        );
        expect(await setRendezvousSettingsInSpace(storage, choice), isTrue);
        final restored = (await rendezvousSettingsInSpace(storage))!;
        final config = restored.applyToToml(
          EmbeddedNode.composeConfig(
            identityToml: identity,
            listenTransport: 'quic://127.0.0.1:0',
            ipcSocket: ipc,
            adminSocket: admin,
            useBundledSeeds: false,
            meetingPoints: const [],
            lib: lib,
          ),
        );
        controller = EmbeddedNodeController(
          appSocketPath: ipc,
          lib: lib,
          starter: () {
            final node = EmbeddedNode.startDeferred(admin, lib: lib);
            try {
              node.applyConfig(config);
              return node;
            } catch (_) {
              node.stop();
              rethrow;
            }
          },
        );
        await controller.start();
        expect(controller.current.phase, NodePhase.connected);
        workDirs = (await dir.list(followLinks: false).toList())
            .whereType<Directory>()
            .where(
              (entry) => entry.uri.pathSegments.any(
                (segment) => segment.startsWith('veil-deferred-'),
              ),
            )
            .toList();
        expect(workDirs, hasLength(1));
      } finally {
        await controller?.stop();
        try {
          expect(await File(ipc).exists(), isFalse);
          for (final workDir in workDirs) {
            expect(await workDir.exists(), isFalse);
          }
        } finally {
          await dir.delete(recursive: true);
        }
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
