import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/yggdrasil.dart';

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  test(
    'two embedded nodes exchange datagrams over trusted IPv6 TCP',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(dylib!));
      Future<({VeilClient client, int port, BootstrapInvite invite})>
      start() async {
        final dir = await Directory.systemTemp.createTemp('xv-ygg-');
        addTearDown(() => dir.delete(recursive: true));
        final reservation = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          0,
        );
        final port = reservation.port;
        await reservation.close();
        final listener = await YggdrasilListener.discover(
          anonymous: false,
          lanListen: true,
          setting: () async => '1',
          port: port,
          addresses: () async => ['201::1'],
          available: (_, _) async => true,
        );
        // Exercise the real config and sockets without requiring a system VPN.
        final config =
            EmbeddedNode.composeConfig(
              identityToml: EmbeddedNode.mineConfig(0, lib: lib),
              listenTransport: 'quic://127.0.0.1:0',
              ipcSocket: '${dir.path}/app.sock',
              adminSocket: '${dir.path}/admin.sock',
              useBundledSeeds: false,
              meetingPoints: const [],
              lib: lib,
            ) +
            listener!.config.replaceFirst('[201::1]', '[::1]');
        final node = EmbeddedNode.startDeferred(
          '${dir.path}/admin.sock',
          lib: lib,
        );
        addTearDown(() async {
          expect(
            await node.stopAsync(budget: const Duration(seconds: 60)),
            isTrue,
          );
        });
        await node.applyConfigAsync(config);
        for (var i = 0; ; i++) {
          try {
            final client = await VeilClient.connect('${dir.path}/app.sock');
            addTearDown(client.close);
            final invite = BootstrapInvite.parse(
              (await client.createBootstrapInvite()).uri,
            );
            return (client: client, port: port, invite: invite);
          } catch (_) {
            if (i >= 20) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      }

      final a = await start();
      final b = await start();
      final left = await a.client.bindNamed(
        namespace: 'xveil',
        name: 'ipv6test',
      );
      addTearDown(left.close);
      final right = await b.client.bindNamed(
        namespace: 'xveil',
        name: 'ipv6test',
      );
      addTearDown(right.close);
      final direct = BootstrapInvite(
        publicKey: b.invite.publicKey,
        nonce: b.invite.nonce,
        algo: b.invite.algo,
        transport: 'tcp://[::1]:${b.port}',
      );
      expect(
        (await a.client.peerPnetStatus(b.invite.nodeId.bytes)).admitted,
        isFalse,
      );
      final result = await a.client.joinBootstrapUri(uri: direct.toUri());
      expect(result.status, JoinBootstrapStatus.ok, reason: result.detail);
      for (var i = 0; i < 100; i++) {
        if ((await a.client.peerPnetStatus(b.invite.nodeId.bytes)).admitted &&
            (await b.client.peerPnetStatus(a.invite.nodeId.bytes)).admitted) {
          break;
        }
        if (i == 99) fail('IPv6 direct session was not admitted on both nodes');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      Future<void> transfer(
        AppHandle from,
        BootstrapInvite src,
        AppHandle to,
        BootstrapInvite dest,
        List<int> bytes,
      ) async {
        final received = to.messages().first;
        await from.send(
          dstNodeId: dest.nodeId.bytes,
          dstAppId: to.appId,
          dstEndpointId: to.endpointId,
          data: Uint8List.fromList(bytes),
          boundedReliable: true,
        );
        final message = await received.timeout(const Duration(seconds: 10));
        expect(message.srcNodeId, src.nodeId.bytes);
        expect(message.data, bytes);
      }

      await transfer(left, a.invite, right, b.invite, [1, 2, 3, 4]);
      await transfer(right, b.invite, left, a.invite, [4, 3, 2, 1]);
    },
    skip: dylib == null,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
