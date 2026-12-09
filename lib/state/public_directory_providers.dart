import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_flutter/veil_ffi.dart' as veil;

import '../core/ids.dart';
import '../core/error_journal.dart';
import '../data/node/space_discovery_transport.dart';
import 'app_controller.dart';
import 'cloud_capability_service.dart';
import 'group_service_providers.dart';
import 'messaging.dart';
import 'providers.dart';
import 'public_directory_service.dart';

/// Lifecycle for the identity's public file directory. Null while locked or
/// before a signer exists; rebuilt on identity switch so a published pointer
/// never crosses deniable spaces. The status provider drives restore and refresh.
final publicDirectoryServiceProvider = Provider<PublicDirectoryService?>((ref) {
  final selfId = ref.watch(sessionWorkIdentityProvider);
  if (selfId == null) return null;
  final signerState = ref.watch(groupSignerProvider);
  final signer = signerState.isLoading ? null : signerState.asData?.value;
  if (signer == null || signer.selfId != selfId) {
    return null;
  }
  final storage = ref.watch(storageProvider);
  if (!storage.isOpen) return null;
  final capabilities = ref.watch(cloudCapabilityServiceProvider);
  if (capabilities == null) return null;
  final service = PublicDirectoryService(
    transport: NativeSpaceDiscoveryTransport(selfId),
    selfId: selfId,
    selfPublicKey: signer.selfPubKey,
    sign: signer.signDetached,
    verify: signer.verifyDetached,
    putSetting: storage.putSetting,
    getSetting: storage.getSetting,
    revokeShare: capabilities.revokePublishedFolderShare,
    localFolderLifetime: capabilities.directoryFolderLifetime,
    resolveNickname: (nickname) async {
      final normalized = veil.normalizeNickname(nickname);
      if (normalized.isEmpty) return null;
      final resolved = await veil.resolveNicknameAsync(
        selfNodeId: selfId.bytes,
        name: normalized,
      );
      if (resolved == null) return null;
      final owner = resolved.ownerNodeId;
      if (owner.length != 32) return null;
      return NodeId(Uint8List.fromList(owner));
    },
  );
  final close = ref
      .read(messagingServiceProvider)
      .registerShutdownTask(service.close);
  ref.onDispose(() => unawaited(close()));
  return service;
});

/// Start the directory as part of an authenticated session, even when nobody
/// opens the cloud screen. Do not expose the default empty status before the
/// saved state has been read. Subscribe before starting so that a timer or a
/// queued mutation cannot race the initial snapshot.
final publicDirectoryStatusProvider = StreamProvider<PublicDirectoryStatus?>((
  ref,
) {
  final service = ref.watch(publicDirectoryServiceProvider);
  if (service == null) return Stream.value(null);
  return Stream.multi((controller) {
    var ready = false;
    var active = true;
    final subscription = service.statusChanges.listen(
      (status) {
        if (ready && active) controller.add(status);
      },
      onDone: () {
        active = false;
        controller.close();
      },
    );
    controller.onCancel = () {
      active = false;
      return subscription.cancel();
    };
    unawaited(
      Future<void>.sync(service.start).then<void>(
        (_) {
          if (!active) return;
          ready = true;
          controller.add(service.status);
        },
        onError: (Object error, StackTrace stack) {
          if (!active) return;
          errorJournal.record(
            kind: 'public-directory-restore',
            error: error,
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
          controller.addError(error, stack);
          controller.close();
        },
      ),
    );
  });
});
