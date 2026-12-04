import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';

import '../e2e/e2e_env.dart';

/// Uses fixture identities on loopback. Set XVEIL_TEST_VEIL_CLI (built with
/// allow-empty-seeds) and VEIL_FFI_DYLIB to matching native binaries.
void main() {
  final cli = Platform.environment['XVEIL_TEST_VEIL_CLI'];
  final library = Platform.environment['VEIL_FFI_DYLIB'];
  final enabled =
      cli != null && cli.isNotEmpty && library != null && library.isNotEmpty;

  test(
    'config-file nodes add a live peer and exchange messages after a restart',
    () async {
      final root = await Directory.systemTemp.createTemp('xs-');
      addTearDown(() => root.delete(recursive: true));
      final lib = DynamicLibrary.open(library!);

      final reserved = <ServerSocket>[];
      final ports = <int>[];
      try {
        for (var i = 0; i < 2; i++) {
          final socket = await ServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          reserved.add(socket);
          ports.add(socket.port);
        }
      } finally {
        await Future.wait(reserved.map((socket) => socket.close()));
      }

      Future<RealVeilStack> start(int index) async {
        final dir = Directory('${root.path}/$index');
        final cfg = File('${dir.path}/node.toml');
        final endpoints = localEndpointPlanFor(
          Platform.operatingSystem,
          runtimeDir: dir.path,
        );
        if (!await cfg.exists()) {
          await dir.create();
          final identity = await File(
            'test/native/fixtures/ratchet_state_identity_$index.toml',
          ).readAsString();
          await cfg.writeAsString(
            EmbeddedNode.composeConfig(
              identityToml: identity,
              listenTransport: 'tcp://127.0.0.1:${ports[index]}',
              ipcSocket: endpoints.ipcEndpoint(dir.path),
              adminSocket: endpoints.adminEndpoint(dir.path),
              useBundledSeeds: false,
              meetingPoints: const [],
              lib: lib,
            ),
          );
        }
        return RealVeilStack.start(
          veilCliPath: cli!,
          configPath: cfg.path,
          appSocketPath: endpoints.ipcSocket(dir.path),
        );
      }

      Future<void> waitForPeer(RealVeilStack from, RealVeilStack to) =>
          waitUntil(
            () async => (await from.transport.peers()).any(
              (peer) => peer.isActive && peer.nodeId == to.myInvite.nodeId,
            ),
            what: 'the configured peer has an active session',
            timeout: const Duration(seconds: 10),
          );

      Future<void> checkMessage(
        RealVeilStack from,
        RealVeilStack to,
        String text,
      ) async {
        final inbox = StreamIterator(to.transport.messages());
        try {
          final arrived = inbox.moveNext();
          await from.transport.send(
            to.myInvite.nodeId,
            Uint8List.fromList(utf8.encode(text)),
          );
          expect(
            await arrived.timeout(
              const Duration(seconds: 8),
              onTimeout: () => fail('peer did not receive "$text"'),
            ),
            isTrue,
          );
          expect(inbox.current.src, from.myInvite.nodeId);
          expect(utf8.decode(inbox.current.payload), text);
        } finally {
          await inbox.cancel();
        }
      }

      final b = await start(1);
      addTearDown(b.dispose);
      final peerCounts = <int>[];
      final peerObservation = b.transport.sessionCount().listen(peerCounts.add);
      addTearDown(peerObservation.cancel);
      Future<void> waitForCount(int count) => waitUntil(
        () async => peerCounts.lastOrNull == count,
        what: 'the session stream reports $count connected peers',
        timeout: const Duration(seconds: 10),
      );

      await waitForCount(0);
      final a = await start(0);
      try {
        expect(await a.transport.nodeId(), a.myInvite.nodeId);
        expect(await b.transport.nodeId(), b.myInvite.nodeId);
        await a.addContact(b.myInvite);
        await waitForPeer(a, b);
        await waitForCount(1);
        await checkMessage(a, b, 'first');
        await checkMessage(b, a, 'reply');
      } finally {
        await a.dispose();
      }
      await waitForCount(0);

      final reopened = await start(0);
      addTearDown(reopened.dispose);
      expect(reopened.myInvite.nodeId, a.myInvite.nodeId);
      await waitForPeer(reopened, b);
      await waitForCount(1);

      Future<(MessagingService, HiddenVolumeStorage)> messenger(
        RealVeilStack host,
        RealVeilStack peer,
      ) async {
        final storage = HiddenVolumeStorage(
          ({required password, required bool create}) => FakeKvLogStore(),
        );
        await storage.open(password: 'fixture');
        addTearDown(storage.close);
        await storage.upsertContact(
          Contact(nodeId: peer.myInvite.nodeId, status: ContactStatus.accepted),
        );
        final messaging = MessagingService(host.transport, storage);
        addTearDown(messaging.dispose);
        messaging.start();
        return (messaging, storage);
      }

      final (_, received) = await messenger(reopened, b);
      final (sending, sent) = await messenger(b, reopened);
      // The restarted CLI node has an empty ratchet cache. Its peer can still
      // send using the old session first, then recover through the outbox.
      final recipient = reopened.myInvite.nodeId;
      expect(await sending.sendText(recipient, 'after restart'), isTrue);
      await waitUntil(
        () async => (await sent.loadMessages(recipient.hex)).any(
          (m) =>
              m.body == 'after restart' && m.status == MessageStatus.delivered,
        ),
        what: 'the queued message is acknowledged after the peer restarts',
        timeout: const Duration(seconds: 20),
      );
      final inbox = await received.loadMessages(b.myInvite.nodeId.hex);
      expect(inbox.map((m) => m.body), ['after restart']);
    },
    skip: enabled ? false : 'set XVEIL_TEST_VEIL_CLI and VEIL_FFI_DYLIB',
    timeout: const Timeout(Duration(seconds: 80)),
  );
}
