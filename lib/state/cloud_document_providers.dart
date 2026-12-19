import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/ids.dart';
import '../data/storage/file_store.dart' show VerifiedFilePieceWrites;
import '../data/storage/storage.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/veil_mailbox.dart';
import '../domain/chat.dart';
import '../domain/content_manifest.dart';
import 'dart:typed_data';

import 'app_controller.dart';
import 'cloud_capability_service.dart' show VeilCloudCapabilityNetwork;
import 'cloud_document_crypto.dart';
import 'cloud_document_envelope_service.dart';
import 'cloud_document_replication_service.dart';
import 'cloud_document_store.dart';
import 'group_crypto.dart' show GroupPublicationTime;
import 'messaging.dart';
import 'cloud_capability_service.dart' show cloudProviderSlotFor;
import 'device_group_reader.dart';
import 'providers.dart';

/// Member content hosting reads and writes files through the same encrypted
/// store the personal cloud uses; this adapter narrows [Storage] to the port
/// the replication service's coordinator needs.
class _StorageMemberFolderAdapter implements CloudMemberFolderStoragePort {
  _StorageMemberFolderAdapter(this._storage);
  final Storage _storage;

  @override
  Future<Uint8List?> readFileRange(String contentId, int offset, int length) =>
      _storage.readFileRange(contentId, offset, length);

  @override
  Future<bool> hasFile(String contentId) => _storage.hasFile(contentId);

  @override
  Future<void> storeFile(String contentId, Uint8List bytes, {String? name}) =>
      _storage.storeFile(contentId, bytes, name: name);

  @override
  Future<void> storeVerifiedFilePiece(
    ContentManifest manifest,
    int index,
    Uint8List bytes, {
    String? name,
  }) => _storage.storeVerifiedFilePiece(manifest, index, bytes, name: name);
}

/// Mutation signer for the identity currently visible in the UI. In all-online
/// mode every hosted identity still receives frames, but only the active
/// identity gets a signer/control surface; switching rebuilds it from that
/// identity's deniable node config.
final cloudDocumentSignerProvider = FutureProvider<CloudDocumentSigner?>((
  ref,
) async {
  final self = ref.watch(sessionWorkIdentityProvider);
  if (self == null) return null;
  final storage = ref.watch(storageProvider);
  if (!storage.isOpen) return null;
  final toml = await storage.loadNodeConfig();
  if (!ref.mounted ||
      ref.read(sessionWorkIdentityProvider) != self ||
      !identical(ref.read(storageProvider), storage)) {
    return null;
  }
  if (toml == null) return null;
  return NativeCloudDocumentSigner(identityToml: toml, selfId: self);
});

/// Production lifecycle for CLOUD-3B2 replication. Null while locked; rebuilt
/// on identity switch so keys and pending invites never cross deniable spaces.
final cloudDocumentReplicationServiceProvider =
    Provider<CloudDocumentReplicationService?>((ref) {
      final self = ref.watch(sessionWorkIdentityProvider);
      if (self == null) return null;
      ref.watch(pipelineRevisionProvider);
      final session = ref.watch(sessionProvider);
      final active = ref.watch(activeIdentityProvider);
      final signerState = ref.watch(cloudDocumentSignerProvider);
      final candidate = signerState.isLoading || signerState.hasError
          ? null
          : signerState.value;
      final signer = candidate?.selfId == self ? candidate : null;
      final shutdownTasks = <Future<void> Function()>[];

      CloudDocumentReplicationService attach({
        required NodeId nodeId,
        required MessagingService messaging,
        required Storage storage,
        required VeilMailboxCrypto crypto,
        required VeilFlutterTransport? transport,
        GroupPublicationTime? publicationTime,
        CloudDocumentSigner? signer,
      }) {
        final service = CloudDocumentReplicationService(
          localNodeId: nodeId,
          verifyRoot: (r) =>
              verifyCloudDocumentRoot(r, publicationTime: publicationTime),
          verifyControl: (c) =>
              verifyCloudDocumentControl(c, publicationTime: publicationTime),
          verifyOperation: (o) =>
              verifyCloudDocumentOperation(o, publicationTime: publicationTime),
          verifyQuiescenceAck: (a) => verifyCloudDocumentQuiescenceAck(
            a,
            publicationTime: publicationTime,
          ),
          // Runtime publishes the active per-instance ML-KEM cert as v1.
          ourCertVersion: 1,
          store: CloudDocumentStore(storage),
          envelopes: CloudDocumentEnvelopeService(crypto),
          sendFrame: (peer, documentId, frameJson) =>
              messaging.sendCloudDocumentFrame(
                peer,
                documentId,
                frameJson,
                awaitInitialSend: false,
              ),
          signer: signer,
          acceptedContact: (peer) async =>
              (await storage.getContact(peer))?.status ==
              ContactStatus.accepted,
          // Member content hosting for shared ACL folders. Loopback/test
          // transports leave the ports null: metadata replication works, no
          // bytes are served.
          memberContentNetwork: transport == null
              ? null
              : VeilCloudCapabilityNetwork(transport),
          memberContentStorage: _StorageMemberFolderAdapter(storage),
          // Slot 0 until the device group is known. Every device of an identity
          // derives the SAME member host seed and alias (both come from
          // documentId + epochKey), so a distinct slot is the only thing that
          // keeps two sovereign devices from registering as one provider — but
          // the device list lives in GroupService, which already watches THIS
          // provider to keep ingress alive. Reading it back here would close a
          // dependency cycle, so groupServiceProvider installs the real
          // resolver via [CloudDocumentReplicationService.memberProviderSlot]
          // once it is built.
          // NOT a constant any more. Only the ACTIVE identity gets a
          // GroupService, so every other identity kept slot 0 — and two
          // devices of one of them, hosting the same shared folder, registered
          // as ONE provider and collided (report20 XV20-M9). The device group
          // is per-identity DATA and always was; what was missing was a way to
          // read it without that identity's live service, and
          // [deviceMembersOf] is that — over the same
          // `GroupService.deviceMembers`, so there is no second implementation
          // to drift.
          //
          // FAIL CLOSED on "unknown": a slot guessed from an unread device
          // list is the collision this exists to stop. `null` from the
          // resolver leaves hosting unregistered rather than registering it
          // wrongly, and a single-device identity answers 0 through the
          // ordinary path because its device list is empty.
          memberProviderSlot: () async {
            final devices = await deviceMembersOf(
              storage: storage,
              selfId: nodeId,
            );
            if (devices == null) return null;
            return cloudProviderSlotFor(nodeId, devices);
          },
        );
        Future<bool> handler(NodeId peer, String frameJson) async {
          try {
            // Invalid/unauthorized input is a terminal silent drop. A valid
            // owner version awaiting its predecessor, or a thrown storage
            // failure, is retryable: Messaging withholds the durable ACK.
            return await service.ingestForTransport(peer, frameJson);
          } catch (_) {
            return false;
          }
        }

        shutdownTasks.add(
          messaging.registerShutdownTask(() {
            // Use closure equality to clear only the handler this service set.
            if (messaging.onCloudDocumentFrame == handler) {
              messaging.onCloudDocumentFrame = null;
            }
            return service.close();
          }),
        );
        messaging.onCloudDocumentFrame = handler;
        unawaited(service.reconcileMemberHosting());
        service.startPublicationRetry();
        return service;
      }

      CloudDocumentReplicationService? selected;
      if (session != null) {
        for (final label in session.labels) {
          final stack = session.stackFor(label);
          final messaging = session.messagingFor(label);
          final storage = session.storageFor(label);
          if (stack == null || messaging == null || storage == null) continue;
          final transport = stack.transport;
          final crypto = transport is VeilFlutterTransport
              ? transport.mailboxCrypto()
              : LoopbackMailboxCrypto(senderForOpen: stack.myInvite.nodeId);
          final service = attach(
            nodeId: stack.myInvite.nodeId,
            publicationTime: stack.allowsDirectPublicationTime
                ? () => (
                    interval: stack.embeddedNode?.publicationVerificationTime,
                  )
                : null,
            messaging: messaging,
            storage: storage,
            crypto: crypto,
            transport: transport is VeilFlutterTransport ? transport : null,
            signer: label == active && signer?.selfId == stack.myInvite.nodeId
                ? signer
                : null,
          );
          if (label == active) selected = service;
        }
      } else {
        final messaging = ref.read(messagingServiceProvider);
        final transport = ref.watch(veilTransportProvider);
        final stack = ref.watch(realStackProvider);
        selected = attach(
          publicationTime: stack != null && stack.allowsDirectPublicationTime
              ? () =>
                    (interval: stack.embeddedNode?.publicationVerificationTime)
              : null,
          nodeId: self,
          messaging: messaging,
          storage: ref.watch(storageProvider),
          crypto: transport is VeilFlutterTransport
              ? transport.mailboxCrypto()
              : LoopbackMailboxCrypto(senderForOpen: self),
          transport: transport is VeilFlutterTransport ? transport : null,
          signer: signer?.selfId == self ? signer : null,
        );
      }
      ref.onDispose(() {
        for (final close in shutdownTasks) {
          unawaited(close());
        }
      });
      return selected;
    });
