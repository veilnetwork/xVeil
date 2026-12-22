// Isolated Android messenger. adb supplies test coordination and invitations.
// Files, device snapshots, cloud metadata and receipts use the Veil session.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'physical_app.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart'
    show NetworkAttachment;
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/state/group_service.dart';
import '../../test/support/stand_services.dart';
import '../../test/support/mesh_history.dart';
import '../../test/support/phone_room.dart';
import 'wifi.dart';
import '../../test/support/mesh_call_media.dart';
import '../../test/support/mesh_peer_calls.dart';
import 'discovery.dart';
import '../stand_tls.dart';

void check(bool value, String stage) {
  if (!value) throw StateError(stage);
}

Future<void> until(
  String stage,
  Future<bool> Function() ready, {
  int seconds = 135,
}) async {
  final watch = Stopwatch()..start();
  while (!await ready()) {
    if (watch.elapsed.inSeconds > seconds) throw StateError(stage);
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode || !Platform.isAndroid) return;
  final dir = await const MethodChannel(
    'xveil/mesh_probe',
  ).invokeMethod<String>('dir');
  if (dir == null ||
      !RegExp(r'/network\.veil\.qa\.meshprobe[0-9]+/files$').hasMatch(dir)) {
    return;
  }
  final state = ValueNotifier('starting');
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder(
            valueListenable: state,
            builder: (context, value, child) => Text('xVeil · $value'),
          ),
        ),
      ),
    ),
  );
  Future<void> report(
    String stage, [
    Map<String, Object> fields = const {},
  ]) async {
    state.value = stage;
    final tmp = File('$dir/state.new');
    await tmp.writeAsString(jsonEncode({'stage': stage, ...fields}));
    await tmp.rename('$dir/state');
  }

  try {
    final restarting = await File('$dir/restart').exists();
    await report('opening');
    final lib = verifiedVeilLibrary();
    final work = await Directory(dir).createTemp('ipc');
    final plan = localEndpointPlanFor('android', runtimeDir: work.path);
    final store = HiddenVolumeStorage.async(workerSpaceOpener('$dir/phone.hv'));
    check(
      await store.open(password: 'mesh-qa', createIfMissing: !restarting),
      'open',
    );
    if (!restarting) await store.putSetting(yggdrasilSetting, '1');
    final mesh = await EmbeddedYggdrasil.start(
      profile: store,
      anonymous: false,
      lanListen: true,
      executable: await EmbeddedYggdrasil.bundledWorker(),
    );
    if (mesh == null) throw StateError('worker');
    // ignore: invalid_use_of_visible_for_testing_member
    final pid = mesh.pid;
    final node = EmbeddedNode.startDeferred(
      plan.adminEndpoint(work.path),
      lib: lib,
    );
    VeilFlutterTransport? transport;
    FfiRatchetStateHandle? handle;
    MessagingService? service;
    MeshDiscovery? discovery;
    MeshPeerCalls? calls;
    const physical = bool.fromEnvironment('PROBE_PHYSICAL');
    PhysicalApp? app;
    String? queuedId;
    const queuedText = 'Queued on LTE';
    StreamSubscription<NetworkAttachment>? receipt;
    final path = <NetworkAttachment>[];
    var live = false;
    var roomDone = false;
    const discover = bool.fromEnvironment('PROBE_DISCOVERY');
    ServerSocket? bridge;
    late String fileId;
    late String sender;
    late String cid;
    var completions = 0;
    var cloudMode = false;
    MeshHistory? projection;
    GroupService? member;
    try {
      await report('boot', {'pid': pid});
      final config = EmbeddedNode.composeConfig(
        identityToml: await rootBundle.loadString('phone.toml'),
        listenTransport: 'quic://127.0.0.1:0',
        adminSocket: plan.adminEndpoint(work.path),
        ipcSocket: plan.ipcEndpoint(work.path),
        useBundledSeeds: false,
        meetingPoints: const [],
        lib: lib,
      );
      await node.applyConfigAsync(config + mesh.listener.config);
      final socket = plan.ipcSocket(work.path);
      final client = transport = await VeilFlutterTransport.connect(socket);
      // Like VeilStack, finish identity resolution before deriving call keys.
      // This fixture starts a standalone node without an identity document.
      client.identityAddress = null;
      handle = FfiRatchetStateHandle.connect(socket, lib: lib);
      mesh.watchNetwork(client.networkAttachments);
      client.embeddedMeshDial = mesh.forDial;
      client.embeddedMeshTransport = mesh.describeTransport;
      final self = BootstrapInvite.parse(await client.createInvite());
      mesh.bindDevice(self.nodeId);
      if (const bool.fromEnvironment('PROBE_ROOM')) {
        final chat = service = MessagingService(client, store, anonymous: false)
          ..start();
        final group = member = standGroupService(
          lib,
          await rootBundle.loadString('phone.toml'),
          self.nodeId,
          client,
          store,
          chat,
        );
        await phoneRoom(
          index: 0,
          lib: lib,
          mesh: mesh,
          client: client,
          store: store,
          group: group,
          sync: (stage, value) async {
            await report(stage, {'value': value, 'pid': pid});
            final input = File('$dir/room-$stage');
            await until(stage, input.exists);
            return (jsonDecode(await input.readAsString()) as List)
                .cast<String>();
          },
        );
        roomDone = true;
        return;
      }
      if (!restarting) {
        await until('uplink', () async => mesh.listener.canAdvertise);
        await report('ready', {
          'invite': discover
              ? BootstrapInvite(
                  publicKey: self.publicKey,
                  nonce: self.nonce,
                  algo: self.algo,
                ).toUri()
              : mesh.listener.invitationFor(self, self)!.toUri(),
          'pid': pid,
        });
      }
      final command = File('$dir/peer');
      await until('peer', command.exists);
      final uri = await command.readAsString();
      var remote = BootstrapInvite.parse(uri);
      final peer = remote.nodeId;
      sender = peer.hex;
      if (!restarting) {
        await store.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
      } else {
        check(
          (await store.getContact(peer))?.status == ContactStatus.accepted,
          'saved peer',
        );
      }
      cloudMode = await File('$dir/cloud').exists();
      final chat = service = MessagingService(
        client,
        store,
        anonymous: false,
        p2pStreamAllowed: (id) async => !cloudMode && id == peer,
      );
      await chat.setFileDownloadPolicy(
        chat.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      Future<List<String>> queued() async => [
        for (final row in await store.pendingOutboxFrames())
          if (row.peerHex == peer.hex) row.frameId,
      ];
      // Capture before the provider's boot sync can schedule new requests.
      final restoredFrames = restarting ? await queued() : const <String>[];
      if (await File('$dir/history').exists()) {
        projection = await MeshHistory.open(
          lib,
          await rootBundle.loadString('phone.toml'),
          self.nodeId,
          client,
          store,
          chat,
        );
        member = projection.group;
      } else if (cloudMode) {
        member = standGroupService(
          lib,
          await rootBundle.loadString('phone.toml'),
          self.nodeId,
          client,
          store,
          chat,
        );
      }
      final devices = await File('$dir/devices').exists();
      final pressure = await File('$dir/pressure').exists();
      final refused = <String>{};
      var retried = false;
      if (pressure && restarting) {
        final receive = chat.onGroupEntry!;
        chat.onGroupEntry = (sender, json) async {
          try {
            final ok = await receive(sender, json);
            if (ok && sender == peer && refused.contains(json)) retried = true;
            return ok;
          } on StateError catch (error) {
            if (error.message == 'group snapshot queue unavailable' &&
                sender == peer &&
                jsonDecode(json)['sreq'] == 1) {
              refused.add(json);
            }
            rethrow;
          }
        };
      }
      Future<bool> admitted() async =>
          (await client.peerPnetStatus(peer.bytes)).admitted;
      chat.start();
      int? rejoinMs;
      Future<void> connect() async {
        await mesh.acceptSignedEndpoint(
          remote,
          peer,
          () async => !restarting || await member!.isMyDeviceOrMaster(peer),
        );
        late bool phoneDials;
        try {
          await mesh.forDial(uri);
          phoneDials = true;
        } on StateError {
          phoneDials = false;
        }
        final admission = Stopwatch()..start();
        await report('configured', {'dial': phoneDials});
        if (phoneDials) await client.joinP2PEndpoint(uri);
        await until('admission', admitted);
        if (restarting) rejoinMs = admission.elapsedMilliseconds;
      }

      if (discover) {
        final config =
            jsonDecode(await File('$dir/nostr').readAsString()) as Map;
        final url = config['url'] as String;
        HttpOverrides.global = StandTrust(
          config['pem'] as String,
          Uri.parse(url),
        );
        check(
          !isCanonicalYggdrasilEndpoint(remote.transport!),
          'checkpoint gate',
        );
        await client.joinP2PEndpoint(uri);
        await until('checkpoint connection', admitted);
        final probe = discovery = MeshDiscovery(
          lib: lib,
          client: client,
          chat: chat,
          store: store,
          handle: handle!,
          mesh: mesh,
          self: self,
          peer: peer,
          identity: await rootBundle.loadString('phone.toml'),
        );
        await probe.prepare(config['code'] as String, url);
        await report('checkpoint');
        await until(
          'checkpoint closed',
          () async =>
              !await admitted() &&
              !(await client.mailboxPeers()).any((p) => p.isActive),
        );
        await report('isolated');
        await until('consent', File('$dir/consent').exists);
        await probe.allow();
        await until('signed mesh admission', () async {
          final signed = await probe.connected();
          if (signed == null) return false;
          remote = signed;
          return true;
        });
        if (config['calls'] == true) {
          live = config['live'] == true;
          calls = MeshPeerCalls(
            MeshCallMedia(client, lib),
            chat,
            peer,
            probe.endpoints,
          );
        }
        if (physical) {
          receipt = client.networkAttachments.listen(path.add);
          final ui = app = PhysicalApp(
            stack: RealVeilStack.overParts(
              controller: StaticNodeController(
                const NodeStatus(phase: NodePhase.connected),
              ),
              transport: client,
              embeddedNode: node,
              myInvite: self,
            ),
            self: self.nodeId,
            peer: peer,
            store: store,
            service: chat,
            mail: probe.mail,
            endpoints: probe.endpoints,
          );
          await ui.open();
          await until('chat screen', () async => ui.inChat, seconds: 15);
          await until(
            'Wi-Fi baseline',
            () async => client.networkChangeGeneration >= 2,
          );
          final baseline = await const MethodChannel(
            'xveil/default_network',
          ).invokeMapMethod<String, dynamic>('current');
          check(baseline?['kind'] == 'wifi', 'native Wi-Fi baseline');
        }
        await report('discovered');
      } else if (!restarting) {
        await connect();
      }
      Future<void> switchLink({Future<void> Function()? disconnected}) async {
        await until(
          'old session',
          () async => calls == null
              ? !await admitted()
              : await discovery!.admissionIs(false),
        );
        if (live) await client.networkChanged(NetworkAttachment.offline);
        await disconnected?.call();
        if (physical) {
          await until(
            'mobile IPC',
            () async => path.contains(NetworkAttachment.cellular),
          );
          check(
            (await chat.pendingAutoResumeContentIds()).contains(cid),
            'lost resume on LTE',
          );
          final ui = app!;
          await ui.queueText(queuedText);
          await until('queued text visible', () async {
            final row = ui.visible(queuedText);
            if (row == null) return false;
            check(row.status != MessageStatus.delivered, 'early delivery');
            queuedId = row.id;
            return true;
          }, seconds: 15);
        }
        await report('offline', {
          'frames': await queued(),
          if (physical) 'mobile': true,
          if (physical) 'queuedId': queuedId!,
        });
        await until('switch', File('$dir/switch').exists);
        if (physical) {
          await until(
            'Wi-Fi IPC',
            () async => path
                .skip(path.lastIndexOf(NetworkAttachment.cellular) + 1)
                .contains(NetworkAttachment.wifi),
          );
          stdout.writeln('Physical Wi-Fi restored');
        } else {
          bridge = await wifiBridge();
        }
        if (!physical) await report('bridged');
        if (live) {
          await until('Wi-Fi ready', File('$dir/wifi-ready').exists);
        }
        final reconnect = Stopwatch()..start();
        if (live) await client.networkChanged(NetworkAttachment.wifi);
        await until('wifi', () async => mesh.listener.canAdvertise);
        final uplinkMs = reconnect.elapsedMilliseconds;
        await report('restored');
        if (calls == null) {
          await until('rejoin', admitted);
        } else {
          await until(
            'Wi-Fi peer',
            () async =>
                (await discovery!.connected())?.transport == remote.transport,
          );
        }
        await report('rejoined', {
          'uplinkMs': uplinkMs,
          'admittedMs': reconnect.elapsedMilliseconds,
        });
      }

      if (calls != null) {
        final session = calls;
        for (final video in [true, false]) {
          final kind = video ? 'video' : 'voice';
          if (!video) {
            if (!live) await switchLink();
            await until('voice ready', File('$dir/voice-ready').exists);
          }
          await session.connect(caller: !video, video: video);
          await report('$kind-active');
          await until('$kind start', File('$dir/$kind-start').exists);
          await session.exchange(video: video, phone: true);
          await report('$kind-received');
          if (live && video) {
            await until('handover', File('$dir/handover').exists);
            final gap = await session.handover(
              phone: true,
              switchLink: switchLink,
              barrier: (stage) async {
                await report(stage);
                await until(stage, File('$dir/$stage').exists);
              },
            );
            await report('wifi-received', {'gap': gap});
          }
          await until('$kind end', File('$dir/$kind-end').exists);
          await session.finish(caller: !video);
          await report('$kind-ended');
        }
        await until('queues', () async => (await queued()).isEmpty);
      } else if (cloudMode) {
        final group = member!;
        final historyBridge = projection;
        Future<void> waitHistory(int count) async {
          if (historyBridge == null) return;
          String? last;
          await until('history $count', () async {
            final issue = await MeshHistory.mismatch(store, count);
            if (issue != last) {
              debugPrint('History projection: $issue');
              last = issue;
            }
            return issue == null && historyBridge.russian;
          }, seconds: 70);
        }

        if (restarting) {
          check(
            await group.deviceGroupIdHex() != null &&
                await group.isMyDeviceOrMaster(peer),
            'saved membership',
          );
        } else {
          final command = File('$dir/group');
          await until('group id', command.exists);
          final gid = NodeId.fromHex((await command.readAsString()).trim());
          await until(
            'signed snapshot',
            () async => await group.load(gid) != null,
          );
          check(
            await group.adoptDeviceGroup(gid) &&
                await group.isMyDeviceOrMaster(peer),
            'adoption',
          );
        }
        final cloud = standCloudService(group, chat, store);
        try {
          await cloud.start();
          final body = '0123456789abcdef' * 32768 + 'Android offline';
          late CloudItem edit;
          if (restarting) {
            edit = (await cloud.listItems()).single;
            check(
              !mesh.listener.canAdvertise && !await admitted(),
              'early link',
            );
            check(await cloud.loadTextNote(edit) == body, 'offline body');
            if (devices) {
              check(
                await standHasPreference(group, 'locale', 'ru'),
                'saved locale',
              );
              check(
                await standHasPreference(group, 'show_reactions', '0'),
                'saved reactions',
              );
            }
            await waitHistory(2);
            if (historyBridge != null) {
              await until(
                'saved reactions',
                () async => historyBridge.reactionsHidden,
              );
            }
            final pending = await queued();
            check(
              restoredFrames.isNotEmpty &&
                  pending.toSet().containsAll(restoredFrames),
              'lost queue',
            );
            bridge = await wifiBridge();
            await report('bridged', {
              'pid': pid,
              'transport': mesh.listener.transport,
              'device': self.nodeId.hex,
              'group': (await group.deviceGroupIdHex())!,
              'id': edit.id,
              'edit': edit.contentId!,
              'frames': restoredFrames,
            });
            await until('wifi', () async => mesh.listener.canAdvertise);
            await connect();
            if (historyBridge != null) {
              check(await historyBridge.request(peer), 'request history');
            }
          } else {
            await report('linked', {
              'group': (await group.deviceGroupIdHex())!,
            });
            await until(
              'note',
              () async => (await cloud.listItems()).isNotEmpty,
            );
            final note = (await cloud.listItems()).single;
            check(
              await cloud.loadTextNote(note) == 'Mac original',
              'note text',
            );
            await until(
              'first receipts',
              () async => (await store.pendingOutboxFrames()).isEmpty,
            );
            if (devices) {
              await until(
                'locale',
                () => standHasPreference(group, 'locale', 'ru'),
              );
            }
            await waitHistory(2);
            final down = mesh.connectivity.firstWhere((v) => !v);
            await report('copied', {'id': note.id, 'cid': note.contentId!});
            await down.timeout(Duration(seconds: physical ? 90 : 35));
            await switchLink(
              disconnected: () async {
                if (pressure) {
                  final id = NodeId.fromHex((await group.deviceGroupIdHex())!);
                  final vector = jsonEncode(
                    (await group.buildGroupSyncRequest(id))!,
                  );
                  final padding = 256 * 1800 - utf8.encode(vector).length;
                  // Whitespace keeps the vector valid and fills a single
                  // transfer whose fragments retire together on terminal ACK.
                  await chat.sendGroupSnapshot(
                    peer,
                    id.hex,
                    vector + ' ' * padding,
                    awaitInitialSend: false,
                    requireEnqueue: true,
                  );
                  final count = (await queued()).length;
                  check(count >= 256, 'pressure queue ($count)');
                }
                if (devices) {
                  check(
                    await group.postPresentationSetting('show_reactions', '0'),
                    'offline preference',
                  );
                }
                if (historyBridge != null) {
                  await historyBridge.hideReactions();
                  await until(
                    'posted reactions',
                    () => standHasPreference(group, 'show_reactions', '0'),
                  );
                }
                edit = await cloud.saveTextNote(
                  itemId: note.id,
                  title: note.name,
                  body: body,
                  expectedRevision: note.revision,
                  expectedContentId: note.contentId,
                );
                await until(
                  'queued edit',
                  () async => (await store.pendingOutboxFrames()).any(
                    (row) => row.peerHex == peer.hex,
                  ),
                );
                check(
                  !mesh.listener.canAdvertise && !await admitted(),
                  'unexpected route',
                );
              },
            );
          }
          await until(
            'file metadata',
            () async => (await cloud.listItems()).length >= 2,
            seconds: pressure ? 320 : 135,
          );
          final items = await cloud.listItems();
          final file = items.singleWhere((item) => item.id != edit.id);
          fileId = file.id;
          cid = file.contentId!;
          check(!await store.hasFile(cid), 'unselected');
          await cloud.setItemSelectedForReplication(fileId, selected: true);
          await cloud.setReplicationMode(CloudReplicationMode.selected);
          await until('replica', () => store.hasFile(cid));
          check(await cloud.verifyItem(file), 'file integrity');
          final current = (await cloud.listItems()).singleWhere(
            (item) => item.id == edit.id,
          );
          check(
            current.contentId == edit.contentId &&
                cloud.noteHeads(current).single.contentId == edit.contentId,
            'note convergence',
          );
          await until(
            'receipts',
            () async => (await store.pendingOutboxFrames()).isEmpty,
          );
          check(
            (await client.mailboxPeers())
                    .where((p) => p.isActive)
                    .single
                    .transport ==
                remote.transport,
            'path',
          );
          if (pressure) check(retried, 'missing retry of refused sync request');
          await waitHistory(3);
          if (historyBridge != null) {
            await historyBridge.updateOnPhone();
            final issue = await MeshHistory.mismatch(store, 3, updated: true);
            check(issue == null, 'phone update: $issue');
          }
          await report('replicated', {
            'edit': edit.contentId!,
            if (restarting) 'rejoinMs': rejoinMs!,
          });
          if (devices) {
            // Request a known reference during the interval between the
            // identity tombstone and the group-control removal.
            await until('retired', File('$dir/retired').exists);
            check(
              await group.requestGroupContent(
                NodeId.fromHex((await group.deviceGroupIdHex())!),
                cid,
                peer,
              ),
              'retired key request',
            );
          }
          // Give the revoked device only the ID of the new version. The
          // signed request must reach the Mac over the live Veil session.
          final probe = File('$dir/probe');
          await until('removed', probe.exists);
          final secretId = await probe.readAsString();
          check(
            await group.requestGroupContent(
              NodeId.fromHex((await group.deviceGroupIdHex())!),
              secretId,
              peer,
            ),
            'request',
          );
          await until('decision', File('$dir/denied').exists);
          await until(
            'request receipts',
            () async => (await store.pendingOutboxFrames()).isEmpty,
          );
          final remaining = await cloud.listItems();
          check(
            remaining.length == 2 &&
                remaining.singleWhere((item) => item.id == edit.id).contentId ==
                    edit.contentId &&
                !await store.hasFile(secretId),
            'revoked revision',
          );
        } finally {
          await cloud.close();
        }
      } else {
        await until(
          'offer',
          () async => (await store.loadMessages(
            sender,
          )).any((m) => m.fileContentId != null),
        );
        final offer = (await store.loadMessages(
          sender,
        )).singleWhere((m) => m.fileContentId != null);
        cid = offer.fileContentId!;
        fileId = offer.id;
        check(!await store.hasFile(cid), 'premature download');
        final sub = chat.contentReceived.listen((event) {
          if (event.contentId == cid) completions++;
        });
        final part = chat.contentProgress.firstWhere(
          (e) => e.contentId == cid && e.done >= 2 * 1024 * 1024,
        );
        final down = mesh.connectivity.firstWhere((v) => !v);
        await chat.downloadContent(peer, cid);
        await part.timeout(const Duration(seconds: 90));
        if (physical) path.clear();
        await report('partial', {'cid': cid, 'id': fileId});
        await down.timeout(Duration(seconds: physical ? 90 : 35));
        check(!await store.hasFile(cid), 'already complete');
        check(
          (await chat.pendingAutoResumeContentIds()).contains(cid),
          'missing intent',
        );
        final prefix = await store.readFileRange(cid, 0, 256 * 1024);
        check(prefix != null && prefix.length == 256 * 1024, 'prefix');
        await switchLink();
        await until(
          'complete',
          () async =>
              completions > 0 &&
              await store.hasFile(cid) &&
              (await chat.pendingAutoResumeContentIds()).isEmpty,
        );
        check(
          (await client.mailboxPeers())
                  .where((p) => p.isActive)
                  .single
                  .transport ==
              remote.transport,
          'path',
        );
        if (physical) {
          await until('queued text delivered in chat', () async {
            final row = app!.visible(queuedText);
            return row?.id == queuedId &&
                row?.status == MessageStatus.delivered;
          });
        }
        await chat.sendText(peer, 'Android verified');
        await until(
          'receipt',
          () async =>
              (await store.loadMessages(sender)).any(
                (m) =>
                    m.body == 'Android verified' &&
                    m.status == MessageStatus.delivered,
              ) &&
              (await store.pendingOutboxFrames()).isEmpty,
        );
        await sub.cancel();
      }
    } finally {
      await app?.close();
      await receipt?.cancel();
      if (projection == null) await member?.dispose();
      projection?.scope.dispose();
      await calls?.close();
      discovery?.close();
      await service?.dispose();
      handle?.close();
      await transport?.dispose();
      await mesh.close();
      await bridge?.close();
      await store.close();
      check(await node.stopAsync(budget: const Duration(seconds: 30)), 'stop');
      if (roomDone) await report('passed', {'pid': pid});
    }
    if (calls != null) {
      await report('passed', {'pid': pid});
      return;
    }
    await report('reopening');
    final history = HiddenVolumeStorage.async(
      workerSpaceOpener('$dir/phone.hv'),
    );
    check(
      await history.open(password: 'mesh-qa', createIfMissing: false),
      'reopen',
    );
    try {
      if (projection != null) {
        final issue = await MeshHistory.mismatch(history, 3, updated: true);
        check(issue == null, 'reopened history: $issue');
      }
      final rows = await history.loadMessages(sender);
      check(
        cloudMode
            ? rows.isEmpty
            : rows.length == (physical ? 3 : 2) &&
                  (!physical ||
                      rows.singleWhere((m) => m.body == queuedText).id ==
                          queuedId) &&
                  rows.singleWhere((m) => m.fileContentId == cid).id == fileId,
        'duplicate',
      );
      final bytes = await history.loadFile(cid);
      if (bytes == null ||
          bytes.length != (cloudMode ? 1 : 8) * 1024 * 1024 + 17) {
        throw StateError('size');
      }
      for (var i = 0; i < bytes.length; i++) {
        check(bytes[i] == ((i * 31 + (i >> 16)) & 255), 'bytes');
      }
      check(
        (cloudMode || completions == 1) &&
            (await history.pendingOutboxFrames()).isEmpty,
        'completion',
      );
    } finally {
      await history.close();
    }
    await report('passed', {'pid': pid, 'id': fileId, 'cid': cid});
  } catch (e, stack) {
    await report('failed', {
      'type': e.runtimeType.toString(),
      'at': stack.toString().split('\n').take(4).join('\n'),
      if (e is StateError) 'reason': e.message,
    });
  }
}
