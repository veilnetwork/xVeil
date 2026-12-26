// Service wiring shared by native Flutter tests and the Android probe.
import 'dart:ffi';
import 'dart:typed_data';

import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/space_discovery_transport.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';

GroupService standGroupService(
  DynamicLibrary lib,
  String identity,
  NodeId id,
  VeilFlutterTransport client,
  HiddenVolumeStorage store,
  MessagingService messaging, {
  bool discovery = false,
}) {
  final service = GroupService(
    store,
    NativeGroupSigner(
      identityToml: identity,
      selfId: id,
      selfPubKey: EmbeddedNode.signMessage(
        identity,
        Uint8List.fromList([1]),
        lib: lib,
      ).publicKey,
      lib: lib,
    ),
    epochService: GroupEpochService(client.mailboxCrypto()),
    activePeers: () => GroupPeerSnapshot.read(client),
    spaceDiscoveryTransport: discovery
        ? NativeSpaceDiscoveryTransport(client.deviceNodeId)
        : null,
    sendPublicFeedRequest: messaging.sendSpacePublicFeedRequest,
    sendPublicFeedChunk: messaging.sendSpacePublicFeedChunk,
    sendContentRequest: messaging.sendGroupContentRequest,
    sendContentReceipt: messaging.sendGroupContentReceipt,
    grantContentServe: messaging.grantGroupContentServe,
    retainContentGrants: messaging.retainGroupContentGrants,
    startContentPull: (peer, id) async =>
        await messaging.downloadContent(peer, id) !=
        ContentDownloadResult.noOffer,
    startContentPullFromAny: (peers, id) async =>
        await messaging.downloadGroupContentFromAny(peers, id) !=
        ContentDownloadResult.noOffer,
    sendGroupCallFrame: messaging.sendGroupCallSignal,
    sendSpaceInvite: messaging.sendSpaceInvite,
    sendSpaceInviteDecision: messaging.sendSpaceInviteDecision,
    sendSpaceJoinRequest: messaging.sendSpaceJoinRequest,
    sendSpaceJoinDecision: messaging.sendSpaceJoinDecision,
    sendSyncResponse: (peer, id, json) => messaging.sendGroupSnapshot(
      peer,
      id.hex,
      json,
      awaitInitialSend: false,
    ),
    sendRequiredSnapshot: (peer, id, json) => messaging.sendGroupSnapshot(
      peer,
      id.hex,
      json,
      awaitInitialSend: false,
      requireEnqueue: true,
    ),
    send: (dst, gid, json) => messaging.sendGroupSnapshot(dst, gid.hex, json),
  );
  messaging.onSpaceInvite = (peer, json) async {
    await service.receiveSpaceInvite(peer, json);
  };
  messaging.onSpaceInviteDecision = (peer, json) async {
    await service.receiveSpaceInviteDecision(peer, json);
  };
  messaging.onSpacePublicFeedRequest = service.handlePublicFeedObjectRequest;
  messaging.onSpacePublicFeedChunk = service.handlePublicFeedObjectChunk;
  messaging.onSpaceJoinRequest = service.receiveSpaceJoinRequest;
  messaging.onSpaceJoinDecision = service.receiveSpaceJoinDecision;
  messaging.onGroupContentRequest = (peer, json) =>
      service.handleContentRequest(json);
  messaging.onGroupContentReceipt = service.handleContentReceipt;
  messaging.onGroupContentOffer = service.noteContentOffer;
  messaging.onGroupContentVerifiedSources =
      service.handleVerifiedContentSources;
  messaging.onGroupCallSignal = service.ingestGroupCallFrame;
  messaging.onGroupEntry = (sender, json) =>
      service.receiveGroupFrame(sender, json, fromStranger: false);
  return service;
}

CloudService standCloudService(
  GroupService group,
  MessagingService messaging,
  HiddenVolumeStorage storage,
) {
  messaging.selfIdentityHex = () async => group.selfId.hex;
  messaging.sovereignAuthority = group.sovereignAuthority;
  messaging.isOwnDevice = group.isMyDeviceOrMaster;
  messaging.myOtherDevices = group.addressableOwnDevices;
  final service = CloudService(
    storage,
    GroupCloudSyncPort(group),
    contentReceived: messaging.contentReceived
        .where((event) => event.savedToPath == null)
        .map((event) => event.contentId),
    contentProgress: messaging.contentProgress,
    contentFailed: messaging.contentDownloadFailed,
    contentCancelled: messaging.contentDownloadCancelled,
    shareStoredContent: messaging.shareStoredContent,
  );
  return service;
}

Future<bool> standHasPreference(
  GroupService group,
  String key,
  String value,
) async {
  final state = await group.deviceSyncState();
  return state[(DeviceSyncKind.settingSet, key)]?.payload['v'] == value;
}
