import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/veil_addressing.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';

// Run with VEIL_MEDIA_IPC_LIVE=1 and VEIL_FFI_DYLIB pointing at a library
// built with node-embedded. Uses only a private local node and fixture identity.
void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final enabled =
      Platform.environment['VEIL_MEDIA_IPC_LIVE'] == '1' &&
      dylib != null &&
      dylib.isNotEmpty;
  test(
    'real IPC media bindings support independent senders and anonymous channel lifecycle',
    () async {
      final temp = await Directory.systemTemp.createTemp('xveil-media-ipc-');
      final socket = '${temp.path}/app.sock';
      final datagram = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = datagram.port;
      datagram.close();
      final lib = DynamicLibrary.open(dylib!);
      final config = EmbeddedNode.composeConfig(
        identityToml: await File(
          'test/native/fixtures/public_discovery_identity_1.toml',
        ).readAsString(),
        listenTransport: 'quic://127.0.0.1:$port',
        ipcSocket: socket,
        adminSocket: '${temp.path}/admin.sock',
        useBundledSeeds: false,
        meetingPoints: const [],
        logFile: '${temp.path}/node.log',
        lib: lib,
      );
      final configFile = File('${temp.path}/config.toml');
      await configFile.writeAsString(config);
      final controller = EmbeddedNodeController(
        configPath: configFile.path,
        appSocketPath: socket,
        lib: lib,
      );
      VeilFlutterTransport? transport;
      final clients = <VeilClient>[];
      final apps = <AppHandle>[];
      int? chan;
      try {
        await controller.start();
        expect(
          controller.current.phase,
          NodePhase.connected,
          reason: controller.current.message,
        );
        transport = await VeilFlutterTransport.connect(socket);
        final destination = (await transport.nodeId()).bytes;
        final txKey = Uint8List.fromList(List.filled(32, 1));
        final rxKey = Uint8List.fromList(List.filled(32, 2));
        expect(AppHandle.supportsMediaFeedbackSender, isTrue);
        final blocker = await VeilClient.connect(socket);
        clients.add(blocker);
        Future<AppHandle> occupyFeedbackEndpoint() => blocker.bindNamed(
          namespace: veilChatNamespace,
          name: veilMediaName,
          endpointId: 19,
        );
        final occupied = await occupyFeedbackEndpoint();
        apps.add(occupied);
        chan = await transport.openMediaChannel(
          destination,
          txKey: txKey,
          rxKey: rxKey,
          relay: true,
        );
        expect(transport.mediaChannelStats(chan), isNotNull);
        expect(transport.hasCallControl(chan), isTrue);
        final receiverReport = Uint8List.fromList([
          0x80,
          201,
          0,
          1,
          0,
          0,
          0,
          7,
        ]);
        expect(transport.sendMediaDatagram(chan, receiverReport), 0);
        transport.closeMediaChannel(chan);
        chan = null;
        await occupied.close();

        // Exercises the product's second connection and native setter before
        // exposing its channel to WebRTC, without depending on an external peer.
        chan = await transport.openMediaChannel(
          destination,
          txKey: txKey,
          rxKey: rxKey,
          relay: true,
        );
        expect(chan, greaterThan(0));
        expect(transport.mediaChannelStats(chan), isNotNull);
        await expectLater(
          () async {
            final extra = await occupyFeedbackEndpoint();
            await extra.close();
          },
          throwsA(
            isA<VeilException>().having(
              (error) => error.toString(),
              'endpoint occupied by the recovered feedback sender',
              contains('endpoint 19 is already bound'),
            ),
          ),
        );
        expect(transport.supportsCallControl, isTrue);
        expect(
          transport.sendCallControl(chan, Uint8List.fromList([1, 2, 3])),
          isTrue,
          reason: 'product opener installs its separate matching sender',
        );
        expect(transport.pollCallControl(chan), isEmpty);
        expect(transport.setMediaScreenSharing(chan, true), 0);
        expect(transport.setMediaScreenSharing(chan, false), 0);
        transport.closeMediaChannel(chan);
        expect(transport.mediaChannelStats(chan), isNull);
        expect(transport.setMediaScreenSharing(chan, true), -1);
        chan = null;

        // Exercise the actual anonymous FFI opener, both queues, repair and
        // teardown against this offline private node. No production relay is
        // needed to verify native ownership and handle lifecycle.
        chan = await transport.openMediaChannel(
          destination,
          txKey: txKey,
          rxKey: rxKey,
        );
        expect(chan, greaterThan(0));
        for (final payloadType in [111, 96]) {
          expect(
            transport.sendMediaDatagram(
              chan,
              Uint8List.fromList([0x80, payloadType, 0, 1]),
            ),
            0,
          );
        }
        expect(transport.repairMediaChannel(chan), anyOf(0, 1));
        transport.closeMediaChannel(chan);
        expect(transport.repairMediaChannel(chan), -1);
        chan = null;

        Future<AppHandle> bind(String name, int endpoint) async {
          final client = await VeilClient.connect(socket);
          clients.add(client);
          final app = await client.bindNamed(
            namespace: 'media-ipc-test',
            name: name,
            endpointId: endpoint,
          );
          apps.add(app);
          return app;
        }

        final primary = await bind('same-app', 21);
        final secondary = await bind('same-app', 22);
        final screen = await bind('same-app', 24);
        final control = await bind('same-app', 25);
        final wrong = await bind('other-app', 23);
        expect(primary.appId, secondary.appId);
        expect(primary.appId, isNot(wrong.appId));
        chan = await primary.openRelayMediaChannel(
          dstNodeId: destination,
          dstAppId: primary.appId,
          dstEndpointId: 21,
          txKey: txKey,
          rxKey: rxKey,
          secondarySender: secondary,
          screenSender: screen,
        );
        expect(primary.mediaChannelStats(chan), isNotNull);
        expect(
          () => wrong.configureCallControl(chan!),
          throwsA(isA<VeilException>()),
        );
        expect(control.configureCallControl(chan), isTrue);
        expect(
          () => control.configureCallControl(chan!),
          throwsA(isA<VeilException>()),
          reason: 'configuration cannot replace an active sender',
        );
        expect(control.sendCallControl(chan, Uint8List(769)), isFalse);
        expect(control.sendCallControl(chan, Uint8List(0)), isFalse);
        expect(
          control.sendCallControl(chan, Uint8List.fromList([4, 5, 6])),
          isTrue,
        );
        expect(control.pollCallControl(chan), isEmpty);
        transport.closeMediaChannel(chan);
        expect(control.sendCallControl(chan, Uint8List.fromList([4])), isFalse);
        expect(control.pollCallControl(chan), isEmpty);
        chan = null;
        await expectLater(
          primary.openRelayMediaChannel(
            dstNodeId: destination,
            dstAppId: primary.appId,
            dstEndpointId: 21,
            txKey: txKey,
            rxKey: rxKey,
            secondarySender: wrong,
          ),
          throwsA(
            isA<VeilException>().having(
              (error) => error.toString(),
              'message',
              contains('same app identity'),
            ),
          ),
        );
        await expectLater(
          primary.openRelayMediaChannel(
            dstNodeId: destination,
            dstAppId: primary.appId,
            dstEndpointId: 21,
            txKey: txKey,
            rxKey: rxKey,
            secondarySender: secondary,
            screenSender: wrong,
          ),
          throwsA(
            isA<VeilException>().having(
              (error) => error.toString(),
              'message',
              contains('same app identity'),
            ),
          ),
        );
      } finally {
        if (chan != null) transport?.closeMediaChannel(chan);
        for (final app in apps.reversed) {
          await app.close();
        }
        for (final client in clients.reversed) {
          await client.close();
        }
        await transport?.dispose();
        await controller.dispose();
        expect(
          controller.lastStopWasAbandoned,
          isFalse,
          reason: 'test must stop its node',
        );
        await temp.delete(recursive: true);
      }
    },
    skip: enabled ? false : 'set VEIL_MEDIA_IPC_LIVE=1 + VEIL_FFI_DYLIB',
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
