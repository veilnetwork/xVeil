import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/ids.dart';
import '../core/boot_session_clock.dart';
import '../core/async_tasks.dart';
import '../core/log.dart';
import '../data/storage/message_batch_store.dart';
import '../data/node/device_delegation_health.dart';
import '../data/node/embedded_node.dart';
import '../data/node/identity_config_fields.dart';
import '../data/storage/storage.dart';
import '../data/node/space_discovery_transport.dart';
import '../data/transport/bootstrap_invite.dart';
import '../data/veil_stack.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/veil_mailbox.dart';
import '../domain/chat.dart'
    show MessageDirection, MessageStatus, isAcceptableWireSeq;
import '../domain/device_sync.dart';
import '../domain/inline_custom_emoji.dart';
import '../domain/space_public_feed_transport.dart';
import 'app_controller.dart';
import 'application_clock_provider.dart';
import 'cloud_capability_service.dart' show cloudProviderSlotFor;
import 'cloud_document_providers.dart';
import 'device_delegation_health.dart';
import 'device_history_backfill.dart' show prepareDeviceMirror;
import 'device_sync_appliers.dart';
import 'group_document_refresh_cadence.dart';
import 'group_epoch_service.dart';
import 'group_crypto.dart';
import 'group_service.dart';
import 'messaging_core.dart';
import 'messaging_providers.dart';
import 'nostr_chat.dart';
import 'providers.dart';

export 'group_service.dart';

/// The group list as a stream: re-emits on every service change signal, so
/// the chats screen rebuilds like any Riverpod-backed surface.
final groupListProvider = StreamProvider<List<GroupListEntry>>((ref) async* {
  final service = ref.watch(groupServiceProvider);
  if (service == null) {
    yield const [];
    return;
  }
  final ticks = StreamController<void>();
  void onTick() {
    if (!ticks.isClosed) ticks.add(null);
  }

  // Subscribe before the initial read so a create that lands while this
  // provider starts cannot disappear between listGroups and addListener.
  service.changes.addListener(onTick);
  ref.onDispose(() {
    service.changes.removeListener(onTick);
    unawaited(ticks.close());
  });
  yield await service.listGroups();
  await for (final _ in ticks.stream) {
    yield await service.listGroups();
  }
});

/// Spaces have a separate user-facing surface from group chats.
final spaceListProvider = StreamProvider<List<GroupListEntry>>((ref) async* {
  final service = ref.watch(groupServiceProvider);
  if (service == null) {
    yield const [];
    return;
  }
  final ticks = StreamController<void>();
  void onTick() {
    if (!ticks.isClosed) ticks.add(null);
  }

  // Spaces use the same durable index protocol and need the same startup-race
  // protection, while remaining a separate list from ordinary group chats.
  service.changes.addListener(onTick);
  ref.onDispose(() {
    service.changes.removeListener(onTick);
    unawaited(ticks.close());
  });
  yield await service.listSpaces();
  await for (final _ in ticks.stream) {
    yield await service.listSpaces();
  }
});

/// Read-only public subscriptions are intentionally separate from member
/// Spaces: consumers can render them together, but no UI accidentally gains a
/// [GroupBundle] or membership action by treating them as [GroupListEntry].
final publicSpaceSubscriptionListProvider =
    StreamProvider<List<SpacePublicSubscriptionView>>((ref) async* {
      final service = ref.watch(groupServiceProvider);
      if (service == null) {
        yield const [];
        return;
      }
      final ticks = StreamController<void>();
      void onTick() {
        if (!ticks.isClosed) ticks.add(null);
      }

      service.changes.addListener(onTick);
      ref.onDispose(() {
        service.changes.removeListener(onTick);
        unawaited(ticks.close());
      });
      yield await service.publicSpaceSubscriptions();
      await for (final _ in ticks.stream) {
        yield await service.publicSpaceSubscriptions();
      }
    });

/// Builds the real signer from the GUI app's active deniable identity.
final groupSignerProvider = FutureProvider<GroupSigner?>((ref) async {
  final selfId = ref.watch(sessionWorkIdentityProvider);
  if (selfId == null) return null;
  final storage = ref.watch(storageProvider);
  if (!storage.isOpen) return null;
  final toml = await storage.loadNodeConfig();
  if (!ref.mounted ||
      ref.read(sessionWorkIdentityProvider) != selfId ||
      !identical(ref.read(storageProvider), storage)) {
    return null;
  }
  if (toml == null) return null;
  try {
    final result = EmbeddedNode.signMessage(toml, Uint8List(0));
    return NativeGroupSigner(
      identityToml: toml,
      selfId: selfId,
      selfPubKey: result.publicKey,
      publicationTime: () {
        if (!ref.mounted || ref.read(sessionWorkIdentityProvider) != selfId) {
          return (interval: null);
        }
        final stack = ref.read(realStackProvider);
        if (stack?.allowsDirectPublicationTime == false ||
            ref.read(appControllerProvider.notifier).activeIsAnonymous) {
          return null;
        }
        return (interval: stack?.embeddedNode?.publicationVerificationTime);
      },
    );
  } catch (_) {
    return null;
  }
});

/// Flutter/Riverpod host wiring around the shared pure-Dart [GroupService].
/// Says out loud what has been silent: the document this device carries does
/// not name the key this device signs with.
///
/// When those two part company, every signature the device makes fails its own
/// author binding — and the failure has no voice. The message is stored (the
/// write precedes the check), filtered out of every read, and skipped by every
/// send, so the device shows its own writing to nobody, itself included, and
/// the log says nothing at all. That silence cost a day.
///
/// Provisioning now names the key the node already runs on, so this should
/// never fire. A device restored BEFORE that landed fires it on every boot,
/// which is the point: it carries a document vouching for a key it does not
/// use, and nothing it writes will be seen until it is restored again.
///
/// A guard, not a repair. Rewriting the document here would need the master
/// and would republish an identity from a boot path — too much authority for
/// a diagnostic to take on its own.
Future<void> _warnIfDocumentDisownsThisDevice(
  Storage storage,
  NodeId identity,
  Uint8List? document,
) async {
  if (document == null || document.isEmpty) return;
  try {
    final toml = await storage.loadNodeConfig();
    final fields = toml == null ? null : identityConfigFields(toml);
    if (fields == null) return;
    try {
      EmbeddedNode.localDelegationCalendarWindow(
        document: document,
        nodeId: identity.bytes,
        publicKey: fields.publicKey,
        historicalAuthorship: true,
      );
      return;
    } on OwnDeviceRevocationDocumentUnavailable {
      // The signed document could not establish this device's membership.
    }
    devLog(
      () =>
          'xVeil[identity]: this device signs with '
          '${NodeId(fields.publicKey).short} but its document cannot verify '
          'that key. '
          'Restore this device again.',
    );
  } on Object catch (e) {
    // A locked container, a missing dylib in a test, a document from another
    // identity: none of them are the condition this watches for, and a guard
    // that can fail the boot is worse than the defect it reports.
    devLog(() => 'xVeil[identity]: could not check the running key: $e');
  }
}

/// How often my own devices are asked what they hold that I do not.
const kOwnDevicePullInterval = Duration(minutes: 15);

@visibleForTesting
final causalDeviceGroupsStandProvider = Provider<bool>((ref) => false);

final groupServiceProvider = Provider<GroupService?>((ref) {
  final selfId = ref.watch(sessionWorkIdentityProvider);
  if (selfId == null) return null;
  final storage = ref.watch(storageProvider);
  if (!storage.isOpen) return null;
  // Keep document ingress wired for this unlocked identity even before the
  // document UI exists; pending invites must survive until explicit adopt.
  final replication = ref.watch(cloudDocumentReplicationServiceProvider);
  final signerState = ref.watch(groupSignerProvider);
  // AsyncValue retains its previous value while a replacement loads. That
  // value belongs to the previous identity/storage owner until proven current.
  if (signerState.isLoading || signerState.hasError) return null;
  final signer = signerState.value;
  if (signer == null || signer.selfId != selfId) return null;
  final messaging = ref.read(messagingServiceProvider);
  final wallClock = ref.watch(applicationWallClockProvider) ?? DateTime.now;
  final tasks = AsyncTasks();
  final transport = ref.watch(veilTransportProvider);
  final epochCrypto = transport is VeilFlutterTransport
      ? transport.mailboxCrypto()
      : LoopbackMailboxCrypto(senderForOpen: signer.selfId);
  final service = GroupService(
    storage,
    signer,
    now: wallClock,
    debugCausalDeviceGroups:
        kDebugMode && ref.watch(causalDeviceGroupsStandProvider),
    notificationBootClock: discoverBootSessionClock,
    delegationCalendarGuard: ref.read(delegationCalendarGuardProvider),
    ownDelegationPublicationTime: () =>
        ref.mounted ? ref.read(delegationPublicationTimeProvider) : null,
    deviceAdoptionVerifiedTime: () {
      if (!ref.mounted ||
          ref.read(sessionWorkIdentityProvider) != selfId ||
          ref.read(delegationPublicationTimeProvider) == null) {
        return null;
      }
      return ref
          .read(realStackProvider)
          ?.embeddedNode
          ?.publicationVerificationTime;
    },
    epochService: GroupEpochService(epochCrypto),
    groupCallDeviceProofAllowed: messaging.deviceProofAllowed,
    ourCertVersion: 1,
    // sendGroupSnapshot fragments this bounded merge into ordinary durable
    // chunks; the receiver need not reload its journal for every few rows.
    deviceSyncBatchBytes: GroupService.chunkedDeviceSyncBatchBytes,

    send: (peer, groupId, json) =>
        messaging.sendGroupSnapshot(peer, groupId.hex, json),
    sendSyncResponse: (peer, groupId, json) => messaging.sendGroupSnapshot(
      peer,
      groupId.hex,
      json,
      awaitInitialSend: false,
    ),
    sendRequiredSnapshot: (peer, groupId, json) => messaging.sendGroupSnapshot(
      peer,
      groupId.hex,
      json,
      awaitInitialSend: false,
      requireEnqueue: true,
    ),
    sendSpaceInvite: messaging.sendSpaceInvite,
    sendSpaceInviteDecision: messaging.sendSpaceInviteDecision,
    sendSpaceJoinRequest: messaging.sendSpaceJoinRequest,
    sendSpaceJoinDecision: messaging.sendSpaceJoinDecision,
    sendSpaceModerationAppeal: messaging.sendSpaceModerationAppeal,
    sendSpaceModerationAppealDecision:
        messaging.sendSpaceModerationAppealDecision,
    sendSpaceAbuseReport: messaging.sendSpaceAbuseReport,
    sendSpaceAbuseReportDecision: messaging.sendSpaceAbuseReportDecision,
    sendSpaceRecommendation: messaging.sendSpaceRecommendation,
    revokeSpaceRecommendation: messaging.revokeSpaceRecommendation,
    sendContentRequest: (holder, json) =>
        messaging.sendGroupContentRequest(holder, json),
    sendContentReceipt: (holder, json) =>
        messaging.sendGroupContentReceipt(holder, json),
    sendPublicFeedRequest: messaging.sendSpacePublicFeedRequest,
    sendPublicFeedChunk: messaging.sendSpacePublicFeedChunk,
    sendPublicMediaGrantRequest: messaging.sendSpacePublicMediaGrantRequest,
    sendGroupCallFrame: messaging.sendGroupCallSignal,
    grantContentServe: messaging.grantGroupContentServe,
    retainContentGrants: messaging.retainGroupContentGrants,
    grantPublicContentServe: (peer, contentId) =>
        messaging.grantGroupContentServe(
          peer,
          contentId,
          ttl: kSpacePublicMediaGrantRequestWindow,
        ),
    startContentPull: (holder, contentId) async =>
        await messaging.downloadContent(holder, contentId) !=
        ContentDownloadResult.noOffer,
    startContentPullFromAny: (holders, contentId) async =>
        await messaging.downloadGroupContentFromAny(holders, contentId) !=
        ContentDownloadResult.noOffer,
    startPublicContentPullFromAny: (holders, contentId) async {
      await messaging.downloadPublicSpaceContentFromAny(holders, contentId);
    },
    groupFallbackPeers: () {
      if (!ref.mounted || !ref.exists(nostrChatsProvider)) return const {};
      final chats = ref.read(nostrChatsProvider);
      return chats != null && chats.me == selfId
          ? chats.groupFallbackPeers
          : const {};
    },
    activePeers: () async => {
      for (final peer in await transport.peers())
        if (peer.isActive) peer.nodeId,
    },
    // The FFI registry is keyed by the running device, while the signer names
    // the logical identity (different after sovereign provisioning/linking).
    // Never fall back to another identity's most recently started node.
    spaceDiscoveryTransport: transport is VeilFlutterTransport
        ? NativeSpaceDiscoveryTransport(transport.deviceNodeId)
        : null,
  );
  // Member content hosting: give every device of this identity its own
  // provider slot. The host seed and alias come from documentId + epochKey, so
  // they are identical on all of them and the slot is the only thing keeping
  // two sovereign devices from registering as the same provider. The device
  // list only exists here, and the replication service cannot read it back
  // (it is built BEFORE this provider, which watches it), so install it now.
  replication?.learnEditorDocument = service.learnEditorDocument;
  replication?.memberProviderSlot = () async =>
      cloudProviderSlotFor(service.selfId, await service.deviceMembers());
  service.startSpaceLifecycleMaintenance();
  service.startScheduledSpacePostMaintenance();
  service.startPublicSpaceDiscoveryMaintenance();

  messaging.onGroupEntry = (peer, bundleJson) => tasks.runRequired(
    () => service.receiveGroupFrame(peer, bundleJson),
  );
  messaging.onSpaceInvite = (peer, inviteJson) => tasks.runRequired(() async {
    await service.receiveSpaceInvite(peer, inviteJson);
  });
  messaging.onSpaceInviteDecision = (peer, decisionJson) =>
      tasks.runRequired(() async {
        await service.receiveSpaceInviteDecision(peer, decisionJson);
      });
  messaging.onSpaceJoinRequest = (a, b) =>
      tasks.runRequired(() => service.receiveSpaceJoinRequest(a, b));
  messaging.onSpaceJoinDecision = (a, b) =>
      tasks.runRequired(() => service.receiveSpaceJoinDecision(a, b));
  messaging.onSpaceModerationAppeal = (a, b) =>
      tasks.runRequired(() => service.receiveSpaceModerationAppeal(a, b));
  messaging.onSpaceModerationAppealDecision = (a, b) => tasks.runRequired(
    () => service.receiveSpaceModerationAppealDecision(a, b),
  );
  messaging.onSpaceAbuseReport = (a, b) =>
      tasks.runRequired(() => service.receiveSpaceAbuseReport(a, b));
  messaging.onSpaceAbuseReportDecision = (a, b) =>
      tasks.runRequired(() => service.receiveSpaceAbuseReportDecision(a, b));
  messaging.onSpaceRecommendation = service.acceptsSpaceRecommendationCard;
  messaging.onGroupContentRequest = (peer, requestJson) {
    tasks.start(() => service.handleContentRequest(requestJson));
  };
  messaging.onGroupContentReceipt = (peer, receiptJson) {
    tasks.start(() => service.handleContentReceipt(peer, receiptJson));
  };
  messaging.onSpacePublicFeedRequest = (a, b) =>
      tasks.runRequired(() => service.handlePublicFeedObjectRequest(a, b));
  messaging.onSpacePublicFeedChunk = service.handlePublicFeedObjectChunk;
  messaging.onSpacePublicMediaGrantRequest = (a, b) =>
      tasks.runRequired(() => service.handlePublicMediaGrantRequest(a, b));
  messaging.onGroupContentOffer = service.noteContentOffer;
  messaging.onGroupContentVerifiedSources = (a, b) =>
      tasks.runRequired(() => service.handleVerifiedContentSources(a, b));
  messaging.onGroupCallSignal = (a, b) =>
      tasks.runRequired(() => service.ingestGroupCallFrame(a, b));
  messaging.onGroupEntryFromStranger = (peer, bundleJson) => tasks.runRequired(
    () => service.receiveGroupFrame(peer, bundleJson, fromStranger: true),
  );
  messaging.allowStrangerGroupSync = service.allowStrangerGroupSync;
  messaging.allowStrangerGroupReassembly = service.allowStrangerGroupReassembly;
  // isMyDeviceOrMaster: a LINKED device's master is not a member of the device
  // group — it is the owner — so `isMyDevice` says no about it, and every lane
  // this answer opens (content serving, ack dedup, call signals, endpoint
  // shares) closed against the one party there is nothing to protect from.
  messaging.isOwnDevice = service.isMyDeviceOrMaster;
  messaging.isSovereignAuthority = (peer) async {
    final hex = await service.deviceGroupIdHex();
    if (hex == null) return false;
    final bundle = await service.load(NodeId.fromHex(hex));
    return bundle?.manifest.isSovereignDevice == true &&
        bundle!.manifest.owner == peer;
  };
  // A local revoke must replace the verifier's held document before another
  // device can project new rows using an old delegation. Otherwise a rejected
  // message can be laundered through this device's valid signature on replay.
  late Future<void> Function() reloadOwnDocumentAfterRevoke;
  service.onMemberRevoked = (device) async {
    await reloadOwnDocumentAfterRevoke();
    await messaging.dropPendingFramesFor(device);
  };
  // The name a PEER knows this identity by. The messaging layer's own
  // `_selfHex()` is the DEVICE it runs on, and for a sovereign identity with
  // more than one device those are different strings — which is why a peer's
  // acknowledgement of our stream, keyed by the identity, was never found.
  messaging.selfIdentityHex = () async => service.selfId.hex;
  messaging.myOtherDevices = service.addressableOwnDevices;
  // The node may have connected before this was known: say it now as well.
  tasks.start(() => messaging.announcePresence());
  messaging.groupBindingsOwner = service;
  messaging.onDisappearingSweep = () => tasks.runRequired(() async {
    final hex = await service.deviceGroupIdHex();
    if (hex != null) await service.compactStateLogs(NodeId.fromHex(hex));
  });
  messaging.deviceSnapshotExpiryGroup = () =>
      tasks.runRequired(service.deviceGroupIdHex);
  messaging.onDeviceSnapshotExpiry = (groupId, snapshot) => tasks.runRequired(
    () => service.filterExpiredDeviceSnapshot(groupId, snapshot),
  );
  // THE PULL on a clock (owner's push/pull scheme, 2026-09-23): whatever a
  // push lost between my own devices is asked for again, at most this long
  // after it went missing. Boot runs the full sync above; a session coming up
  // and a resume run the same pull between ticks.
  final ownDevicePull = Timer.periodic(
    kOwnDevicePullInterval,
    (_) => tasks.start(service.pullFromMyDevices),
  );
  ref.onDispose(ownDevicePull.cancel);

  // Multi-device mirror emit: bytes remain lazy content references.
  //
  // The event is built by [deviceMirrorOf], which is also what a history
  // replay posts and what the archive walk writes. One builder on purpose: the
  // receiving side cannot tell the three apart and must not have to, and a
  // field added to one copy of this payload and not the others is how a mirror
  // comes to carry less than the message it mirrors (the archive's copy was
  // already dropping inline custom emoji that way).
  messaging.onMessageStored = (peer, message) => tasks.runRequired(() async {
    if (peer == service.selfId || await service.isMyDevice(peer)) return;
    if (await service.deviceGroupIdHex() == null) return;
    final hasFile = (message.fileContentId ?? message.fileId) != null;
    if (!hasFile && message.body.isEmpty) return;
    final mirror = await prepareDeviceMirror(
      peer.hex,
      message,
      storage: service.storage,
      registerContent: messaging.registerGroupContent,
    );
    // postDeviceEvent completes after its local durable batch save; network
    // broadcast is independent. Sending must not outrun this recovery record.
    if (!await service.postDeviceEvent(
      mirror.event,
      attachment: mirror.attachment,
    )) {
      throw StateError('Could not persist the own-device message mirror');
    }
  });

  // The same message, one tick later. Tiny by design: the mirror already
  // carried the message, this carries only how far it has got, and it is keyed
  // by the message id so the fold keeps one row per message however many ticks
  // it collects.
  messaging.onMessageStatusChanged = (peer, msgId, status) {
    if (peer == service.selfId) return;
    tasks.start(() async {
      if (await service.isMyDevice(peer)) return;
      await service.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.msgStatus,
          key: msgId,
          // A REAL event time, unlike the mirror's, which is the message's own
          // time and decides where the chat puts it.
          tsMs: wallClock().millisecondsSinceEpoch,
          payload: {'peer': peer.hex, 'st': status.name},
        ),
      );
    });
  };

  // The message taken back. Tiny, and keyed by the message id so a second
  // erase of the same id is the same row rather than another one.
  messaging.onMessageDeleted = (peer, msgId) => tasks.runRequired(() async {
    if (peer == service.selfId) return;
    if (await service.isMyDevice(peer)) return;
    if (await service.deviceGroupIdHex() == null) return;
    if (!await service.postDeviceEvent(
      DeviceSyncEvent(
        kind: DeviceSyncKind.msgGone,
        key: msgId,
        // The DELETION's time, not the message's: the erase is the event.
        tsMs: wallClock().millisecondsSinceEpoch,
        payload: {'peer': peer.hex},
      ),
    )) {
      throw StateError('Could not persist the own-device message deletion');
    }
  });

  // The same message, different words. Keyed by the message so the fold holds
  // the latest text rather than one row per change of mind.
  messaging.onMessageEdited = (peer, msgId, body, customEmoji) {
    if (peer == service.selfId) return Future<void>.value();
    return tasks.runRequired(() async {
      if (await service.isMyDevice(peer)) return;
      if (await service.deviceGroupIdHex() == null) return;
      // Read the current winning value with its own revision. A delayed
      // callback must not attach a later revision to the earlier argument's
      // text, or publish a losing concurrent edit as the current state.
      for (var attempt = 0; attempt < 3; attempt++) {
        final before = (await service.storage.editSeqs(peer.hex))[msgId];
        final current = await service.storage.loadMessageById(peer.hex, msgId);
        final after = (await service.storage.editSeqs(peer.hex))[msgId];
        if (before != after) continue;
        if (current == null || after == null) return;
        if (current.reflectedEdit) return;
        if (!await service.postDeviceEvent(
          DeviceSyncEvent(
            kind: DeviceSyncKind.msgEdit,
            key: msgId,
            tsMs: wallClock().millisecondsSinceEpoch,
            payload: {
              'peer': peer.hex,
              'body': current.body,
              if (current.customEmoji.isNotEmpty)
                'ce': encodeInlineCustomEmoji(current.customEmoji),
              'sq': after,
            },
          ),
        )) {
          throw StateError('Could not persist the current message edit');
        }
        return;
      }
      throw StateError('Message edit changed during publication');
    });
  };

  // A GROUP clear request the person has to answer joins the same list as the
  // 1:1 ones, and the "yes" from that list comes back here — the messages it
  // is about live in this service, not in the conversation store.
  service.rememberClearRequest = messaging.rememberClearRequest;
  messaging.onGroupClearAccepted = service.applyPendingGroupClear;

  messaging.publishObservedMessageDeletions = (peer, ids) => tasks.runRequired(
    () async {
      if (peer == service.selfId || await service.isMyDevice(peer)) return;
      if (await service.deviceGroupIdHex() == null) return;
      if (!await service.postDeviceEvent(
        messageDeletionBatch(peer.hex, ids, wallClock().millisecondsSinceEpoch),
      )) {
        throw StateError('Could not persist the conversation erasures');
      }
    },
  );

  // Multi-device mirror apply: idempotent, content bytes remain opt-in.
  //
  // One handler for both arrivals — the live stream, and the folded state
  // replayed once at wiring. The same live-only gap the sync bridge had: a
  // mirror that lands in a snapshot chunk or a mailbox drain while this
  // listener is not attached folds into device-sync state, shows up in every
  // probe, and is never applied. Measured on the three-instance stand: C's
  // second message reached the master, the mirror event reached the sibling's
  // fold, and the sibling's conversation stayed one message short for good.
  // Returns the write rather than dropping it: the live stream still ignores
  // the future (nobody is waiting there), while an offline import awaits it,
  // so "merged" is said after the messages are actually stored.
  Future<void> applyMirrorEvent(
    DeviceSyncEvent event, {
    String? attachmentThumb,
    PreparedMessageAppender? appendPrepared,
    PreparedOrderingAdopter? adoptPrepared,
  }) => tasks.run(() async {
    if (event.kind != DeviceSyncKind.msgMirror) return;
    final peerHex = event.payload['peer'];
    final body = event.payload['body'];
    final direction = event.payload['dir'] == 'outgoing'
        ? MessageDirection.outgoing
        : MessageDirection.incoming;
    final rawStatus = event.payload['st'];
    MessageStatus? initialStatus;
    if (rawStatus != null) {
      initialStatus = switch (rawStatus) {
        'delivered' => MessageStatus.delivered,
        'failed' => MessageStatus.failed,
        _ => null,
      };
      if (initialStatus == null || direction != MessageDirection.outgoing) {
        return;
      }
    }
    if (peerHex is! String ||
        body is! String ||
        peerHex == service.selfId.hex ||
        (event.payload['er'] != null && event.payload['er'] is! bool)) {
      return;
    }
    final contentId = event.payload['cid'];
    final fileName = event.payload['fname'];
    final fileSize = event.payload['fsize'];
    final customEmoji = parseInlineCustomEmoji(body, event.payload['ce']);
    final author = event.payload['au'];
    final seq = event.payload['sq'];
    final replyTo = event.payload['r'];
    final forwardedFrom = event.payload['fw'];
    await messaging.applyMirroredMessage(
      appendPrepared: appendPrepared,
      adoptPrepared: adoptPrepared,
      author: author is String && author.isNotEmpty ? author : null,
      seq: seq is int && isAcceptableWireSeq(seq) ? seq : null,
      positionVerified: event.payload['pv'] is bool
          ? event.payload['pv'] as bool
          : null,
      readSequencePortable: event.payload['rs'] == true,
      reflectedEdit: event.payload['er'] == true,
      replyToId: replyTo is String ? replyTo : null,
      forwardedFrom: forwardedFrom is String ? forwardedFrom : null,
      peer: NodeId.fromHex(peerHex),
      msgId: event.key,
      direction: direction,
      status: initialStatus,
      body: body,
      tsMs: event.tsMs,
      fileContentId: contentId is String && contentId.isNotEmpty
          ? contentId
          : null,
      fileName: fileName is String ? fileName : null,
      fileSize: fileSize is int ? fileSize : null,
      thumb: attachmentThumb != null && attachmentThumb != 'AA=='
          ? attachmentThumb
          : null,
      customEmoji: customEmoji,
    );
  });

  // The bounded journal is a fast lane, not the history source. A reconnect
  // may need originals already compacted out of it. These authenticated pages
  // use exactly the live mirror codec/applier, and never re-append old history
  // to the device log or call the ordinary local publication hooks.
  messaging.ownHistoryEncode = (peer, message) => tasks.runRequired(() async {
    final mirror = await prepareDeviceMirror(
      peer.hex,
      message,
      storage: service.storage,
      registerContent: messaging.registerGroupContent,
    );
    return mirror.event;
  });
  messaging.ownHistoryApply = (event) => tasks.runRequired(() async {
    await applyMirrorEvent(event);
    if (tasks.isClosed) throw StateError('Device history session closed');
  });
  messaging.ownHistoryApplyPrepared = (event, writes) =>
      tasks.runRequired(() async {
        await applyMirrorEvent(
          event,
          appendPrepared: writes.append,
          adoptPrepared: writes.adoptOrdering,
        );
        if (tasks.isClosed) throw StateError('Device history session closed');
      });

  /// One tick later on the message the mirror already delivered.
  ///
  /// Idempotent by construction: it writes a status onto a message id, and
  /// writing the same one twice changes nothing. A message that has not
  /// arrived yet is simply not there to update — the mirror carrying it and
  /// this event travel the same log, so the next fold replay applies it once
  /// the message exists.
  Future<void> applyStatusEvent(DeviceSyncEvent event) => tasks.run(() async {
    final status = deviceMessageStatus(event);
    if (status == null) return;
    await messaging.applyMirroredMessageStatus(
      peer: NodeId.fromHex(status.peer),
      msgId: event.key,
      status: status.status,
    );
  });

  /// A sibling erased this message, so erase it here.
  ///
  /// A deletion is durable even when its post has never reached this device.
  /// Replaying an already known tombstone changes nothing.
  Future<void> applyGoneEvent(DeviceSyncEvent event) => tasks.run(() async {
    final batch = deviceMessageDeletionBatch(event);
    if (batch != null) {
      if (batch.peer != service.selfId.hex) {
        await messaging.applyObservedMessageDeletions(
          NodeId.fromHex(batch.peer),
          batch.ids,
        );
      }
      return;
    }
    final peerHex = deviceMessageDeletionPeer(event);
    if (peerHex == null || peerHex == service.selfId.hex) return;
    await messaging.applyMirroredDelete(
      peer: NodeId.fromHex(peerHex),
      msgId: event.key,
    );
  });

  ref.onDispose(
    ref.read(deviceSyncAppliersProvider).register(applyStatusEvent),
  );

  /// A sibling emptied this conversation, so empty it here.
  ///
  /// The payload is refused rather than guessed at when a field is missing or
  /// of the wrong shape: the guess would be "clear everything", and a clear is
  /// not reversible.
  Future<void> applyClearEvent(DeviceSyncEvent event) => tasks.run(() async {
    if (event.kind != DeviceSyncKind.convClear) return;
    final author = event.payload['au'];
    final seq = event.payload['sq'];
    final rawWm = event.payload['wm'];
    if (author is! String ||
        author.isEmpty ||
        seq is! int ||
        rawWm is! Map ||
        event.key.isEmpty ||
        event.key == service.selfId.hex) {
      return;
    }
    final watermark = <String, int>{};
    rawWm.forEach((k, v) {
      if (k is String && v is int) watermark[k] = v;
    });
    await messaging.applyMirroredClear(
      peer: NodeId.fromHex(event.key),
      author: author,
      seq: seq,
      watermark: watermark,
      atMs: event.tsMs,
    );
  });

  /// A sibling replaced this message's text, so replace it here.
  Future<void> applyEditEvent(DeviceSyncEvent event) => tasks.run(() async {
    final edit = deviceMessageEdit(event);
    if (edit == null || edit.peer == service.selfId.hex) return;
    await messaging.applyMirroredEdit(
      peer: NodeId.fromHex(edit.peer),
      msgId: event.key,
      seq: edit.revision,
      body: edit.body,
      customEmoji: parseInlineCustomEmoji(edit.body, event.payload['ce']),
    );
  });

  ref.onDispose(ref.read(deviceSyncAppliersProvider).register(applyGoneEvent));
  ref.onDispose(ref.read(deviceSyncAppliersProvider).register(applyEditEvent));
  ref.onDispose(ref.read(deviceSyncAppliersProvider).register(applyClearEvent));

  // Reachable by an offline import too: a mirror out of an archive is the same
  // event a sibling would have sent, and `applyMirroredMessage` is keyed by
  // message id, so importing the same archive twice adds nothing the second
  // time.
  ref.onDispose(
    ref.read(deviceSyncAppliersProvider).register(applyMirrorEvent),
  );

  Future<void> replayDeviceMessages() async {
    final folded = await service.deviceSyncState();
    bool erased(DeviceSyncEvent event) {
      final gone = folded[(DeviceSyncKind.msgGone, event.key)];
      if (gone == null) return false;
      final peer = event.payload['peer'];
      if (peer is! String) return false;
      final normalized = peer.toLowerCase();
      return normalized != service.selfId.hex &&
          normalized == deviceMessageDeletionPeer(gone);
    }

    // Install durable erasures before replay can write any old message body.
    for (final event in folded.values) {
      await applyGoneEvent(event);
    }
    for (final event in folded.values) {
      if (event.kind == DeviceSyncKind.msgMirror && !erased(event)) {
        await applyMirrorEvent(event);
      }
    }
    // AFTER the mirrors, not interleaved: a status is written onto a message
    // id, and on a device catching up the message itself arrives in this same
    // replay. Applying statuses first would drop every one whose message had
    // not been stored yet.
    for (final event in folded.values) {
      if (event.kind == DeviceSyncKind.msgStatus && !erased(event)) {
        await applyStatusEvent(event);
      }
    }
    // Apply edits after their message rows exist. Clear watermarks below also
    // need replay because a cold device can miss the live stream entirely.
    for (final event in folded.values) {
      if (event.kind == DeviceSyncKind.msgEdit && !erased(event)) {
        await applyEditEvent(event);
      }
    }
    for (final event in folded.values) {
      await applyClearEvent(event);
    }
  }

  Timer? replayRetry;
  void retryDeviceMessages(Object error) {
    if (tasks.isClosed || replayRetry != null) return;
    devLog(() => 'xVeil[devices]: retrying journal projection: $error');
    // The verified journal owns retries. Do not retain parsed clear batches
    // or other payloads in a second queue while storage is unavailable.
    replayRetry = Timer(const Duration(seconds: 5), () {
      replayRetry = null;
      unawaited(
        tasks.run(replayDeviceMessages).catchError(retryDeviceMessages),
      );
    });
  }

  final deviceMirror = service.deviceIncoming.listen((message) {
    final event = DeviceSyncEvent.fromBody(message.body);
    if (event == null) return;
    unawaited(
      applyMirrorEvent(event, attachmentThumb: message.attachment?.dataB64),
    );
    unawaited(applyStatusEvent(event));
    unawaited(applyGoneEvent(event).catchError(retryDeviceMessages));
    unawaited(applyEditEvent(event));
    unawaited(applyClearEvent(event));
  });
  unawaited(tasks.run(replayDeviceMessages).catchError(retryDeviceMessages));
  final closeBindings = messaging.registerShutdownTask(() async {
    _detachGroupBindings(messaging, service);
    replayRetry?.cancel();
    ownDevicePull.cancel();
    service.beginShutdown();
    final pending = tasks.close();
    try {
      await Future.wait([pending, deviceMirror.cancel()]);
    } finally {
      await service.dispose();
    }
  });
  ref.onDispose(() {
    // Detach before disposing, and only what is still ours.
    //
    // In all-online the messaging service belongs to one identity and lives for
    // the whole session; THIS provider is rebuilt for the active identity and
    // disposed on every switch. Its callbacks used to stay attached, so the
    // next frame arriving on the old identity's pipeline was handed to a
    // disposed group service: it could still write storage and then throw on a
    // closed controller, with durable frames already acknowledged and
    // deduplicated by then.
    //
    // Guarded by the owner token because dispose order is not something to bet
    // on: if a newer build has already installed its own callbacks on this same
    // service, clearing them here would break the identity that just became
    // active. `_detachGroupBindings` is a no-op in that case.
    unawaited(closeBindings());
  });
  // THIS DEVICE's own transport key, from the NODE CONFIG — the copy that is
  // rewritten when a deniably-booted node is promoted to its real identity.
  // The transport's cached id is the stub's on a promoted node, and a device
  // group that believes it is the stub excludes nobody: measured as a restored
  // device sending every snapshot to itself.
  //
  // Assigned rather than constructed because reading it is asynchronous and
  // this provider is not. Until it lands a device group sends nothing, which is
  // the safe half of the trade — see `snapshotRecipients`.
  // OUR OWN DOCUMENT, so a signature made by THIS DEVICE's subkey verifies.
  //
  // Verification binds a key to an author by hash, which is right when someone
  // signs with their own key and wrong for an identity with several devices —
  // the author is the identity, the key is the device's. Without the document a
  // restored device fails to verify its OWN messages, and they end up stored,
  // invisible and unsent at once.
  //
  // Held as a cached value because the lookup is synchronous and reading the
  // container is not. Linking also refreshes this cache explicitly BEFORE the
  // first snapshot: a held pre-link document otherwise refused the sibling's
  // first signed delta, whose transport frame had already been acknowledged.
  //
  // Only OUR identity is answered here. A peer's document travels with its
  // snapshot and is a separate wiring; until it exists their device subkeys
  // verify exactly as they did before, which is to say not at all — the safe
  // direction, since the alternative would be accepting what we cannot justify.
  Uint8List? ownDocument;
  final ownIdentity = signer.selfId;
  // The identity the held document actually BELONGS to — its node_id. On the
  // master these coincide with selfId; on a linked device they do not:
  // selfId is the device's transport id, while every family-authored row
  // names the IDENTITY. The eighteenth face of the device/identity class,
  // measured live 2026-08-17: a linked device held the four-key document,
  // the sibling's rows arrived, and the lookup answered null for their
  // author because it only knew this device's own id — every family-signed
  // row "signature verify failed" on a device that carried the very
  // document proving them.
  NodeId? documentIdentity;
  final documentRefresh = GroupDocumentRefreshCadence();
  Future<void> documentReadTail = Future<void>.value();
  Future<void> readOwnDocument() {
    documentRefresh.readStarted();
    // An explicit post-link refresh must wait for older reads, and an older
    // read must never finish later and restore the pre-link authorization.
    final read = documentReadTail.then((_) async {
      try {
        final doc = await RealVeilStack.storedSovereignDocument(
          service.storage,
        );
        if (tasks.isClosed || service.isDisposed) return;
        if (doc != null) {
          ownDocument = doc;
          try {
            documentIdentity = NodeId(EmbeddedNode.identityDocumentNodeId(doc));
          } catch (_) {
            documentIdentity = null; // an undecodable doc answers as before
          }
          tasks.start(
            () => _warnIfDocumentDisownsThisDevice(
              service.storage,
              ownIdentity,
              doc,
            ),
          );
        }
      } catch (_) {
        // A locked container is not an error worth surfacing: the lookup
        // keeps its prior answer until the next canonical read succeeds.
      }
    });
    documentReadTail = read;
    return read;
  }

  reloadOwnDocumentAfterRevoke = readOwnDocument;
  service.refreshOwnIdentityDocument = () => tasks.runRequired(readOwnDocument);
  final ownDocumentReady = tasks.run(readOwnDocument);
  final peerDocumentsReady = tasks.run(service.loadPeerDocuments);
  final unregisterDocumentLookup = registerIdentityDocumentLookup((identity) {
    if (identity != ownIdentity && identity != documentIdentity) {
      // ANOTHER identity: the document a group snapshot carried for it, if
      // any. Without this the lookup answered only for ourselves, and every
      // member whose device key is not their identity key was unverifiable
      // to everyone else — measured as an invited member left holding a bare
      // manifest while the owner's rows were refused one by one.
      final peer = service.peerDocument(identity);
      if (peer != null) return peer;
      // Not read yet — on a cold start the first read runs while the
      // container is still locked. Ask again; the next row will find it.
      if (!service.peerDocumentsLoaded) {
        tasks.start(() => service.loadPeerDocuments());
      }
      // documentIdentity == null means UNRESOLVED, not foreign: a document
      // adopted mid-session (the production linking path) sets it only via
      // readOwnDocument, and the re-read below used to be unreachable from
      // here — this early return fired first, so asks for the identity the
      // new document actually names kept answering null until restart.
      // Measured live 2026-08-17: a freshly linked phone held the document,
      // authorize said true, and every sibling row still failed — for one
      // whole boot. Schedule the same throttled read and let the NEXT ask
      // find the resolved identity.
      if (documentIdentity == null && documentRefresh.due(unresolved: true)) {
        tasks.start(() => readOwnDocument());
      }
      return null;
    }
    // A ONE-SHOT read here was the thirteenth face of the device/identity
    // class: a document merged MID-SESSION (device adoption) stayed
    // invisible to this closure until restart, so every row signed by the
    // new sibling's subkey failed validation and was dropped — and the
    // content-keyed frame that carried them had already been acked, so the
    // re-send was deduped away for good. Measured: a freshly linked phone
    // stuck at 15/22, missing exactly the sibling-signed rows. A miss now
    // schedules a fresh read (throttled), so the NEXT row of the same
    // delivery — and every re-drive — validates against the merged truth.
    if (documentRefresh.due(unresolved: ownDocument == null)) {
      // The second arm covers a HELD document going stale the same way: a
      // device linked later must become verifiable without a restart.
      tasks.start(() => readOwnDocument());
    }
    return ownDocument;
  });
  ref.onDispose(unregisterDocumentLookup);

  // Given as a READER, not a value. The eager version ran before the store was
  // unlocked, threw "storage is locked", and left the id null for the rest of
  // the session — invisible on the master-key device, and on a restored one the
  // reason its own posts went nowhere.
  service.myDeviceReader = () async {
    final toml = await service.storage.loadNodeConfig();
    final fields = toml == null ? null : identityConfigFields(toml);
    if (fields == null) return null;
    return BootstrapInvite(
      publicKey: fields.publicKey,
      nonce: fields.nonce,
      algo: fields.algo,
    ).nodeId;
  };
  // Boot sync must run after both document reads AND after the synchronous
  // verifier lookup above is installed. A linked device otherwise describes
  // its stored, device-signed history as empty and asks its siblings to send
  // the entire group again at every restart.
  tasks.start(() async {
    await ownDocumentReady;
    await peerDocumentsReady;
    if (!tasks.isClosed && !service.isDisposed) {
      messaging.onOwnDeviceHistoryReady(service);
      await service.nudgeGroupSyncAll();
    }
  });
  return service;
});

/// Clear the group-layer callbacks [service] installed on [messaging].
///
/// A no-op unless [service] is still the owner: a newer build may already have
/// rebound this same messaging service to its own group service, and clearing
/// those would silence the identity that just became active.
///
/// Every `messaging.<callback> =` in [groupServiceProvider] has its counterpart
/// here, and `group_bindings_detached_test` fails if one grows without the
/// other — a binding that outlives its service is invisible until a frame
/// arrives for it.
void _detachGroupBindings(MessagingService messaging, GroupService service) {
  if (!identical(messaging.groupBindingsOwner, service)) return;
  messaging.groupBindingsOwner = null;
  messaging.onDisappearingSweep = null;
  messaging.onDeviceSnapshotExpiry = null;
  messaging.deviceSnapshotExpiryGroup = null;
  messaging.onGroupEntry = null;
  messaging.onSpaceInvite = null;
  messaging.onSpaceInviteDecision = null;
  messaging.onSpaceJoinRequest = null;
  messaging.onSpaceJoinDecision = null;
  messaging.onSpaceModerationAppeal = null;
  messaging.onSpaceModerationAppealDecision = null;
  messaging.onSpaceAbuseReport = null;
  messaging.onSpaceAbuseReportDecision = null;
  messaging.onSpaceRecommendation = null;
  messaging.onGroupContentRequest = null;
  messaging.onGroupContentReceipt = null;
  messaging.onSpacePublicFeedRequest = null;
  messaging.onSpacePublicFeedChunk = null;
  messaging.onSpacePublicMediaGrantRequest = null;
  messaging.onGroupContentOffer = null;
  messaging.onGroupContentVerifiedSources = null;
  messaging.onGroupCallSignal = null;
  messaging.onGroupEntryFromStranger = null;
  messaging.allowStrangerGroupSync = null;
  messaging.allowStrangerGroupReassembly = null;
  messaging.isOwnDevice = null;
  messaging.isSovereignAuthority = null;
  messaging.onMessageStored = null;
  messaging.ownHistoryEncode = null;
  messaging.ownHistoryApply = null;
  messaging.ownHistoryApplyPrepared = null;
  messaging.onMessageStatusChanged = null;
  messaging.onMessageDeleted = null;
  messaging.onMessageEdited = null;
  messaging.publishObservedMessageDeletions = null;
  messaging.selfIdentityHex = null;
  messaging.myOtherDevices = null;
  messaging.onGroupClearAccepted = null;
}
