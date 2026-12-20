import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';

class IsolatedChatStand {
  const IsolatedChatStand(this.lib, this.hosts);
  final DynamicLibrary lib;
  final List<String> hosts;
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
  start(int index, {int listenPort = 0}) async {
    final dir = await Directory.systemTemp.createTemp('xv-ygg-');
    addTearDown(() => dir.delete(recursive: true));
    final reservation = await ServerSocket.bind(
      InternetAddress.loopbackIPv6,
      listenPort,
    );
    final port = reservation.port;
    await reservation.close();
    final listener = await YggdrasilListener.discover(
      anonymous: false,
      lanListen: true,
      setting: () async => '1',
      port: port,
      addresses: () async => [hosts[index]],
      available: (_, _) async => true,
    );
    // Exercise the real config and sockets without requiring a system VPN.
    final config =
        EmbeddedNode.composeConfig(
          identityToml: await File(
            'test/native/fixtures/ratchet_state_identity_$index.toml',
          ).readAsString(),
          listenTransport: 'quic://127.0.0.1:0',
          ipcSocket: '${dir.path}/app.sock',
          adminSocket: '${dir.path}/admin.sock',
          useBundledSeeds: false,
          meetingPoints: const [],
          lib: lib,
        ) +
        listener!.config.replaceFirst('[${hosts[index]}]', '[::1]');
    final node = EmbeddedNode.startDeferred('${dir.path}/admin.sock', lib: lib);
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
    await node.applyConfigAsync(config);
    for (var i = 0; ; i++) {
      try {
        final client = await VeilFlutterTransport.connect(
          '${dir.path}/app.sock',
        );
        transport = client;
        handle = FfiRatchetStateHandle.connect(
          '${dir.path}/app.sock',
          lib: lib,
        );
        final invite = BootstrapInvite.parse(await client.createInvite());
        return (
          client: client,
          handle: handle,
          port: port,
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
  }) async {
    final store = HiddenVolumeStorage.async(workerSpaceOpener(path));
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
    if (!reopen) {
      await store.upsertContact(
        Contact(nodeId: peer.nodeId, status: ContactStatus.accepted),
      );
    }
    service = MessagingService(client, store, anonymous: false)..start();
    return (service: service, store: store, close: close);
  }
}
