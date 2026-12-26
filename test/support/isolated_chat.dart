import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage_acl_approval.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/media_object.dart';
import 'package:xveil/domain/space_channel.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';

import 'stand_services.dart';

Future<Directory> standProfileRoot({String prefix = 'ng-profile'}) async {
  if (!Platform.isWindows) {
    return Directory.systemTemp.createTemp('xv-ng-profile-');
  }
  Future<String> claim() => claimRuntimeDirUnder(
    Directory.systemTemp.path,
    uniqueSuffix: '$prefix-$pid',
    windowsRequireUnredirectedBase: true,
    windowsOfferAccessReview: true,
  );
  try {
    return Directory(await claim());
  } on RuntimeDirNotPrivate catch (error) {
    final review = error.accessReview;
    if (review == null) rethrow;
    final fingerprint = review.approval.fingerprint;
    if (Platform.environment['XV_YGG_WINDOWS_RUNTIME_APPROVAL'] !=
        fingerprint) {
      fail('Review Windows runtime ACL for ${review.base} ($fingerprint)');
    }
    final previous = storageAclApprovalsForWorker();
    try {
      approveStorageAcl(fingerprint);
      return Directory(await claim());
    } finally {
      restoreStorageAclApprovals(previous);
    }
  }
}

// Reproduce a pre-marker profile without changing the production reader.
class _LegacyReplicaStorage extends HiddenVolumeStorage {
  _LegacyReplicaStorage(String path) : super.async(workerSpaceOpener(path));

  @override
  Future<void> putSetting(String key, String value) async {
    if (!key.startsWith('group-content:')) await super.putSetting(key, value);
  }
}

class IsolatedChatStand {
  const IsolatedChatStand(this.lib, this.hosts);
  final DynamicLibrary lib;
  final List<String> hosts;
  Future<GroupService> groups(
    int index,
    NodeId id,
    VeilFlutterTransport client,
    HiddenVolumeStorage store,
    MessagingService messaging, {
    bool discovery = false,
    String? identityFixture,
  }) async {
    final identity = await File(
      identityFixture ??
          'test/native/fixtures/ratchet_state_identity_$index.toml',
    ).readAsString();
    final service = standGroupService(
      lib,
      identity,
      id,
      client,
      store,
      messaging,
      discovery: discovery,
    );
    addTearDown(() async {
      if (!service.isDisposed) await closeGroups(messaging, service);
    });
    return service;
  }

  Future<void> closeGroups(
    MessagingService messaging,
    GroupService service,
  ) async {
    messaging.onGroupContentRequest = null;
    messaging.onGroupContentReceipt = null;
    messaging.onGroupContentOffer = null;
    messaging.onGroupContentVerifiedSources = null;
    messaging.onGroupCallSignal = null;
    messaging.onGroupEntry = null;
    messaging.onSpaceInvite = null;
    messaging.onSpaceInviteDecision = null;
    messaging.onSpacePublicFeedRequest = null;
    messaging.onSpacePublicFeedChunk = null;
    messaging.onSpaceJoinRequest = null;
    messaging.onSpaceJoinDecision = null;
    await service.dispose();
  }

  Future<({NodeId space, NodeId channel})> exerciseChannel(
    GroupService owner,
    GroupService member,
    NodeId invitee,
    Future<void> Function(String, Future<bool> Function()) waitFor,
  ) async {
    final space = await owner.createSpace('Isolated community');
    final channel = await owner.createChannel(
      space,
      name: 'Members',
      kind: SpaceChannelKind.text,
    );
    expect(channel, isNotNull);
    expect(await owner.inviteToSpace(space, invitee), isTrue);
    await waitFor(
      'community invitation',
      () async => (await member.pendingSpaceInvites()).isNotEmpty,
    );
    expect(await member.load(space), isNull);
    expect((await owner.stateOf(space))!.isMember(invitee), isFalse);
    final invite = (await member.pendingSpaceInvites()).single.invite;
    expect(
      await member.decideSpaceInvite(invite.inviteId, accept: true),
      isTrue,
    );
    await waitFor(
      'community admission',
      () async => (await member.stateOf(space))?.isMember(invitee) == true,
    );
    expect(
      await owner.postMessage(space, 'channel post', channelId: channel),
      isTrue,
    );
    await waitFor(
      'channel delivery',
      () async => (await member.messagesOf(
        space,
        channelId: channel,
      )).any((m) => m.body == 'channel post'),
    );
    expect(
      await member.postMessage(space, 'channel reply', channelId: channel),
      isTrue,
    );
    await waitFor(
      'channel reply',
      () async => (await owner.messagesOf(
        space,
        channelId: channel,
      )).any((m) => m.body == 'channel reply'),
    );
    for (final service in [owner, member]) {
      expect(
        (await service.messagesOf(
          space,
          channelId: channel,
        )).map((m) => m.body),
        unorderedEquals(['channel post', 'channel reply']),
      );
    }
    // Exchange the link out of band. Both parties are existing contacts.
    final public = await owner.createSpace(
      'Public by link',
      visibility: SpaceVisibility.public,
    );
    final link = await owner.createSpaceJoinCode(public);
    expect(link, isNotNull);
    expect(await member.requestToJoinSpace(link!), isTrue);
    await waitFor(
      'public community join',
      () async =>
          (await member.stateOf(public))?.isMember(invitee) == true &&
          (await member.outgoingSpaceJoinRequests()).isEmpty,
    );
    expect((await owner.stateOf(public))!.isMember(invitee), isTrue);
    expect(await owner.pendingSpaceJoinRequests(public), isEmpty);
    return (space: space, channel: channel!);
  }

  Future<
    ({
      VeilFlutterTransport client,
      FfiRatchetStateHandle? handle,
      int port,
      BootstrapInvite invite,
      String path,
      YggdrasilListener listener,
      Future<void> Function() stop,
    })
  >
  start(
    int index, {
    int listenPort = 0,
    HiddenVolumeStorage? listenerProfile,
    bool regularRelay = false,
    int? mailboxPeriodSeconds,
    String? identityFixture,
    Future<Uint8List> Function(String dir, String toml)? provisionIdentity,
  }) async {
    final dir = Platform.isWindows
        ? await standProfileRoot(prefix: 'ygg-$index')
        : await Directory.systemTemp.createTemp('xv-ygg-');
    if (runtimeCleanupAllowed(dir.path)) {
      addTearDown(() => dir.delete(recursive: true));
    }
    final plan = localEndpointPlanFor(
      Platform.operatingSystem,
      runtimeDir: dir.path,
    );
    final admin = plan.adminEndpoint(dir.path);
    final ipc = plan.ipcSocket(dir.path);
    var port = listenPort;
    if (port == 0) {
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        0,
      );
      port = reservation.port;
      await reservation.close();
    }
    final listener = await YggdrasilListener.discover(
      anonymous: false,
      lanListen: true,
      setting: () async => '1',
      port: port,
      profile: listenerProfile,
      addresses: () async => [hosts[index]],
      available: (_, candidate) async {
        final probe = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          candidate,
        );
        await probe.close();
        return true;
      },
    );
    // Exercise the real config and sockets without requiring a system VPN.
    final toml = await File(
      identityFixture ??
          'test/native/fixtures/ratchet_state_identity_$index.toml',
    ).readAsString();
    final address = await provisionIdentity?.call(dir.path, toml);
    var config =
        EmbeddedNode.composeConfig(
          identityToml: toml,
          identityDir: address == null ? null : dir.path,
          listenTransport: 'quic://127.0.0.1:0',
          ipcSocket: plan.ipcEndpoint(dir.path),
          adminSocket: admin,
          useBundledSeeds: false,
          serveDht: regularRelay ? true : null,
          meetingPoints: const [],
          lib: lib,
        ) +
        listener!.config.replaceFirst('[${hosts[index]}]', '[::1]');
    if (mailboxPeriodSeconds != null) {
      expect(mailboxPeriodSeconds, inInclusiveRange(8 * 86400, 9 * 86400));
      final period = RegExp(r'^mlkem_rotation_secs\s*=\s*\d+', multiLine: true);
      expect(period.allMatches(config), hasLength(1));
      config = config.replaceFirst(
        period,
        'mlkem_rotation_secs = $mailboxPeriodSeconds',
      );
    }
    final EmbeddedNode node;
    if (regularRelay) {
      // The relay role is a boot-time setting. Only the public test
      // fixture goes into this short-lived config file.
      config = config.replaceFirst(
        '[anonymity]',
        '[anonymity]\nrelay_capable = true\nadvertised_bps = 128000',
      );
      final file = await File('${dir.path}/node.toml').writeAsString(config);
      node = EmbeddedNode.start(file.path, lib: lib);
    } else {
      node = EmbeddedNode.startDeferred(admin, lib: lib);
    }
    VeilFlutterTransport? transport;
    FfiRatchetStateHandle? handle;
    var stopped = false;
    Future<void> stop() async {
      if (stopped) return;
      stopped = true;
      try {
        handle?.close();
        await transport?.dispose();
      } finally {
        expect(
          await node.stopAsync(budget: const Duration(seconds: 60)),
          isTrue,
        );
      }
    }

    addTearDown(stop);
    if (!regularRelay) await node.applyConfigAsync(config);
    for (var i = 0; ; i++) {
      try {
        final client = await VeilFlutterTransport.connect(ipc);
        // Mirror VeilStack before room media resolves its local ID.
        client.identityAddress = address;
        transport = client;
        handle = FfiRatchetStateHandle.connect(ipc, lib: lib);
        final invite = BootstrapInvite.parse(await client.createInvite());
        return (
          client: client,
          handle: handle,
          port: listener.port,
          invite: invite,
          path: '${dir.path}/chat.hv',
          listener: listener,
          stop: stop,
        );
      } catch (_) {
        if (transport != null || i >= 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  Future<
    ({
      MessagingService service,
      HiddenVolumeStorage store,
      Future<void> Function() close,
    })
  >
  chat(
    VeilFlutterTransport client,
    String path,
    BootstrapInvite peer, {
    bool reopen = false,
  }) => chatWithId(client, path, peer.nodeId, reopen: reopen);

  Future<
    ({
      MessagingService service,
      HiddenVolumeStorage store,
      Future<void> Function() close,
    })
  >
  chatWithId(
    VeilFlutterTransport client,
    String path,
    NodeId? peer, {
    bool reopen = false,
    Future<bool> Function(NodeId)? p2pStreamAllowed,
    bool legacyReplica = false,
  }) async {
    final store = legacyReplica
        ? _LegacyReplicaStorage(path)
        : HiddenVolumeStorage.async(workerSpaceOpener(path));
    expect(
      await store.open(password: 'ipv6-stand-only', createIfMissing: !reopen),
      isTrue,
    );
    MessagingService? service;
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      try {
        await service?.dispose();
      } finally {
        await store.close();
      }
    }

    addTearDown(close);
    if (!reopen && peer != null) {
      await store.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
    }
    service = MessagingService(
      client,
      store,
      anonymous: false,
      p2pStreamAllowed: p2pStreamAllowed,
    )..start();
    return (service: service, store: store, close: close);
  }
}

typedef AttachmentStandWait =
    Future<void> Function(String, Future<bool> Function());

Future<(String, Uint8List)> postStandAttachment(
  NodeId gid,
  MessagingService holder,
  GroupService author,
  GroupService reader,
  AttachmentStandWait groupWait, {
  int size = 1024 * 1024 + 17,
  void Function(int, int)? onRead,
}) async {
  const groupName = 'nostr-ygg.bin';
  final groupData = Uint8List(size);
  for (var i = 0; i < groupData.length; i++) {
    groupData[i] = (i ^ (i >> 8) ^ (i >> 16)) & 255;
  }
  final groupCid = onRead == null
      ? await holder.registerGroupContent(groupData, name: groupName)
      : await holder.registerGroupContentStreaming(
          groupName,
          groupData.length,
          (offset, length) async {
            onRead(offset, length);
            return Uint8List.sublistView(groupData, offset, offset + length);
          },
          close: () async {},
        );
  expect(
    await author.postMessage(
      gid,
      'shared file',
      attachment: MediaObject(
        kind: 'file',
        cid: groupCid,
        name: groupName,
        dataB64: 'QQ==',
        w: groupData.length,
        h: 1,
      ),
    ),
    isTrue,
  );
  await groupWait(
    'Nostr attachment reference',
    () async => (await reader.messagesOf(
      gid,
    )).any((m) => m.attachment?.contentId == groupCid),
  );

  return (groupCid, groupData);
}

/// After granting consent, only the user's fetch may initiate discovery.
/// No manual mailbox polling or endpoint announcements in this interval.
Future<void> fetchColdAttachment({
  required NodeId gid,
  required String groupCid,
  required Uint8List groupData,
  required GroupService owner,
  required NodeId holderId,
  required HiddenVolumeStorage store,
  required Iterable<String> Function() addresses,
  required void Function() permit,
  required Future<bool> Function() direct,
  required void Function(Iterable<String>) verifyRoute,
  required void Function() disconnectRelay,
  Future<void> Function()? interrupt,
  required AttachmentStandWait waitFor,
}) async {
  expect(addresses(), isEmpty);
  expect(await direct(), isFalse);
  expect(await store.hasFile(groupCid), isFalse);
  permit();
  final started = Stopwatch()..start();
  final download = owner.fetchGroupContent(gid, groupCid, holderId);
  await waitFor('cold attachment route', () async {
    expect(started.elapsed, lessThan(const Duration(seconds: 12)));
    return direct();
  });
  expect(started.elapsed, lessThan(const Duration(seconds: 12)));
  verifyRoute(addresses());
  disconnectRelay();
  stdout.writeln('Cold Nostr attachment route in ${started.elapsed}');
  await interrupt?.call();
  expect(await download, isTrue);
  await waitFor('verified group attachment', () => store.hasFile(groupCid));
  expect(await store.loadFile(groupCid), groupData);
  expect((await owner.messagesOf(gid)).single.attachment?.contentId, groupCid);
  expect(
    (await store.loadMessages(holderId.hex)).where((m) => m.isFile),
    isEmpty,
  );
  await waitFor(
    'attachment receipt',
    () async => !(await store.pendingOutboxFrames()).any(
      (row) => row.frameId.startsWith('gcr:'),
    ),
  );
}
