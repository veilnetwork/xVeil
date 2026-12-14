import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/identity/veil_identity.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/identity_config_fields.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';

import '../e2e/e2e_env.dart' show freePort;
import '../support/clock_stand_cases.dart';

void main() {
  final veil = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['XVEIL_HV_DYLIB'];
  final skip = veil == null || hv == null
      ? 'set VEIL_FFI_DYLIB and XVEIL_HV_DYLIB'
      : false;

  test(
    'live sovereign stack distinguishes its real credential from time expiry and unreadable material',
    () async {
      final root = await Directory.systemTemp.createTemp('delegation-health-');
      addTearDown(() => root.delete(recursive: true));
      final storage = HiddenVolumeStorage.async(
        workerSpaceOpener('${root.path}/store.hv'),
      );
      expect(
        await storage.open(password: 'fixture', createIfMissing: true),
        isTrue,
      );
      addTearDown(storage.close);
      final phrase = veilGeneratePhrase()!;
      final lib = DynamicLibrary.open(veil!);
      final stack = await RealVeilStack.startDeniable(
        storage: storage,
        runtimeDirBase: '${root.path}/runtime',
        lib: lib,
        identityPhrase: phrase,
        listenPort: await freePort(),
        debugMetricsPort: await freePort(),
        useBundledSeeds: false,
        meetingPoints: const [],
      );
      addTearDown(stack.dispose);
      // Also run with legacy XVEIL_PUBLICATION_TIME pins embedded. No
      // external clock is needed to open or check this device credential.
      expect(stack.allowsDirectPublicationTime, isFalse);
      expect(stack.publicationRoutes, isEmpty);
      final transport = stack.transport as VeilFlutterTransport;
      expect(await transport.peerFacingNodeId(), stack.myInvite.nodeId);
      expect(transport.identityAddress, stack.receiveIdentityAddress);
      expect(transport.debugChatBindingMatches, isTrue);
      expect(transport.debugRealtimeBindingMatches, isTrue);
      final health = stack.ownDeviceDelegationHealth(lib: lib);
      expect(health.state, DeviceDelegationState.current);
      final expiry = health.validUntilUnix!;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final document = File('${stack.identityDir}/$kIdentityDocumentFile');
      final original = await document.readAsBytes();
      final fields = identityConfigFields((await storage.loadNodeConfig())!)!;
      final verified = EmbeddedNode.localDelegationCalendarWindow(
        document: original,
        nodeId: stack.myInvite.nodeId.bytes,
        publicKey: fields.publicKey,
        lib: lib,
      );
      expect(verified.validUntilUnix, expiry);
      for (final seconds in clockStandOffsets) {
        final reading = now + seconds;
        final observed = stack.ownDeviceDelegationHealth(
          lib: lib,
          nowUnix: reading,
        );
        final expected = reading < verified.notBeforeUnix
            ? DeviceDelegationState.notYetValid
            : reading >= expiry
            ? DeviceDelegationState.expired
            : expiry - reading <= deviceDelegationWarningSeconds
            ? DeviceDelegationState.expiring
            : DeviceDelegationState.current;
        expect(observed.state, expected, reason: 'offset $seconds');
      }
      expect(
        stack.ownDeviceDelegationHealth(lib: lib, nowUnix: expiry).state,
        DeviceDelegationState.expired,
      );
      // Only the test's ephemeral copy, not a user store or running identity.
      try {
        await document.writeAsBytes([0]);
        expect(
          stack.ownDeviceDelegationHealth(lib: lib).state,
          DeviceDelegationState.unavailable,
        );
      } finally {
        await document.writeAsBytes(original);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
