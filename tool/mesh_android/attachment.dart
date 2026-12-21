// Isolated Android file receiver. Only the two test devices' invitations
// travel via adb. File contents and delivery receipts use the Veil session.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';
import 'wifi.dart';

void check(bool value, String stage) {
  if (!value) throw StateError(stage);
}

Future<void> until(String stage, Future<bool> Function() ready) async {
  final watch = Stopwatch()..start();
  while (!await ready()) {
    if (watch.elapsed.inSeconds > 135) throw StateError(stage);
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
    await report('opening');
    final lib = verifiedVeilLibrary();
    final work = await Directory(dir).createTemp('ipc');
    final plan = localEndpointPlanFor('android', runtimeDir: work.path);
    final store = HiddenVolumeStorage.async(workerSpaceOpener('$dir/phone.hv'));
    check(await store.open(password: 'mesh-qa', createIfMissing: true), 'open');
    await store.putSetting(yggdrasilSetting, '1');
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
    ServerSocket? bridge;
    late String fileId;
    late String sender;
    late String cid;
    var completions = 0;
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
      handle = FfiRatchetStateHandle.connect(socket, lib: lib);
      client.embeddedMeshDial = mesh.forDial;
      client.embeddedMeshTransport = mesh.describeTransport;
      final self = BootstrapInvite.parse(await client.createInvite());
      mesh.bindDevice(self.nodeId);
      await until('uplink', () async => mesh.listener.canAdvertise);
      await report('ready', {
        'invite': mesh.listener.invitationFor(self, self)!.toUri(),
        'pid': pid,
      });
      final command = File('$dir/peer');
      await until('peer', command.exists);
      final uri = await command.readAsString();
      final remote = BootstrapInvite.parse(uri);
      final peer = remote.nodeId;
      sender = peer.hex;
      await store.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      final chat = service = MessagingService(
        client,
        store,
        anonymous: false,
        p2pStreamAllowed: (id) async => id == peer,
      );
      await chat.setFileDownloadPolicy(
        chat.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      chat.start();
      await mesh.acceptSignedEndpoint(remote, peer, () async => true);
      late bool phoneDials;
      try {
        await mesh.forDial(uri);
        phoneDials = true;
      } on StateError {
        phoneDials = false;
      }
      await report('configured', {'dial': phoneDials});
      if (phoneDials) await client.joinP2PEndpoint(uri);
      Future<bool> admitted() async =>
          (await client.peerPnetStatus(peer.bytes)).admitted;
      await until('admission', admitted);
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
      await report('partial', {'cid': cid, 'id': fileId});
      await down.timeout(const Duration(seconds: 35));
      check(!await store.hasFile(cid), 'already complete');
      check(
        (await chat.pendingAutoResumeContentIds()).contains(cid),
        'missing intent',
      );
      final prefix = await store.readFileRange(cid, 0, 256 * 1024);
      check(prefix != null && prefix.length == 256 * 1024, 'prefix');
      await until('old session', () async => !await admitted());
      await report('offline');
      await until('switch', File('$dir/switch').exists);
      bridge = await wifiBridge();
      await report('bridged');
      await until('wifi', () async => mesh.listener.canAdvertise);
      await report('restored');
      await until('rejoin', admitted);
      await report('rejoined');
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
    } finally {
      await service?.dispose();
      handle?.close();
      await transport?.dispose();
      await mesh.close();
      await bridge?.close();
      await store.close();
      check(await node.stopAsync(budget: const Duration(seconds: 30)), 'stop');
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
      final rows = await history.loadMessages(sender);
      check(
        rows.length == 2 &&
            rows.singleWhere((m) => m.fileContentId == cid).id == fileId,
        'duplicate',
      );
      final bytes = await history.loadFile(cid);
      if (bytes == null || bytes.length != 8 * 1024 * 1024 + 17) {
        throw StateError('size');
      }
      for (var i = 0; i < bytes.length; i++) {
        check(bytes[i] == ((i * 31 + (i >> 16)) & 255), 'bytes');
      }
      check(
        completions == 1 && (await history.pendingOutboxFrames()).isEmpty,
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
