import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';

import '../tool/mesh_android/physical_app.dart';

class _Wifi extends Fake implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => [
    ConnectivityResult.wifi,
  ];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _Mail extends Fake implements NostrChats {}

class _Routes extends Fake implements P2PEndpointService {}

void main() {
  testWidgets('mesh stand opens the current peer chat', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final root = Directory.systemTemp.createTempSync('mesh-chat-');
    addTearDown(() => root.deleteSync(recursive: true));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => root.path,
    );
    final store = HiddenVolumeStorage(
      ({required password, required bool create}) => FakeKvLogStore(),
    );
    await store.open(password: 'pw', createIfMissing: true);

    final invite = BootstrapInvite(
      publicKey: Uint8List(32),
      nonce: Uint8List(8),
    );
    final peer = NodeId.fromHex('aa' * 32);
    await store.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final client = LoopbackTransport(localNodeId: invite.nodeId);

    final chat = MessagingService(client, store, anonymous: false)..start();
    final app = PhysicalApp(
      stack: RealVeilStack.overParts(
        controller: StaticNodeController(NodeStatus.stopped),
        transport: client,
        myInvite: invite,
      ),
      self: invite.nodeId,
      peer: peer,
      store: store,
      service: chat,
      mail: _Mail(),
      endpoints: _Routes(),
      testConnectivity: _Wifi(),
    );
    // The app also starts filesystem-backed providers. Let real IO finish
    // while advancing the widget clock for navigation and storage debouncing.
    Future<void> pumpUntil(bool Function() done) async {
      for (var i = 0; i < 80 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    try {
      final opening = app.open();
      await pumpUntil(() => app.inChat);
      await opening;
      final queued = app.queueText('Queued on LTE');
      await pumpUntil(() => app.visible('Queued on LTE') != null);
      await queued;
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Queued on LTE', findRichText: true), findsOneWidget);
    } finally {
      var disposed = false;
      final closing = app
          .close()
          .then((_) => chat.dispose())
          .then((_) => client.dispose())
          .then((_) => store.close())
          .whenComplete(() => disposed = true);
      await pumpUntil(() => disposed);
      await closing;
    }
  });
}
