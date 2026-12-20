import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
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
  start(
    int index, {
    int listenPort = 0,
    bool regularRelay = false,
    bool earlierMailboxEpoch = false,
    String? identityFixture,
  }) async {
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
    var config =
        EmbeddedNode.composeConfig(
          identityToml: await File(
            identityFixture ??
                'test/native/fixtures/ratchet_state_identity_$index.toml',
          ).readAsString(),
          listenTransport: 'quic://127.0.0.1:0',
          ipcSocket: '${dir.path}/app.sock',
          adminSocket: '${dir.path}/admin.sock',
          useBundledSeeds: false,
          serveDht: regularRelay ? true : null,
          meetingPoints: const [],
          lib: lib,
        ) +
        listener!.config.replaceFirst('[${hosts[index]}]', '[::1]');
    if (earlierMailboxEpoch) {
      // Only for the old, disposable peer. A nine-day interval selects
      // an older epoch than the default eight days without clock changes.
      final period = RegExp(r'^mlkem_rotation_secs\s*=\s*\d+', multiLine: true);
      expect(period.allMatches(config), hasLength(1));
      config = config.replaceFirst(period, 'mlkem_rotation_secs = 777600');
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
      node = EmbeddedNode.startDeferred('${dir.path}/admin.sock', lib: lib);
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
    if (!reopen && peer != null) {
      await store.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
    }
    service = MessagingService(client, store, anonymous: false)..start();
    return (service: service, store: store, close: close);
  }
}
